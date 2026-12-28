/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.PreconditionConflictException;
import com.sun.net.httpserver.HttpExchange;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Shared HTTP optimistic-concurrency precondition parsing ({@code expected_version}, {@code
 * expected_updated_at}, {@code If-Match}) and {@code 409 Conflict} response rendering across
 * connectors, skills, and routines.
 */
final class Preconditions {

  record SkillPrecondition(Integer expectedVersion, Instant expectedUpdatedAt) {

    static final SkillPrecondition NONE = new SkillPrecondition(null, null);
  }

  private Preconditions() {}

  static Instant optionalExpectedUpdatedAt(Map<String, Object> body, HttpExchange exchange) {
    var fieldAt = optionalInstantField(body, "expected_updated_at");
    var header = unquotedIfMatch(exchange);
    if (header == null) {
      return fieldAt;
    }
    var headerAt = parseInstant(header, "If-Match");
    if (fieldAt != null && !fieldAt.equals(headerAt)) {
      throw refused("expected_updated_at", "If-Match header disagrees with expected_updated_at.");
    }
    return headerAt;
  }

  static SkillPrecondition optionalSkillPrecondition(
      Map<String, Object> body, HttpExchange exchange) {
    var fieldVersion = optionalPositiveIntField(body, "expected_version");
    var fieldAt = optionalInstantField(body, "expected_updated_at");
    var header = unquotedIfMatch(exchange);
    if (header == null) {
      return new SkillPrecondition(fieldVersion, fieldAt);
    }
    if (header.matches("[0-9]+")) {
      var headerVersion = parsePositiveInt(header, "If-Match");
      if (fieldVersion != null && !fieldVersion.equals(headerVersion)) {
        throw refused("expected_version", "If-Match header disagrees with expected_version.");
      }
      return new SkillPrecondition(headerVersion, fieldAt);
    }
    var headerAt = parseInstant(header, "If-Match");
    if (fieldAt != null && !fieldAt.equals(headerAt)) {
      throw refused("expected_updated_at", "If-Match header disagrees with expected_updated_at.");
    }
    return new SkillPrecondition(fieldVersion, headerAt);
  }

  static ApiResponse conflictResponse(PreconditionConflictException conflict) {
    var payload = new LinkedHashMap<String, Object>();
    payload.put(
        "error", new ApiError(ErrorCode.CONFLICT.code(), conflict.getMessage(), null).toMap());
    if (conflict.currentVersion() != null) {
      payload.put("current_version", conflict.currentVersion());
    }
    if (!Strings.isBlank(conflict.updatedBy())) {
      payload.put("updated_by", conflict.updatedBy());
    }
    if (!Strings.isBlank(conflict.updatedByName())) {
      payload.put("updated_by_name", conflict.updatedByName());
    }
    if (conflict.updatedAt() != null) {
      payload.put("updated_at", DateTimeUtils.format(conflict.updatedAt()));
    }
    return MessagingViews.at(
        new ApiResponse(409, ApiJson.withSchema(payload), Map.of(), null), conflict.seq());
  }

  private static String unquotedIfMatch(HttpExchange exchange) {
    var raw = exchange.getRequestHeaders().getFirst("If-Match");
    if (Strings.isBlank(raw)) {
      return null;
    }
    var trimmed = raw.trim();
    if (trimmed.startsWith("W/")) {
      trimmed = trimmed.substring(2).trim();
    }
    if (trimmed.length() >= 2 && trimmed.startsWith("\"") && trimmed.endsWith("\"")) {
      trimmed = trimmed.substring(1, trimmed.length() - 1).trim();
    }
    if (trimmed.isEmpty()) {
      throw new IllegalArgumentException("If-Match header must not be empty.");
    }
    return trimmed;
  }

  private static Instant optionalInstantField(Map<String, Object> body, String field) {
    if (!body.containsKey(field) || body.get(field) == null) {
      return null;
    }
    var raw = body.get(field);
    if (!(raw instanceof String text) || Strings.isBlank(text)) {
      throw refused(field, "'" + field + "' must be an ISO-8601 timestamp.");
    }
    return FieldsRefused.naming(field, () -> parseInstant(text.trim(), field));
  }

  private static Integer optionalPositiveIntField(Map<String, Object> body, String field) {
    if (!body.containsKey(field) || body.get(field) == null) {
      return null;
    }
    var raw = body.get(field);
    if (!(raw instanceof Integer || raw instanceof Long)) {
      throw refused(field, "'" + field + "' must be a positive integer.");
    }
    var value = ((Number) raw).longValue();
    if (value < 1L || value > Integer.MAX_VALUE) {
      throw refused(field, "'" + field + "' must be at least 1.");
    }
    return (int) value;
  }

  private static int parsePositiveInt(String raw, String name) {
    try {
      var parsed = Integer.parseInt(raw.trim());
      if (parsed < 1) {
        throw new IllegalArgumentException("'" + name + "' must be at least 1.");
      }
      return parsed;
    } catch (NumberFormatException bad) {
      throw new IllegalArgumentException("'" + name + "' must be a positive integer.", bad);
    }
  }

  private static Instant parseInstant(String raw, String name) {
    try {
      return DateTimeUtils.parse(raw);
    } catch (DateTimeParseException bad) {
      throw new IllegalArgumentException("'" + name + "' must be an ISO-8601 timestamp.", bad);
    }
  }

  private static FieldsRefused refused(String field, String message) {
    return new FieldsRefused(message, Map.of(field, message));
  }
}
