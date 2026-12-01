/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.DropClash;
import ai.singlr.sail.pty.PtyMessage.DropItem;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.zip.Deflater;

/**
 * The frames a drop's client sends, and the writes a drop lands under, as the drop tests make them.
 */
final class DropFrames {

  private DropFrames() {}

  static FilesConnection.Writes writes(FilesConnection.Gate gate) {
    return new FilesConnection.Writes(
        new FilesConnection.WorkspaceLock(),
        ConcurrentHashMap.newKeySet(),
        gate,
        Duration.ZERO,
        Duration.ZERO);
  }

  /** Writes whose saves run to their end, and whose lock asks a held process once. */
  static FilesConnection.Writes savingWrites() {
    return new FilesConnection.Writes(
        new FilesConnection.WorkspaceLock(),
        ConcurrentHashMap.newKeySet(),
        () -> null,
        FilesConnection.AFTER_GO,
        Duration.ZERO);
  }

  /** A save under way on a files connection of its own: what it is said. */
  record Saving(FilesConnection saver, BlockingQueue<PtyMessage> said) {

    /**
     * Saves {@code file}, new, of "mine", through {@code files} in {@code container} under {@code
     * writes}.
     */
    static Saving of(FileScripts files, String container, FilesConnection.Writes writes, Path file)
        throws InterruptedException {
      var said = new LinkedBlockingQueue<PtyMessage>();
      var saver =
          new FilesConnection(
              files, container, "dock", said::add, () -> null, e -> {}, writes, null);
      var content = "mine".getBytes(StandardCharsets.UTF_8);
      saver.write(
          new PtyMessage.FilesWrite(7, file.toString(), PtyMessage.ABSENT, "", content.length));
      saver.chunk(new PtyMessage.PutChunk(7, 0, content));
      saver.end(new PtyMessage.PutEnd(7, sha256(content)));
      return new Saving(saver, said);
    }

    /** Its answer, once it came, its connection then closed: failing after 30 s. */
    PtyMessage answer() throws InterruptedException {
      try {
        while (true) {
          var message = said.poll(30, TimeUnit.SECONDS);
          if (message == null) {
            throw new AssertionError("the save was not answered within 30 s");
          }
          if (!(message instanceof PtyMessage.PutAck)) {
            return message;
          }
        }
      } finally {
        saver.close();
      }
    }
  }

  /**
   * Has {@code writes}' lock hold back every write for {@code temporary}, as a save its lock ended
   * past its go leaves it while its process still holds that file.
   */
  static void holdBack(FilesConnection.Writes writes, Path temporary)
      throws ReflectiveOperationException {
    var held = FilesConnection.WorkspaceLock.class.getDeclaredField("held");
    held.setAccessible(true);
    @SuppressWarnings("unchecked")
    var holding = (AtomicReference<FilesConnection.Held>) held.get(writes.lock());
    holding.set(new FilesConnection.Held(temporary.toString(), false));
  }

  static PtyMessage.DropBegin into(Path folder, long items, long bytes, DropItem... tops) {
    return new PtyMessage.DropBegin(folder.toString(), "", items, bytes, List.of(tops));
  }

  static DropItem keep(String name) {
    return new DropItem(name, DropClash.KEEP_BOTH);
  }

  static PtyMessage.DropEntry file(String path, String content) {
    return new PtyMessage.DropEntry(path, false, false, 1_700_000_000L, content.length());
  }

  static PtyMessage.DropEntry folder(String path) {
    return new PtyMessage.DropEntry(path, true, false, 1_700_000_000L, 0);
  }

  static PtyMessage[] sent(PtyMessage.DropEntry entry, String content) {
    var bytes = content.getBytes(StandardCharsets.UTF_8);
    return new PtyMessage[] {
      entry, new PtyMessage.DropBytes(false, bytes), new PtyMessage.DropFileEnd(sha256(bytes))
    };
  }

  static byte[] sha256(byte[] bytes) {
    try {
      return MessageDigest.getInstance("SHA-256").digest(bytes);
    } catch (NoSuchAlgorithmException absent) {
      throw new IllegalStateException(absent);
    }
  }

  static PtyMessage bytes(String content) {
    return new PtyMessage.DropBytes(false, content.getBytes(StandardCharsets.UTF_8));
  }

  static PtyMessage end(String content) {
    return new PtyMessage.DropFileEnd(sha256(content.getBytes(StandardCharsets.UTF_8)));
  }

  static byte[] deflated(byte[] raw) {
    var deflater = new Deflater(1, true);
    deflater.setInput(raw);
    deflater.finish();
    var out = new byte[raw.length + 1024];
    var length = deflater.deflate(out);
    deflater.end();
    return Arrays.copyOf(out, length);
  }
}
