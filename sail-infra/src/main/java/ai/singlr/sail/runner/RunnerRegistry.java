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
import java.util.function.BiConsumer;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * In-memory registry of live connected {@link RunnerSession} instances. Serializes session
 * registration/unregistration per {@code runnerId} so reconnect superseding and revocation races
 * never invert DB online/offline status, fails in-flight futures on disconnect, and dispatches JSON
 * RPCs and binary stream frames by runner id.
 */
public final class RunnerRegistry {

  private final ConcurrentHashMap<String, RunnerSession> sessions = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Object> runnerLocks = new ConcurrentHashMap<>();
  private final BiConsumer<String, Map<String, Object>> turnEventSink;
  private final BiConsumer<String, RunnerStreamFrame> streamFrameSink;
  private final Consumer<String> onOffline;

  public RunnerRegistry(
      BiConsumer<String, Map<String, Object>> turnEventSink,
      BiConsumer<String, RunnerStreamFrame> streamFrameSink,
      Consumer<String> onOffline) {
    this.turnEventSink = Objects.requireNonNull(turnEventSink, "turnEventSink");
    this.streamFrameSink = Objects.requireNonNull(streamFrameSink, "streamFrameSink");
    this.onOffline = Objects.requireNonNull(onOffline, "onOffline");
  }

  public static RunnerRegistry defaultSinks(Consumer<String> onOffline) {
    return new RunnerRegistry((id, payload) -> {}, (id, frame) -> {}, onOffline);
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
    synchronized (lockFor(session.runnerId())) {
      if (!activate.getAsBoolean()) {
        return false;
      }
      superseded = sessions.put(session.runnerId(), session);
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
    synchronized (lockFor(session.runnerId())) {
      if (sessions.remove(session.runnerId(), session)) {
        onOffline.accept(session.runnerId());
      }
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
    synchronized (lockFor(runnerId)) {
      removed = sessions.remove(runnerId);
      if (removed != null) {
        onOffline.accept(runnerId);
      }
    }
    if (removed != null) {
      removed.close(reason);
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

  void dispatchTurnEvent(String runnerId, Map<String, Object> payload) {
    turnEventSink.accept(runnerId, payload);
  }

  void dispatchStreamFrame(String runnerId, RunnerStreamFrame frame) {
    streamFrameSink.accept(runnerId, frame);
  }

  public void closeAll() {
    for (var id : List.copyOf(sessions.keySet())) {
      disconnect(id, "server-shutdown");
    }
  }

  private Object lockFor(String runnerId) {
    return runnerLocks.computeIfAbsent(runnerId, ignored -> new Object());
  }
}
