/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.io.OutputStream;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.TimeUnit;

/**
 * A drop's bytes on their way into the workspace's {@code tar}: written to its input on a thread of
 * its own, behind a hand-off of at most {@link #HELD} pieces, so the host hashes the next chunk
 * while the workspace takes the last one. A full hand-off blocks {@link #put}, which stops the
 * socket being read, so a slow disk slows the sender through TCP and the host holds at most {@link
 * #HELD} pieces and the one being written.
 */
final class DropIntake {

  /** The most pieces held for the workspace: four chunks of 512 KiB, 2 MiB. */
  static final int HELD = 4;

  private static final byte[] END = new byte[0];

  private final BlockingQueue<byte[]> pieces = new ArrayBlockingQueue<>(HELD);
  private final OutputStream input;
  private final Thread writer;
  private volatile IOException failed;

  DropIntake(OutputStream input) {
    this.input = input;
    this.writer = Thread.ofVirtual().name("pty-drop-intake").start(this::write);
  }

  /** Hands {@code piece} on, waiting while {@link #HELD} are held; throws once a write failed. */
  void put(byte[] piece) throws IOException, InterruptedException {
    if (piece.length == 0) {
      return;
    }
    while (!pieces.offer(piece, 100, TimeUnit.MILLISECONDS)) {
      requireWriting();
    }
    requireWriting();
  }

  /** Writes what is held, closes the input, and waits for both; throws when a write failed. */
  void finish() throws IOException, InterruptedException {
    requireWriting();
    pieces.put(END);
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

  private void requireWriting() throws IOException {
    if (failed != null) {
      throw failed;
    }
  }

  private void write() {
    try {
      for (var piece = pieces.take(); piece != END; piece = pieces.take()) {
        input.write(piece);
      }
      input.close();
    } catch (IOException broken) {
      failed = broken;
    } catch (InterruptedException stopped) {
      failed = new IOException("the drop's input was stopped");
    }
  }
}
