/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import java.util.Objects;
import java.util.function.Predicate;

/** Suggests the next available numbered slug when a requested slug is already taken. */
public final class SlugSuggestions {

  private static final int MAX_ATTEMPT = 50;

  private SlugSuggestions() {}

  /**
   * Returns {@code "Try '<candidate>'."} for the first unused {@code <base>-2}..{@code <base>-50}
   * slug within {@code maxLength}, or {@code null} if every candidate is taken.
   */
  public static String tryFree(String baseSlug, int maxLength, Predicate<String> exists) {
    var candidate = nextAvailable(baseSlug, maxLength, exists);
    return candidate == null ? null : "Try '" + candidate + "'.";
  }

  /**
   * Returns the first unused {@code <base>-2}..{@code <base>-50} slug within {@code maxLength}, or
   * {@code null} if every candidate is taken.
   */
  public static String nextAvailable(String baseSlug, int maxLength, Predicate<String> exists) {
    Objects.requireNonNull(exists, "exists");
    if (Strings.isBlank(baseSlug) || maxLength < 3) {
      return null;
    }
    var trimmed = baseSlug.trim();
    for (var i = 2; i <= MAX_ATTEMPT; i++) {
      var suffix = "-" + i;
      var stemLimit = maxLength - suffix.length();
      if (stemLimit < 1) {
        return null;
      }
      var stem = trimmed.length() > stemLimit ? trimmed.substring(0, stemLimit) : trimmed;
      while (stem.endsWith("-")) {
        stem = stem.substring(0, stem.length() - 1);
      }
      if (stem.isEmpty()) {
        return null;
      }
      var candidate = stem + suffix;
      if (!exists.test(candidate)) {
        return candidate;
      }
    }
    return null;
  }
}
