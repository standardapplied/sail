/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.sun.management.HotSpotDiagnosticMXBean;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.lang.management.ManagementFactory;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * The hand-off between a drop's reader and the workspace's input: while the input takes nothing,
 * the reader is held after {@link DropIntake#HELD} pieces and the one being written, never holding
 * more; what it held is written in order once the input takes it; a failed write fails the reader's
 * next put and the finish, a failure as the input closes too; a stop ends the writer whether it
 * waits for a piece or is stuck in a write the workspace never takes.
 */
@Timeout(value = 30, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropIntakeTest {

  @TempDir Path dir;

  /**
   * Waits, for up to 20 s, until at most {@code most} intake writers run on this JVM, counted in a
   * dump of every thread: one a drop parked by another test may still run, so a test counts those
   * first.
   */
  static void awaitWriters(Path dir, int most) throws IOException {
    var until = System.nanoTime() + TimeUnit.SECONDS.toNanos(20);
    while (writers(dir) > most && System.nanoTime() < until) {
      Thread.onSpinWait();
    }
  }

  /** How many intake writers run on this JVM. */
  static int writers(Path dir) throws IOException {
    var dump = dir.resolve("threads-" + System.nanoTime() + ".json");
    ManagementFactory.getPlatformMXBean(HotSpotDiagnosticMXBean.class)
        .dumpThreads(dump.toString(), HotSpotDiagnosticMXBean.ThreadDumpFormat.JSON);
    try {
      return Files.readString(dump).split("\"pty-drop-intake\"", -1).length - 1;
    } finally {
      Files.delete(dump);
    }
  }

  /** An input that takes nothing until it is let go, then everything. */
  private static final class Held extends OutputStream {
    final CountDownLatch go = new CountDownLatch(1);
    final CountDownLatch writing = new CountDownLatch(1);
    final ByteArrayOutputStream taken = new ByteArrayOutputStream();
    boolean closed;
    int writes;

    @Override
    public void write(int b) {
      throw new UnsupportedOperationException();
    }

    @Override
    public synchronized void write(byte[] bytes, int offset, int length) throws IOException {
      writing.countDown();
      try {
        go.await();
      } catch (InterruptedException stopped) {
        throw new IOException("stopped");
      }
      taken.write(bytes, offset, length);
      writes++;
    }

    @Override
    public void close() {
      closed = true;
    }
  }

  /** An input whose write, as a full pipe's, ignores an interrupt and returns only once closed. */
  private static final class Stuck extends OutputStream {
    final CountDownLatch writing = new CountDownLatch(1);
    private boolean closed;

    @Override
    public void write(int b) {
      throw new UnsupportedOperationException();
    }

    @Override
    public synchronized void write(byte[] bytes, int offset, int length) throws IOException {
      writing.countDown();
      while (!closed) {
        try {
          wait();
        } catch (InterruptedException interrupted) {
          var unused = interrupted;
        }
      }
      throw new IOException("the input was closed");
    }

    @Override
    public synchronized void close() {
      closed = true;
      notifyAll();
    }
  }

  @Test
  void anInputThatTakesNothingHoldsTheReaderAfterTheHandOffNotMemory() throws Exception {
    var input = new Held();
    var intake = new DropIntake(input);
    var handed = new AtomicInteger();
    var reader =
        Thread.ofVirtual()
            .start(
                () -> {
                  try {
                    for (var i = 0; i < 10; i++) {
                      var chunk = new byte[PtyMessage.DROP_CHUNK];
                      Arrays.fill(chunk, (byte) i);
                      intake.put(chunk);
                      handed.incrementAndGet();
                    }
                    intake.finish();
                  } catch (IOException | InterruptedException failed) {
                    throw new IllegalStateException(failed);
                  }
                });
    input.writing.await();
    while (handed.get() < DropIntake.HELD + 1) {
      Thread.onSpinWait();
    }
    while (reader.getState() != Thread.State.TIMED_WAITING) {
      Thread.onSpinWait();
    }
    assertEquals(DropIntake.HELD + 1, handed.get(), "one being written and four held, no more");
    input.go.countDown();
    reader.join();
    var taken = input.taken.toByteArray();
    assertEquals(10 * PtyMessage.DROP_CHUNK, taken.length);
    for (var i = 0; i < 10; i++) {
      assertEquals(i, taken[i * PtyMessage.DROP_CHUNK]);
      assertEquals(i, taken[(i + 1) * PtyMessage.DROP_CHUNK - 1]);
    }
    assertEquals(true, input.closed);
  }

  /**
   * A put whose hand-off stays full past one look waits on and hands its piece once the input takes
   * again: nothing is dropped, the input takes every piece in order.
   */
  @Test
  void aHandOffFullPastOneLookStillTakesEveryPiece() throws Exception {
    var input = new Held();
    var intake = new DropIntake(input, Duration.ZERO);
    intake.put(new byte[] {0});
    input.writing.await();
    for (var i = 1; i <= DropIntake.HELD; i++) {
      intake.put(new byte[] {(byte) i});
    }
    var putter =
        Thread.ofPlatform()
            .start(
                () -> {
                  try {
                    intake.put(new byte[] {(byte) (DropIntake.HELD + 1)});
                  } catch (IOException | InterruptedException failed) {
                    throw new IllegalStateException(failed);
                  }
                });
    DropsTest.awaitSeen(
        () ->
            !putter.isAlive()
                || Stream.of(putter.getStackTrace())
                    .anyMatch(
                        frame ->
                            frame.getClassName().equals(DropIntake.class.getName())
                                && frame.getMethodName().equals("hand")),
        "the put to wait on the full hand-off");
    input.go.countDown();
    putter.join();
    intake.finish();
    assertArrayEquals(new byte[] {0, 1, 2, 3, 4, 5}, input.taken.toByteArray());
  }

  /**
   * Small pieces held while the input is busy reach it gathered: the first alone, the three held
   * behind it in one write.
   */
  @Test
  void smallPiecesHeldWhileTheInputIsBusyReachItInOneWrite() throws Exception {
    var input = new Held();
    var intake = new DropIntake(input);
    intake.put(new byte[] {0});
    input.writing.await();
    intake.put(new byte[] {1});
    intake.put(new byte[] {2});
    intake.put(new byte[] {3});
    input.go.countDown();
    intake.finish();
    assertArrayEquals(new byte[] {0, 1, 2, 3}, input.taken.toByteArray());
    assertEquals(2, input.writes);
  }

  /** An input whose first write waits until it is let go, then fails, as a tar that ended does. */
  private static final class Failing extends OutputStream {
    final CountDownLatch go = new CountDownLatch(1);

    @Override
    public void write(int b) {
      throw new UnsupportedOperationException();
    }

    @Override
    public void write(byte[] bytes, int offset, int length) throws IOException {
      try {
        go.await();
      } catch (InterruptedException stopped) {
        throw new IOException("stopped");
      }
      throw new IOException("the workspace's tar ended");
    }
  }

  /** A write that fails fails the next put, while the hand-off has room, and the finish. */
  @Test
  void aWriteThatFailsFailsTheNextPutAndTheFinish() throws Exception {
    var input = new Failing();
    var intake = new DropIntake(input);
    intake.put(new byte[] {1});
    input.go.countDown();
    assertEquals(
        "the workspace's tar ended", assertThrows(IOException.class, intake::finish).getMessage());
    assertThrows(IOException.class, () -> intake.put(new byte[] {2}));
    intake.put(new byte[0]);
  }

  /** A write that fails while the hand-off is full fails the put waiting on it, and the finish. */
  @Test
  void aWriteThatFailsBehindAFullHandOffFailsThePutAndTheFinishNeverWaits() throws Exception {
    var input = new Failing();
    var intake = new DropIntake(input);
    for (var i = 0; i <= DropIntake.HELD; i++) {
      intake.put(new byte[PtyMessage.DROP_CHUNK]);
    }
    input.go.countDown();
    assertEquals(
        "the workspace's tar ended",
        assertThrows(IOException.class, () -> intake.put(new byte[] {2})).getMessage());
    assertEquals(
        "the workspace's tar ended", assertThrows(IOException.class, intake::finish).getMessage());
  }

  @Test
  void anInputThatFailsAsItClosesFailsTheFinish() throws Exception {
    var intake =
        new DropIntake(
            new ByteArrayOutputStream() {
              @Override
              public void close() throws IOException {
                throw new IOException("the workspace's tar failed at its end");
              }
            });
    intake.put(new byte[] {1});
    assertEquals(
        "the workspace's tar failed at its end",
        assertThrows(IOException.class, intake::finish).getMessage());
  }

  @Test
  void aStopEndsTheWriterWhetherItWaitsForAPieceOrIsStuckInAWrite() throws Exception {
    var before = writers(dir);
    new DropIntake(new ByteArrayOutputStream()).stop();
    awaitWriters(dir, before);
    var input = new Stuck();
    var stuck = new DropIntake(input);
    stuck.put(new byte[] {1});
    input.writing.await();
    stuck.stop();
    awaitWriters(dir, before);
    assertEquals(before, writers(dir), "the writers ended");
    assertEquals(
        "the input was closed", assertThrows(IOException.class, stuck::finish).getMessage());
  }
}
