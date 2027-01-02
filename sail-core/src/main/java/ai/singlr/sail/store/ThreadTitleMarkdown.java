/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.Deque;
import java.util.HashMap;

/**
 * Strictly linear-time ({@code O(n)}) scanners for Sail mention tokens ({@code <@id>}), Markdown
 * links ({@code [label](url)} / {@code ![alt](url)}), backtick code spans ({@code `...`}), and
 * inline Markdown formatting ({@code ***...***}, {@code **...**}, {@code *...*}, {@code _..._},
 * {@code ~~...~~}) used by {@link ThreadTitles}.
 */
final class ThreadTitleMarkdown {

  private static final int MAX_MENTION_ID_LEN = 128;
  private static final int MARKER_KINDS = 5;
  private static final int KIND_STAR_1 = 0;
  private static final int KIND_STAR_2 = 1;
  private static final int KIND_STAR_3 = 2;
  private static final int KIND_UNDERSCORE = 3;
  private static final int KIND_STRIKE = 4;

  private ThreadTitleMarkdown() {}

  private record MaskedText(String text, boolean[] protectedMask) {}

  /**
   * Cleans a single line in strict {@code O(n)} time: matched backtick code spans are identified
   * first and emitted verbatim (outer backticks stripped) with a protection mask so mentions,
   * links, math, and emphasis inside code spans are never altered; non-code segments have mentions
   * stripped, links unwrapped (preserving protected code spans inside labels), and matched inline
   * emphasis removed while preserving math ({@code 2*3}, {@code x*y*z}, {@code 2**10}) and
   * identifiers ({@code snake_case}, {@code __init__.py}).
   */
  static String cleanInline(String line) {
    var len = line.length();
    if (len == 0) {
      return line;
    }
    var masked = extractCodeSpansAndStripMentions(line);
    var unwrapped = unwrapLinksMasked(masked.text(), masked.protectedMask());
    return stripInlineEmphasisMasked(unwrapped.text(), unwrapped.protectedMask()).text();
  }

  private static MaskedText extractCodeSpansAndStripMentions(String line) {
    var len = line.length();
    var nextBacktick = indexBacktickRuns(line);
    var combined = new StringBuilder(len);
    var protectedMask = new boolean[len];
    var plainStart = 0;
    for (var i = 0; i < len; ) {
      if (line.charAt(i) == '`' && !isEscaped(line, i)) {
        var runEnd = runEnd(line, i, '`');
        var closeStart = nextBacktick[i];
        if (closeStart >= 0) {
          if (i > plainStart) {
            combined.append(stripInlineMentions(line.substring(plainStart, i)));
          }
          var spanStart = combined.length();
          combined.append(line, runEnd, closeStart);
          var spanEnd = combined.length();
          Arrays.fill(protectedMask, spanStart, spanEnd, true);
          var tickLen = runEnd - i;
          i = closeStart + tickLen;
          plainStart = i;
          continue;
        }
        i = runEnd;
        continue;
      }
      i++;
    }
    if (plainStart < len) {
      combined.append(stripInlineMentions(line.substring(plainStart)));
    }
    return new MaskedText(combined.toString(), protectedMask);
  }

  static String unwrapLinks(String line) {
    return unwrapLinksMasked(line, new boolean[line.length()]).text();
  }

  /**
   * Precomputes, in a single right-to-left {@code O(n)} pass, the next matching closing backtick
   * run of identical length for every backtick run start.
   */
  private static int[] indexBacktickRuns(String line) {
    var len = line.length();
    var nextMatch = new int[len];
    Arrays.fill(nextMatch, -1);
    var nextByLen = new HashMap<Integer, Integer>();
    for (var i = len - 1; i >= 0; ) {
      if (line.charAt(i) != '`') {
        i--;
        continue;
      }
      var end = i + 1;
      var start = i;
      while (start > 0 && line.charAt(start - 1) == '`') {
        start--;
      }
      var runLen = end - start;
      var next = nextByLen.get(runLen);
      if (next != null) {
        nextMatch[start] = next;
      }
      nextByLen.put(runLen, start);
      i = start - 1;
    }
    return nextMatch;
  }

  static String stripInlineMentions(String line) {
    if (!line.contains("<@")) {
      return line;
    }
    var out = new StringBuilder(line.length());
    for (var i = 0; i < line.length(); ) {
      var tokenEnd = matchMentionEnd(line, i);
      if (tokenEnd > i) {
        i = tokenEnd;
        if (!out.isEmpty() && !Character.isWhitespace(out.charAt(out.length() - 1))) {
          out.append(' ');
        }
      } else {
        out.append(line.charAt(i++));
      }
    }
    return out.toString();
  }

  static int matchMentionEnd(String line, int start) {
    var len = line.length();
    if (start + 3 >= len || line.charAt(start) != '<' || line.charAt(start + 1) != '@') {
      return -1;
    }
    if (isEscaped(line, start)) {
      return -1;
    }
    var limit = Math.min(len, start + 2 + MAX_MENTION_ID_LEN + 1);
    for (var i = start + 2; i < limit; i++) {
      var ch = line.charAt(i);
      if (ch == '>') {
        return i > start + 2 ? i + 1 : -1;
      }
      if (ch == '<' || Character.isWhitespace(ch)) {
        return -1;
      }
    }
    return -1;
  }

  private static MaskedText unwrapLinksMasked(String line, boolean[] protectedMask) {
    if (!line.contains("](")) {
      return new MaskedText(line, protectedMask);
    }
    var len = line.length();
    var out = new StringBuilder(len);
    var outMask = new boolean[len];
    for (var i = 0; i < len; ) {
      var bracket = linkBracketAt(line, protectedMask, i);
      if (bracket < 0) {
        outMask[out.length()] = protectedMask[i];
        out.append(line.charAt(i++));
        continue;
      }
      var close = scanLinkLabelEnd(line, protectedMask, bracket + 1);
      if (close < 0) {
        var next = bracket + 1;
        while (next < len
            && (protectedMask[next] || (line.charAt(next) != '[' && line.charAt(next) != '!'))) {
          next++;
        }
        appendMasked(out, outMask, line, protectedMask, i, next);
        i = next;
        continue;
      }
      var end = scanBalancedParens(line, protectedMask, close + 2);
      if (end < 0) {
        appendMasked(out, outMask, line, protectedMask, i, len);
        break;
      }
      var label =
          stripInlineEmphasisMasked(
              line.substring(bracket + 1, close),
              Arrays.copyOfRange(protectedMask, bracket + 1, close));
      appendMasked(out, outMask, label.text(), label.protectedMask(), 0, label.text().length());
      i = end;
    }
    return new MaskedText(out.toString(), outMask);
  }

  private static void appendMasked(
      StringBuilder out, boolean[] outMask, String line, boolean[] inMask, int start, int end) {
    var count = end - start;
    if (count <= 0) {
      return;
    }
    System.arraycopy(inMask, start, outMask, out.length(), count);
    out.append(line, start, end);
  }

  private static MaskedText stripInlineEmphasisMasked(String line, boolean[] protectedMask) {
    var len = line.length();
    if (len == 0) {
      return new MaskedText(line, protectedMask);
    }
    var drop = new boolean[len];
    @SuppressWarnings("unchecked")
    Deque<Integer>[] opens = new Deque[MARKER_KINDS];
    for (var k = 0; k < MARKER_KINDS; k++) {
      opens[k] = new ArrayDeque<>();
    }
    for (var i = 0; i < len; ) {
      if (protectedMask[i]) {
        i++;
        continue;
      }
      var ch = line.charAt(i);
      if ((ch == '*' || ch == '_' || ch == '~') && !isEscaped(line, i)) {
        var runEnd = unprotectedRunEnd(line, protectedMask, i, ch);
        processDelimiterRun(line, i, runEnd, ch, runEnd - i, opens, drop);
        i = runEnd;
      } else {
        i++;
      }
    }
    var out = new StringBuilder(len);
    var outMask = new boolean[len];
    for (var j = 0; j < len; j++) {
      if (!drop[j]) {
        outMask[out.length()] = protectedMask[j];
        out.append(line.charAt(j));
      }
    }
    return new MaskedText(out.toString(), outMask);
  }

  private static int unprotectedRunEnd(String line, boolean[] protectedMask, int start, char ch) {
    var end = start + 1;
    var len = line.length();
    while (end < len && !protectedMask[end] && line.charAt(end) == ch) {
      end++;
    }
    return end;
  }

  private static void processDelimiterRun(
      String line,
      int start,
      int end,
      char ch,
      int runLen,
      Deque<Integer>[] opens,
      boolean[] drop) {
    var len = line.length();
    var prev = start > 0 ? line.charAt(start - 1) : 0;
    var next = end < len ? line.charAt(end) : 0;
    var prevSpace = start == 0 || Character.isWhitespace(prev);
    var nextSpace = end == len || Character.isWhitespace(next);
    int kind;
    boolean canOpen;
    boolean canClose;
    if (ch == '*') {
      if (runLen > 3 || (isWordChar(prev) && isWordChar(next))) {
        return;
      }
      kind = runLen == 1 ? KIND_STAR_1 : (runLen == 2 ? KIND_STAR_2 : KIND_STAR_3);
      canOpen = !nextSpace && (runLen > 1 || !isWordChar(prev));
      canClose = !prevSpace && (runLen > 1 || !isWordChar(next));
    } else if (ch == '_') {
      if (runLen != 1) {
        return;
      }
      kind = KIND_UNDERSCORE;
      canOpen = !nextSpace && !isWordChar(prev);
      canClose = !prevSpace && !isWordChar(next);
    } else {
      if (runLen != 2) {
        return;
      }
      kind = KIND_STRIKE;
      canOpen = !nextSpace;
      canClose = !prevSpace;
    }
    var stack = opens[kind];
    if (canClose && !stack.isEmpty()) {
      var openStart = stack.pop();
      markDropped(drop, openStart, openStart + runLen);
      markDropped(drop, start, end);
    } else if (canOpen) {
      stack.push(start);
    }
  }

  private static int linkBracketAt(String line, boolean[] protectedMask, int i) {
    if (protectedMask[i]) {
      return -1;
    }
    var ch = line.charAt(i);
    if (ch == '[') {
      return i;
    }
    return ch == '!' && i + 1 < line.length() && !protectedMask[i + 1] && line.charAt(i + 1) == '['
        ? i + 1
        : -1;
  }

  private static int scanLinkLabelEnd(String line, boolean[] protectedMask, int start) {
    var len = line.length();
    for (var i = start; i < len; i++) {
      if (protectedMask[i]) {
        continue;
      }
      var ch = line.charAt(i);
      if (ch == '[') {
        return -1;
      }
      if (ch == ']') {
        return i + 1 < len && !protectedMask[i + 1] && line.charAt(i + 1) == '(' ? i : -1;
      }
    }
    return -1;
  }

  private static int scanBalancedParens(String line, boolean[] protectedMask, int start) {
    var depth = 1;
    for (var i = start; i < line.length(); i++) {
      if (protectedMask[i]) {
        continue;
      }
      var ch = line.charAt(i);
      if (ch == '(') {
        depth++;
      } else if (ch == ')' && --depth == 0) {
        return i + 1;
      }
    }
    return -1;
  }

  private static boolean isWordChar(char ch) {
    return ch != 0 && (Character.isLetterOrDigit(ch) || ch == '_');
  }

  private static boolean isEscaped(String line, int index) {
    var backslashes = 0;
    for (var j = index - 1; j >= 0 && line.charAt(j) == '\\'; j--) {
      backslashes++;
    }
    return (backslashes & 1) == 1;
  }

  private static int runEnd(String line, int start, char ch) {
    var end = start + 1;
    var len = line.length();
    while (end < len && line.charAt(end) == ch) {
      end++;
    }
    return end;
  }

  private static void markDropped(boolean[] drop, int start, int end) {
    for (var i = start; i < end; i++) {
      drop[i] = true;
    }
  }
}
