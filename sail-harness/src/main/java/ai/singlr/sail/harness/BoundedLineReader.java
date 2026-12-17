/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.Reader;
import java.nio.charset.StandardCharsets;
import java.util.Objects;

/**
 * Buffered UTF-8 newline-delimited reader enforcing a strict character cap (including carriage
 * returns) so a misbehaving subprocess can never cause unbounded memory allocation or loop forever
 * on repeated {@code \r} bytes.
 */
public final class BoundedLineReader implements Closeable {

  private static final int BUFFER_SIZE = 4096;

  /**
   * Raised when an incoming line exceeds {@code maxChars}; the remainder of the line is discarded.
   */
  public static final class LineTooLongException extends IOException {
    LineTooLongException(int maxChars) {
      super("Line exceeded maximum length of " + maxChars + " characters");
    }
  }

  private final Reader reader;
  private final int maxChars;
  private final char[] buffer = new char[BUFFER_SIZE];
  private int pos;
  private int limit;

  public BoundedLineReader(InputStream in, int maxChars) {
    this(new InputStreamReader(Objects.requireNonNull(in, "in"), StandardCharsets.UTF_8), maxChars);
  }

  public BoundedLineReader(Reader reader, int maxChars) {
    if (maxChars <= 0) {
      throw new IllegalArgumentException("maxChars must be positive");
    }
    this.reader = Objects.requireNonNull(reader, "reader");
    this.maxChars = maxChars;
  }

  /**
   * Reads the next line up to {@code maxChars} characters (counting {@code \r} toward the budget
   * and stripping trailing/embedded {@code \r} from the returned text), or {@code null} at EOF.
   * Throws {@link LineTooLongException} if the line exceeds {@code maxChars}, after draining up to
   * the next newline or EOF so subsequent lines remain aligned.
   */
  public String readLine() throws IOException {
    var ch = nextChar();
    if (ch == -1) {
      return null;
    }
    var line = new StringBuilder();
    var seen = 0;
    while (ch != -1 && ch != '\n') {
      seen++;
      if (seen > maxChars) {
        drainToNewline();
        throw new LineTooLongException(maxChars);
      }
      if (ch != '\r') {
        line.append((char) ch);
      }
      ch = nextChar();
    }
    return line.toString();
  }

  private int nextChar() throws IOException {
    if (pos >= limit) {
      limit = reader.read(buffer, 0, buffer.length);
      pos = 0;
      if (limit <= 0) {
        return -1;
      }
    }
    return buffer[pos++];
  }

  private void drainToNewline() throws IOException {
    int ch;
    while ((ch = nextChar()) != -1 && ch != '\n') {
      if (ch == '\r') {
        continue;
      }
    }
  }

  /**
   * Drains {@code in} until EOF and closes it so a child process never blocks on a full stderr
   * pipe.
   */
  static void drainQuietly(InputStream in) {
    var buf = new byte[BUFFER_SIZE];
    try (in) {
      while (in.read(buf) != -1) {
        if (Thread.currentThread().isInterrupted()) {
          return;
        }
      }
    } catch (IOException ignored) {
      return;
    }
  }

  @Override
  public void close() throws IOException {
    reader.close();
  }
}
