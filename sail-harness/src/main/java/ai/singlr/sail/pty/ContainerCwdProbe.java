/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.Closeable;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

/**
 * Reads the current working directory of a shell running inside an Incus container without shell
 * integration. Each non-sign-in container session exports {@link #SESSION_ID_ENV} with its unique
 * {@code instanceId}; when output quiets after input, a bounded one-shot {@code sh} probe over
 * {@link FileScripts} locates that session leader in {@code /proc}, extracts {@code tpgid} past the
 * last {@code ')'} of {@code /proc/$sid/stat}, and reads {@code /proc/$tpgid/cwd}.
 */
final class ContainerCwdProbe {

  static final String SESSION_ID_ENV = "SAIL_SESSION_ID";
  static final Duration TIMEOUT = Duration.ofSeconds(2);
  static final int MAX_OUTPUT_BYTES = 8192;
  private static final long KILL_REAP_MILLIS = 200L;

  /**
   * Shared POSIX {@code sh} prefix that locates the session leader ({@code $sid}) carrying {@code
   * SAIL_SESSION_ID=$1} in {@code /proc} and extracts its controlling terminal foreground process
   * group ({@code $tpgid}) past the last {@code ')'} of {@code /proc/$sid/stat}.
   */
  static final String FIND_SESSION_SCRIPT =
      """
      PATH=/usr/bin:/bin
      LC_ALL=C
      export PATH LC_ALL
      target="SAIL_SESSION_ID=$1"
      sid=""
      tpgid=""
      fb_pid=""
      fb_tpgid=""
      for p in /proc/[0-9]*; do
        pid=${p#/proc/}
        [ -r "$p/environ" ] || continue
        if { tr '\\n\\0' ' \\n' < "$p/environ"; } 2>/dev/null | grep -Fqx -- "$target"; then
          IFS= read -r stat 2>/dev/null < "$p/stat" || continue
          rest=${stat##*) }
          set -f
          set -- $rest
          set +f
          if [ "$4" = "$pid" ] && [ "$5" != "0" ]; then
            sid=$pid
            tpgid=$6
            break
          fi
          if [ -z "$fb_pid" ] && [ "$5" != "0" ]; then
            fb_pid=$pid
            fb_tpgid=$6
          fi
        fi
      done
      if [ -z "$sid" ]; then
        sid=$fb_pid
        tpgid=$fb_tpgid
      fi
      [ -n "$sid" ] || exit 1
      """;

  static final String SCRIPT =
      FIND_SESSION_SCRIPT
          + """
          nl='
          '
          front=1
          prog_pid=$sid
          cwd=""
          if [ -n "$tpgid" ] && [ "$tpgid" -gt 0 ] 2>/dev/null; then
            [ "$tpgid" = "$sid" ] || front=0
            prog_pid=$tpgid
            cwd=$(readlink "/proc/$tpgid/cwd" 2>/dev/null && printf x) || cwd=""
          fi
          if [ -z "$cwd" ]; then
            cwd=$(readlink "/proc/$sid/cwd" 2>/dev/null && printf x) || exit 1
          fi
          has_prog=0
          a0=""
          a1=""
          if [ -r "/proc/$prog_pid/cmdline" ]; then
            cmd=$(dd bs=4096 count=1 < "/proc/$prog_pid/cmdline" 2>/dev/null | tr '\\n\\r\\0' '  \\n')
            if [ -n "$cmd" ]; then
              has_prog=1
              a0=${cmd%%"$nl"*}
              if [ "$a0" != "$cmd" ]; then
                rest=${cmd#*"$nl"}
                a1=${rest%%"$nl"*}
              fi
              case "$a1" in
                -*|*=*|*:*|*' '*|*'	'*) a1="" ;;
              esac
            fi
          fi
          printf '%s\\n%s\\n%s\\n%s\\n%s' "$front" "$has_prog" "$a0" "$a1" "${cwd%"${nl}x"}"
          """;

  private ContainerCwdProbe() {}

  /** Whether {@code sessionId} is safe to carry in {@link #SESSION_ID_ENV} and probe for. */
  static boolean isValidSessionId(String sessionId) {
    if (sessionId == null || sessionId.isEmpty()) {
      return false;
    }
    for (var i = 0; i < sessionId.length(); i++) {
      var ch = sessionId.charAt(i);
      if (ch == '\0' || ch == '\n' || ch == '\r' || ch == '=') {
        return false;
      }
    }
    return true;
  }

  /** Creates a container CWD probe for {@code sessionId} inside {@code container}. */
  static CwdProbe of(FileScripts files, String container, String sessionId) {
    return of(files, container, sessionId, TIMEOUT);
  }

  static CwdProbe of(FileScripts files, String container, String sessionId, Duration timeout) {
    if (files == null || container == null || container.isBlank() || !isValidSessionId(sessionId)) {
      return CwdProbe.NONE;
    }
    var command = List.of("sh", "-c", SCRIPT, "sail-cwd", sessionId);
    return () -> run(files, container, command, timeout);
  }

  private static Optional<CwdProbe.Reading> run(
      FileScripts files, String container, List<String> command, Duration timeout) {
    return runBounded(files, container, command, timeout)
        .flatMap(bytes -> parse(new String(bytes, StandardCharsets.UTF_8)));
  }

  /**
   * Runs {@code command} inside {@code container} via {@code files} under a single bounded {@code
   * timeout}, returning stdout bytes on exit status {@code 0} (capped at {@value
   * #MAX_OUTPUT_BYTES}) or empty on error, non-zero exit, truncation, or timeout.
   */
  static Optional<byte[]> runBounded(
      FileScripts files, String container, List<String> command, Duration timeout) {
    Process process;
    try {
      var full = new ArrayList<>(files.place.asDev().apply(container));
      full.addAll(command);
      process = files.processes.start(full);
    } catch (IOException unreachable) {
      return Optional.empty();
    }
    var deadlineNanos = System.nanoTime() + timeout.toNanos();
    var killer =
        CompletableFuture.runAsync(
            () -> killTree(process),
            CompletableFuture.delayedExecutor(timeout.toMillis(), TimeUnit.MILLISECONDS));
    try {
      closeQuietly(process.getOutputStream());
      var bytes = process.getInputStream().readNBytes(MAX_OUTPUT_BYTES);
      if (bytes.length == MAX_OUTPUT_BYTES) {
        killTree(process);
        return Optional.empty();
      }
      var remainingNanos = Math.max(1L, deadlineNanos - System.nanoTime());
      if (!process.waitFor(remainingNanos, TimeUnit.NANOSECONDS)) {
        killTree(process);
        return Optional.empty();
      }
      if (process.exitValue() != 0) {
        return Optional.empty();
      }
      return Optional.of(bytes);
    } catch (InterruptedException interrupted) {
      killTree(process);
      Thread.currentThread().interrupt();
      return Optional.empty();
    } catch (IOException failed) {
      killTree(process);
      return Optional.empty();
    } finally {
      killer.cancel(false);
      closeQuietly(process.getOutputStream());
      closeQuietly(process.getInputStream());
      closeQuietly(process.getErrorStream());
      if (process.isAlive()) {
        killTree(process);
      }
    }
  }

  private static void killTree(Process process) {
    process.descendants().forEach(ProcessHandle::destroyForcibly);
    process.destroyForcibly();
    try {
      var unused = process.waitFor(KILL_REAP_MILLIS, TimeUnit.MILLISECONDS);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }

  private static void closeQuietly(Closeable pipe) {
    try {
      pipe.close();
    } catch (IOException alreadyGone) {
      var unused = alreadyGone;
    }
  }

  /**
   * Parses {@code "<0|1>\n<0|1>\n<argv0>\n<argv1>\n<abs-path>"} produced by {@link #SCRIPT} (or the
   * legacy {@code "<0|1>\n<abs-path>"} two-line format with {@code program = null}).
   */
  static Optional<CwdProbe.Reading> parse(String output) {
    if (output == null || output.length() < 3) {
      return Optional.empty();
    }
    var front = output.charAt(0);
    if ((front != '0' && front != '1') || output.charAt(1) != '\n') {
      return Optional.empty();
    }
    if (output.charAt(2) == '/') {
      var path = output.substring(2);
      return CwdProbe.isValidPath(path)
          ? Optional.of(new CwdProbe.Reading(path, front == '1', null))
          : Optional.empty();
    }
    var hasProg = output.charAt(2);
    if ((hasProg != '0' && hasProg != '1') || output.length() < 6 || output.charAt(3) != '\n') {
      return Optional.empty();
    }
    var nl2 = output.indexOf('\n', 4);
    if (nl2 < 0) {
      return Optional.empty();
    }
    var nl3 = output.indexOf('\n', nl2 + 1);
    if (nl3 < 0 || nl3 + 1 >= output.length()) {
      return Optional.empty();
    }
    var a0 = output.substring(4, nl2);
    var a1 = output.substring(nl2 + 1, nl3);
    var path = output.substring(nl3 + 1);
    if (!CwdProbe.isValidPath(path)) {
      return Optional.empty();
    }
    var program = hasProg == '1' ? ForegroundProgram.of(a0, a1) : null;
    return Optional.of(new CwdProbe.Reading(path, front == '1', program));
  }
}
