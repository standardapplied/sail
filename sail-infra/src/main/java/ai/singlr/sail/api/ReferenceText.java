/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.nio.charset.StandardCharsets;
import java.util.regex.Pattern;

/**
 * Deterministic head+tail line and UTF-8 byte budget clipping for R2 structured message references
 * ({@link ReferenceExpander}).
 */
final class ReferenceText {

  static final int MAX_BYTES_PER_REF = 50 * 1024;
  static final int MAX_LINES_PER_REF = 2_000;
  static final int MAX_TOTAL_BYTES = 200 * 1024;
  private static final int HEAD_PERCENT = 60;
  private static final Pattern LINE_SEP = Pattern.compile("\\R");

  record Clipped(String text, boolean truncated) {}

  private ReferenceText() {}

  /**
   * Deterministically clips {@code text} to {@code maxBytes} UTF-8 bytes and {@code maxLines}
   * lines, keeping head + tail with an explicit truncation notice when over budget.
   */
  static Clipped clip(String raw, int maxBytes, int maxLines) {
    if (raw == null || raw.isEmpty()) {
      return new Clipped("", false);
    }
    var byteCap = Math.max(0, maxBytes);
    if (byteCap == 0) {
      return new Clipped("", true);
    }
    var text = LINE_SEP.matcher(raw).replaceAll("\n");
    var lines = text.split("\n", -1);
    var utf8Bytes = text.getBytes(StandardCharsets.UTF_8).length;
    if (utf8Bytes <= byteCap && lines.length <= maxLines) {
      return new Clipped(text, false);
    }
    var clippedByLines = lines.length > maxLines ? keepHeadTailLines(lines, maxLines) : text;
    if (clippedByLines.getBytes(StandardCharsets.UTF_8).length <= byteCap) {
      return new Clipped(clippedByLines, true);
    }
    return new Clipped(keepHeadTailBytes(text, byteCap, utf8Bytes, lines.length), true);
  }

  /**
   * Normalizes {@code \R} line breaks on pre-sliced {@code headRaw} and {@code tailRaw} chunks and
   * caps total lines to {@code maxLines} (60% head / 40% tail) around a single {@code notice}.
   */
  static String joinHeadTailCappedLines(
      String headRaw, String notice, String tailRaw, int maxLines) {
    var headMax = Math.max(1, (maxLines * HEAD_PERCENT) / 100);
    var tailMax = Math.max(0, maxLines - headMax);
    var head = firstLines(LINE_SEP.matcher(headRaw).replaceAll("\n"), headMax);
    var tail = lastLines(LINE_SEP.matcher(tailRaw).replaceAll("\n"), tailMax);
    return head + notice + tail;
  }

  private static String firstLines(String text, int maxLines) {
    var count = 0;
    for (var i = 0; i < text.length(); i++) {
      if (text.charAt(i) == '\n' && ++count >= maxLines) {
        return text.substring(0, i);
      }
    }
    return text;
  }

  private static String lastLines(String text, int maxLines) {
    var count = 0;
    for (var i = text.length() - 1; i >= 0; i--) {
      if (text.charAt(i) == '\n' && ++count >= maxLines) {
        return text.substring(i + 1);
      }
    }
    return text;
  }

  /**
   * Ensures post-CDATA-escaped output stays strictly within {@code maxBytes} UTF-8 bytes even when
   * adversarial payloads repeat {@code ]]>} (which expands 5x under CDATA neutralization).
   */
  static Clipped capCdata(Clipped clipped, int maxBytes) {
    if (clipped.text().isEmpty() || maxBytes <= 0) {
      return maxBytes <= 0 ? new Clipped("", true) : clipped;
    }
    var escaped = ReferenceXml.sanitizeCdata(clipped.text());
    if (escaped.getBytes(StandardCharsets.UTF_8).length <= maxBytes) {
      return clipped;
    }
    var trimmed = prefixUtf8(clipped.text(), Math.max(1, maxBytes / 5));
    return new Clipped(trimmed, true);
  }

  private static String keepHeadTailLines(String[] lines, int maxLines) {
    var headCount = Math.max(1, (maxLines * HEAD_PERCENT) / 100);
    var tailCount = Math.max(0, maxLines - headCount);
    var omitted = lines.length - headCount - tailCount;
    var sb = new StringBuilder();
    for (var i = 0; i < headCount; i++) {
      if (i > 0) {
        sb.append('\n');
      }
      sb.append(lines[i]);
    }
    sb.append("\n... [truncated: omitted ")
        .append(omitted)
        .append(" lines; inspect directly for full content] ...\n");
    for (var i = lines.length - tailCount; i < lines.length; i++) {
      if (i > lines.length - tailCount) {
        sb.append('\n');
      }
      sb.append(lines[i]);
    }
    return sb.toString();
  }

  private static String keepHeadTailBytes(
      String text, int maxBytes, int totalBytes, int totalLines) {
    var notice =
        "\n... [truncated: "
            + totalBytes
            + " bytes / "
            + totalLines
            + " lines total; inspect directly for full content] ...\n";
    var noticeBytes = notice.getBytes(StandardCharsets.UTF_8).length;
    if (maxBytes <= noticeBytes + 16) {
      return prefixUtf8(text, maxBytes);
    }
    var payloadBudget = maxBytes - noticeBytes;
    var headBudget = (payloadBudget * HEAD_PERCENT) / 100;
    var tailBudget = payloadBudget - headBudget;
    return prefixUtf8(text, headBudget) + notice + suffixUtf8(text, tailBudget);
  }

  private static String prefixUtf8(String text, int maxBytes) {
    var used = 0;
    var end = 0;
    while (end < text.length()) {
      var cp = text.codePointAt(end);
      var w = utf8Length(cp);
      if (used + w > maxBytes) {
        break;
      }
      used += w;
      end += Character.charCount(cp);
    }
    return text.substring(0, end);
  }

  private static String suffixUtf8(String text, int maxBytes) {
    var used = 0;
    var start = text.length();
    while (start > 0) {
      var cp = text.codePointBefore(start);
      var w = utf8Length(cp);
      if (used + w > maxBytes) {
        break;
      }
      used += w;
      start -= Character.charCount(cp);
    }
    return text.substring(start);
  }

  private static int utf8Length(int codePoint) {
    if (codePoint <= 0x7F) {
      return 1;
    }
    if (codePoint <= 0x7FF) {
      return 2;
    }
    if (codePoint <= 0xFFFF) {
      return 3;
    }
    return 4;
  }
}
