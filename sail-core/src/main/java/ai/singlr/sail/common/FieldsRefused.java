/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.function.Supplier;

/**
 * A value refused for the fields it names, each with the sentence said under it, so a door that
 * draws a form says each refusal under its field (the API's {@code field_errors}) and a door that
 * prints says its message.
 */
public final class FieldsRefused extends IllegalArgumentException {

  private final transient Map<String, String> fields;
  private final transient Map<String, String> remedies;

  /** Refused with {@code message}, saying each of {@code fields}' sentences under its field. */
  public FieldsRefused(String message, Map<String, String> fields) {
    this(message, fields, Map.of());
  }

  /**
   * Refused with {@code message}, saying each of {@code fields}' sentences and optional remedies
   * under its field.
   */
  public FieldsRefused(String message, Map<String, String> fields, Map<String, String> remedies) {
    super(message);
    this.fields = Collections.unmodifiableMap(new LinkedHashMap<>(fields));
    var cleaned = new LinkedHashMap<String, String>();
    if (remedies != null) {
      for (var entry : remedies.entrySet()) {
        if (!Strings.isBlank(entry.getValue())) {
          cleaned.put(entry.getKey(), entry.getValue().trim());
        }
      }
    }
    this.remedies = Collections.unmodifiableMap(cleaned);
  }

  /** Single-field refusal carrying an optional remedy sentence. */
  public static FieldsRefused of(String field, String message, String remedy) {
    return Strings.isBlank(remedy)
        ? new FieldsRefused(message, Map.of(field, message))
        : new FieldsRefused(message, Map.of(field, message), Map.of(field, remedy));
  }

  /** What {@code read} reads, its refusal said under {@code field}. */
  public static <T> T naming(String field, Supplier<T> read) {
    return naming(field, null, read);
  }

  /** What {@code read} reads, its refusal said under {@code field} with an optional remedy. */
  public static <T> T naming(String field, String remedy, Supplier<T> read) {
    try {
      return read.get();
    } catch (FieldsRefused alreadyNamed) {
      throw alreadyNamed;
    } catch (IllegalArgumentException refused) {
      var sentence = Objects.requireNonNullElse(refused.getMessage(), field + " is refused.");
      throw of(field, sentence, remedy);
    }
  }

  /** Runs {@code check}, attributing any {@link IllegalArgumentException} to {@code field}. */
  public static void checking(String field, String remedy, Runnable check) {
    naming(
        field,
        remedy,
        () -> {
          check.run();
          return null;
        });
  }

  /** The sentence said under each field refused, by field, in the order they were refused. */
  public Map<String, String> fields() {
    return fields;
  }

  /** The optional remedy said under {@code field}, or {@code null} when none was supplied. */
  public String remedy(String field) {
    return remedies.get(field);
  }
}
