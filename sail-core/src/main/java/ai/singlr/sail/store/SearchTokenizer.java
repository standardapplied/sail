/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.text.Normalizer;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Shared SQLite FTS5 ({@code unicode61 remove_diacritics 2}) word boundary classifier, word
 * extractor, and case/diacritic folder used by {@link SearchQuery} and {@link SearchHighlights}.
 */
final class SearchTokenizer {

  static final int MAX_WORDS = 12;

  private SearchTokenizer() {}

  /**
   * Splits {@code text} into at most {@code maxWords} raw words using SQLite FTS5 {@code unicode61}
   * token boundaries ({@code L* N* Co M*}; underscore {@code _} is a separator). Preserves
   * combining marks ({@code M*}) inside words so NFD-decomposed queries stay intact.
   */
  static List<String> extractWords(String text, int maxWords) {
    if (text == null || text.isEmpty() || maxWords <= 0) {
      return List.of();
    }
    var words = new ArrayList<String>();
    var len = text.length();
    var i = 0;
    while (i < len && words.size() < maxWords) {
      var cp = text.codePointAt(i);
      if (!isWordCodePoint(cp)) {
        i += Character.charCount(cp);
        continue;
      }
      var start = i;
      i = advanceWord(text, i, len);
      var word = text.substring(start, i);
      if (!fold(word).isEmpty()) {
        words.add(word);
      }
    }
    return List.copyOf(words);
  }

  static int advanceWord(String text, int start, int len) {
    var i = start;
    while (i < len && isWordCodePoint(text.codePointAt(i))) {
      i += Character.charCount(text.codePointAt(i));
    }
    return i;
  }

  static int skipCombiningMarks(String text, int pos, int end) {
    var i = pos;
    while (i < end && isCombiningMark(Character.getType(text.codePointAt(i)))) {
      i += Character.charCount(text.codePointAt(i));
    }
    return i;
  }

  static String fold(String raw) {
    if (isAscii(raw)) {
      return raw.toLowerCase(Locale.ROOT);
    }
    var decomposed = Normalizer.normalize(raw, Normalizer.Form.NFD);
    var out = new StringBuilder(decomposed.length());
    for (var i = 0; i < decomposed.length(); ) {
      var cp = decomposed.codePointAt(i);
      if (!isCombiningMark(Character.getType(cp))) {
        out.appendCodePoint(cp);
      }
      i += Character.charCount(cp);
    }
    return out.toString().toLowerCase(Locale.ROOT);
  }

  private static boolean isAscii(String raw) {
    for (var i = 0; i < raw.length(); i++) {
      if (raw.charAt(i) >= 0x80) {
        return false;
      }
    }
    return true;
  }

  static boolean isWordCodePoint(int cp) {
    var type = Character.getType(cp);
    return Character.isLetter(cp)
        || Character.isDigit(cp)
        || type == Character.LETTER_NUMBER
        || type == Character.OTHER_NUMBER
        || type == Character.PRIVATE_USE
        || isCombiningMark(type);
  }

  static boolean isCombiningMark(int type) {
    return type == Character.NON_SPACING_MARK
        || type == Character.COMBINING_SPACING_MARK
        || type == Character.ENCLOSING_MARK;
  }
}
