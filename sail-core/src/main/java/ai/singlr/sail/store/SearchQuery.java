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

/**
 * Pure query validation, FTS5 tokenization, {@code LIKE} escaping, and opaque Base64URL cursor
 * encoding/decoding for {@link SearchStore}.
 */
final class SearchQuery {

  private static final Base64.Encoder ENCODER = Base64.getUrlEncoder().withoutPadding();
  private static final Base64.Decoder DECODER = Base64.getUrlDecoder();

  record MessageCursor(long rankKey, long atMillis, String threadId, long seq) {}

  record ThreadCursor(long rankKey, long activity, String threadId) {}

  record ArtifactCursor(long rankKey, long updatedAtMillis, String artifactId) {}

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
    return SearchTokenizer.extractWords(query, SearchTokenizer.MAX_WORDS);
  }

  static String toFtsQuery(String query) {
    return toFtsQuery(extractTokens(query));
  }

  static String toFtsQuery(List<String> tokens) {
    var totalBaseChars =
        tokens.stream()
            .map(SearchTokenizer::fold)
            .mapToInt(folded -> folded.codePointCount(0, folded.length()))
            .sum();
    if (totalBaseChars < SearchStore.MIN_QUERY_CHARS) {
      return null;
    }
    var parts = new ArrayList<String>(tokens.size());
    for (var token : tokens) {
      parts.add("\"" + token + "\"*");
    }
    return String.join(" ", parts);
  }

  static String snippet(String text, List<String> tokens) {
    return SearchSnippet.format(text, tokens);
  }

  static List<SearchStore.MatchRange> matchRanges(String text, List<String> tokens) {
    return SearchHighlights.matchRanges(text, tokens);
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

  static String encodeArtifactCursor(ArtifactCursor cursor) {
    var raw = "s3." + cursor.rankKey() + "." + cursor.updatedAtMillis() + "." + cursor.artifactId();
    return ENCODER.encodeToString(raw.getBytes(StandardCharsets.US_ASCII));
  }

  static ArtifactCursor decodeArtifactCursor(String token) {
    try {
      var decoded = new String(DECODER.decode(token), StandardCharsets.US_ASCII);
      if (!decoded.startsWith("s3.")) {
        throw invalidCursor();
      }
      var parts = decoded.substring(3).split("\\.", 3);
      if (parts.length != 3) {
        throw invalidCursor();
      }
      var rankKey = Long.parseLong(parts[0]);
      var updatedAtMillis = Long.parseLong(parts[1]);
      var artifactId = Ids.requireUuid(parts[2]);
      if (updatedAtMillis < 0L) {
        throw invalidCursor();
      }
      var parsed = new ArtifactCursor(rankKey, updatedAtMillis, artifactId);
      if (!encodeArtifactCursor(parsed).equals(token)) {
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
