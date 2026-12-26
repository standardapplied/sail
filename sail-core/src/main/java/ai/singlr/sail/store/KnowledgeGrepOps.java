/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Pattern;
import java.util.regex.PatternSyntaxException;

/** Bounded literal and ReDoS-safe regex line grep for Sail Knowledge files. */
public final class KnowledgeGrepOps {

  public static final int MAX_GREP_PATTERN_CHARS = 200;
  public static final int DEFAULT_GREP_LIMIT = 50;
  public static final int MAX_GREP_LIMIT = 100;
  public static final int MAX_GREP_CONTEXT = 5;
  public static final int DEFAULT_REGEX_BUDGET = 1_000_000;
  public static final int MAX_LINE_PREVIEW_CHARS = 1_000;
  public static final int MAX_RESPONSE_CHARS = 128 * 1024;

  /** One line hit inside a file with bounded surrounding context lines. */
  public record LineHit(int line, String text, List<String> before, List<String> after) {
    int estimatedChars() {
      var chars = text.length() + 64;
      for (var b : before) {
        chars += b.length();
      }
      for (var a : after) {
        chars += a.length();
      }
      return chars;
    }
  }

  private static final class BudgetExceededException extends RuntimeException {
    private static final long serialVersionUID = 1L;
  }

  /**
   * Zero-copy slice {@link CharSequence} wrapper that deterministically aborts pathological regex
   * backtracking.
   */
  private static final class BudgetedCharSequence implements CharSequence {
    private final String delegate;
    private final int offset;
    private final int len;
    private final AtomicInteger remaining;

    BudgetedCharSequence(String delegate, AtomicInteger remaining) {
      this(delegate, 0, delegate.length(), remaining);
    }

    private BudgetedCharSequence(String delegate, int offset, int len, AtomicInteger remaining) {
      this.delegate = delegate;
      this.offset = offset;
      this.len = len;
      this.remaining = remaining;
    }

    @Override
    public int length() {
      return len;
    }

    @Override
    public char charAt(int index) {
      if (index < 0 || index >= len) {
        throw new IndexOutOfBoundsException(index);
      }
      if (remaining.decrementAndGet() < 0) {
        throw new BudgetExceededException();
      }
      return delegate.charAt(offset + index);
    }

    @Override
    public CharSequence subSequence(int start, int end) {
      if (start < 0 || end < start || end > len) {
        throw new IndexOutOfBoundsException("start=" + start + ", end=" + end);
      }
      return new BudgetedCharSequence(delegate, offset + start, end - start, remaining);
    }

    @Override
    public String toString() {
      return delegate.substring(offset, offset + len);
    }
  }

  private KnowledgeGrepOps() {}

  /** Compiles a grep regex safely or throws {@link IllegalArgumentException}. */
  public static Pattern compilePattern(String pattern, boolean regex) {
    if (pattern == null || pattern.isEmpty() || pattern.length() > MAX_GREP_PATTERN_CHARS) {
      throw new IllegalArgumentException(
          "pattern must be 1 to " + MAX_GREP_PATTERN_CHARS + " characters.");
    }
    if (!regex) {
      return null;
    }
    try {
      return Pattern.compile(pattern, Pattern.CASE_INSENSITIVE | Pattern.UNICODE_CASE);
    } catch (PatternSyntaxException bad) {
      throw new IllegalArgumentException("Invalid regular expression: " + bad.getDescription());
    }
  }

  /** Searches lines of one file using literal substring or ReDoS-budgeted regex matching. */
  public static List<LineHit> grepLines(
      String content,
      String pattern,
      Pattern compiledRegex,
      int contextLines,
      int maxHits,
      AtomicInteger regexBudget) {
    var lines = KnowledgeTextOps.splitLines(content);
    var safeContext = Math.clamp(contextLines, 0, MAX_GREP_CONTEXT);
    var needleLower = compiledRegex == null ? pattern.toLowerCase(Locale.ROOT) : null;
    var hits = new ArrayList<LineHit>();
    for (var i = 0; i < lines.size() && hits.size() < maxHits; i++) {
      var line = lines.get(i);
      var matched = matchesLine(line, needleLower, compiledRegex, regexBudget);
      if (matched < 0) {
        regexBudget.set(0);
        break;
      }
      if (matched > 0) {
        var beforeStart = Math.max(0, i - safeContext);
        var afterEnd = Math.min(lines.size(), i + 1 + safeContext);
        hits.add(
            new LineHit(
                i + 1,
                clipLine(line),
                clipLines(lines.subList(beforeStart, i)),
                clipLines(lines.subList(i + 1, afterEnd))));
      }
    }
    return List.copyOf(hits);
  }

  private static List<String> clipLines(List<String> slice) {
    if (slice.isEmpty()) {
      return List.of();
    }
    var out = new ArrayList<String>(slice.size());
    for (var line : slice) {
      out.add(clipLine(line));
    }
    return List.copyOf(out);
  }

  private static String clipLine(String line) {
    if (line.length() <= MAX_LINE_PREVIEW_CHARS) {
      return line;
    }
    var cut = MAX_LINE_PREVIEW_CHARS;
    if (Character.isHighSurrogate(line.charAt(cut - 1))) {
      cut--;
    }
    return line.substring(0, cut) + "…";
  }

  private static int matchesLine(
      String line, String needleLower, Pattern compiledRegex, AtomicInteger budget) {
    if (compiledRegex == null) {
      return line.toLowerCase(Locale.ROOT).contains(needleLower) ? 1 : 0;
    }
    try {
      return compiledRegex.matcher(new BudgetedCharSequence(line, budget)).find() ? 1 : 0;
    } catch (BudgetExceededException | StackOverflowError aborted) {
      return -1;
    }
  }
}
