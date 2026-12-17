/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import java.time.Duration;
import java.util.Objects;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Leased background worker claiming durable wakes from {@link ai.singlr.sail.store.WakeStore},
 * maintaining a resilient virtual-thread lease heartbeat, running trusted routine {@link
 * PrecheckRunner} gates before opening any turn or cold trace, and delegating execution to {@link
 * WakeExecutor}.
 */
public final class WakeWorker implements AutoCloseable {

  /** Default lease duration per claimed wake. */
  public static final Duration DEFAULT_LEASE_DURATION = Duration.ofSeconds(90);

  /** Default virtual-thread lease heartbeat interval (30 s). */
  public static final Duration DEFAULT_HEARTBEAT_INTERVAL = Duration.ofSeconds(30);

  /** Default poll interval when the wake queue is idle. */
  public static final Duration DEFAULT_POLL_INTERVAL = Duration.ofMillis(250);

  /** Short reschedule delay when a thread already holds another open turn. */
  public static final Duration DEFAULT_TURN_BUSY_BACKOFF = Duration.ofSeconds(15);

  private static final long JOIN_TIMEOUT_MS = 5_000L;

  private final WakeStores stores;
  private final PrecheckRunner precheckRunner;
  private final WakeDispatch dispatch;
  private final String leaseOwner;
  private final Duration leaseDuration;
  private final Duration heartbeatInterval;
  private final Duration pollInterval;

  private final Object lifecycleLock = new Object();
  private final AtomicBoolean closed = new AtomicBoolean();
  private final CountDownLatch stopSignal = new CountDownLatch(1);
  private Thread workerThread;

  public WakeWorker(
      WakeStores stores, PrecheckRunner precheckRunner, WakeExecutor executor, String leaseOwner) {
    this(
        stores,
        precheckRunner,
        executor,
        leaseOwner,
        DEFAULT_LEASE_DURATION,
        DEFAULT_HEARTBEAT_INTERVAL,
        DEFAULT_POLL_INTERVAL,
        DEFAULT_TURN_BUSY_BACKOFF,
        RoutineStore.DEFAULT_AUTO_PAUSE_THRESHOLD);
  }

  public WakeWorker(
      WakeStores stores,
      PrecheckRunner precheckRunner,
      WakeExecutor executor,
      String leaseOwner,
      Duration leaseDuration,
      Duration heartbeatInterval,
      Duration pollInterval,
      Duration turnBusyBackoff,
      int autoPauseThreshold) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.precheckRunner = Objects.requireNonNull(precheckRunner, "precheckRunner");
    Objects.requireNonNull(executor, "executor");
    this.leaseOwner = Strings.requireNonBlank(leaseOwner, "leaseOwner").trim();
    this.leaseDuration = requireAtLeastOneMilli(leaseDuration, "leaseDuration");
    this.heartbeatInterval = requireAtLeastOneMilli(heartbeatInterval, "heartbeatInterval");
    if (this.heartbeatInterval.compareTo(this.leaseDuration) >= 0) {
      throw new IllegalArgumentException(
          "heartbeatInterval ("
              + this.heartbeatInterval
              + ") must be strictly less than leaseDuration ("
              + this.leaseDuration
              + ")");
    }
    this.pollInterval = requireAtLeastOneMilli(pollInterval, "pollInterval");
    var validBusyBackoff = requireAtLeastOneMilli(turnBusyBackoff, "turnBusyBackoff");
    if (autoPauseThreshold < 1) {
      throw new IllegalArgumentException(
          "autoPauseThreshold must be at least 1: " + autoPauseThreshold);
    }
    this.dispatch =
        new WakeDispatch(
            this.stores, executor, this.leaseOwner, validBusyBackoff, autoPauseThreshold);
  }

  /**
   * Starts the background virtual polling thread (idempotent, synchronized with {@link #close}).
   */
  public void start() {
    synchronized (lifecycleLock) {
      if (closed.get() || workerThread != null) {
        return;
      }
      workerThread =
          Thread.ofVirtual().name("sail-wake-worker-" + leaseOwner).start(this::pollLoop);
    }
  }

  /**
   * Claims and processes at most one due wake synchronously. Returns {@code true} when a wake was
   * claimed and handled, {@code false} when no due wake was available.
   */
  public boolean processOne() {
    var claimed = stores.wakes().claimNext(leaseOwner, leaseDuration);
    if (claimed.isEmpty()) {
      return false;
    }
    var wake = claimed.get();
    var stopHeartbeatFlag = new AtomicBoolean();
    var stopHeartbeatLatch = new CountDownLatch(1);
    var heartbeat =
        Thread.ofVirtual()
            .name("sail-wake-heartbeat-" + wake.id())
            .start(() -> runHeartbeat(wake.id(), stopHeartbeatFlag, stopHeartbeatLatch));
    try {
      var payload = WakeDispatch.parsePayload(wake.payloadJson());
      var routineId = WakeDispatch.stringField(payload, "routine_id", null);
      Routine routine =
          routineId != null && stores.routines() != null
              ? stores.routines().findById(routineId).orElse(null)
              : null;
      if (routine != null && !routine.enabled()) {
        stores.wakes().markSkippedPrecheck(wake.id(), leaseOwner, "Routine disabled");
        return true;
      }
      if (routine != null && !Strings.isBlank(routine.precheckCommand())) {
        var check = precheckRunner.run(routine.precheckCommand());
        if (!check.shouldWake()) {
          stores.wakes().markSkippedPrecheck(wake.id(), leaseOwner, check.summary());
          return true;
        }
      }
      dispatch.executeClaimed(wake, routine, payload);
    } catch (Throwable failure) {
      safeFailLease(wake.id(), failure);
      if (failure instanceof Error err) {
        throw err;
      }
    } finally {
      stopHeartbeatFlag.set(true);
      stopHeartbeatLatch.countDown();
      joinQuietly(heartbeat);
    }
    return true;
  }

  /** Stops polling, interrupts any blocked precheck/wait, and awaits the worker cleanly. */
  @Override
  public void close() {
    Thread thread;
    synchronized (lifecycleLock) {
      if (!closed.compareAndSet(false, true)) {
        return;
      }
      stopSignal.countDown();
      thread = workerThread;
      if (thread != null) {
        thread.interrupt();
      }
    }
    if (thread != null) {
      joinQuietly(thread);
    }
  }

  private void pollLoop() {
    while (!closed.get()) {
      var handled = false;
      try {
        handled = processOne();
      } catch (RuntimeException ignored) {
        // Keep polling after transient store/loop errors until closed.
      }
      if (!handled) {
        try {
          if (stopSignal.await(pollInterval.toMillis(), TimeUnit.MILLISECONDS)) {
            return;
          }
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
          return;
        }
      }
    }
  }

  private void runHeartbeat(String wakeId, AtomicBoolean stopFlag, CountDownLatch stopLatch) {
    while (!stopFlag.get()) {
      try {
        if (stopLatch.await(heartbeatInterval.toMillis(), TimeUnit.MILLISECONDS)
            || stopFlag.get()) {
          return;
        }
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        return;
      }
      try {
        if (!stores.wakes().renewLease(wakeId, leaseOwner, leaseDuration)) {
          return;
        }
      } catch (RuntimeException ignored) {
        // Retry on the next heartbeat interval until stopFlag is set or lease ownership is lost.
      }
    }
  }

  private void safeFailLease(String wakeId, Throwable failure) {
    var msg =
        Strings.isBlank(failure.getMessage())
            ? failure.getClass().getSimpleName()
            : failure.getMessage();
    try {
      stores.wakes().markFailed(wakeId, leaseOwner, msg, false);
    } catch (RuntimeException ignored) {
      // Best-effort lease release on unexpected failure.
    }
  }

  private static Duration requireAtLeastOneMilli(Duration duration, String field) {
    Objects.requireNonNull(duration, field);
    if (duration.toMillis() < 1L) {
      throw new IllegalArgumentException(field + " must be at least 1ms: " + duration);
    }
    return duration;
  }

  private static void joinQuietly(Thread thread) {
    try {
      thread.join(JOIN_TIMEOUT_MS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }
}
