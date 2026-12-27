/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * Linear-time ({@code O(n)}) scanners for Sail mention tokens ({@code <@id>}) and Markdown links
 * ({@code [label](url)} / {@code ![alt](url)}) used by {@link ThreadTitles}.
 */
final class ThreadTitleMarkdown {

  private static final int MAX_MENTION_ID_LEN = 128;

  private ThreadTitleMarkdown() {}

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
    var backslashes = 0;
    for (var j = start - 1; j >= 0 && line.charAt(j) == '\\'; j--) {
      backslashes++;
    }
    if ((backslashes & 1) == 1) {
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

  static String unwrapLinks(String line) {
    if (!line.contains("](")) {
      return line;
    }
    var out = new StringBuilder(line.length());
    var len = line.length();
    for (var i = 0; i < len; ) {
      var bracket = linkBracketAt(line, i);
      if (bracket < 0) {
        out.append(line.charAt(i++));
        continue;
      }
      var close = scanLinkLabelEnd(line, bracket + 1);
      if (close < 0) {
        var next = bracket + 1;
        while (next < len && line.charAt(next) != '[' && line.charAt(next) != '!') {
          next++;
        }
        out.append(line, i, next);
        i = next;
        continue;
      }
      var end = scanBalancedParens(line, close + 2);
      if (end < 0) {
        out.append(line, i, len);
        break;
      }
      out.append(line, bracket + 1, close);
      i = end;
    }
    return out.toString();
  }

  private static int linkBracketAt(String line, int i) {
    var ch = line.charAt(i);
    if (ch == '[') {
      return i;
    }
    return ch == '!' && i + 1 < line.length() && line.charAt(i + 1) == '[' ? i + 1 : -1;
  }

  private static int scanLinkLabelEnd(String line, int start) {
    var len = line.length();
    for (var i = start; i < len; i++) {
      var ch = line.charAt(i);
      if (ch == '[') {
        return -1;
      }
      if (ch == ']') {
        return i + 1 < len && line.charAt(i + 1) == '(' ? i : -1;
      }
    }
    return -1;
  }

  private static int scanBalancedParens(String line, int start) {
    var depth = 1;
    for (var i = start; i < line.length(); i++) {
      var ch = line.charAt(i);
      if (ch == '(') {
        depth++;
      } else if (ch == ')' && --depth == 0) {
        return i + 1;
      }
    }
    return -1;
  }
}
