/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import com.standardapplied.helios.core.model.CancellationToken;
import com.standardapplied.helios.session.execution.ExecutionResult;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Set;
import java.util.concurrent.TimeUnit;

/**
 * Executes a single bounded sandbox command with asynchronous stdin feeding, capped stdout/stderr
 * capture ({@value #MAX_OUTPUT_BYTES} bytes per stream), full process-tree teardown on timeout,
 * cancellation, or thread interruption, and explicit host API-key env scrubbing.
 */
final class BoundedProcessRunner {

  /**
   * Hard per-stream output ceiling (1 MiB) preventing runaway commands from exhausting host RAM.
   */
  static final int MAX_OUTPUT_BYTES = 1024 * 1024;

  private static final long JOIN_TIMEOUT_MS = 2_000L;

  private BoundedProcessRunner() {}

  static ExecutionResult run(
      List<String> argv,
      Set<String> scrubbedHostEnvKeys,
      String stdin,
      Duration timeout,
      CancellationToken cancellation) {
    var startNanos = System.nanoTime();
    var builder = new ProcessBuilder(argv);
    var hostEnv = builder.environment();
    hostEnv
        .keySet()
        .removeIf(k -> scrubbedHostEnvKeys.contains(k.toUpperCase(java.util.Locale.ROOT)));

    Process process;
    try {
      process = builder.start();
    } catch (IOException e) {
      return new ExecutionResult(
          127,
          "",
          "Failed to launch container command: " + e.getMessage(),
          elapsedSince(startNanos),
          false);
    }

    var reg =
        cancellation == null
            ? CancellationToken.Registration.NOOP
            : cancellation.onCancel(() -> destroyTree(process));
    var stdoutBuf = new ByteArrayOutputStream();
    var stderrBuf = new ByteArrayOutputStream();
    var stdinWriter =
        Thread.ofVirtual().name("sail-helios-exec-in").start(() -> writeStdin(process, stdin));
    var outDrainer =
        Thread.ofVirtual()
            .name("sail-helios-exec-out")
            .start(() -> drainBounded(process.getInputStream(), stdoutBuf));
    var errDrainer =
        Thread.ofVirtual()
            .name("sail-helios-exec-err")
            .start(() -> drainBounded(process.getErrorStream(), stderrBuf));
    try {
      var finished = process.waitFor(timeout.toMillis(), TimeUnit.MILLISECONDS);
      if (!finished) {
        destroyTree(process);
        process.waitFor(JOIN_TIMEOUT_MS, TimeUnit.MILLISECONDS);
      }
      joinPreservingInterrupt(stdinWriter);
      joinPreservingInterrupt(outDrainer);
      joinPreservingInterrupt(errDrainer);
      if (cancellation != null && cancellation.isCancelled()) {
        return ExecutionResult.refusal(cancellation.reason().orElse("Execution cancelled."));
      }
      var stdout = stdoutBuf.toString(StandardCharsets.UTF_8);
      var stderr = stderrBuf.toString(StandardCharsets.UTF_8);
      if (!finished) {
        return new ExecutionResult(-1, stdout, stderr, elapsedSince(startNanos), true);
      }
      return new ExecutionResult(
          process.exitValue(), stdout, stderr, elapsedSince(startNanos), false);
    } catch (InterruptedException interrupted) {
      destroyTree(process);
      waitQuietlyAfterKill(process);
      joinPreservingInterrupt(stdinWriter);
      joinPreservingInterrupt(outDrainer);
      joinPreservingInterrupt(errDrainer);
      Thread.currentThread().interrupt();
      return new ExecutionResult(-1, "", "Execution interrupted.", elapsedSince(startNanos), false);
    } finally {
      reg.remove();
      destroyTree(process);
    }
  }

  private static void destroyTree(Process process) {
    try {
      process.descendants().forEach(ProcessHandle::destroyForcibly);
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
    if (process.isAlive()) {
      process.destroyForcibly();
    }
    closeQuietly(process.getOutputStream());
    closeQuietly(process.getInputStream());
    closeQuietly(process.getErrorStream());
  }

  private static void waitQuietlyAfterKill(Process process) {
    var wasInterrupted = Thread.interrupted();
    try {
      process.waitFor(500L, TimeUnit.MILLISECONDS);
    } catch (InterruptedException ignored) {
      wasInterrupted = true;
    } finally {
      if (wasInterrupted) {
        Thread.currentThread().interrupt();
      }
    }
  }

  private static void writeStdin(Process process, String stdin) {
    try (var out = process.getOutputStream()) {
      if (stdin != null && !stdin.isEmpty()) {
        out.write(stdin.getBytes(StandardCharsets.UTF_8));
        out.flush();
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static void drainBounded(InputStream in, ByteArrayOutputStream target) {
    var buffer = new byte[8192];
    var total = 0;
    var truncated = false;
    try (in) {
      int read;
      while ((read = in.read(buffer)) >= 0) {
        var remaining = MAX_OUTPUT_BYTES - total;
        if (remaining > 0) {
          var toWrite = Math.min(read, remaining);
          target.write(buffer, 0, toWrite);
          total += toWrite;
        }
        if (read > remaining) {
          truncated = true;
        }
      }
      if (truncated) {
        target.write("\n...[output truncated at 1 MiB]".getBytes(StandardCharsets.UTF_8));
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static void joinPreservingInterrupt(Thread thread) {
    var wasInterrupted = Thread.interrupted();
    try {
      thread.join(JOIN_TIMEOUT_MS);
    } catch (InterruptedException ignored) {
      wasInterrupted = true;
    } finally {
      if (wasInterrupted) {
        Thread.currentThread().interrupt();
      }
    }
  }

  private static void closeQuietly(Closeable closeable) {
    try {
      closeable.close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static Duration elapsedSince(long startNanos) {
    return Duration.ofNanos(Math.max(0L, System.nanoTime() - startNanos));
  }
}
