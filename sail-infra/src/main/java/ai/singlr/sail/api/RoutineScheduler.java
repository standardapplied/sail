/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import java.time.Duration;
import java.time.InstantSource;
import java.util.Objects;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Semaphore;

/**
 * Periodic scheduler for due company routines and attached scheduled triggers: runs every {@value
 * #INTERVAL_SECONDS} seconds via {@link PeriodicPass}, atomically claims due items, and dispatches
 * them on a bounded virtual thread executor.
 */
public final class RoutineScheduler implements AutoCloseable {

  static final int INTERVAL_SECONDS = 15;
  static final Duration INTERVAL = Duration.ofSeconds(INTERVAL_SECONDS);
  static final int DEFAULT_MAX_CONCURRENT = 4;

  private final RoutineStore routines;
  private final RoutineTriggerStore triggers;
  private final RoutineRunner runner;
  private final InstantSource clock;
  private final int maxConcurrent;
  private final Semaphore permits;
  private final ExecutorService executor;
  private final PeriodicPass pass;

  public RoutineScheduler(
      RoutineStore routines, RoutineRunner runner, InstantSource clock, int maxConcurrent) {
    this(routines, null, runner, clock, maxConcurrent);
  }

  public RoutineScheduler(
      RoutineStore routines,
      RoutineTriggerStore triggers,
      RoutineRunner runner,
      InstantSource clock,
      int maxConcurrent) {
    this.routines = Objects.requireNonNull(routines, "routines");
    this.triggers = triggers;
    this.runner = Objects.requireNonNull(runner, "runner");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.maxConcurrent = Math.max(1, maxConcurrent);
    this.permits = new Semaphore(this.maxConcurrent);
    this.executor =
        Executors.newThreadPerTaskExecutor(Thread.ofVirtual().name("sail-routine-", 0).factory());
    this.pass = new PeriodicPass("routines", this::tick);
  }

  /** Starts the 15-second periodic routine claim pass. */
  public void start() {
    pass.start(INTERVAL);
  }

  /** Claims up to {@code maxConcurrent} due routines and scheduled triggers and dispatches them. */
  public int tick() {
    var now = clock.instant();
    var claimed = routines.claimDue(now, maxConcurrent);
    for (var item : claimed) {
      dispatchAsync(() -> runner.execute(item, null));
    }
    var count = claimed.size();
    if (triggers != null) {
      var dueTriggers = triggers.claimDueScheduled(now, maxConcurrent);
      for (var item : dueTriggers) {
        dispatchAsync(() -> runner.executeTrigger(item, null, null));
      }
      count += dueTriggers.size();
    }
    return count;
  }

  private void dispatchAsync(Runnable work) {
    executor.execute(
        () -> {
          permits.acquireUninterruptibly();
          try {
            work.run();
          } finally {
            permits.release();
          }
        });
  }

  @Override
  public void close() {
    pass.close();
    executor.close();
  }
}
