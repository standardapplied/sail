/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.nio.ByteBuffer;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;
import java.util.function.IntSupplier;

/**
 * Outbound WebSocket runner client built on JDK 25 {@link HttpClient#newWebSocketBuilder()}.
 * Authenticates via {@code Authorization: Bearer} header, announces {@code hello}, dispatches
 * inbound {@code rpc.req} calls to {@link RpcHandler}, relays binary {@link RunnerStreamFrame}s,
 * and reconnects with bounded exponential backoff.
 */
public final class RunnerClient implements AutoCloseable {

  @FunctionalInterface
  public interface RpcHandler {
    Map<String, Object> handle(String method, Map<String, Object> params) throws Exception;
  }

  public record Config(
      URI endpoint,
      String token,
      String kind,
      String os,
      String arch,
      Map<String, Object> capabilities,
      Duration initialBackoff,
      Duration maxBackoff) {

    public Config {
      Objects.requireNonNull(endpoint, "endpoint");
      Objects.requireNonNull(token, "token");
      Objects.requireNonNull(kind, "kind");
      Objects.requireNonNull(os, "os");
      Objects.requireNonNull(arch, "arch");
      capabilities = capabilities == null ? Map.of() : Map.copyOf(capabilities);
      Objects.requireNonNull(initialBackoff, "initialBackoff");
      Objects.requireNonNull(maxBackoff, "maxBackoff");
    }
  }

  private record ActiveSocket(WebSocket ws, CountDownLatch disconnected) {}

  private static final Duration SEND_TIMEOUT = Duration.ofSeconds(10);

  private final Config config;
  private final RpcHandler rpcHandler;
  private final Consumer<RunnerStreamFrame> streamHandler;
  private final IntSupplier activeComputers;
  private final HttpClient httpClient;
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final AtomicReference<ActiveSocket> activeSocket = new AtomicReference<>();
  private final ConcurrentHashMap<String, CompletableFuture<Map<String, Object>>> pendingReverse =
      new ConcurrentHashMap<>();
  private final AtomicReference<Runnable> onConnect = new AtomicReference<>(() -> {});
  private final AtomicReference<Runnable> onDisconnect = new AtomicReference<>(() -> {});
  private final Object sendLock = new Object();
  private volatile Thread loopThread;

  public RunnerClient(
      Config config,
      RpcHandler rpcHandler,
      Consumer<RunnerStreamFrame> streamHandler,
      IntSupplier activeComputers) {
    this.config = Objects.requireNonNull(config, "config");
    this.rpcHandler = Objects.requireNonNull(rpcHandler, "rpcHandler");
    this.streamHandler = Objects.requireNonNull(streamHandler, "streamHandler");
    this.activeComputers = Objects.requireNonNull(activeComputers, "activeComputers");
    this.httpClient = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).build();
  }

  public void setOnConnect(Runnable listener) {
    onConnect.set(Objects.requireNonNull(listener, "listener"));
  }

  public void setOnDisconnect(Runnable listener) {
    onDisconnect.set(Objects.requireNonNull(listener, "listener"));
  }

  public void startAsync() {
    this.loopThread = Thread.ofVirtual().name("sail-runner-client").start(this::runLoop);
  }

  public void runLoop() {
    this.loopThread = Thread.currentThread();
    var backoffMs = Math.max(10L, config.initialBackoff().toMillis());
    var maxMs = Math.max(backoffMs, config.maxBackoff().toMillis());
    while (!closed.get()) {
      var connected = connectOnce();
      if (closed.get()) {
        break;
      }
      if (connected) {
        backoffMs = Math.max(10L, config.initialBackoff().toMillis());
      }
      try {
        Thread.sleep(backoffMs);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        break;
      }
      backoffMs = Math.min(maxMs, backoffMs * 2L);
    }
  }

  public void sendTurnEvent(Map<String, Object> event) {
    var msg = new LinkedHashMap<String, Object>(event);
    msg.put("type", "turn.event");
    sendTextQuietly(YamlUtil.dumpJson(msg));
  }

  public void sendHeartbeat() {
    sendTextQuietly(
        YamlUtil.dumpJson(
            Map.of("type", "heartbeat", "active_computers", activeComputers.getAsInt())));
  }

  /**
   * Sends a reverse JSON RPC request from the worker to the control plane (e.g. {@code
   * company.call}, {@code auth.capture}, {@code terminal.event}).
   */
  public CompletableFuture<Map<String, Object>> call(
      String method, Map<String, Object> params, Duration timeout) {
    Objects.requireNonNull(method, "method");
    Objects.requireNonNull(timeout, "timeout");
    if (closed.get() || activeSocket.get() == null) {
      return CompletableFuture.failedFuture(new IOException("Runner client is not connected."));
    }
    var reqId = Ids.newId().toString();
    var future = new CompletableFuture<Map<String, Object>>();
    pendingReverse.put(reqId, future);
    var message = new LinkedHashMap<String, Object>();
    message.put("type", "rpc.req");
    message.put("id", reqId);
    message.put("method", method);
    message.put("params", params == null ? Map.of() : params);
    try {
      if (!sendText(null, YamlUtil.dumpJson(message))) {
        pendingReverse.remove(reqId, future);
        future.completeExceptionally(new IOException("Runner client is not connected."));
        return future;
      }
    } catch (Exception e) {
      pendingReverse.remove(reqId, future);
      if (e instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
      future.completeExceptionally(
          e instanceof IOException io ? io : new IOException("Failed to send reverse RPC.", e));
      return future;
    }
    if (closed.get() || activeSocket.get() == null) {
      if (pendingReverse.remove(reqId, future)) {
        future.completeExceptionally(new IOException("Runner client disconnected."));
      }
      return future;
    }
    return future
        .orTimeout(timeout.toMillis(), TimeUnit.MILLISECONDS)
        .whenComplete((ignored, error) -> pendingReverse.remove(reqId, future));
  }

  public void sendBinary(RunnerStreamFrame frame) {
    synchronized (sendLock) {
      var current = activeSocket.get();
      if (closed.get() || current == null) {
        throw new IllegalStateException("Runner client is not connected.");
      }
      try {
        current
            .ws()
            .sendBinary(ByteBuffer.wrap(frame.encode()), true)
            .get(SEND_TIMEOUT.toMillis(), TimeUnit.MILLISECONDS);
      } catch (Exception e) {
        if (e instanceof InterruptedException) {
          Thread.currentThread().interrupt();
        }
        abortSocketLocked(current);
        throw new IllegalStateException("Failed to send runner binary frame.", e);
      }
    }
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    synchronized (sendLock) {
      var current = activeSocket.getAndSet(null);
      if (current != null) {
        try {
          current.ws().sendClose(WebSocket.NORMAL_CLOSURE, "shutdown").get(2, TimeUnit.SECONDS);
        } catch (Exception ignored) {
          current.ws().abort();
        }
        current.disconnected().countDown();
      }
    }
    failPendingReverse("shutdown");
    var thread = loopThread;
    if (thread != null && thread != Thread.currentThread()) {
      thread.interrupt();
      try {
        thread.join(2000);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
    httpClient.shutdown();
    try {
      if (!httpClient.awaitTermination(Duration.ofSeconds(2))) {
        httpClient.shutdownNow();
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      httpClient.shutdownNow();
    }
  }

  private boolean connectOnce() {
    var disconnected = new CountDownLatch(1);
    var openedSocket = new AtomicReference<WebSocket>();
    var attemptCancelled = new AtomicBoolean(false);
    var listener =
        new RunnerFrameListener(
            ws -> registerOpenedSocket(ws, disconnected, openedSocket, attemptCancelled),
            disconnected,
            (ws, text) ->
                RunnerFrameListener.dispatchInboundText(
                    text, rpcHandler, this::completeReverseRpc, json -> sendRpcResponse(ws, json)),
            streamHandler);
    WebSocket ws;
    try {
      ws =
          httpClient
              .newWebSocketBuilder()
              .header("Authorization", "Bearer " + config.token())
              .connectTimeout(Duration.ofSeconds(10))
              .buildAsync(config.endpoint(), listener)
              .join();
    } catch (Exception e) {
      cleanupFailedOpen(openedSocket, attemptCancelled, disconnected);
      return false;
    }
    ActiveSocket current = null;
    synchronized (sendLock) {
      var active = activeSocket.get();
      if (!closed.get() && active != null && active.ws() == ws) {
        current = active;
      }
    }
    if (current == null) {
      ws.abort();
      disconnected.countDown();
      failPendingReverse("disconnected");
      return false;
    }
    var connected = false;
    try {
      if (!sendHello(ws)) {
        ws.abort();
        disconnected.countDown();
        return false;
      }
      connected = true;
      onConnect.get().run();
      disconnected.await();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      ws.abort();
    } catch (Exception ignored) {
      ws.abort();
      return false;
    } finally {
      synchronized (sendLock) {
        activeSocket.compareAndSet(current, null);
      }
      failPendingReverse("disconnected");
      if (connected) {
        onDisconnect.get().run();
      }
    }
    return true;
  }

  private boolean registerOpenedSocket(
      WebSocket ws,
      CountDownLatch disconnected,
      AtomicReference<WebSocket> openedSocket,
      AtomicBoolean attemptCancelled) {
    synchronized (sendLock) {
      if (closed.get() || attemptCancelled.get()) {
        return false;
      }
      openedSocket.set(ws);
      activeSocket.set(new ActiveSocket(ws, disconnected));
      return true;
    }
  }

  private void cleanupFailedOpen(
      AtomicReference<WebSocket> openedSocket,
      AtomicBoolean attemptCancelled,
      CountDownLatch disconnected) {
    WebSocket opened;
    synchronized (sendLock) {
      attemptCancelled.set(true);
      opened = openedSocket.get();
      if (opened != null) {
        var active = activeSocket.get();
        if (active != null && active.ws() == opened) {
          activeSocket.compareAndSet(active, null);
        }
      }
    }
    if (opened != null) {
      opened.abort();
      disconnected.countDown();
      failPendingReverse("disconnected");
    }
  }

  private boolean sendHello(WebSocket ws) throws Exception {
    var hello = new LinkedHashMap<String, Object>();
    hello.put("type", "hello");
    hello.put("kind", config.kind());
    hello.put("os", config.os());
    hello.put("arch", config.arch());
    hello.put("capabilities", config.capabilities());
    hello.put("active_computers", activeComputers.getAsInt());
    return sendText(ws, YamlUtil.dumpJson(hello));
  }

  private boolean sendText(WebSocket expected, String json) throws Exception {
    synchronized (sendLock) {
      var current = activeSocket.get();
      if (closed.get() || current == null || (expected != null && current.ws() != expected)) {
        return false;
      }
      try {
        current.ws().sendText(json, true).get(SEND_TIMEOUT.toMillis(), TimeUnit.MILLISECONDS);
        return true;
      } catch (Exception e) {
        abortSocketLocked(current);
        throw e;
      }
    }
  }

  private void abortSocketLocked(ActiveSocket current) {
    current.ws().abort();
    current.disconnected().countDown();
    activeSocket.compareAndSet(current, null);
  }

  private void sendRpcResponse(WebSocket target, String json) {
    try {
      sendText(target, json);
    } catch (Exception e) {
      if (e instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
    }
  }

  @SuppressWarnings("unchecked")
  private void completeReverseRpc(Map<String, Object> message) {
    var reqId = message.get("id") instanceof String value ? value : null;
    if (reqId == null) {
      return;
    }
    var future = pendingReverse.remove(reqId);
    if (future == null) {
      return;
    }
    if (Boolean.TRUE.equals(message.get("ok"))) {
      var result =
          message.get("result") instanceof Map<?, ?> map
              ? (Map<String, Object>) map
              : Map.<String, Object>of();
      future.complete(result);
    } else {
      var error =
          message.get("error") instanceof String value ? value : "Control-plane RPC failed.";
      future.completeExceptionally(new IOException(error));
    }
  }

  private void failPendingReverse(String reason) {
    var failure = new IOException("Runner disconnected: " + reason);
    for (var entry : pendingReverse.entrySet()) {
      if (pendingReverse.remove(entry.getKey(), entry.getValue())) {
        entry.getValue().completeExceptionally(failure);
      }
    }
  }

  private void sendTextQuietly(String json) {
    try {
      sendText(null, json);
    } catch (Exception e) {
      if (e instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
    }
  }
}
