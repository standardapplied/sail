/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.io.OutputStream;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;

/**
 * One live connected runner WebSocket session. Multiplexes bidirectional JSON RPC
 * requests/responses, runner {@code turn.event} messages, and binary {@link RunnerStreamFrame}s
 * over a single outbound connection.
 */
public final class RunnerSession {

  private static final int MAX_CONCURRENT_REVERSE_RPCS = 64;
  private static final long CLOSE_FRAME_TIMEOUT_MS = 500L;

  /** Callbacks invoked when the runner reports metadata or emits events. */
  public interface Callbacks {
    default void onHello(String runnerId, Map<String, Object> payload) {}

    default void onHeartbeat(String runnerId, Map<String, Object> payload) {}

    default void onTurnEvent(String runnerId, Map<String, Object> payload) {}

    default void onStreamFrame(String runnerId, RunnerStreamFrame frame) {}

    default Map<String, Object> onRpcRequest(
        String runnerId, String method, Map<String, Object> params) throws Exception {
      throw new UnsupportedOperationException("Unsupported reverse runner RPC: " + method);
    }
  }

  private final RunnerStore.Runner runner;
  private final OutputStream out;
  private final Runnable closeSocket;
  private final InstantSource clock;
  private final Callbacks callbacks;
  private final Object writeLock = new Object();
  private final ConcurrentHashMap<String, CompletableFuture<Map<String, Object>>> pending =
      new ConcurrentHashMap<>();
  private final Semaphore reverseRpcPermits = new Semaphore(MAX_CONCURRENT_REVERSE_RPCS);
  private final AtomicReference<Instant> lastActivity;
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final AtomicBoolean pingInFlight = new AtomicBoolean(false);

  public RunnerSession(
      RunnerStore.Runner runner,
      OutputStream out,
      Runnable closeSocket,
      InstantSource clock,
      Callbacks callbacks) {
    this.runner = Objects.requireNonNull(runner, "runner");
    this.out = Objects.requireNonNull(out, "out");
    this.closeSocket = Objects.requireNonNull(closeSocket, "closeSocket");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.callbacks = Objects.requireNonNull(callbacks, "callbacks");
    this.lastActivity = new AtomicReference<>(clock.instant());
  }

  public RunnerStore.Runner runner() {
    return runner;
  }

  public String runnerId() {
    return runner.id();
  }

  public boolean isOpen() {
    return !closed.get();
  }

  public void touch() {
    lastActivity.set(clock.instant());
  }

  public boolean isStale(Duration timeout) {
    return Duration.between(lastActivity.get(), clock.instant()).compareTo(timeout) > 0;
  }

  public CompletableFuture<Map<String, Object>> call(
      String method, Map<String, Object> params, Duration timeout) {
    Objects.requireNonNull(method, "method");
    Objects.requireNonNull(timeout, "timeout");
    if (closed.get()) {
      return CompletableFuture.failedFuture(
          new IOException("Runner session is closed: " + runner.id()));
    }
    var reqId = Ids.newId().toString();
    var future = new CompletableFuture<Map<String, Object>>();
    pending.put(reqId, future);
    var message = new LinkedHashMap<String, Object>();
    message.put("type", "rpc.req");
    message.put("id", reqId);
    message.put("method", method);
    message.put("params", params == null ? Map.of() : params);
    try {
      sendText(YamlUtil.dumpJson(message));
    } catch (IOException e) {
      pending.remove(reqId, future);
      future.completeExceptionally(e);
      return future;
    }
    if (closed.get()) {
      if (pending.remove(reqId, future)) {
        future.completeExceptionally(new IOException("Runner session closed: " + runner.id()));
      }
      return future;
    }
    return future
        .orTimeout(timeout.toMillis(), TimeUnit.MILLISECONDS)
        .whenComplete((ignored, error) -> pending.remove(reqId, future));
  }

  /**
   * Atomically runs {@code activate} and writes the RFC 6455 {@code 101 Switching Protocols}
   * response while holding {@code writeLock}, guaranteeing no concurrent ping, RPC, or close frame
   * can interleave with or precede the HTTP upgrade response on the wire.
   */
  boolean runUpgrade(BooleanSupplier activate, String wsKey) throws IOException {
    synchronized (writeLock) {
      if (!activate.getAsBoolean()) {
        return false;
      }
      WebSocketHandshake.writeSwitchingProtocols(out, wsKey);
      return true;
    }
  }

  public void sendBinary(RunnerStreamFrame frame) throws IOException {
    Objects.requireNonNull(frame, "frame");
    synchronized (writeLock) {
      if (closed.get()) {
        throw new IOException("Runner session is closed: " + runner.id());
      }
      WebSocketCodec.writeBinary(out, frame.encode());
    }
  }

  public boolean tryBeginPing() {
    return !closed.get() && pingInFlight.compareAndSet(false, true);
  }

  public void endPing() {
    pingInFlight.set(false);
  }

  public void sendPing(byte[] payload) throws IOException {
    synchronized (writeLock) {
      if (closed.get()) {
        throw new IOException("Runner session is closed: " + runner.id());
      }
      WebSocketCodec.writePing(out, payload);
    }
  }

  public void sendPong(byte[] payload) throws IOException {
    synchronized (writeLock) {
      if (closed.get()) {
        return;
      }
      WebSocketCodec.writePong(out, payload);
    }
  }

  public void handleText(String json) {
    touch();
    var message = YamlUtil.parseJsonLine(json, WebSocketCodec.MAX_FRAME_BYTES);
    var type = message.get("type") instanceof String value ? value : "";
    switch (type) {
      case "rpc.res" -> RunnerSessionRpc.completeRpc(pending, message);
      case "rpc.req" ->
          RunnerSessionRpc.dispatchReverseRpc(
              runner.id(), message, reverseRpcPermits, callbacks, this::sendText);
      case "hello" -> callbacks.onHello(runner.id(), message);
      case "heartbeat" -> callbacks.onHeartbeat(runner.id(), message);
      case "turn.event" -> callbacks.onTurnEvent(runner.id(), message);
      default -> {}
    }
  }

  public void handleBinary(byte[] payload) {
    touch();
    callbacks.onStreamFrame(runner.id(), RunnerStreamFrame.decode(payload));
  }

  /** Cleanly closes with a WebSocket Close frame (code 1000) and fails all in-flight RPCs. */
  public void close(String reason) {
    closeWithCode(1000, reason, true);
  }

  /** Cleanly closes with an explicit WebSocket Close status code (e.g. 1002 or 1003). */
  public void closeWithCode(int code, String reason) {
    closeWithCode(code, reason, true);
  }

  /**
   * Aborts the socket immediately without writing a Close frame so a stalled/blackholed peer TCP
   * buffer can never block the dead-peer reaper.
   */
  public void abort(String reason) {
    closeWithCode(1006, reason, false);
  }

  private void closeWithCode(int code, String reason, boolean sendCloseFrame) {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    if (sendCloseFrame) {
      var writer =
          Thread.ofVirtual()
              .name("sail-runner-close")
              .start(
                  () -> {
                    try {
                      synchronized (writeLock) {
                        WebSocketCodec.writeClose(out, code, reason);
                      }
                    } catch (IOException ignored) {
                      var unused = ignored;
                    }
                  });
      try {
        writer.join(CLOSE_FRAME_TIMEOUT_MS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
    closeSocket.run();
    var failure = new IOException("Runner disconnected: " + reason);
    for (var entry : pending.entrySet()) {
      if (pending.remove(entry.getKey(), entry.getValue())) {
        entry.getValue().completeExceptionally(failure);
      }
    }
  }

  private void sendText(String json) throws IOException {
    synchronized (writeLock) {
      if (closed.get()) {
        throw new IOException("Runner session is closed: " + runner.id());
      }
      WebSocketCodec.writeText(out, json);
    }
  }
}
