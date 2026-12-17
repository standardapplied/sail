/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.store.WakeStore;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Leased background worker claiming durable wakes from {@link WakeStore}, maintaining a resilient
 * virtual-thread lease heartbeat, and delegating precheck and execution handling to {@link
 * WakeClaimHandler}.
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

  /** Default production concurrency (distinct agents processed in parallel). */
  public static final int DEFAULT_WORKER_COUNT = 4;

  private static final long JOIN_TIMEOUT_MS = 5_000L;

  private final WakeStores stores;
  private final WakeClaimHandler claimHandler;
  private final String leaseOwner;
  private final Duration leaseDuration;
  private final Duration heartbeatInterval;
  private final Duration pollInterval;
  private final int workerCount;

  private final Object lifecycleLock = new Object();
  private final AtomicBoolean closed = new AtomicBoolean();
  private final CountDownLatch stopSignal = new CountDownLatch(1);
  private List<Thread> workerThreads = List.of();

  public WakeWorker(
      WakeStores stores, PrecheckRunner precheckRunner, WakeExecutor executor, String leaseOwner) {
    this(
        stores,
        precheckRunner,
        executor,
        null,
        leaseOwner,
        DEFAULT_LEASE_DURATION,
        DEFAULT_HEARTBEAT_INTERVAL,
        DEFAULT_POLL_INTERVAL,
        DEFAULT_TURN_BUSY_BACKOFF,
        RoutineStore.DEFAULT_AUTO_PAUSE_THRESHOLD,
        1);
  }

  public WakeWorker(
      WakeStores stores,
      PrecheckRunner precheckRunner,
      WakeExecutor executor,
      SessionPreparer sessionPreparer,
      String leaseOwner,
      int workerCount) {
    this(
        stores,
        precheckRunner,
        executor,
        sessionPreparer,
        leaseOwner,
        DEFAULT_LEASE_DURATION,
        DEFAULT_HEARTBEAT_INTERVAL,
        DEFAULT_POLL_INTERVAL,
        DEFAULT_TURN_BUSY_BACKOFF,
        RoutineStore.DEFAULT_AUTO_PAUSE_THRESHOLD,
        workerCount);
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
    this(
        stores,
        precheckRunner,
        executor,
        null,
        leaseOwner,
        leaseDuration,
        heartbeatInterval,
        pollInterval,
        turnBusyBackoff,
        autoPauseThreshold,
        1);
  }

  public WakeWorker(
      WakeStores stores,
      PrecheckRunner precheckRunner,
      WakeExecutor executor,
      SessionPreparer sessionPreparer,
      String leaseOwner,
      Duration leaseDuration,
      Duration heartbeatInterval,
      Duration pollInterval,
      Duration turnBusyBackoff,
      int autoPauseThreshold,
      int workerCount) {
    this.stores = Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(precheckRunner, "precheckRunner");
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
    if (workerCount < 1) {
      throw new IllegalArgumentException("workerCount must be at least 1: " + workerCount);
    }
    this.workerCount = workerCount;
    var dispatch =
        new WakeDispatch(
            this.stores, executor, sessionPreparer, validBusyBackoff, autoPauseThreshold);
    this.claimHandler = new WakeClaimHandler(this.stores, precheckRunner, dispatch, closed::get);
  }

  /**
   * Starts the background virtual polling thread(s) (idempotent, synchronized with {@link #close}).
   */
  public void start() {
    synchronized (lifecycleLock) {
      if (closed.get() || !workerThreads.isEmpty()) {
        return;
      }
      var started = new ArrayList<Thread>(workerCount);
      for (var i = 0; i < workerCount; i++) {
        var workerLeaseOwner = workerCount == 1 ? leaseOwner : leaseOwner + "#" + i;
        started.add(
            Thread.ofVirtual()
                .name("sail-wake-worker-" + workerLeaseOwner)
                .start(() -> pollLoop(workerLeaseOwner)));
      }
      workerThreads = List.copyOf(started);
    }
  }

  /**
   * Claims and processes at most one due wake synchronously. Returns {@code true} when a wake was
   * claimed and handled, {@code false} when no due wake was available.
   */
  public boolean processOne() {
    return processOneAs(leaseOwner);
  }

  private boolean processOneAs(String workerLeaseOwner) {
    var claimed = stores.wakes().claimNext(workerLeaseOwner, leaseDuration);
    if (claimed.isEmpty()) {
      return false;
    }
    var wake = claimed.get();
    var stopHeartbeatFlag = new AtomicBoolean();
    var stopHeartbeatLatch = new CountDownLatch(1);
    var heartbeat =
        Thread.ofVirtual()
            .name("sail-wake-heartbeat-" + wake.id())
            .start(
                () ->
                    runHeartbeat(
                        wake.id(), workerLeaseOwner, stopHeartbeatFlag, stopHeartbeatLatch));
    try {
      claimHandler.handle(wake, workerLeaseOwner);
    } finally {
      stopHeartbeatFlag.set(true);
      stopHeartbeatLatch.countDown();
      heartbeat.interrupt();
      joinPreservingInterrupt(heartbeat);
    }
    return true;
  }

  /** Stops polling, interrupts any blocked precheck/wait, and awaits all workers cleanly. */
  @Override
  public void close() {
    List<Thread> threadsToJoin;
    synchronized (lifecycleLock) {
      if (!closed.compareAndSet(false, true)) {
        return;
      }
      stopSignal.countDown();
      threadsToJoin = workerThreads;
      for (var thread : threadsToJoin) {
        thread.interrupt();
      }
    }
    for (var thread : threadsToJoin) {
      joinQuietly(thread);
    }
  }

  private void pollLoop(String workerLeaseOwner) {
    while (!closed.get()) {
      var handled = false;
      try {
        handled = processOneAs(workerLeaseOwner);
      } catch (RuntimeException ignored) {
        var unused = ignored;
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

  private void runHeartbeat(
      String wakeId, String workerLeaseOwner, AtomicBoolean stopFlag, CountDownLatch stopLatch) {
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
        if (!stores.wakes().renewLease(wakeId, workerLeaseOwner, leaseDuration)) {
          return;
        }
      } catch (RuntimeException ignored) {
        var unused = ignored;
      }
    }
  }

  private static Duration requireAtLeastOneMilli(Duration duration, String field) {
    Objects.requireNonNull(duration, field);
    if (duration.toMillis() < 1L) {
      throw new IllegalArgumentException(field + " must be at least 1ms: " + duration);
    }
    return duration;
  }

  private static void joinPreservingInterrupt(Thread thread) {
    var wasInterrupted = Thread.interrupted();
    try {
      thread.join(JOIN_TIMEOUT_MS);
    } catch (InterruptedException e) {
      wasInterrupted = true;
    } finally {
      if (wasInterrupted) {
        Thread.currentThread().interrupt();
      }
    }
  }

  private static void joinQuietly(Thread thread) {
    try {
      thread.join(JOIN_TIMEOUT_MS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }
}
