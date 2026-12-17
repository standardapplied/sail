/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import java.time.Duration;
import java.util.HashMap;
import java.util.Map;
import java.util.Objects;

/**
 * Per-workspace trailing debouncer for {@code terminal.sessions.changed} notifications driven by
 * foreground program transitions (I28). Coalesces rapid bursts per {@link Key} into a single
 * emission after {@code debounce} quiet, uses at most one virtual thread per active key (zero
 * threads while idle), and swallows runtime failures so observational notifications never
 * destabilize the pty host.
 */
final class TerminalSessionsDebouncer implements AutoCloseable {

  static final Duration DEFAULT_DEBOUNCE = Duration.ofMillis(500);

  record Key(String project, String workspace, String ownerFde) {}

  private static final class Entry {
    Runnable task;
    long deadlineNanos;
    boolean pending;
    boolean workerActive;
    Thread worker;
  }

  private final long debounceNanos;
  private final Object lock = new Object();
  private final Map<Key, Entry> entries = new HashMap<>();
  private boolean closed;

  TerminalSessionsDebouncer() {
    this(DEFAULT_DEBOUNCE);
  }

  TerminalSessionsDebouncer(Duration debounce) {
    this.debounceNanos = Math.max(1L, Objects.requireNonNull(debounce, "debounce").toNanos());
  }

  /** Schedules {@code task} for {@code key}, extending any pending quiet window. */
  void schedule(Key key, Runnable task) {
    Objects.requireNonNull(key, "key");
    Objects.requireNonNull(task, "task");
    synchronized (lock) {
      if (closed) {
        return;
      }
      var entry = entries.computeIfAbsent(key, ignored -> new Entry());
      entry.task = task;
      entry.deadlineNanos = System.nanoTime() + debounceNanos;
      entry.pending = true;
      if (!entry.workerActive) {
        entry.workerActive = true;
        var worker =
            Thread.ofVirtual()
                .name("sail-term-notify-" + key.project() + "-" + key.workspace())
                .unstarted(() -> run(key, entry));
        entry.worker = worker;
        worker.start();
      } else {
        lock.notifyAll();
      }
    }
  }

  private void run(Key key, Entry entry) {
    try {
      while (true) {
        Runnable toRun;
        synchronized (lock) {
          while (true) {
            if (closed || !entry.pending) {
              entry.workerActive = false;
              entry.worker = null;
              entries.remove(key, entry);
              return;
            }
            var waitNanos = entry.deadlineNanos - System.nanoTime();
            if (waitNanos <= 0L) {
              toRun = entry.task;
              entry.pending = false;
              entry.task = null;
              break;
            }
            var millis = waitNanos / 1_000_000L;
            var nanos = (int) (waitNanos % 1_000_000L);
            try {
              lock.wait(millis, nanos);
            } catch (InterruptedException interrupted) {
              if (closed) {
                entry.workerActive = false;
                entry.worker = null;
                entries.remove(key, entry);
                return;
              }
            }
          }
        }
        try {
          toRun.run();
        } catch (RuntimeException ignored) {
          var unused = ignored;
        }
      }
    } finally {
      synchronized (lock) {
        entry.workerActive = false;
        entry.worker = null;
        if (closed || !entry.pending) {
          entries.remove(key, entry);
        }
      }
    }
  }

  @Override
  public void close() {
    synchronized (lock) {
      closed = true;
      for (var entry : entries.values()) {
        entry.pending = false;
        if (entry.worker != null) {
          entry.worker.interrupt();
        }
      }
      entries.clear();
      lock.notifyAll();
    }
  }
}
