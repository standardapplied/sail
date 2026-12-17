/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.store.ThreadStore;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Function;

/**
 * Zero-token shell precheck seam invoked by {@link WakeWorker} before opening any turn, LLM call,
 * or cold trace. Exit code {@code 0} wakes the agent; any non-zero exit or timeout skips the wake
 * at zero token and subscription cost.
 */
@FunctionalInterface
public interface PrecheckRunner {

  /** Hard default timeout for precheck commands (10 seconds). */
  Duration DEFAULT_TIMEOUT = Duration.ofSeconds(10);

  /** Maximum bytes captured from stdout and stderr combined/each (8 KiB). */
  int DEFAULT_MAX_OUTPUT_BYTES = 8 * 1024;

  /** Standard POSIX timeout exit status returned when a precheck exceeds its deadline. */
  int TIMEOUT_EXIT_CODE = 124;

  /** Outcome of executing one precheck command. */
  record PrecheckOutcome(boolean shouldWake, int exitCode, String summary) {

    public PrecheckOutcome {
      summary = summary == null ? "" : summary;
    }

    public static PrecheckOutcome wake() {
      return new PrecheckOutcome(true, 0, "");
    }

    public static PrecheckOutcome wake(String summary) {
      return new PrecheckOutcome(true, 0, summary);
    }

    public static PrecheckOutcome skip(int exitCode, String summary) {
      return new PrecheckOutcome(false, exitCode, summary);
    }
  }

  /** Runs {@code command} and decides whether the wake should proceed or skip. */
  PrecheckOutcome run(String command);

  /**
   * Runs {@code command} in the context of {@code thread} (e.g., inside its isolated container).
   * Defaults to {@link #run(String)} for stateless or test implementations.
   */
  default PrecheckOutcome run(ThreadStore.Thread thread, String command) {
    return run(command);
  }

  /** Local production runner executing {@code sh -c <command>} with 10 s timeout and 8 KiB cap. */
  static PrecheckRunner local() {
    return local(DEFAULT_TIMEOUT, DEFAULT_MAX_OUTPUT_BYTES);
  }

  /** Local production runner with custom timeout and capture bound. */
  static PrecheckRunner local(Duration timeout, int maxOutputBytes) {
    return withCommandBuilder(command -> List.of("sh", "-c", command), timeout, maxOutputBytes);
  }

  /**
   * Production runner that builds the process argv via {@code commandBuilder} (for example,
   * prefixing {@code sh -c <command>} with a container exec command).
   */
  static PrecheckRunner withCommandBuilder(
      Function<String, List<String>> commandBuilder, Duration timeout, int maxOutputBytes) {
    Objects.requireNonNull(commandBuilder, "commandBuilder");
    Objects.requireNonNull(timeout, "timeout");
    if (timeout.isZero() || timeout.isNegative()) {
      throw new IllegalArgumentException("timeout must be positive: " + timeout);
    }
    if (maxOutputBytes < 1) {
      throw new IllegalArgumentException("maxOutputBytes must be positive: " + maxOutputBytes);
    }
    return command -> {
      var clean = Strings.requireNonBlank(command, "command");
      var argv = commandBuilder.apply(clean);
      if (argv == null || argv.isEmpty()) {
        throw new IllegalArgumentException("commandBuilder returned empty argv");
      }
      return BoundedProcess.run(argv, timeout, maxOutputBytes);
    };
  }

  /** Bounded-process executor closing all 3 pipes and destroying descendants on timeout. */
  final class BoundedProcess {

    private static final long CLEANUP_WAIT_MS = 2_000L;
    private static final int READ_CHUNK_BYTES = 4_096;

    private BoundedProcess() {}

    static PrecheckOutcome run(List<String> argv, Duration timeout, int maxOutputBytes) {
      var pb = new ProcessBuilder(argv);
      pb.redirectInput(ShellExecutor.NO_INPUT);
      pb.redirectErrorStream(false);
      Process process;
      try {
        process = pb.start();
      } catch (IOException e) {
        return PrecheckOutcome.skip(-1, "Precheck failed to start: " + e.getMessage());
      }

      var stdout = new AtomicReference<>("");
      var stderr = new AtomicReference<>("");
      var stdoutThread =
          Thread.ofVirtual()
              .name("sail-precheck-out-", 0)
              .start(() -> stdout.set(readBounded(process.getInputStream(), maxOutputBytes)));
      var stderrThread =
          Thread.ofVirtual()
              .name("sail-precheck-err-", 0)
              .start(() -> stderr.set(readBounded(process.getErrorStream(), maxOutputBytes)));

      var timedOut = false;
      var interrupted = false;
      try {
        if (!process.waitFor(timeout.toMillis(), TimeUnit.MILLISECONDS)) {
          timedOut = true;
          destroyTree(process);
        }
      } catch (InterruptedException e) {
        interrupted = true;
        destroyTree(process);
      } finally {
        if (timedOut || interrupted) {
          closeQuietly(process.getOutputStream());
          closeQuietly(process.getInputStream());
          closeQuietly(process.getErrorStream());
        }
        joinQuietly(stdoutThread);
        joinQuietly(stderrThread);
        closeQuietly(process.getOutputStream());
        closeQuietly(process.getInputStream());
        closeQuietly(process.getErrorStream());
      }

      if (interrupted) {
        Thread.currentThread().interrupt();
        return PrecheckOutcome.skip(-1, "Precheck interrupted");
      }
      if (timedOut) {
        var detail = summarize(stderr.get(), stdout.get(), maxOutputBytes);
        var msg = "Precheck timed out after " + timeout.toMillis() + "ms";
        return PrecheckOutcome.skip(
            TIMEOUT_EXIT_CODE, detail.isEmpty() ? msg : msg + ": " + detail);
      }
      var exitCode = process.exitValue();
      if (exitCode == 0) {
        return PrecheckOutcome.wake(summarize(stdout.get(), stderr.get(), maxOutputBytes));
      }
      return PrecheckOutcome.skip(exitCode, summarize(stderr.get(), stdout.get(), maxOutputBytes));
    }

    private static void destroyTree(Process process) {
      process.descendants().forEach(ProcessHandle::destroyForcibly);
      process.destroyForcibly();
      try {
        process.waitFor(CLEANUP_WAIT_MS, TimeUnit.MILLISECONDS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }

    private static String readBounded(InputStream in, int maxBytes) {
      var out = new ByteArrayOutputStream(Math.min(maxBytes, READ_CHUNK_BYTES));
      var buf = new byte[READ_CHUNK_BYTES];
      var remaining = maxBytes;
      try (in) {
        int read;
        while ((read = in.read(buf)) != -1) {
          if (remaining > 0) {
            var keep = Math.min(read, remaining);
            out.write(buf, 0, keep);
            remaining -= keep;
          }
        }
      } catch (IOException ignored) {
        // Pipe closed on timeout/teardown; return whatever bytes were captured.
      }
      return out.toString(StandardCharsets.UTF_8);
    }

    private static String summarize(String primary, String fallback, int maxBytes) {
      var chosen = !Strings.isBlank(primary) ? primary.trim() : fallback.trim();
      if (chosen.isEmpty()) {
        return "";
      }
      var bytes = chosen.getBytes(StandardCharsets.UTF_8);
      if (bytes.length <= maxBytes) {
        return chosen;
      }
      return new String(bytes, 0, maxBytes, StandardCharsets.UTF_8);
    }

    private static void joinQuietly(Thread thread) {
      try {
        thread.join(CLEANUP_WAIT_MS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }

    private static void closeQuietly(Closeable stream) {
      try {
        stream.close();
      } catch (IOException ignored) {
        // Already closed by reader or process exit.
      }
    }
  }
}
