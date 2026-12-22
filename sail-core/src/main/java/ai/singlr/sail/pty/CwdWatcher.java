/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.time.Duration;
import java.util.Optional;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * Debounced, zero-idle-polling folder watcher for one {@link PtySession}. Runs at most one virtual
 * worker thread only while awaiting quiet output after input with at least one subscriber attached,
 * serializing at most one in-flight {@link CwdProbe} call per session. When a probe reports a
 * foreground command still running ({@code !inFront}), it stays armed (with a cooldown against
 * streaming output) so a chained command like {@code sleep 1 && cd sub} is caught once the shell
 * prompt returns; output arriving while a probe is in flight is tracked so wakeups are never lost.
 */
final class CwdWatcher {

  /** How long output must stay quiet after input before reading the shell's folder. */
  static final Duration DEFAULT_SETTLE = Duration.ofMillis(250);

  /** Minimum interval between probes while a foreground child keeps producing output. */
  static final Duration NOT_IN_FRONT_COOLDOWN = Duration.ofSeconds(2);

  /** Bounded transient empty-read retries while a foreground command was last known in front. */
  static final int MAX_EMPTY_RETRIES = 3;

  private final String sessionName;
  private final CwdProbe probe;
  private final long settleNanos;
  private final long cooldownNanos;
  private final BooleanSupplier hasSubscribers;
  private final Consumer<CwdProbe.Reading> onReading;

  private final Object lock = new Object();
  private volatile String current;
  private volatile boolean watchActive;
  private volatile boolean stopped;
  private boolean pending;
  private boolean probing;
  private boolean outputDuringProbe;
  private boolean hasDeadline;
  private long deadlineNanos;
  private long lastNotInFrontNanos;
  private boolean lastInFront = true;
  private int consecutiveEmptyReads;
  private boolean workerActive;
  private Thread workerThread;

  CwdWatcher(
      String sessionName,
      CwdProbe probe,
      String initialCwd,
      Duration settle,
      Duration cooldown,
      BooleanSupplier hasSubscribers,
      Consumer<String> onCwd) {
    this(
        sessionName,
        probe,
        initialCwd,
        settle,
        cooldown,
        hasSubscribers,
        (CwdProbe.Reading reading) -> {
          if (CwdProbe.isValidPath(reading.path())) {
            onCwd.accept(reading.path());
          }
        },
        true);
  }

  CwdWatcher(
      String sessionName,
      CwdProbe probe,
      String initialCwd,
      Duration settle,
      Duration cooldown,
      BooleanSupplier hasSubscribers,
      Consumer<CwdProbe.Reading> onReading,
      boolean ignored) {
    this.sessionName = sessionName;
    this.probe = probe;
    this.current = CwdProbe.isValidPath(initialCwd) ? initialCwd : "";
    this.settleNanos = Math.max(1L, settle.toNanos());
    this.cooldownNanos = Math.max(1L, cooldown.toNanos());
    this.hasSubscribers = hasSubscribers;
    this.onReading = onReading;
  }

  /**
   * Arms a one-shot check to fire once terminal output arrives and settles, without spawning a
   * worker thread while the session is silent (used on session start and when resuming a session
   * whose persisted foreground program was non-empty).
   */
  void armOnOutput() {
    if (probe == CwdProbe.NONE || stopped) {
      return;
    }
    synchronized (lock) {
      if (stopped) {
        return;
      }
      pending = true;
      watchActive = true;
    }
  }

  /** The last known folder of this session, or blank when none has been observed yet. */
  String current() {
    return current;
  }

  /**
   * Updates the remembered folder to {@code path} when it is valid and differs from the current
   * value; returns {@code true} only on an actual change. Callers synchronize with frame delivery.
   */
  boolean update(String path) {
    if (!CwdProbe.isValidPath(path) || path.equals(current)) {
      return false;
    }
    current = path;
    return true;
  }

  /** Notes accepted keyboard input: arms a folder check once output settles. */
  void noteInput() {
    if (probe == CwdProbe.NONE || stopped) {
      return;
    }
    synchronized (lock) {
      if (stopped) {
        return;
      }
      pending = true;
      watchActive = true;
      lastNotInFrontNanos = 0L;
      consecutiveEmptyReads = 0;
      hasDeadline = true;
      deadlineNanos = System.nanoTime() + settleNanos;
      ensureWorkerLocked();
      lock.notifyAll();
    }
  }

  /** Notes new terminal output: pushes the settle deadline forward while a check is pending. */
  void noteOutput() {
    if (probe == CwdProbe.NONE || stopped || !watchActive) {
      return;
    }
    synchronized (lock) {
      if (stopped) {
        return;
      }
      if (probing) {
        outputDuringProbe = true;
        return;
      }
      if (!pending || !hasSubscribers.getAsBoolean()) {
        return;
      }
      scheduleOutputDeadlineLocked(System.nanoTime());
      ensureWorkerLocked();
      lock.notifyAll();
    }
  }

  /**
   * Notes a subscriber attaching: if a check stayed armed while detached (for example, a command
   * that finished while nobody was attached), arms a one-shot settle check so the client hears the
   * current folder.
   */
  void noteAttach() {
    if (probe == CwdProbe.NONE || stopped || !watchActive) {
      return;
    }
    synchronized (lock) {
      if (stopped) {
        return;
      }
      if (probing) {
        outputDuringProbe = true;
        return;
      }
      if (!pending) {
        return;
      }
      lastNotInFrontNanos = 0L;
      hasDeadline = true;
      deadlineNanos = System.nanoTime() + settleNanos;
      ensureWorkerLocked();
      lock.notifyAll();
    }
  }

  /** Stops watching and interrupts any sleeping or in-flight worker immediately. */
  void stop() {
    stopped = true;
    watchActive = false;
    Thread active;
    synchronized (lock) {
      pending = false;
      hasDeadline = false;
      outputDuringProbe = false;
      lock.notifyAll();
      active = workerThread;
    }
    if (active != null) {
      active.interrupt();
    }
  }

  private void scheduleOutputDeadlineLocked(long now) {
    var next = now + settleNanos;
    if (lastNotInFrontNanos != 0L) {
      var earliest = lastNotInFrontNanos + cooldownNanos;
      if (earliest - next > 0L) {
        next = earliest;
      }
    }
    hasDeadline = true;
    deadlineNanos = next;
  }

  private void ensureWorkerLocked() {
    if (workerActive) {
      return;
    }
    workerActive = true;
    var worker = Thread.ofVirtual().name("pty-cwd-" + sessionName).unstarted(this::runLoop);
    workerThread = worker;
    worker.start();
  }

  private void runLoop() {
    while (true) {
      if (!awaitDeadline()) {
        return;
      }
      var reading = readQuietly();
      if (stopped) {
        exitWorker();
        return;
      }
      var inFront = true;
      if (reading.isPresent()) {
        var found = reading.get();
        onReading.accept(found);
        inFront = found.inFront();
      }
      synchronized (lock) {
        probing = false;
        var sawOutput = outputDuringProbe;
        outputDuringProbe = false;
        if (stopped) {
          workerActive = false;
          workerThread = null;
          watchActive = false;
          return;
        }
        var allowEmptyFollowUp = false;
        if (reading.isPresent()) {
          lastInFront = inFront;
          consecutiveEmptyReads = 0;
        } else if (consecutiveEmptyReads < MAX_EMPTY_RETRIES) {
          if (!lastInFront) {
            consecutiveEmptyReads++;
            inFront = false;
          } else if (sawOutput && !pending && hasSubscribers.getAsBoolean()) {
            consecutiveEmptyReads++;
            allowEmptyFollowUp = true;
          }
        } else {
          lastInFront = true;
          consecutiveEmptyReads = 0;
        }
        if (!inFront) {
          if (!pending) {
            pending = true;
            var now = System.nanoTime();
            lastNotInFrontNanos = now;
            if (sawOutput && hasSubscribers.getAsBoolean()) {
              scheduleOutputDeadlineLocked(now);
            }
          }
        } else if ((reading.isPresent() || allowEmptyFollowUp)
            && sawOutput
            && !pending
            && hasSubscribers.getAsBoolean()) {
          pending = true;
          hasDeadline = true;
          deadlineNanos = System.nanoTime() + settleNanos;
        }
        watchActive = pending;
      }
    }
  }

  private boolean awaitDeadline() {
    synchronized (lock) {
      while (true) {
        if (stopped || !pending || !hasDeadline) {
          workerActive = false;
          workerThread = null;
          probing = false;
          watchActive = pending;
          return false;
        }
        if (!hasSubscribers.getAsBoolean()) {
          hasDeadline = false;
          workerActive = false;
          workerThread = null;
          probing = false;
          watchActive = pending;
          return false;
        }
        var waitNanos = deadlineNanos - System.nanoTime();
        if (waitNanos <= 0L) {
          pending = false;
          hasDeadline = false;
          probing = true;
          outputDuringProbe = false;
          watchActive = true;
          return true;
        }
        var millis = waitNanos / 1_000_000L;
        var nanos = (int) (waitNanos % 1_000_000L);
        try {
          lock.wait(millis, nanos);
        } catch (InterruptedException interrupted) {
          if (stopped) {
            workerActive = false;
            workerThread = null;
            probing = false;
            watchActive = false;
            return false;
          }
        }
      }
    }
  }

  private void exitWorker() {
    synchronized (lock) {
      workerActive = false;
      workerThread = null;
      probing = false;
      watchActive = false;
    }
  }

  private Optional<CwdProbe.Reading> readQuietly() {
    try {
      return probe.read();
    } catch (RuntimeException failed) {
      return Optional.empty();
    }
  }
}
