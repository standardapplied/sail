/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * Deterministic latch-based concurrency tests for {@link RunnerStreamMux} inbound {@code OPENED}
 * frame ordering and {@link ScriptedShellExecutor} thread-safe snapshot reads.
 */
class RunnerStreamMuxOrderTest {

  @Test
  void spawnedWriterBlocksUntilOpenedIsSentThenEmitsDataAndCloseInStrictOrder() throws Exception {
    var workerFrames = new CopyOnWriteArrayList<RunnerStreamFrame.Op>();
    var writerEntered = new CountDownLatch(1);
    var allowAcceptReturn = new CountDownLatch(1);
    var serverMuxRef = new AtomicReference<RunnerStreamMux>();
    var serverPipe = Executors.newSingleThreadExecutor();
    var workerPipe = Executors.newSingleThreadExecutor();
    try {
      var workerMux =
          new RunnerStreamMux(
              false,
              frame -> {
                workerFrames.add(frame.op());
                serverPipe.execute(() -> serverMuxRef.get().onFrame(frame));
              },
              (header, stream) -> {
                Thread.ofVirtual()
                    .start(
                        () -> {
                          writerEntered.countDown();
                          try {
                            stream.outputStream().write("payload".getBytes(StandardCharsets.UTF_8));
                            stream.outputStream().close();
                          } catch (IOException ignored) {
                            var unused = ignored;
                          }
                        });
                assertTrue(writerEntered.await(5, TimeUnit.SECONDS));
                allowAcceptReturn.await(5, TimeUnit.SECONDS);
              });
      var serverMux =
          new RunnerStreamMux(
              true,
              frame -> workerPipe.execute(() -> workerMux.onFrame(frame)),
              (h, s) -> {
                throw new UnsupportedOperationException();
              });
      serverMuxRef.set(serverMux);

      var openFuture =
          Executors.newVirtualThreadPerTaskExecutor()
              .submit(() -> serverMux.open(Map.of("kind", "file"), Duration.ofSeconds(5)));
      assertTrue(writerEntered.await(5, TimeUnit.SECONDS));
      // Give the spawned writer time to hit awaitOutboundOpenReady() before releasing onOpen.
      Thread.sleep(30);
      assertTrue(workerFrames.isEmpty(), "no DATA/CLOSE may precede OPENED: " + workerFrames);
      allowAcceptReturn.countDown();

      try (var clientStream = openFuture.get(5, TimeUnit.SECONDS)) {
        var text = new String(clientStream.inputStream().readAllBytes(), StandardCharsets.UTF_8);
        assertEquals("payload", text);
      }
      assertEquals(
          List.of(
              RunnerStreamFrame.Op.OPENED, RunnerStreamFrame.Op.DATA, RunnerStreamFrame.Op.CLOSE),
          workerFrames);
    } finally {
      serverPipe.shutdownNow();
      workerPipe.shutdownNow();
    }
  }

  @Test
  void synchronousCloseInsideOnOpenDefersCloseUntilAfterOpenedWithNoStreamLeak() throws Exception {
    var workerFrames = new CopyOnWriteArrayList<RunnerStreamFrame.Op>();
    var serverMuxRef = new AtomicReference<RunnerStreamMux>();
    var serverPipe = Executors.newSingleThreadExecutor();
    var workerPipe = Executors.newSingleThreadExecutor();
    try {
      var workerMux =
          new RunnerStreamMux(
              false,
              frame -> {
                workerFrames.add(frame.op());
                serverPipe.execute(() -> serverMuxRef.get().onFrame(frame));
              },
              (header, stream) -> stream.close());
      var serverMux =
          new RunnerStreamMux(
              true,
              frame -> workerPipe.execute(() -> workerMux.onFrame(frame)),
              (h, s) -> {
                throw new UnsupportedOperationException();
              });
      serverMuxRef.set(serverMux);

      try (var clientStream = serverMux.open(Map.of("kind", "file"), Duration.ofSeconds(5))) {
        assertEquals(-1, clientStream.inputStream().read());
      }
      assertEquals(List.of(RunnerStreamFrame.Op.OPENED, RunnerStreamFrame.Op.CLOSE), workerFrames);
      assertEquals(0, workerMux.openStreamCount());
    } finally {
      serverPipe.shutdownNow();
      workerPipe.shutdownNow();
    }
  }

  @Test
  void synchronousWriteThenThrowEmitsOpenedDataAndCloseSoInitiatorNeverHangs() throws Exception {
    var workerFrames = new CopyOnWriteArrayList<RunnerStreamFrame.Op>();
    var serverMuxRef = new AtomicReference<RunnerStreamMux>();
    var serverPipe = Executors.newSingleThreadExecutor();
    var workerPipe = Executors.newSingleThreadExecutor();
    try {
      var workerMux =
          new RunnerStreamMux(
              false,
              frame -> {
                workerFrames.add(frame.op());
                serverPipe.execute(() -> serverMuxRef.get().onFrame(frame));
              },
              (header, stream) -> {
                stream.outputStream().write("partial".getBytes(StandardCharsets.UTF_8));
                throw new IOException("late failure");
              });
      var serverMux =
          new RunnerStreamMux(
              true,
              frame -> workerPipe.execute(() -> workerMux.onFrame(frame)),
              (h, s) -> {
                throw new UnsupportedOperationException();
              });
      serverMuxRef.set(serverMux);

      try (var clientStream = serverMux.open(Map.of("kind", "file"), Duration.ofSeconds(5))) {
        var text = new String(clientStream.inputStream().readAllBytes(), StandardCharsets.UTF_8);
        assertEquals("partial", text);
      }
      assertEquals(
          List.of(
              RunnerStreamFrame.Op.OPENED, RunnerStreamFrame.Op.DATA, RunnerStreamFrame.Op.CLOSE),
          workerFrames);
      assertEquals(0, workerMux.openStreamCount());
    } finally {
      serverPipe.shutdownNow();
      workerPipe.shutdownNow();
    }
  }

  @Test
  void spawnedWriterBlockedWhenOnOpenThrowsEmitsOnlyOpenedErrorWithZeroDataOrClose()
      throws Exception {
    var workerFrames = new CopyOnWriteArrayList<RunnerStreamFrame.Op>();
    var writerEntered = new CountDownLatch(1);
    var writerFailed = new CountDownLatch(1);
    var serverMuxRef = new AtomicReference<RunnerStreamMux>();
    var serverPipe = Executors.newSingleThreadExecutor();
    var workerPipe = Executors.newSingleThreadExecutor();
    try {
      var workerMux =
          new RunnerStreamMux(
              false,
              frame -> {
                workerFrames.add(frame.op());
                serverPipe.execute(() -> serverMuxRef.get().onFrame(frame));
              },
              (header, stream) -> {
                Thread.ofVirtual()
                    .start(
                        () -> {
                          writerEntered.countDown();
                          try {
                            stream.outputStream().write("nope".getBytes(StandardCharsets.UTF_8));
                          } catch (IOException expected) {
                            writerFailed.countDown();
                          }
                        });
                assertTrue(writerEntered.await(5, TimeUnit.SECONDS));
                Thread.sleep(20);
                throw new IllegalArgumentException("rejected");
              });
      var serverMux =
          new RunnerStreamMux(
              true,
              frame -> workerPipe.execute(() -> workerMux.onFrame(frame)),
              (h, s) -> {
                throw new UnsupportedOperationException();
              });
      serverMuxRef.set(serverMux);

      var ex =
          assertThrows(
              IOException.class,
              () -> serverMux.open(Map.of("kind", "file"), Duration.ofSeconds(5)));
      assertTrue(ex.getMessage().contains("rejected"), ex.getMessage());
      assertTrue(writerFailed.await(5, TimeUnit.SECONDS));
      assertEquals(List.of(RunnerStreamFrame.Op.OPENED), workerFrames);
      assertEquals(0, workerMux.openStreamCount());
    } finally {
      serverPipe.shutdownNow();
      workerPipe.shutdownNow();
    }
  }

  @Test
  void closeAllWakesBlockedInboundWriterAndSuppressesZombieOpenedFrames() throws Exception {
    var workerFrames = new CopyOnWriteArrayList<RunnerStreamFrame.Op>();
    var onOpenEntered = new CountDownLatch(1);
    var releaseOnOpen = new CountDownLatch(1);
    var writerWokeWithIo = new CountDownLatch(1);
    var workerMux =
        new RunnerStreamMux(
            false,
            frame -> workerFrames.add(frame.op()),
            (header, stream) -> {
              Thread.ofVirtual()
                  .start(
                      () -> {
                        try {
                          stream.outputStream().write("x".getBytes(StandardCharsets.UTF_8));
                        } catch (IOException expected) {
                          writerWokeWithIo.countDown();
                        }
                      });
              onOpenEntered.countDown();
              releaseOnOpen.await(5, TimeUnit.SECONDS);
            });

    workerMux.onFrame(
        new RunnerStreamFrame(
            RunnerStreamFrame.Op.OPEN, 1, "{\"kind\":\"file\"}".getBytes(StandardCharsets.UTF_8)));
    assertTrue(onOpenEntered.await(5, TimeUnit.SECONDS));
    Thread.sleep(20);
    workerMux.closeAll("replaced");
    assertTrue(writerWokeWithIo.await(5, TimeUnit.SECONDS));
    releaseOnOpen.countDown();
    Thread.sleep(20);
    assertTrue(
        workerFrames.isEmpty(), "closed mux must emit zero zombie OPENED frames: " + workerFrames);
  }

  @Test
  void scriptedShellExecutorSnapshotsAreSafeUnderConcurrentWrites() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "ok\n", ""));
    var running = new AtomicBoolean(true);
    var writer =
        Thread.ofVirtual()
            .start(
                () -> {
                  for (int i = 0; i < 500; i++) {
                    try {
                      shell.exec(List.of("cmd", String.valueOf(i)));
                      shell.execWithInput(List.of("in", String.valueOf(i)), null, Duration.ZERO);
                      shell.run(List.of("run", String.valueOf(i)), line -> {});
                    } catch (IOException ignored) {
                      var unused = ignored;
                    }
                  }
                  running.set(false);
                });
    while (running.get()) {
      for (var cmd : shell.invocations()) {
        assertTrue(cmd != null);
      }
      assertTrue(shell.arguments().size() >= 0);
      assertTrue(shell.inputs().size() >= 0);
      assertTrue(shell.unbounded().size() <= shell.invocations().size());
    }
    writer.join(5_000);
    assertEquals(1500, shell.invocations().size());
    assertEquals(500, shell.inputs().size());
    assertEquals(500, shell.unbounded().size());
  }
}
