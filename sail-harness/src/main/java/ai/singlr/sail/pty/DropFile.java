/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.zip.DataFormatException;
import java.util.zip.Inflater;

/**
 * The file under way in a drop: the entry that declared it, its bytes taken so far, inflated where
 * flagged and hashed as they pass, and their SHA-256 checked at its end. The inflater and the
 * buffer it inflates into are the drop's, made once for all its files.
 */
final class DropFile {

  private final PtyMessage.DropEntry entry;
  private final Inflater inflater;
  private final byte[] inflated;
  private final MessageDigest digest = sha256();
  private long received;

  DropFile(PtyMessage.DropEntry entry, Inflater inflater, byte[] inflated) {
    this.entry = entry;
    this.inflater = inflater;
    this.inflated = inflated;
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
   * Takes {@code chunk}: its raw bytes, hashed; refused when it is no whole deflate where flagged,
   * or would make the file longer than declared.
   */
  byte[] take(PtyMessage.DropBytes chunk) throws Drop.Refused {
    var raw = chunk.deflated() ? inflate(chunk.bytes()) : chunk.bytes();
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

  private byte[] inflate(byte[] deflated) throws Drop.Refused {
    inflater.reset();
    inflater.setInput(deflated);
    try {
      var length = inflater.inflate(inflated);
      if (!inflater.finished() || inflater.getRemaining() != 0) {
        throw Drop.Refused.broken("a deflated chunk was not whole, or held more than a chunk");
      }
      var raw = new byte[length];
      System.arraycopy(inflated, 0, raw, 0, length);
      return raw;
    } catch (DataFormatException corrupt) {
      throw Drop.Refused.broken("a deflated chunk was not deflate");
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
