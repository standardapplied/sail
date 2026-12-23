/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Objects;

/**
 * Shared workspace-path safety validator and 1-line JSON header + bounded raw byte stream framing
 * used by {@link IncusDocumentBackend}, {@link ai.singlr.sail.runner.LocalWorkspaceFiles}, and
 * remote runner file streaming without buffering large payloads into memory.
 */
public final class BoundedFileStream {

  private static final int MAX_HEADER_BYTES = 4096;

  private BoundedFileStream() {}

  /**
   * Validates a workspace-relative file path, rejecting traversal, leading slashes, backslashes,
   * control characters, and Sail/git internal segments ({@code .git}, {@code .sail}, {@code
   * .sail-thread}) case-insensitively.
   */
  public static String requireSafeWorkspacePath(String raw) {
    return WorkspaceFiles.requireSafeWorkspacePath(raw);
  }

  /**
   * Reads the single JSON status line from {@code raw} byte-by-byte (without lookahead buffering)
   * and returns the decoded {@link DocumentBackend.FileStream}. Closes {@code raw} and {@code
   * extraCloser} on any non-present outcome or failure.
   */
  public static DocumentBackend.FileStream parseHeader(
      InputStream raw, long maxBytes, AutoCloseable extraCloser) throws IOException {
    try {
      var line = readLineUnbuffered(raw, MAX_HEADER_BYTES);
      if (line == null || line.isBlank()) {
        closeQuietly(raw, extraCloser);
        return new DocumentBackend.FileStream.Missing();
      }
      var parsed = YamlUtil.parseJsonLine(line, MAX_HEADER_BYTES);
      var status = parsed.get("status") instanceof String s ? s : "missing";
      return switch (status) {
        case "missing" -> {
          closeQuietly(raw, extraCloser);
          yield new DocumentBackend.FileStream.Missing();
        }
        case "refused" -> {
          closeQuietly(raw, extraCloser);
          throw new IllegalArgumentException(
              "Document path must refer to a regular file inside the workspace.");
        }
        case "too_large" -> {
          closeQuietly(raw, extraCloser);
          var reported = parsed.get("size") instanceof Number n ? n.longValue() : maxBytes + 1L;
          yield new DocumentBackend.FileStream.TooLarge(Math.max(reported, maxBytes + 1L));
        }
        case "present" -> {
          var size = parsed.get("size") instanceof Number n ? n.longValue() : -1L;
          if (size < 0L) {
            closeQuietly(raw, extraCloser);
            throw new IOException("Invalid workspace file stream size.");
          }
          if (size > maxBytes) {
            closeQuietly(raw, extraCloser);
            yield new DocumentBackend.FileStream.TooLarge(size);
          }
          yield new DocumentBackend.FileStream.Present(bounded(raw, size, extraCloser), size);
        }
        default -> {
          closeQuietly(raw, extraCloser);
          throw new IOException("Unexpected workspace file stream status: " + status);
        }
      };
    } catch (IOException | RuntimeException failed) {
      closeQuietly(raw, extraCloser);
      throw failed;
    }
  }

  /** Wraps {@code raw} so callers read at most {@code exactBytes} bytes and close cleanly. */
  public static InputStream bounded(InputStream raw, long exactBytes, AutoCloseable extraCloser) {
    Objects.requireNonNull(raw, "raw");
    return new InputStream() {
      private long remaining = exactBytes;
      private boolean closed;

      @Override
      public int read() throws IOException {
        if (closed || remaining <= 0L) {
          return -1;
        }
        var b = raw.read();
        if (b < 0) {
          throw new EOFException(
              "Workspace file stream ended early with " + remaining + " bytes unread.");
        }
        remaining--;
        return b;
      }

      @Override
      public int read(byte[] b, int off, int len) throws IOException {
        Objects.checkFromIndexSize(off, len, b.length);
        if (len == 0) {
          return 0;
        }
        if (closed || remaining <= 0L) {
          return -1;
        }
        var toRead = (int) Math.min(len, remaining);
        var n = raw.read(b, off, toRead);
        if (n < 0) {
          throw new EOFException(
              "Workspace file stream ended early with " + remaining + " bytes unread.");
        }
        remaining -= n;
        return n;
      }

      @Override
      public void close() throws IOException {
        if (!closed) {
          closed = true;
          try {
            raw.close();
          } finally {
            if (extraCloser != null) {
              try {
                extraCloser.close();
              } catch (Exception ignored) {
                var unused = ignored;
              }
            }
          }
        }
      }
    };
  }

  private static String readLineUnbuffered(InputStream raw, int maxBytes) throws IOException {
    var buf = new ByteArrayOutputStream(128);
    int b;
    while ((b = raw.read()) != -1) {
      if (b == '\n') {
        break;
      }
      if (buf.size() >= maxBytes) {
        throw new IOException("Workspace file stream header exceeded " + maxBytes + " bytes.");
      }
      buf.write(b);
    }
    if (b == -1 && buf.size() == 0) {
      return null;
    }
    return buf.toString(StandardCharsets.UTF_8).strip();
  }

  private static void closeQuietly(InputStream raw, AutoCloseable extraCloser) {
    try {
      raw.close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
    if (extraCloser != null) {
      try {
        extraCloser.close();
      } catch (Exception ignored) {
        var unused = ignored;
      }
    }
  }
}
