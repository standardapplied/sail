/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.io.IOException;
import java.time.Duration;
import java.util.Collection;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiConsumer;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * In-memory registry of live connected {@link RunnerSession} instances. Serializes session
 * registration/unregistration per {@code runnerId} over fixed lock stripes so reconnect superseding
 * and revocation races never invert DB online/offline status or leak lock entries, fails in-flight
 * futures on disconnect, dispatches bidirectional JSON RPCs, and manages per-session {@link
 * RunnerStreamMux} multiplexers.
 */
public final class RunnerRegistry {

  /** Reverse RPC handler invoked when a connected runner calls the control plane. */
  @FunctionalInterface
  public interface ReverseRpcHandler {
    Map<String, Object> handle(String runnerId, String method, Map<String, Object> params)
        throws Exception;
  }

  private static final int LOCK_STRIPES = 256;

  private final Object[] lockStripes = createStripes();
  private final ConcurrentHashMap<String, RunnerSession> sessions = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, RunnerStreamMux> muxes = new ConcurrentHashMap<>();
  private final AtomicReference<BiConsumer<String, Map<String, Object>>> turnEventSink;
  private final AtomicReference<BiConsumer<String, RunnerStreamFrame>> streamFrameSink;
  private final AtomicReference<ReverseRpcHandler> reverseRpcHandler =
      new AtomicReference<>(
          (runnerId, method, params) -> {
            throw new UnsupportedOperationException("Unsupported reverse runner RPC: " + method);
          });
  private final AtomicReference<Consumer<String>> onConnect = new AtomicReference<>(id -> {});
  private final AtomicReference<Consumer<String>> onDisconnect = new AtomicReference<>(id -> {});
  private final Consumer<String> onOffline;

  public RunnerRegistry(
      BiConsumer<String, Map<String, Object>> turnEventSink,
      BiConsumer<String, RunnerStreamFrame> streamFrameSink,
      Consumer<String> onOffline) {
    this.turnEventSink =
        new AtomicReference<>(Objects.requireNonNull(turnEventSink, "turnEventSink"));
    this.streamFrameSink =
        new AtomicReference<>(Objects.requireNonNull(streamFrameSink, "streamFrameSink"));
    this.onOffline = Objects.requireNonNull(onOffline, "onOffline");
  }

  public static RunnerRegistry defaultSinks(Consumer<String> onOffline) {
    return new RunnerRegistry((id, payload) -> {}, (id, frame) -> {}, onOffline);
  }

  public void setTurnEventSink(BiConsumer<String, Map<String, Object>> sink) {
    turnEventSink.set(Objects.requireNonNull(sink, "sink"));
  }

  public void setStreamFrameSink(BiConsumer<String, RunnerStreamFrame> sink) {
    streamFrameSink.set(Objects.requireNonNull(sink, "sink"));
  }

  public void setReverseRpcHandler(ReverseRpcHandler handler) {
    reverseRpcHandler.set(Objects.requireNonNull(handler, "handler"));
  }

  public void setOnConnect(Consumer<String> listener) {
    onConnect.set(Objects.requireNonNull(listener, "listener"));
  }

  public void setOnDisconnect(Consumer<String> listener) {
    onDisconnect.set(Objects.requireNonNull(listener, "listener"));
  }

  /**
   * Atomically verifies {@code activate} (e.g. door open and {@code markOnline} succeeded) and
   * registers {@code session} under the per-runner lock. Closes any superseded session outside the
   * lock so closing a stale socket never blocks the new connection.
   */
  public boolean activate(RunnerSession session, BooleanSupplier activate) {
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(activate, "activate");
    RunnerSession superseded;
    RunnerStreamMux supersededMux;
    var freshMux = new RunnerStreamMux(true, session::sendBinary, null);
    synchronized (lockFor(session.runnerId())) {
      if (!activate.getAsBoolean()) {
        return false;
      }
      superseded = sessions.put(session.runnerId(), session);
      supersededMux = muxes.put(session.runnerId(), freshMux);
    }
    if (supersededMux != null) {
      supersededMux.closeAll("superseded");
    }
    if (superseded != null && superseded != session) {
      superseded.close("superseded");
    }
    return true;
  }

  /**
   * Atomically unregisters {@code session} under the per-runner lock and runs {@code onOffline}
   * only when this session was the sole active session for {@code runnerId}.
   */
  public void deactivate(RunnerSession session) {
    Objects.requireNonNull(session, "session");
    RunnerStreamMux closedMux = null;
    var wentOffline = false;
    synchronized (lockFor(session.runnerId())) {
      if (sessions.remove(session.runnerId(), session)) {
        closedMux = muxes.remove(session.runnerId());
        onOffline.accept(session.runnerId());
        wentOffline = true;
      }
    }
    if (closedMux != null) {
      closedMux.closeAll("disconnected");
    }
    if (wentOffline) {
      onDisconnect.get().accept(session.runnerId());
    }
  }

  public Optional<RunnerSession> get(String runnerId) {
    if (runnerId == null) {
      return Optional.empty();
    }
    return Optional.ofNullable(sessions.get(runnerId)).filter(RunnerSession::isOpen);
  }

  public boolean isOnline(String runnerId) {
    return get(runnerId).isPresent();
  }

  public Collection<RunnerSession> activeSessions() {
    return List.copyOf(sessions.values());
  }

  /**
   * Immediately disconnects and closes the live tunnel for {@code runnerId}, marking it offline
   * under the per-runner lock so concurrent reconnects/revocations stay strictly ordered.
   */
  public void disconnect(String runnerId, String reason) {
    if (runnerId == null) {
      return;
    }
    RunnerSession removed;
    RunnerStreamMux removedMux = null;
    synchronized (lockFor(runnerId)) {
      removed = sessions.remove(runnerId);
      if (removed != null) {
        removedMux = muxes.remove(runnerId);
        onOffline.accept(runnerId);
      }
    }
    if (removedMux != null) {
      removedMux.closeAll(reason);
    }
    if (removed != null) {
      removed.close(reason);
      onDisconnect.get().accept(runnerId);
    }
  }

  public CompletableFuture<Map<String, Object>> rpc(
      String runnerId, String method, Map<String, Object> params, Duration timeout) {
    var session = get(runnerId);
    if (session.isEmpty()) {
      return CompletableFuture.failedFuture(new IOException("Runner is offline: " + runnerId));
    }
    return session.get().call(method, params, timeout);
  }

  public void sendBinary(String runnerId, RunnerStreamFrame frame) throws IOException {
    var session =
        get(runnerId).orElseThrow(() -> new IOException("Runner is offline: " + runnerId));
    session.sendBinary(frame);
  }

  /** Opens a flow-controlled binary stream to the connected runner {@code runnerId}. */
  public RunnerStreamMux.MultiplexedStream openStream(
      String runnerId, Map<String, Object> header, Duration timeout) throws IOException {
    var mux = muxes.get(runnerId);
    if (mux == null || !isOnline(runnerId)) {
      throw new IOException("Runner is offline: " + runnerId);
    }
    return mux.open(header, timeout);
  }

  void dispatchConnected(String runnerId) {
    var listener = onConnect.get();
    Thread.ofVirtual()
        .name("sail-runner-on-connect-" + runnerId)
        .start(
            () -> {
              try {
                listener.accept(runnerId);
              } catch (RuntimeException ignored) {
                var unused = ignored;
              }
            });
  }

  void dispatchTurnEvent(String runnerId, Map<String, Object> payload) {
    turnEventSink.get().accept(runnerId, payload);
  }

  void dispatchStreamFrame(String runnerId, RunnerStreamFrame frame) {
    var mux = muxes.get(runnerId);
    if (mux != null) {
      mux.onFrame(frame);
    }
    streamFrameSink.get().accept(runnerId, frame);
  }

  Map<String, Object> dispatchReverseRpc(String runnerId, String method, Map<String, Object> params)
      throws Exception {
    return reverseRpcHandler.get().handle(runnerId, method, params);
  }

  public void closeAll() {
    for (var id : List.copyOf(sessions.keySet())) {
      disconnect(id, "server-shutdown");
    }
  }

  private Object lockFor(String runnerId) {
    return lockStripes[Math.floorMod(runnerId.hashCode(), LOCK_STRIPES)];
  }

  private static Object[] createStripes() {
    var stripes = new Object[LOCK_STRIPES];
    for (int i = 0; i < LOCK_STRIPES; i++) {
      stripes[i] = new Object();
    }
    return stripes;
  }
}
