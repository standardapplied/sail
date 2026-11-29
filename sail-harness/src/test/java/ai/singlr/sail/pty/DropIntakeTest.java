/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

/**
 * The hand-off between a drop's reader and the workspace's input: while the input takes nothing,
 * the reader is held after {@link DropIntake#HELD} pieces and the one being written, never holding
 * more; what it held is written in order once the input takes it; a failed write fails the reader's
 * next put and the finish.
 */
@Timeout(value = 30, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropIntakeTest {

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

  @Test
  void aWriteThatFailsFailsTheNextPutAndTheFinish() throws Exception {
    var intake =
        new DropIntake(
            new OutputStream() {
              @Override
              public void write(int b) throws IOException {
                throw new IOException("the workspace's tar ended");
              }

              @Override
              public void write(byte[] bytes, int offset, int length) throws IOException {
                throw new IOException("the workspace's tar ended");
              }
            });
    var failed =
        assertThrows(
            IOException.class,
            () -> {
              while (true) {
                intake.put(new byte[] {2});
              }
            });
    assertEquals("the workspace's tar ended", failed.getMessage());
    assertEquals(
        "the workspace's tar ended", assertThrows(IOException.class, intake::finish).getMessage());
    intake.put(new byte[0]);
  }
}
