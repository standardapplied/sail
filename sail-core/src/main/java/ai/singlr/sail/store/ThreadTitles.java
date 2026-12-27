/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.regex.Pattern;

/**
 * Pure, linear-time thread title derivation from a thread's first {@code text} message when no
 * explicit title was given (AD2).
 *
 * <p>Skips structural lines, strips Sail mention tokens ({@code <@id>}) and leading Markdown block
 * prefixes, unwraps Markdown links without corrupting identifiers or math, collapses whitespace,
 * and cuts cleanly at a word boundary around {@value #MAX_DERIVED_CHARS} characters.
 */
public final class ThreadTitles {

  /** Target maximum length in UTF-16 code units for a server-derived first-line title. */
  public static final int MAX_DERIVED_CHARS = 60;

  private static final int MIN_WORD_CUT_CHARS = 20;

  private static final Pattern FENCE_OR_RULE =
      Pattern.compile("^(?:```.*|~~~.*|(?:-[ \\t]*){3,}|(?:\\*[ \\t]*){3,}|(?:_[ \\t]*){3,})$");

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
    if (text == null || text.isBlank()) {
      return "";
    }
    return text.lines()
        .map(ThreadTitles::cleanLine)
        .filter(candidate -> !candidate.isEmpty())
        .findFirst()
        .map(candidate -> cutAtWord(candidate, MAX_DERIVED_CHARS))
        .orElse("");
  }

  private static String cleanLine(String rawLine) {
    var s = stripLeadingPrefixesAndMentions(rawLine.strip());
    if (s.isEmpty() || FENCE_OR_RULE.matcher(s).matches()) {
      return "";
    }
    var plain = ThreadTitleMarkdown.unwrapLinks(ThreadTitleMarkdown.stripInlineMentions(s));
    var unwrapped = unwrapOuterEmphasis(plain.replace("`", "").strip());
    var collapsed = MessagingLimits.clipOneLine(unwrapped, MessagingLimits.TITLE_MAX);
    return collapsed == null || !hasSubstantiveChar(collapsed) ? "" : collapsed;
  }

  private static String stripLeadingPrefixesAndMentions(String input) {
    var s = input;
    while (!s.isEmpty() && !FENCE_OR_RULE.matcher(s).matches()) {
      var afterBlock = LEADING_BLOCK.matcher(s).replaceFirst("").strip();
      if (afterBlock.length() < s.length()) {
        s = afterBlock;
        continue;
      }
      var mentionEnd = ThreadTitleMarkdown.matchMentionEnd(s, 0);
      if (mentionEnd > 0) {
        s = LEADING_ADDRESS_SEP.matcher(s.substring(mentionEnd)).replaceFirst("").strip();
        continue;
      }
      break;
    }
    return s;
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
