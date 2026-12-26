/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/**
 * Pure UTF-8 text validation, line slicing, and unique surgical patching for Sail Knowledge files.
 */
public final class KnowledgeTextOps {

  public static final int MAX_FILE_BYTES = 2 * 1024 * 1024;
  public static final int DEFAULT_READ_LINES = 200;
  public static final int MAX_READ_LINES = 1_000;
  public static final int MAX_READ_CHARS = 48_000;

  /** Bounded line-range slice of a knowledge file. */
  public record LineSlice(
      String content, int startLine, int endLine, int totalLines, boolean truncated) {}

  private KnowledgeTextOps() {}

  /** Validates non-null UTF-8 text content without NUL bytes and within {@link #MAX_FILE_BYTES}. */
  public static byte[] validateUtf8(String content) {
    if (content == null) {
      throw new IllegalArgumentException("content is required.");
    }
    if (content.indexOf('\0') >= 0) {
      throw new IllegalArgumentException("Knowledge files must be UTF-8 text without NUL bytes.");
    }
    var bytes = content.getBytes(StandardCharsets.UTF_8);
    if (bytes.length > MAX_FILE_BYTES) {
      throw new IllegalArgumentException(
          "Knowledge file exceeds the " + (MAX_FILE_BYTES / (1024 * 1024)) + " MiB limit.");
    }
    return bytes;
  }

  /** Splits text into logical lines (preserving empty trailing content cleanly). */
  public static List<String> splitLines(String content) {
    if (content == null || content.isEmpty()) {
      return List.of();
    }
    var raw = content.split("\r?\n", -1);
    var len = raw.length;
    if (len > 0 && raw[len - 1].isEmpty() && content.endsWith("\n")) {
      len--;
    }
    var out = new ArrayList<String>(len);
    for (var i = 0; i < len; i++) {
      out.add(raw[i]);
    }
    return List.copyOf(out);
  }

  public static int countLines(String content) {
    return splitLines(content).size();
  }

  /** Slices lines {@code [startLine, startLine + lineCount)} bounded by {@code maxChars}. */
  public static LineSlice sliceLines(String content, int startLine, int lineCount, int maxChars) {
    var lines = splitLines(content);
    var total = lines.size();
    if (total == 0) {
      return new LineSlice("", 1, 0, 0, false);
    }
    var safeStart = Math.max(1, startLine);
    var safeCount = Math.max(1, lineCount);
    if (safeStart > total) {
      return new LineSlice("", safeStart, safeStart - 1, total, false);
    }
    var sb = new StringBuilder();
    var endLine = safeStart - 1;
    var truncated = false;
    var maxEnd = (int) Math.min((long) total, (long) safeStart + safeCount - 1L);
    for (var lineNum = safeStart; lineNum <= maxEnd; lineNum++) {
      var line = lines.get(lineNum - 1);
      var addition = (sb.isEmpty() ? 0 : 1) + line.length();
      if (!sb.isEmpty() && sb.length() + addition > maxChars) {
        truncated = true;
        break;
      }
      if (!sb.isEmpty()) {
        sb.append('\n');
      }
      if (line.length() > maxChars) {
        sb.append(line, 0, maxChars);
        endLine = lineNum;
        truncated = true;
        break;
      }
      sb.append(line);
      endLine = lineNum;
    }
    return new LineSlice(sb.toString(), safeStart, endLine, total, truncated || endLine < total);
  }

  /** Replaces a single unique occurrence of {@code oldText} with {@code newText}. */
  public static String applySurgicalEdit(String current, String oldText, String newText) {
    if (oldText == null || oldText.isEmpty()) {
      throw new IllegalArgumentException("old_text must be non-empty.");
    }
    if (newText == null) {
      throw new IllegalArgumentException("new_text is required.");
    }
    var first = current.indexOf(oldText);
    if (first < 0) {
      throw new IllegalArgumentException(
          "old_text was not found in the current file revision; re-read before editing.");
    }
    if (current.indexOf(oldText, first + oldText.length()) >= 0) {
      throw new IllegalArgumentException(
          "old_text matched multiple places in the file; provide more surrounding context.");
    }
    var updated =
        current.substring(0, first) + newText + current.substring(first + oldText.length());
    validateUtf8(updated);
    return updated;
  }
}
