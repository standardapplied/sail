/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.time.Duration;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Coalescing asynchronous runner for best-effort per-container subscription auth capture. Allows at
 * most one in-flight capture and one pending re-run per container instance so rapid turns or
 * session exits never spawn unbounded virtual threads, swallows unexpected errors so nothing
 * escapes a background thread, and drains in-flight captures on {@link #close()}.
 */
public final class PersonAuthCapturer implements AutoCloseable {

  private static final Duration CLOSE_WAIT = Duration.ofSeconds(5);

  private final Object lock = new Object();
  private final Set<String> running = new HashSet<>();
  private final Map<String, Runnable> pending = new HashMap<>();
  private final Map<String, Thread> workers = new HashMap<>();
  private boolean closed;

  /**
   * Schedules {@code task} for {@code instance}, coalescing duplicate requests while a capture is
   * already running for {@code instance}. No-op for templates or after {@link #close()}.
   */
  public void submit(String instance, Runnable task) {
    Objects.requireNonNull(task, "task");
    if (instance == null || instance.isBlank() || PersonAuthMount.isTemplate(instance)) {
      return;
    }
    synchronized (lock) {
      if (closed) {
        return;
      }
      if (running.contains(instance)) {
        pending.put(instance, task);
        return;
      }
      running.add(instance);
      var worker =
          Thread.ofVirtual()
              .name("sail-person-auth-capture-" + instance)
              .start(() -> drain(instance, task));
      workers.put(instance, worker);
    }
  }

  private void drain(String instance, Runnable initial) {
    var current = initial;
    try {
      while (true) {
        try {
          current.run();
        } catch (RuntimeException ignored) {
          // Best-effort capture; never escapes the virtual thread.
        }
        synchronized (lock) {
          var next = closed ? null : pending.remove(instance);
          if (next == null) {
            running.remove(instance);
            workers.remove(instance);
            return;
          }
          current = next;
        }
      }
    } finally {
      synchronized (lock) {
        running.remove(instance);
        workers.remove(instance);
      }
    }
  }

  /** Waits briefly for all currently in-flight captures to finish. */
  public void drain() {
    List<Thread> active;
    synchronized (lock) {
      pending.clear();
      active = List.copyOf(workers.values());
    }
    for (var worker : active) {
      try {
        worker.join(CLOSE_WAIT);
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        return;
      }
    }
  }

  /** Stops accepting new captures and waits briefly for in-flight captures to finish. */
  @Override
  public void close() {
    synchronized (lock) {
      closed = true;
    }
    drain();
  }
}
