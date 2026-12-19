/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.Locale;
import java.util.Set;

/** Untrusted-text sanitizer, Base64 decoder, and stored-attention validator for terminal alerts. */
final class AttentionText {

  static final int MAX_TITLE_CHARS = 200;
  static final int MAX_BODY_CHARS = 280;
  static final int MAX_ID_CHARS = 64;

  static final Set<String> ALLOWED_KIND =
      Set.of("bell", "notification", "blocked", "done", "error");
  static final Set<String> ALLOWED_WHY = Set.of("permission", "question", "auth");

  private AttentionText() {}

  /** Validates and re-sanitizes a sidecar-persisted {@link PtyMessage.Attention} on resume. */
  static PtyMessage.Attention sanitizeStored(PtyMessage.Attention initial) {
    if (initial == null || initial.isEmpty()) {
      return PtyMessage.Attention.NONE;
    }
    var kind = initial.kind().toLowerCase(Locale.ROOT);
    if (!ALLOWED_KIND.contains(kind)) {
      return PtyMessage.Attention.NONE;
    }
    var whyLower = initial.why().toLowerCase(Locale.ROOT);
    var why = "blocked".equals(kind) && ALLOWED_WHY.contains(whyLower) ? whyLower : "";
    return new PtyMessage.Attention(
        kind,
        why,
        sanitize(initial.title(), MAX_TITLE_CHARS),
        sanitize(initial.body(), MAX_BODY_CHARS),
        Math.max(0L, initial.atMillis()));
  }

  static String decodeBase64(String encoded) {
    if (encoded.isEmpty()) {
      return "";
    }
    try {
      return new String(Base64.getDecoder().decode(encoded), StandardCharsets.UTF_8);
    } catch (IllegalArgumentException invalid) {
      return "";
    }
  }

  /**
   * Sanitizes untrusted program text to a single line bounded to {@code maxChars} UTF-16 code
   * units, collapsing whitespace (including non-breaking spaces) and stripping all control,
   * invisible formatting, line/paragraph separator, surrogate, private-use, and unassigned code
   * points.
   */
  static String sanitize(String raw, int maxChars) {
    if (raw == null || raw.isEmpty() || maxChars <= 0) {
      return "";
    }
    var out = new StringBuilder(Math.min(raw.length(), maxChars));
    var pendingSpace = false;
    var i = 0;
    while (i < raw.length()) {
      var cp = raw.codePointAt(i);
      i += Character.charCount(cp);
      if (isSpace(cp)) {
        pendingSpace = !out.isEmpty();
        continue;
      }
      if (isForbidden(cp)) {
        continue;
      }
      var needed = (pendingSpace ? 1 : 0) + Character.charCount(cp);
      if (out.length() + needed > maxChars) {
        break;
      }
      if (pendingSpace) {
        out.append(' ');
        pendingSpace = false;
      }
      out.appendCodePoint(cp);
    }
    return out.toString();
  }

  private static boolean isSpace(int cp) {
    return cp == '\r'
        || cp == '\n'
        || cp == '\t'
        || Character.isWhitespace(cp)
        || Character.isSpaceChar(cp);
  }

  private static boolean isForbidden(int cp) {
    var type = Character.getType(cp);
    return type == Character.CONTROL
        || type == Character.FORMAT
        || type == Character.LINE_SEPARATOR
        || type == Character.PARAGRAPH_SEPARATOR
        || type == Character.SURROGATE
        || type == Character.PRIVATE_USE
        || type == Character.UNASSIGNED;
  }
}
