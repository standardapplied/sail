/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.time.Duration;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.Condition;
import java.util.concurrent.locks.ReentrantLock;

/**
 * Controllable test executor that runs tasks off the caller's thread (preserving lock order with
 * {@link ChatProcess} and {@link ai.singlr.sail.store.Sqlite}) and supports both automatic
 * execution with deterministic {@link #quiesce()} and a held mode where tasks queue until {@link
 * #release()}.
 */
final class TurnTestExecutor implements Executor, AutoCloseable {

  private static final long PATIENCE_SECONDS = 20;

  private final ReentrantLock lock = new ReentrantLock();
  private final Condition changed = lock.newCondition();
  private final Deque<Runnable> queue = new ArrayDeque<>();
  private final Thread worker;
  private boolean holding;
  private boolean running;
  private boolean closed;
  private Throwable failure;

  TurnTestExecutor() {
    this.worker = Thread.ofVirtual().name("sail-test-turns-worker").start(this::loop);
  }

  @Override
  public void execute(Runnable command) {
    lock.lock();
    try {
      if (closed) {
        return;
      }
      queue.addLast(command);
      changed.signalAll();
    } finally {
      lock.unlock();
    }
  }

  void hold() {
    lock.lock();
    try {
      holding = true;
    } finally {
      lock.unlock();
    }
  }

  void release() {
    lock.lock();
    try {
      holding = false;
      changed.signalAll();
    } finally {
      lock.unlock();
    }
    quiesce();
  }

  int pendingCount() {
    lock.lock();
    try {
      return queue.size();
    } finally {
      lock.unlock();
    }
  }

  void quiesce() {
    lock.lock();
    try {
      var remaining = TimeUnit.SECONDS.toNanos(PATIENCE_SECONDS);
      while (!queue.isEmpty() || running) {
        if (holding && !running) {
          return;
        }
        if (remaining <= 0) {
          throw new AssertionError("Timed out waiting for turn executor to quiesce");
        }
        remaining = changed.awaitNanos(remaining);
      }
      rethrowFailure();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new AssertionError("Interrupted waiting for turn executor", interrupted);
    } finally {
      lock.unlock();
    }
  }

  private void loop() {
    while (true) {
      Runnable task;
      lock.lock();
      try {
        while (!closed && (holding || queue.isEmpty())) {
          changed.awaitUninterruptibly();
        }
        if (closed && queue.isEmpty()) {
          return;
        }
        task = queue.pollFirst();
        if (task == null) {
          continue;
        }
        running = true;
      } finally {
        lock.unlock();
      }
      try {
        task.run();
      } catch (Throwable t) {
        lock.lock();
        try {
          if (failure == null) {
            failure = t;
          }
        } finally {
          lock.unlock();
        }
      } finally {
        lock.lock();
        try {
          running = false;
          changed.signalAll();
        } finally {
          lock.unlock();
        }
      }
    }
  }

  private void rethrowFailure() {
    if (failure != null) {
      var thrown = failure;
      failure = null;
      if (thrown instanceof RuntimeException re) {
        throw re;
      }
      if (thrown instanceof Error err) {
        throw err;
      }
      throw new AssertionError("Task failed on turn executor", thrown);
    }
  }

  @Override
  public void close() {
    lock.lock();
    try {
      closed = true;
      holding = false;
      changed.signalAll();
    } finally {
      lock.unlock();
    }
    try {
      worker.join(Duration.ofSeconds(5));
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }
}
