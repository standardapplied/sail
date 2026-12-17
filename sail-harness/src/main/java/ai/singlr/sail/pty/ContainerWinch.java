/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.time.Duration;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Raises {@code SIGWINCH} for the foreground process group of a terminal session running inside an
 * Incus container when a writer re-asserts the PTY's current size (where {@code incus exec}'s
 * forwarded {@code TIOCSWINSZ} is a kernel no-op). Reuses {@link ContainerCwdProbe}'s {@link
 * ContainerCwdProbe#SESSION_ID_ENV} tagging, {@code /proc} session-leader scan, and bounded exec
 * runner, coalescing concurrent triggers on a virtual thread so rapid same-size resizes never spawn
 * overlapping {@code incus exec} calls.
 */
final class ContainerWinch {

  static final String SCRIPT =
      ContainerCwdProbe.FIND_SESSION_SCRIPT
          + """
          if [ -n "$tpgid" ] && [ "$tpgid" -gt 1 ] 2>/dev/null; then
            kill -WINCH "-$tpgid" 2>/dev/null && exit 0
          fi
          if [ -n "$sid" ] && [ "$sid" -gt 1 ] 2>/dev/null; then
            kill -WINCH "$sid" 2>/dev/null
          fi
          """;

  private static final Runnable NO_OP = () -> {};

  private ContainerWinch() {}

  /** Returns a non-blocking, coalesced {@code SIGWINCH} trigger for {@code sessionId}. */
  static Runnable of(FileScripts files, String container, String sessionId) {
    return of(files, container, sessionId, ContainerCwdProbe.TIMEOUT, NO_OP);
  }

  static Runnable of(FileScripts files, String container, String sessionId, Duration timeout) {
    return of(files, container, sessionId, timeout, NO_OP);
  }

  static Runnable of(
      FileScripts files,
      String container,
      String sessionId,
      Duration timeout,
      Runnable onComplete) {
    if (files == null
        || container == null
        || container.isBlank()
        || !ContainerCwdProbe.isValidSessionId(sessionId)) {
      return NO_OP;
    }
    var done = onComplete == null ? NO_OP : onComplete;
    var command = List.of("sh", "-c", SCRIPT, "sail-winch", sessionId);
    var inFlight = new AtomicBoolean();
    var threadName = "pty-winch-" + container + "-" + sessionId;
    return () -> {
      if (!inFlight.compareAndSet(false, true)) {
        return;
      }
      var started = false;
      try {
        Thread.ofVirtual()
            .name(threadName)
            .start(
                () -> {
                  try {
                    ContainerCwdProbe.runBounded(files, container, command, timeout);
                  } finally {
                    inFlight.set(false);
                    done.run();
                  }
                });
        started = true;
      } finally {
        if (!started) {
          inFlight.set(false);
        }
      }
    };
  }
}
