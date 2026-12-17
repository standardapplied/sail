/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.AccessDeniedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Objects;
import java.util.Optional;

/**
 * Reads the current working directory of a session's shell without shell integration: for a local
 * Linux terminal, {@code TIOCGPGRP} on the master descriptor followed by {@code /proc/<pgrp>/cwd};
 * for a container session, supplied by the host over its container exec lane.
 */
@FunctionalInterface
public interface CwdProbe {

  /**
   * One probe reading: {@code path} as an absolute POSIX path, {@code inFront} when the session's
   * own shell is the foreground process group leader (nothing it started currently holds the
   * terminal), and {@code program} as the foreground program ({@code null} when unreadable/unknown,
   * {@link PtyMessage.Program#NONE} when the shell itself was observed in front).
   */
  record Reading(String path, boolean inFront, PtyMessage.Program program) {
    public Reading(String path, boolean inFront) {
      this(path, inFront, null);
    }
  }

  /**
   * How a {@link PtySession} tracks its shell's folder: {@code probe} ({@code null} to resolve
   * {@link #local} from the spawned terminal), an optional {@code initialCwd} known before the
   * first probe (blank when unknown), and the quiet-settle / foreground-cooldown timings.
   */
  record Tracking(CwdProbe probe, String initialCwd, Duration settle, Duration cooldown) {

    /** Local Linux PTY tracking with no pre-seeded folder. */
    public static final Tracking LOCAL =
        new Tracking(null, "", CwdWatcher.DEFAULT_SETTLE, CwdWatcher.NOT_IN_FRONT_COOLDOWN);

    /** Disables folder tracking entirely (for example, harness sign-in sessions). */
    public static final Tracking NONE =
        new Tracking(
            CwdProbe.NONE, "", CwdWatcher.DEFAULT_SETTLE, CwdWatcher.NOT_IN_FRONT_COOLDOWN);

    public Tracking {
      initialCwd = isValidPath(initialCwd) ? initialCwd : "";
      settle = Objects.requireNonNullElse(settle, CwdWatcher.DEFAULT_SETTLE);
      cooldown = Objects.requireNonNullElse(cooldown, CwdWatcher.NOT_IN_FRONT_COOLDOWN);
    }

    /** Tracks with {@code probe} and optional {@code initialCwd} using default timings. */
    public static Tracking of(CwdProbe probe, String initialCwd) {
      return new Tracking(
          probe, initialCwd, CwdWatcher.DEFAULT_SETTLE, CwdWatcher.NOT_IN_FRONT_COOLDOWN);
    }

    /** Resolves {@code probe} against {@code pty} and {@code shimPid} when none was supplied. */
    CwdProbe resolve(Pty pty, long shimPid) {
      return probe != null ? probe : CwdProbe.local(pty, shimPid);
    }
  }

  /** Reads the session's current folder, or empty when unavailable. */
  Optional<Reading> read();

  /** A probe that never reports a folder (non-Linux local hosts, sign-in sessions). */
  CwdProbe NONE = Optional::empty;

  /** Whether {@code path} is a live absolute POSIX folder path suitable for the wire. */
  static boolean isValidPath(String path) {
    return path != null && path.startsWith("/") && !path.endsWith(" (deleted)");
  }

  /**
   * Reads a local terminal's foreground process group leader on Linux ({@code TIOCGPGRP} + {@code
   * /proc/<pgrp>/cwd}); a graceful no-op on macOS, where no {@code /proc} exists.
   */
  static CwdProbe local(Pty pty, long shimPid) {
    if (Native.PLATFORM != Native.LINUX) {
      return NONE;
    }
    return () -> readLocal(pty, shimPid);
  }

  private static Optional<Reading> readLocal(Pty pty, long shimPid) {
    var pgrp = pty.foregroundPgrp();
    if (pgrp <= 0) {
      return Optional.empty();
    }
    var program = readLocalProgram(pgrp, shimPid);
    try {
      var target = Files.readSymbolicLink(Path.of("/proc/" + pgrp + "/cwd")).toString();
      if (!isValidPath(target)) {
        return Optional.empty();
      }
      var inFront = shimPid <= 0 || pgrp == shimPid || isDirectChild(pgrp, shimPid);
      return Optional.of(new Reading(target, inFront, program));
    } catch (AccessDeniedException denied) {
      return readShellFallback(shimPid, pgrp, program);
    } catch (IOException unreadable) {
      return Optional.empty();
    }
  }

  private static PtyMessage.Program readLocalProgram(int pgrp, long shimPid) {
    var targetPid = (long) pgrp;
    if (shimPid > 0 && pgrp == shimPid) {
      var child = ProcessHandle.of(shimPid).flatMap(handle -> handle.children().findFirst());
      if (child.isEmpty()) {
        return null;
      }
      targetPid = child.get().pid();
    }
    try (InputStream in = Files.newInputStream(Path.of("/proc/" + targetPid + "/cmdline"))) {
      return ForegroundProgram.fromCmdline(in.readNBytes(ForegroundProgram.MAX_CMDLINE_BYTES));
    } catch (IOException unreadable) {
      return null;
    }
  }

  /**
   * When the foreground process group belongs to another user (for example {@code sudo sleep 3 &&
   * cd /tmp}), falls back to the shell child of {@code shimPid} with {@code inFront = false} so the
   * watcher stays armed and catches the folder change once the privileged command exits.
   */
  private static Optional<Reading> readShellFallback(
      long shimPid, int pgrp, PtyMessage.Program program) {
    if (shimPid <= 0) {
      return Optional.empty();
    }
    var shell = ProcessHandle.of(shimPid).flatMap(handle -> handle.children().findFirst());
    if (shell.isEmpty() || shell.get().pid() == pgrp) {
      return Optional.empty();
    }
    try {
      var target =
          Files.readSymbolicLink(Path.of("/proc/" + shell.get().pid() + "/cwd")).toString();
      return isValidPath(target)
          ? Optional.of(new Reading(target, false, program))
          : Optional.empty();
    } catch (IOException unreadable) {
      return Optional.empty();
    }
  }

  private static boolean isDirectChild(int pid, long shimPid) {
    try {
      var ppid = parseParentPid(Files.readString(Path.of("/proc/" + pid + "/stat")));
      return ppid < 0 || ppid == shimPid;
    } catch (IOException unreadable) {
      return true;
    }
  }

  /**
   * Extracts {@code ppid} (field 4) from a Linux {@code /proc/<pid>/stat} line, stripping past the
   * last {@code ')'} so process names containing spaces or parentheses parse safely.
   */
  static long parseParentPid(String stat) {
    if (stat == null) {
      return -1L;
    }
    var close = stat.lastIndexOf(')');
    if (close < 0 || close + 2 >= stat.length()) {
      return -1L;
    }
    var fields = stat.substring(close + 2).trim().split("\\s+");
    if (fields.length < 2) {
      return -1L;
    }
    try {
      return Long.parseLong(fields[1]);
    } catch (NumberFormatException malformed) {
      return -1L;
    }
  }
}
