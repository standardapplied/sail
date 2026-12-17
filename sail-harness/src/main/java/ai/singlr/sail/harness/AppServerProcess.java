/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import java.io.BufferedWriter;
import java.io.IOException;
import java.io.OutputStreamWriter;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

/**
 * Owns a persistent {@code codex app-server} child process, its three stdio pipes, bounded stdout
 * line reading, stderr draining, and deterministic shutdown/reaping. Background I/O threads are
 * started explicitly via {@link #start} after the owning client is fully constructed.
 */
final class AppServerProcess implements AutoCloseable {

  private final Process process;
  private final BufferedWriter stdin;
  private final BoundedLineReader stdout;
  private final Duration shutdownGrace;
  private final Object writeLock = new Object();
  private final Object closeLock = new Object();
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final AtomicBoolean started = new AtomicBoolean(false);
  private volatile Thread readerThread;
  private volatile Thread stderrThread;

  AppServerProcess(CodexAppServerClient.Options options, Map<String, String> inheritedEnv)
      throws IOException {
    Objects.requireNonNull(options, "options");
    this.shutdownGrace = options.shutdownGrace();
    var builder = new ProcessBuilder(options.command());
    if (options.workingDir() != null) {
      builder.directory(options.workingDir().toFile());
    }
    if (inheritedEnv != null) {
      builder.environment().putAll(inheritedEnv);
    }
    SubscriptionEnv.scrubApiKeys(
        builder.environment(), Harnesses.of("codex"), options.subscriptionMode());
    builder.environment().putAll(options.env());
    var spawned = builder.start();
    try {
      this.process = spawned;
      this.stdin =
          new BufferedWriter(
              new OutputStreamWriter(spawned.getOutputStream(), StandardCharsets.UTF_8));
      this.stdout = new BoundedLineReader(spawned.getInputStream(), options.maxLineChars());
    } catch (RuntimeException e) {
      spawned.destroyForcibly();
      closeQuietly(spawned.getOutputStream(), null);
      closeQuietly(spawned.getInputStream(), null);
      closeQuietly(spawned.getErrorStream(), null);
      throw e;
    }
  }

  void start(Consumer<String> onLine, Consumer<Throwable> onError, Runnable onEof) {
    if (!started.compareAndSet(false, true)) {
      return;
    }
    this.stderrThread =
        Thread.ofVirtual()
            .name("codex-app-server-stderr")
            .start(() -> BoundedLineReader.drainQuietly(process.getErrorStream()));
    this.readerThread =
        Thread.ofVirtual()
            .name("codex-app-server-stdout")
            .start(() -> readLoop(onLine, onError, onEof));
  }

  void writeLine(String line) throws IOException {
    synchronized (writeLock) {
      if (closed.get()) {
        throw new IOException("CodexAppServerClient is closed");
      }
      stdin.write(line);
      stdin.write('\n');
      stdin.flush();
    }
  }

  boolean isAlive() {
    return process.isAlive();
  }

  boolean isClosed() {
    return closed.get();
  }

  boolean isReaderThread() {
    return Thread.currentThread() == readerThread;
  }

  boolean markClosed() {
    return closed.compareAndSet(false, true);
  }

  @Override
  public void close() {
    synchronized (closeLock) {
      markClosed();
      closeQuietly(stdin, writeLock);
      reapProcess();
      closeQuietly(stdout, null);
      closeQuietly(process.getErrorStream(), null);
      joinQuietly(readerThread);
      joinQuietly(stderrThread);
    }
  }

  private void readLoop(Consumer<String> onLine, Consumer<Throwable> onError, Runnable onEof) {
    try {
      while (!closed.get()) {
        String line;
        try {
          line = stdout.readLine();
        } catch (BoundedLineReader.LineTooLongException oversize) {
          onError.accept(oversize);
          continue;
        }
        if (line == null) {
          break;
        }
        if (!line.isBlank()) {
          onLine.accept(line);
        }
      }
    } catch (IOException e) {
      if (!closed.get()) {
        onError.accept(e);
      }
    } finally {
      onEof.run();
    }
  }

  private void reapProcess() {
    try {
      var graceMs = shutdownGrace.toMillis();
      if (graceMs > 0 && process.waitFor(graceMs, TimeUnit.MILLISECONDS)) {
        return;
      }
      process.destroy();
      if (process.waitFor(500L, TimeUnit.MILLISECONDS)) {
        return;
      }
      process.destroyForcibly();
      process.waitFor(2000L, TimeUnit.MILLISECONDS);
    } catch (InterruptedException e) {
      process.destroyForcibly();
      Thread.currentThread().interrupt();
    }
  }

  private static void closeQuietly(AutoCloseable closeable, Object monitor) {
    if (closeable == null) {
      return;
    }
    try {
      if (monitor != null) {
        synchronized (monitor) {
          closeable.close();
        }
      } else {
        closeable.close();
      }
    } catch (Exception ignored) {
      return;
    }
  }

  private static void joinQuietly(Thread thread) {
    if (thread == null || Thread.currentThread() == thread) {
      return;
    }
    try {
      thread.join(Duration.ofSeconds(2));
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }
}
