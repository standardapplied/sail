/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;

/** Bounded HTTP/1.1 body reader supporting plain {@code Content-Length} and chunked encoding. */
final class Http1BodyReader {

  private static final int MAX_LINE_BYTES = 16 * 1024;

  record BoundedBytes(byte[] bytes, boolean truncated) {}

  private Http1BodyReader() {}

  static BoundedBytes readPlain(InputStream in, long contentLength, int maxBytes)
      throws IOException {
    var out = new ByteArrayOutputStream();
    var buf = new byte[8192];
    var total = 0;
    var remaining = contentLength;
    while (remaining != 0) {
      var want = maxBytes - total + 1;
      if (remaining > 0 && remaining < want) {
        want = (int) remaining;
      }
      var n = in.read(buf, 0, Math.min(buf.length, want));
      if (n < 0) {
        return new BoundedBytes(out.toByteArray(), false);
      }
      if (remaining > 0) {
        remaining -= n;
      }
      if (total + n > maxBytes) {
        out.write(buf, 0, maxBytes - total);
        return new BoundedBytes(out.toByteArray(), true);
      }
      out.write(buf, 0, n);
      total += n;
    }
    return new BoundedBytes(out.toByteArray(), false);
  }

  static BoundedBytes readChunked(InputStream in, int maxBytes) throws IOException {
    var out = new ByteArrayOutputStream();
    var buf = new byte[8192];
    var total = 0;
    while (true) {
      var sizeLine = readLine(in);
      if (sizeLine == null) {
        return new BoundedBytes(out.toByteArray(), false);
      }
      var chunkSize = parseChunkSize(sizeLine);
      if (chunkSize == 0) {
        return new BoundedBytes(out.toByteArray(), false);
      }
      var left = chunkSize;
      while (left > 0) {
        var n = in.read(buf, 0, Math.min(buf.length, left));
        if (n < 0) {
          throw new IOException("Unexpected EOF inside HTTP chunk.");
        }
        left -= n;
        if (total + n > maxBytes) {
          out.write(buf, 0, maxBytes - total);
          return new BoundedBytes(out.toByteArray(), true);
        }
        out.write(buf, 0, n);
        total += n;
      }
      var terminator = readLine(in);
      if (terminator == null || !terminator.isEmpty()) {
        throw new IOException("Malformed HTTP chunk terminator.");
      }
    }
  }

  static String readLine(InputStream in) throws IOException {
    var out = new ByteArrayOutputStream();
    var prev = -1;
    while (true) {
      var b = in.read();
      if (b < 0) {
        return out.size() == 0 && prev < 0 ? null : out.toString(StandardCharsets.ISO_8859_1);
      }
      if (b == '\n') {
        var bytes = out.toByteArray();
        var len =
            bytes.length > 0 && bytes[bytes.length - 1] == '\r' ? bytes.length - 1 : bytes.length;
        return new String(bytes, 0, len, StandardCharsets.ISO_8859_1);
      }
      if (out.size() >= MAX_LINE_BYTES) {
        throw new IOException("HTTP line exceeds limit.");
      }
      out.write(b);
      prev = b;
    }
  }

  private static int parseChunkSize(String sizeLine) throws IOException {
    var semi = sizeLine.indexOf(';');
    var hex = (semi >= 0 ? sizeLine.substring(0, semi) : sizeLine).trim();
    if (!isStrictHex(hex)) {
      throw new IOException("Invalid chunked transfer size.");
    }
    try {
      var size = Integer.parseInt(hex, 16);
      if (size < 0) {
        throw new IOException("Negative chunked transfer size.");
      }
      return size;
    } catch (NumberFormatException e) {
      throw new IOException("Invalid chunked transfer size.", e);
    }
  }

  private static boolean isStrictHex(String hex) {
    if (hex.isEmpty() || hex.length() > 8) {
      return false;
    }
    for (var i = 0; i < hex.length(); i++) {
      var ch = hex.charAt(i);
      var digit = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F');
      if (!digit) {
        return false;
      }
    }
    return true;
  }
}
