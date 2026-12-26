/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.Locale;

/** Linear-time, zero-ReDoS POSIX glob matcher ({@code *}, {@code ?}, {@code **}) for knowledge. */
public final class KnowledgeGlob {

  public static final int MAX_GLOB_CHARS = 200;

  private KnowledgeGlob() {}

  /** Validates an optional glob pattern bounded to {@link #MAX_GLOB_CHARS}. */
  public static String validate(String raw) {
    if (Strings.isBlank(raw)) {
      return "";
    }
    var trimmed = raw.trim();
    if (trimmed.length() > MAX_GLOB_CHARS || trimmed.indexOf('\\') >= 0) {
      throw new IllegalArgumentException(
          "Glob pattern must be at most " + MAX_GLOB_CHARS + " characters.");
    }
    for (var i = 0; i < trimmed.length(); i++) {
      var ch = trimmed.charAt(i);
      if (ch < 0x20 || ch == 0x7f || Character.isISOControl(ch)) {
        throw new IllegalArgumentException("Glob pattern must not contain control characters.");
      }
    }
    return trimmed;
  }

  /**
   * Matches {@code path} against {@code glob}. Patterns without {@code /} match the basename
   * (ripgrep-style); patterns with {@code /} match full relative path segments.
   */
  public static boolean matches(String path, String glob) {
    if (glob == null || glob.isEmpty()) {
      return true;
    }
    var normPath = path.toLowerCase(Locale.ROOT);
    var normGlob = glob.toLowerCase(Locale.ROOT);
    if (normGlob.indexOf('/') < 0) {
      var slash = normPath.lastIndexOf('/');
      var base = slash >= 0 ? normPath.substring(slash + 1) : normPath;
      return matchSegments(base.split("/", -1), normGlob.split("/", -1));
    }
    return matchSegments(normPath.split("/", -1), normGlob.split("/", -1));
  }

  private static boolean matchSegments(String[] pathSegs, String[] globSegs) {
    var m = pathSegs.length;
    var n = globSegs.length;
    var dp = new boolean[m + 1][n + 1];
    dp[m][n] = true;
    for (var j = n - 1; j >= 0; j--) {
      if ("**".equals(globSegs[j])) {
        dp[m][j] = dp[m][j + 1];
      }
    }
    for (var i = m - 1; i >= 0; i--) {
      for (var j = n - 1; j >= 0; j--) {
        if ("**".equals(globSegs[j])) {
          dp[i][j] = dp[i][j + 1] || dp[i + 1][j];
        } else if (matchOneSegment(pathSegs[i], globSegs[j])) {
          dp[i][j] = dp[i + 1][j + 1];
        }
      }
    }
    return dp[0][0];
  }

  private static boolean matchOneSegment(String text, String pattern) {
    var t = 0;
    var p = 0;
    var starIdx = -1;
    var matchIdx = 0;
    while (t < text.length()) {
      if (p < pattern.length()
          && (pattern.charAt(p) == '?' || pattern.charAt(p) == text.charAt(t))) {
        t++;
        p++;
      } else if (p < pattern.length() && pattern.charAt(p) == '*') {
        starIdx = p++;
        matchIdx = t;
      } else if (starIdx != -1) {
        p = starIdx + 1;
        t = ++matchIdx;
      } else {
        return false;
      }
    }
    while (p < pattern.length() && pattern.charAt(p) == '*') {
      p++;
    }
    return p == pattern.length();
  }
}
