/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import java.time.Duration;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * One recurring maintenance pass on its own single-threaded scheduler: passes never overlap (a slow
 * pass makes the next tick a no-op rather than stacking), a throwing pass — {@link Throwable}
 * included, since an escaped {@link Error} would silently cancel every future tick — is logged with
 * its stack and never cancels the schedule, and {@link #close()} stops the timer after waiting out
 * any in-flight pass, so shutdown never interrupts a half-applied reconciliation. A tick that finds
 * a pass still running is skipped and said once, not again until a pass has finished. Shared by the
 * reconciliation loops so their scheduling discipline cannot drift apart.
 */
final class PeriodicPass implements AutoCloseable {

  private final String name;
  private final Runnable pass;
  private final ScheduledExecutorService scheduler;
  private final AtomicBoolean running = new AtomicBoolean();
  private final AtomicBoolean skipSaid = new AtomicBoolean();

  PeriodicPass(String name, Runnable pass) {
    this.name = name;
    this.pass = pass;
    this.scheduler =
        Executors.newSingleThreadScheduledExecutor(
            Thread.ofVirtual().name("sail-" + name + "-", 0).factory());
  }

  /** Starts a periodic pass named {@code name} on {@code interval} and returns how to stop it. */
  static Runnable start(String name, Runnable pass, Duration interval) {
    var scheduled = new PeriodicPass(name, pass);
    scheduled.start(interval);
    return scheduled::close;
  }

  void start(Duration interval) {
    scheduler.scheduleAtFixedRate(
        this::runIfIdle, interval.toMillis(), interval.toMillis(), TimeUnit.MILLISECONDS);
  }

  /**
   * Runs one pass, as this box's machinery, unless another is still in flight. Returns whether the
   * pass ran.
   */
  boolean runIfIdle() {
    if (!running.compareAndSet(false, true)) {
      if (skipSaid.compareAndSet(false, true)) {
        System.err.println("  [" + name + "] a pass is still running, so this one is skipped");
      }
      return false;
    }
    try {
      Actor.run(Actor.system(), pass);
    } catch (Throwable t) {
      System.err.println("  [" + name + "] pass failed: " + t);
      t.printStackTrace();
    } finally {
      skipSaid.set(false);
      running.set(false);
    }
    return true;
  }

  @Override
  public void close() {
    scheduler.close();
  }
}
