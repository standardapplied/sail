/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.ArrayList;
import java.util.List;

/**
 * Pure exact UTF-16 prefix-match range computation over FTS5-aligned word boundaries for {@link
 * SearchStore} (T5).
 */
final class SearchHighlights {

  private SearchHighlights() {}

  /**
   * Computes exact non-overlapping UTF-16 code-unit {@link SearchStore.MatchRange} offsets in
   * {@code text} where a word starts with one of the folded query words (case and diacritics
   * ignored; longest matching query word wins).
   */
  static List<SearchStore.MatchRange> matchRanges(String text, List<String> tokens) {
    return collectMatches(text, tokens, Integer.MAX_VALUE);
  }

  /** Returns the UTF-16 start offset of the first matching word in {@code text}, or {@code -1}. */
  static int firstMatchStart(String text, List<String> tokens) {
    var first = collectMatches(text, tokens, 1);
    return first.isEmpty() ? -1 : first.getFirst().start();
  }

  private static List<SearchStore.MatchRange> collectMatches(
      String text, List<String> tokens, int maxMatches) {
    if (text == null || text.isEmpty() || tokens == null || tokens.isEmpty() || maxMatches <= 0) {
      return List.of();
    }
    var wanted = foldedQueryWords(tokens);
    if (wanted.isEmpty()) {
      return List.of();
    }
    var ranges = new ArrayList<SearchStore.MatchRange>();
    var len = text.length();
    var i = 0;
    while (i < len && ranges.size() < maxMatches) {
      var cp = text.codePointAt(i);
      if (!SearchTokenizer.isWordCodePoint(cp)) {
        i += Character.charCount(cp);
        continue;
      }
      var wordStart = i;
      i = SearchTokenizer.advanceWord(text, i, len);
      var matched = matchWordPrefix(text, wordStart, i, wanted);
      if (matched != null) {
        ranges.add(matched);
      }
    }
    return List.copyOf(ranges);
  }

  private static List<String> foldedQueryWords(List<String> tokens) {
    var words = new ArrayList<String>(Math.min(tokens.size(), SearchTokenizer.MAX_WORDS));
    for (var token : tokens) {
      if (words.size() >= SearchTokenizer.MAX_WORDS) {
        break;
      }
      for (var word :
          SearchTokenizer.extractWords(token, SearchTokenizer.MAX_WORDS - words.size())) {
        var folded = SearchTokenizer.fold(word);
        if (!folded.isEmpty()) {
          words.add(folded);
        }
      }
    }
    return words;
  }

  private static SearchStore.MatchRange matchWordPrefix(
      String text, int wordStart, int wordEnd, List<String> wanted) {
    var start = SearchTokenizer.skipCombiningMarks(text, wordStart, wordEnd);
    if (start >= wordEnd) {
      return null;
    }
    var folded = new StringBuilder();
    var bestEnd = -1;
    var pos = start;
    while (pos < wordEnd) {
      var next =
          SearchTokenizer.skipCombiningMarks(
              text, pos + Character.charCount(text.codePointAt(pos)), wordEnd);
      folded.append(SearchTokenizer.fold(text.substring(pos, next)));
      pos = next;
      var current = folded.toString();
      var prefixMatch = false;
      for (var w : wanted) {
        if (w.equals(current)) {
          bestEnd = pos;
        }
        if (w.startsWith(current)) {
          prefixMatch = true;
        }
      }
      if (!prefixMatch) {
        break;
      }
    }
    return bestEnd > start ? new SearchStore.MatchRange(start, bestEnd - start) : null;
  }
}
