/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

/**
 * The file under way in a drop: the entry that declared it, its bytes taken so far, hashed as they
 * pass, and their SHA-256 checked at its end.
 */
final class DropFile {

  private final PtyMessage.DropEntry entry;
  private final MessageDigest digest = sha256();
  private long received;

  DropFile(PtyMessage.DropEntry entry) {
    this.entry = entry;
  }

  /** The entry that declared it. */
  PtyMessage.DropEntry entry() {
    return entry;
  }

  /** The bytes of it taken so far. */
  long received() {
    return received;
  }

  /**
   * Takes {@code raw}, a chunk's bytes as the file holds them, hashed: refused when it is more than
   * a chunk or would make the file longer than declared.
   */
  byte[] take(byte[] raw) throws Drop.Refused {
    if (raw.length > PtyMessage.DROP_CHUNK || received + raw.length > entry.size()) {
      throw Drop.Refused.broken("a file came with more bytes than it declared");
    }
    digest.update(raw);
    received += raw.length;
    return raw;
  }

  /** Ends it: refused when its bytes came short, or are not the digest {@code end} says. */
  void end(PtyMessage.DropFileEnd end) throws Drop.Refused {
    if (received != entry.size()) {
      throw Drop.Refused.broken("a file ended before all its bytes came");
    }
    if (!MessageDigest.isEqual(digest.digest(), end.sha256())) {
      throw new Drop.Refused(
          FilesRefusal.FAILED,
          "The bytes of a dropped file did not match their SHA-256, so nothing was added.");
    }
  }

  private static MessageDigest sha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException absent) {
      throw new IllegalStateException(absent);
    }
  }
}
