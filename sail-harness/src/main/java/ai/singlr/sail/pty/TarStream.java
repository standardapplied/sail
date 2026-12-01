/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/**
 * The tar stream a drop becomes, written by the host from the entries it validated, so {@code tar}
 * in the workspace only ever reads plain relative names, regular files and folders: a ustar header
 * for each, preceded by a pax record for a name over 100 bytes or a size past what ustar's eleven
 * octal digits hold; mode 0755 for a folder or an executable file, else 0644; no owner, no link, no
 * device. A client's own tar never reaches the workspace.
 */
final class TarStream {

  static final int BLOCK = 512;

  private static final int NAME = 100;
  private static final long OCTAL_SIZE = 1L << 33;

  private TarStream() {}

  /**
   * The header blocks of {@code entry}, checked first by {@link DropDeclared}, so a folder's size
   * is 0; its bytes and their padding follow for a file.
   */
  static byte[] header(PtyMessage.DropEntry entry) {
    var name = entry.folder() ? entry.path() + "/" : entry.path();
    var bytes = name.getBytes(StandardCharsets.UTF_8);
    var size = entry.size();
    var records = new StringBuilder();
    if (bytes.length > NAME) {
      records.append(record("path", name));
    }
    if (size >= OCTAL_SIZE) {
      records.append(record("size", Long.toString(size)));
    }
    var out = new ByteArrayOutputStream();
    if (!records.isEmpty()) {
      var pax = records.toString().getBytes(StandardCharsets.UTF_8);
      out.writeBytes(
          block("././@PaxHeader".getBytes(StandardCharsets.US_ASCII), 0644, pax.length, 0, 'x'));
      out.writeBytes(pax);
      out.writeBytes(new byte[padding(pax.length)]);
    }
    var mode = entry.folder() || entry.executable() ? 0755 : 0644;
    var shown = bytes.length > NAME ? Arrays.copyOf(bytes, NAME) : bytes;
    out.writeBytes(
        block(
            shown,
            mode,
            size >= OCTAL_SIZE ? 0 : size,
            Math.clamp(entry.mtimeSeconds(), 0, OCTAL_SIZE - 1),
            entry.folder() ? '5' : '0'));
    return out.toByteArray();
  }

  /** The zeros that fill a file of {@code size} bytes out to its last block. */
  static int padding(long size) {
    return (int) ((BLOCK - size % BLOCK) % BLOCK);
  }

  /** The two zero blocks that end an archive. */
  static byte[] end() {
    return new byte[2 * BLOCK];
  }

  /** One pax record, {@code "<length> key=value\n"}, its length counting itself. */
  private static String record(String key, String value) {
    var body = " " + key + "=" + value + "\n";
    var length = body.getBytes(StandardCharsets.UTF_8).length;
    var digits = Integer.toString(length).length();
    while (Integer.toString(length + digits).length() != digits) {
      digits++;
    }
    return (length + digits) + body;
  }

  private static byte[] block(byte[] name, int mode, long size, long mtime, char type) {
    var header = new byte[BLOCK];
    System.arraycopy(name, 0, header, 0, name.length);
    octal(header, 100, 8, mode);
    octal(header, 108, 8, 0);
    octal(header, 116, 8, 0);
    octal(header, 124, 12, size);
    octal(header, 136, 12, mtime);
    Arrays.fill(header, 148, 156, (byte) ' ');
    header[156] = (byte) type;
    System.arraycopy("ustar\0".getBytes(StandardCharsets.US_ASCII), 0, header, 257, 6);
    header[263] = '0';
    header[264] = '0';
    var sum = 0L;
    for (var b : header) {
      sum += b & 0xff;
    }
    octal(header, 148, 7, sum);
    return header;
  }

  /** {@code value} in octal, zero-padded to {@code width - 1} digits and a NUL. */
  private static void octal(byte[] header, int at, int width, long value) {
    var digits = Long.toOctalString(value);
    var padded = "0".repeat(width - 1 - digits.length()) + digits;
    System.arraycopy(padded.getBytes(StandardCharsets.US_ASCII), 0, header, at, width - 1);
    header[at + width - 1] = 0;
  }
}
