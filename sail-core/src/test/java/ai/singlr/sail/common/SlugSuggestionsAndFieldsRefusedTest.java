/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import java.util.Set;
import org.junit.jupiter.api.Test;

final class SlugSuggestionsAndFieldsRefusedTest {

  @Test
  void slugSuggestionsPickFirstFreeSuffixAndRespectMaxLength() {
    assertEquals(
        "Try 'morning-triage-2'.", SlugSuggestions.tryFree("morning-triage", 64, s -> false));
    assertEquals(
        "Try 'morning-triage-3'.",
        SlugSuggestions.tryFree("morning-triage", 64, Set.of("morning-triage-2")::contains));

    var base64 = "a".repeat(62) + "-b";
    var next = SlugSuggestions.nextAvailable(base64, 64, s -> false);
    assertEquals("a".repeat(62) + "-2", next);

    assertNull(SlugSuggestions.tryFree("taken", 64, s -> true));
    assertNull(SlugSuggestions.tryFree(null, 64, s -> false));
    assertNull(SlugSuggestions.tryFree("   ", 64, s -> false));
    assertNull(SlugSuggestions.tryFree("ok", 2, s -> false));
  }

  @Test
  void fieldsRefusedCarriesPerFieldRemedyAndPreservesInnerFieldsRefused() {
    var direct = FieldsRefused.of("slug", "Bad slug.", "Use lowercase letters.");
    assertEquals("Bad slug.", direct.fields().get("slug"));
    assertEquals("Use lowercase letters.", direct.remedy("slug"));
    assertNull(direct.remedy("other"));

    var blankRemedy = FieldsRefused.of("slug", "Bad slug.", "   ");
    assertNull(blankRemedy.remedy("slug"));

    var wrapped =
        assertThrows(
            FieldsRefused.class,
            () ->
                FieldsRefused.naming(
                    "cron",
                    "Use 5 fields.",
                    () -> {
                      throw new IllegalArgumentException("Bad cron");
                    }));
    assertEquals("Bad cron", wrapped.fields().get("cron"));
    assertEquals("Use 5 fields.", wrapped.remedy("cron"));

    var preserved =
        assertThrows(
            FieldsRefused.class,
            () ->
                FieldsRefused.naming(
                    "outer",
                    "Outer remedy.",
                    () -> {
                      throw direct;
                    }));
    assertSame(direct, preserved);

    var checked =
        assertThrows(
            FieldsRefused.class,
            () ->
                FieldsRefused.checking(
                    "budget",
                    "Enter 0 or more.",
                    () -> {
                      throw new IllegalArgumentException("Negative budget");
                    }));
    assertEquals("Negative budget", checked.fields().get("budget"));
    assertEquals("Enter 0 or more.", checked.remedy("budget"));

    var checkedPreserved =
        assertThrows(
            FieldsRefused.class,
            () ->
                FieldsRefused.checking(
                    "outer",
                    "Outer remedy.",
                    () -> {
                      throw direct;
                    }));
    assertSame(direct, checkedPreserved);
  }

  @Test
  void conflictExceptionAndRoutineNotFoundCarryExpectedWordingAndRemedy() {
    var plain = new MessagingConflictException("slug", "Already exists.");
    assertNull(plain.remedy());
    var withRemedy = new MessagingConflictException("slug", "Already exists.", "Try 'foo-2'.");
    assertEquals("Try 'foo-2'.", withRemedy.remedy());
    assertEquals("Agent not found.", MessagingNotFoundException.routine().getMessage());
  }
}
