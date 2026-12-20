/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;

/**
 * Pure query validation, FTS5 tokenization, snippet formatting, {@code LIKE} escaping, and opaque
 * Base64URL cursor encoding/decoding for {@link SearchStore}.
 */
final class SearchQuery {

  private static final int MAX_TOKENS = 12;
  private static final int SNIPPET_MAX_CHARS = 160;
  private static final Pattern TOKEN = Pattern.compile("[\\p{L}\\p{N}_]+");
  private static final Base64.Encoder ENCODER = Base64.getUrlEncoder().withoutPadding();
  private static final Base64.Decoder DECODER = Base64.getUrlDecoder();

  record MessageCursor(long rankKey, long atMillis, String threadId, long seq) {}

  record ThreadCursor(long rankKey, long activity, String threadId) {}

  private SearchQuery() {}

  static String requireQuery(String raw) {
    if (raw == null) {
      throw new IllegalArgumentException("q is required.");
    }
    if (raw.indexOf('\0') >= 0) {
      throw new IllegalArgumentException("Search query cannot contain NUL characters.");
    }
    var trimmed = raw.strip();
    var codePoints = trimmed.codePointCount(0, trimmed.length());
    if (codePoints < SearchStore.MIN_QUERY_CHARS || codePoints > SearchStore.MAX_QUERY_CHARS) {
      throw new IllegalArgumentException(
          "Search query must be between "
              + SearchStore.MIN_QUERY_CHARS
              + " and "
              + SearchStore.MAX_QUERY_CHARS
              + " characters.");
    }
    return trimmed;
  }

  static int requireLimit(Integer raw) {
    if (raw == null) {
      return SearchStore.DEFAULT_LIMIT;
    }
    if (raw < 1 || raw > SearchStore.MAX_LIMIT) {
      throw new IllegalArgumentException(
          "limit must be between 1 and " + SearchStore.MAX_LIMIT + ".");
    }
    return raw;
  }

  static List<String> extractTokens(String query) {
    var matcher = TOKEN.matcher(query);
    var tokens = new ArrayList<String>();
    while (matcher.find() && tokens.size() < MAX_TOKENS) {
      tokens.add(matcher.group());
    }
    return List.copyOf(tokens);
  }

  static String toFtsQuery(String query) {
    return toFtsQuery(extractTokens(query));
  }

  static String toFtsQuery(List<String> tokens) {
    var totalCodePoints =
        tokens.stream().mapToInt(tok -> tok.codePointCount(0, tok.length())).sum();
    if (totalCodePoints < SearchStore.MIN_QUERY_CHARS) {
      return null;
    }
    var parts = new ArrayList<String>(tokens.size());
    for (var token : tokens) {
      parts.add("\"" + token + "\"*");
    }
    return String.join(" ", parts);
  }

  /**
   * Formats a compact excerpt of {@code text} centered on the first match of {@code tokens}, never
   * exceeding {@value #SNIPPET_MAX_CHARS} characters (plus ellipsis markers).
   */
  static String snippet(String text, List<String> tokens) {
    if (text == null || text.length() <= SNIPPET_MAX_CHARS) {
      return text == null ? "" : text;
    }
    var lower = text.toLowerCase(Locale.ROOT);
    var hit = -1;
    for (var token : tokens) {
      var idx = lower.indexOf(token.toLowerCase(Locale.ROOT));
      if (idx >= 0 && (hit < 0 || idx < hit)) {
        hit = idx;
      }
    }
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

  static String escapeLike(String raw) {
    return raw.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_");
  }

  static String encodeMessageCursor(MessageCursor cursor) {
    var raw =
        "s1."
            + cursor.rankKey()
            + "."
            + cursor.atMillis()
            + "."
            + cursor.threadId()
            + "."
            + cursor.seq();
    return ENCODER.encodeToString(raw.getBytes(StandardCharsets.US_ASCII));
  }

  static MessageCursor decodeMessageCursor(String token) {
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      if (!decoded.startsWith("s1.")) {
        throw invalidCursor();
      }
      var parts = decoded.substring(3).split("\\.", 4);
      if (parts.length != 4) {
        throw invalidCursor();
      }
      var rankKey = Long.parseLong(parts[0]);
      var atMillis = Long.parseLong(parts[1]);
      var threadId = Ids.requireUuid(parts[2]);
      var seq = Long.parseLong(parts[3]);
      if (atMillis < 0L || seq < 1L) {
        throw invalidCursor();
      }
      var parsed = new MessageCursor(rankKey, atMillis, threadId, seq);
      if (!encodeMessageCursor(parsed).equals(token)) {
        throw invalidCursor();
      }
      return parsed;
    } catch (IllegalArgumentException e) {
      throw invalidCursor(e);
    }
  }

  static String encodeThreadCursor(ThreadCursor cursor) {
    var raw = "s2." + cursor.rankKey() + "." + cursor.activity() + "." + cursor.threadId();
    return ENCODER.encodeToString(raw.getBytes(StandardCharsets.US_ASCII));
  }

  static ThreadCursor decodeThreadCursor(String token) {
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      if (!decoded.startsWith("s2.")) {
        throw invalidCursor();
      }
      var parts = decoded.substring(3).split("\\.", 3);
      if (parts.length != 3) {
        throw invalidCursor();
      }
      var rankKey = Long.parseLong(parts[0]);
      var activity = Long.parseLong(parts[1]);
      var threadId = Ids.requireUuid(parts[2]);
      if (activity < 1L) {
        throw invalidCursor();
      }
      var parsed = new ThreadCursor(rankKey, activity, threadId);
      if (!encodeThreadCursor(parsed).equals(token)) {
        throw invalidCursor();
      }
      return parsed;
    } catch (IllegalArgumentException e) {
      throw invalidCursor(e);
    }
  }

  private static IllegalArgumentException invalidCursor() {
    return new IllegalArgumentException("Page token must be a valid opaque cursor.");
  }

  private static IllegalArgumentException invalidCursor(Throwable cause) {
    return new IllegalArgumentException("Page token must be a valid opaque cursor.", cause);
  }
}
