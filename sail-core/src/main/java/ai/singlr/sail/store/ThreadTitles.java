/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Objects;
import java.util.regex.Pattern;

/**
 * Pure, linear-time thread title derivation from a thread's first {@code text} message when no
 * explicit title was given (AD2, AS1).
 *
 * <p>Skips structural lines, strips Sail mention tokens ({@code <@id>}), leading Markdown block
 * prefixes, Markdown links, code-span backticks, and inline emphasis ({@code ***}, {@code **},
 * {@code *}, {@code _}, {@code ~~}) without corrupting identifiers or math, collapses whitespace,
 * and cuts cleanly at a word boundary around {@value #MAX_DERIVED_CHARS} characters.
 */
public final class ThreadTitles {

  /** Target maximum length in UTF-16 code units for a server-derived first-line title. */
  public static final int MAX_DERIVED_CHARS = 60;

  /**
   * One-shot {@code company_seeds} key for cleaning legacy Markdown-marked derived titles (AS1).
   */
  public static final String CLEAN_MARKDOWN_SEED_KEY = "clean_markdown_titles_v1";

  private static final int MIN_WORD_CUT_CHARS = 20;

  private static final Pattern LEADING_BLOCK =
      Pattern.compile(
          "^(?:#{1,6}(?:\\s+|$)|>\\s*|[-*+]\\s+(?:\\[[ xX]\\](?:\\s+|$))?"
              + "|\\d+[.)]\\s+(?:\\[[ xX]\\](?:\\s+|$))?)");

  private static final Pattern LEADING_ADDRESS_SEP = Pattern.compile("^[\\s,:\\-\u2013\u2014]+");
  private static final Pattern TRAILING_CONNECTORS = Pattern.compile("[\\s,;:\\-\u2013\u2014]+$");

  private ThreadTitles() {}

  /**
   * Derives a clean single-line title from {@code text}. Returns {@code ""} when nothing printable
   * remains (for example a mention-only or rule-only message).
   */
  public static String fromFirstMessage(String text) {
    return derive(text, false);
  }

  /**
   * Pre-AS1 title derivation (stripped outer {@code **...**} only), used strictly to verify an
   * existing stored thread title was auto-derived before re-deriving it during {@link
   * #cleanStoredMarkdownTitlesOnce}.
   */
  static String fromFirstMessageLegacy(String text) {
    return derive(text, true);
  }

  /**
   * One-shot cleanup of previously auto-derived thread titles that still carry inline Markdown
   * marks (AS1). Keyed in {@code company_seeds} under {@value #CLEAN_MARKDOWN_SEED_KEY} so it runs
   * once per database and only rewrites rows whose stored title exact-matches {@link
   * #fromFirstMessageLegacy} of their first {@code text} message, never touching human-typed
   * titles.
   */
  public static int cleanStoredMarkdownTitlesOnce(Sqlite db, Instant now) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(now, "now");
    return db.transaction(
        () -> {
          var alreadyRan =
              db.queryOne(
                      "SELECT 1 FROM company_seeds WHERE seed_key = ?1",
                      row -> 1,
                      CLEAN_MARKDOWN_SEED_KEY)
                  .isPresent();
          if (alreadyRan) {
            return 0;
          }
          db.execute(
              "INSERT INTO company_seeds (seed_key, seeded_at) VALUES (?1, ?2)",
              CLEAN_MARKDOWN_SEED_KEY,
              now);
          record Candidate(String threadId, String title, String firstText) {}
          var candidates =
              db.query(
                  """
                  SELECT t.id, t.title,
                         (SELECT m.text FROM messages m
                          WHERE m.thread_id = t.id AND m.kind = 'text' AND m.seq <= 2
                          ORDER BY m.seq ASC LIMIT 1)
                  FROM threads t
                  WHERE (instr(t.title, '*') > 0 OR instr(t.title, '_') > 0
                         OR instr(t.title, '~') > 0)
                    AND NOT EXISTS (
                        SELECT 1 FROM thread_computers tc
                        WHERE tc.thread_id = t.id AND tc.keep_alive = 1)""",
                  row -> new Candidate(row.text(0), row.text(1), row.text(2)));
          var updated = 0;
          for (var candidate : candidates) {
            if (candidate.firstText() == null) {
              continue;
            }
            var legacy = fromFirstMessageLegacy(candidate.firstText());
            if (!candidate.title().equals(legacy)) {
              continue;
            }
            var cleaned = fromFirstMessage(candidate.firstText());
            if (!cleaned.equals(candidate.title())) {
              db.execute(
                  "UPDATE threads SET title = ?2 WHERE id = ?1", candidate.threadId(), cleaned);
              updated++;
            }
          }
          return updated;
        });
  }

  private static String derive(String text, boolean legacy) {
    if (text == null || text.isBlank()) {
      return "";
    }
    return text.lines()
        .map(line -> cleanLine(line, legacy))
        .filter(candidate -> !candidate.isEmpty())
        .findFirst()
        .map(candidate -> cutAtWord(candidate, MAX_DERIVED_CHARS))
        .orElse("");
  }

  private static String cleanLine(String rawLine, boolean legacy) {
    var s = stripLeadingPrefixesAndMentions(rawLine.strip());
    if (s.isEmpty() || isFenceOrRule(s, 0)) {
      return "";
    }
    var unwrapped =
        legacy
            ? unwrapOuterEmphasis(
                ThreadTitleMarkdown.unwrapLinks(ThreadTitleMarkdown.stripInlineMentions(s))
                    .replace("`", "")
                    .strip())
            : ThreadTitleMarkdown.cleanInline(s).strip();
    var collapsed = MessagingLimits.clipOneLine(unwrapped, MessagingLimits.TITLE_MAX);
    return collapsed == null || !hasSubstantiveChar(collapsed) ? "" : collapsed;
  }

  private static String stripLeadingPrefixesAndMentions(String input) {
    var len = input.length();
    var pos = 0;
    var blockMatcher = LEADING_BLOCK.matcher(input);
    var sepMatcher = LEADING_ADDRESS_SEP.matcher(input);
    while (pos < len) {
      while (pos < len && Character.isWhitespace(input.charAt(pos))) {
        pos++;
      }
      if (pos >= len || isFenceOrRule(input, pos)) {
        break;
      }
      blockMatcher.region(pos, len);
      if (blockMatcher.lookingAt() && blockMatcher.end() > pos) {
        pos = blockMatcher.end();
        continue;
      }
      var mentionEnd = ThreadTitleMarkdown.matchMentionEnd(input, pos);
      if (mentionEnd > pos) {
        pos = mentionEnd;
        sepMatcher.region(pos, len);
        if (sepMatcher.lookingAt()) {
          pos = sepMatcher.end();
        }
        continue;
      }
      break;
    }
    return pos == 0 ? input : input.substring(pos);
  }

  private static boolean isFenceOrRule(String s, int from) {
    var len = s.length();
    if (from + 3 <= len
        && ((s.charAt(from) == '`' && s.charAt(from + 1) == '`' && s.charAt(from + 2) == '`')
            || (s.charAt(from) == '~' && s.charAt(from + 1) == '~' && s.charAt(from + 2) == '~'))) {
      return true;
    }
    var first = s.charAt(from);
    if (first != '-' && first != '*' && first != '_') {
      return false;
    }
    var count = 0;
    for (var i = from; i < len; i++) {
      var ch = s.charAt(i);
      if (ch == first) {
        count++;
      } else if (ch != ' ' && ch != '\t') {
        return false;
      }
    }
    return count >= 3;
  }

  private static String unwrapOuterEmphasis(String s) {
    return s.length() > 4 && s.startsWith("**") && s.indexOf("**", 2) == s.length() - 2
        ? s.substring(2, s.length() - 2).strip()
        : s;
  }

  private static boolean hasSubstantiveChar(String s) {
    return s.codePoints()
        .anyMatch(
            cp ->
                Character.isLetterOrDigit(cp)
                    || Character.getType(cp) == Character.OTHER_SYMBOL
                    || Character.getType(cp) == Character.CURRENCY_SYMBOL);
  }

  private static String cutAtWord(String cleaned, int maxChars) {
    if (cleaned.length() <= maxChars) {
      return cleaned;
    }
    var cut = cleaned.charAt(maxChars) == ' ' ? maxChars : cleaned.lastIndexOf(' ', maxChars - 1);
    if (cut >= MIN_WORD_CUT_CHARS) {
      var trimmed = TRAILING_CONNECTORS.matcher(cleaned.substring(0, cut)).replaceFirst("");
      if (!trimmed.isEmpty()) {
        return trimmed;
      }
    }
    return MessagingLimits.truncateChars(cleaned, maxChars);
  }
}
