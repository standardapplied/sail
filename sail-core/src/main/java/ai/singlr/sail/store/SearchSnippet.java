/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.List;
import java.util.Locale;

/**
 * Pure plain-text snippet centering for {@link SearchStore}: cuts text to at most {@value
 * #SNIPPET_MAX_CHARS} characters (plus ellipsis markers) around the first match.
 */
final class SearchSnippet {

  private static final int SNIPPET_MAX_CHARS = 160;

  private SearchSnippet() {}

  static String format(String text, List<String> tokens) {
    if (text == null || text.length() <= SNIPPET_MAX_CHARS) {
      return text == null ? "" : text;
    }
    var hit = firstMatchOffset(text, tokens);
    var start = hit < 0 ? 0 : Math.max(0, hit - SNIPPET_MAX_CHARS / 3);
    if (start > 0) {
      var space = text.indexOf(' ', start);
      if (space > start && space - start < 20) {
        start = space + 1;
      }
    }
    var end = Math.min(text.length(), start + SNIPPET_MAX_CHARS);
    if (end < text.length()) {
      var space = text.lastIndexOf(' ', end);
      if (space > start + SNIPPET_MAX_CHARS / 2) {
        end = space;
      }
    }
    if (start > 0 && Character.isLowSurrogate(text.charAt(start))) {
      start++;
    }
    if (end < text.length() && Character.isHighSurrogate(text.charAt(end - 1))) {
      end--;
    }
    var out = text.substring(start, end).strip();
    return (start > 0 ? "…" : "") + out + (end < text.length() ? "…" : "");
  }

  private static int firstMatchOffset(String text, List<String> tokens) {
    var first = SearchHighlights.firstMatchStart(text, tokens);
    if (first >= 0) {
      return first;
    }
    var lower = text.toLowerCase(Locale.ROOT);
    var hit = -1;
    for (var token : tokens) {
      var idx = lower.indexOf(token.toLowerCase(Locale.ROOT));
      if (idx >= 0 && (hit < 0 || idx < hit)) {
        hit = idx;
      }
    }
    return hit;
  }
}
