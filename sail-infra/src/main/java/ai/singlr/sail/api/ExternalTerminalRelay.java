/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.StreamLog;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.BiConsumer;
import java.util.function.BooleanSupplier;

/**
 * Tracks the database watermark and in-process dedup set used to relay {@code
 * terminal.sessions.changed} events committed by another OS process (such as {@code sail-pty-host})
 * into {@link StreamHub}. Kept independent from in-process event publication so neither later
 * in-process writes nor newly opened streams can hide an unpolled external row from existing
 * connections.
 */
final class ExternalTerminalRelay {

  private final AtomicLong highWaterSeq = new AtomicLong();
  private final Set<Long> inProcessSeqs = ConcurrentHashMap.newKeySet();
  private volatile BooleanSupplier externalSubscribers = () -> false;
  private volatile boolean externalWasActive;

  void setExternalSubscribers(BooleanSupplier supplier) {
    this.externalSubscribers = Objects.requireNonNull(supplier, "supplier");
  }

  /**
   * Initializes the relay watermark when the hub transitions from zero to one open connection,
   * dropping any stale in-process tracking entries from prior connections.
   */
  void resetTo(long position) {
    highWaterSeq.set(position);
    inProcessSeqs.clear();
    externalWasActive = externalSubscribers.getAsBoolean();
  }

  void resetIfIdle(long position) {
    if (!externalSubscribers.getAsBoolean()) {
      resetTo(position);
    }
  }

  /** Records an in-process personal relay event so external polling skips it. */
  void recordInProcessIfActive(boolean hasConnections, StreamLog.Event event) {
    if (!hasConnections && !externalSubscribers.getAsBoolean()) {
      return;
    }
    if (event.type() == StreamLog.EventType.TERMINAL_SESSIONS_CHANGED
        || event.type() == StreamLog.EventType.AGENT_AUTH_CHANGED) {
      inProcessSeqs.add(event.seq());
    }
  }

  /**
   * Queries {@code log} past the relay watermark, forwards each external {@code
   * terminal.sessions.changed} event to {@code deliver}, advances the watermark, and prunes tracked
   * in-process sequences up to the new watermark.
   */
  int relayIfActive(
      boolean hasConnections,
      StreamLog log,
      int limit,
      BiConsumer<StreamLog.Event, StreamLog.Audience> deliver) {
    var externalActive = externalSubscribers.getAsBoolean();
    if (!hasConnections && !externalActive) {
      externalWasActive = false;
      return 0;
    }
    if (!hasConnections && !externalWasActive) {
      resetTo(log.position());
      return 0;
    }
    externalWasActive = externalActive;
    var count = new int[1];
    var advanced =
        log.relayExternalTerminalSessions(
            highWaterSeq::get,
            limit,
            event -> {
              if (inProcessSeqs.remove(event.seq())) {
                return;
              }
              deliver.accept(event, StreamLog.Audience.personOnly(event.personId()));
              count[0]++;
            });
    highWaterSeq.accumulateAndGet(advanced, Math::max);
    inProcessSeqs.removeIf(seq -> seq <= advanced);
    return count[0];
  }
}
