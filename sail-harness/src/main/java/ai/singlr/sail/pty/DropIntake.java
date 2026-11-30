/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.BufferedOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.time.Duration;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.TimeUnit;

/**
 * A drop's bytes on their way into the workspace's {@code tar}: written to its input on a thread of
 * its own, behind a hand-off of at most {@link #HELD} pieces, so the host hashes the next chunk
 * while the workspace takes the last one. A full hand-off blocks {@link #put}, which stops the
 * socket being read, so a slow disk slows the sender through TCP and the host holds at most {@link
 * #HELD} pieces and the one being written. Small pieces (a tar header, a small file) are gathered
 * into writes of up to {@link #GATHERED} bytes, flushed whenever nothing more is held, so a tree of
 * many small files costs the pipe a write per {@link #GATHERED}, not three per file. Each write
 * into the workspace is said ({@link #onWritten}), so a drop whose workspace still takes its bytes
 * is moving, its stream's end among them.
 */
final class DropIntake {

  /** The most pieces held for the workspace: four chunks of 512 KiB, 2 MiB. */
  static final int HELD = 4;

  /** The most bytes of small pieces gathered into one write. */
  static final int GATHERED = 64 << 10;

  /**
   * How long a put waits on a full hand-off before it looks again whether the writer failed, and
   * waits again: a writer that failed takes nothing more, so the put throws rather than wait on it.
   */
  static final Duration HANDING = Duration.ofMillis(100);

  private static final byte[] END = new byte[0];

  private final BlockingQueue<byte[]> pieces = new ArrayBlockingQueue<>(HELD);
  private final OutputStream input;
  private final Duration handing;
  private final Thread writer;
  private volatile IOException failed;
  private volatile Runnable written = () -> {};

  DropIntake(OutputStream input) {
    this(input, HANDING);
  }

  /** An intake whose put looks again every {@code handing} while the hand-off is full. */
  DropIntake(OutputStream input, Duration handing) {
    this.input = input;
    this.handing = handing;
    this.writer = Thread.ofVirtual().name("pty-drop-intake").start(this::write);
  }

  /** Hands {@code piece} on, waiting while {@link #HELD} are held; throws once a write failed. */
  void put(byte[] piece) throws IOException, InterruptedException {
    if (piece.length == 0) {
      return;
    }
    hand(piece);
    requireWriting();
  }

  /** Runs {@code then} after each write into the workspace, from the thread that wrote. */
  void onWritten(Runnable then) {
    written = then;
  }

  /** Writes what is held, closes the input, and waits for both; throws when a write failed. */
  void finish() throws IOException, InterruptedException {
    hand(END);
    writer.join();
    requireWriting();
  }

  /** Stops writing and closes the input, whatever is held. */
  void stop() {
    writer.interrupt();
    try {
      input.close();
    } catch (IOException closed) {
      var unused = closed;
    }
  }

  /** The next piece held, what was gathered written first when there is none yet. */
  private byte[] next(OutputStream out) throws IOException, InterruptedException {
    var piece = pieces.poll();
    if (piece == null) {
      out.flush();
      written.run();
      piece = pieces.take();
    }
    return piece;
  }

  /**
   * Hands {@code piece} to the writer once it has room, throwing instead once a write failed, as a
   * writer that failed takes nothing more.
   */
  private void hand(byte[] piece) throws IOException, InterruptedException {
    while (!pieces.offer(piece, handing.toNanos(), TimeUnit.NANOSECONDS)) {
      requireWriting();
    }
  }

  private void requireWriting() throws IOException {
    if (failed != null) {
      throw failed;
    }
  }

  private void write() {
    try (var out = new BufferedOutputStream(input, GATHERED)) {
      for (var piece = next(out); piece != END; piece = next(out)) {
        out.write(piece);
        written.run();
      }
    } catch (IOException broken) {
      failed = broken;
    } catch (InterruptedException stopped) {
      failed = new IOException("the drop's input was stopped");
    }
  }
}
