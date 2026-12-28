/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.KnowledgePath;
import ai.singlr.sail.store.KnowledgeTypes;
import com.sun.net.httpserver.HttpExchange;
import java.util.LinkedHashMap;
import java.util.Map;

/** Request parsing, CAS conflict rendering, and access enforcement for {@link KnowledgeService}. */
final class KnowledgeRequests {

  static final int MAX_WRITE_BODY_BYTES = 4 * 1024 * 1024;

  private KnowledgeRequests() {}

  static String normalizeChannelId(String raw) {
    return raw == null ? "" : raw.trim();
  }

  static int optionalPositiveInt(Map<String, String> query, String key, int fallback) {
    var raw = query.get(key);
    if (Strings.isBlank(raw)) {
      return fallback;
    }
    return parseIntWithMin(raw, key, 1);
  }

  static int optionalNonNegativeInt(Map<String, String> query, String key, int fallback) {
    var raw = query.get(key);
    if (Strings.isBlank(raw)) {
      return fallback;
    }
    return parseIntWithMin(raw, key, 0);
  }

  static int requirePositiveInt(Map<String, String> query, String key) {
    var raw = query.get(key);
    if (Strings.isBlank(raw)) {
      throw new IllegalArgumentException("Query parameter '" + key + "' is required.");
    }
    return parseIntWithMin(raw, key, 1);
  }

  static int requireNonNegativeInt(Map<String, String> query, String key) {
    var raw = query.get(key);
    if (Strings.isBlank(raw)) {
      throw new IllegalArgumentException("Query parameter '" + key + "' is required.");
    }
    return parseIntWithMin(raw, key, 0);
  }

  static boolean optionalBool(Map<String, String> query, String key) {
    var raw = query.get(key);
    if (Strings.isBlank(raw)) {
      return false;
    }
    if ("true".equalsIgnoreCase(raw) || "1".equals(raw)) {
      return true;
    }
    if ("false".equalsIgnoreCase(raw) || "0".equals(raw)) {
      return false;
    }
    throw new IllegalArgumentException("Query parameter '" + key + "' must be true or false.");
  }

  static Integer optionalDepth(Map<String, String> query) {
    var raw = query.get("depth");
    if (Strings.isBlank(raw)) {
      return null;
    }
    if (!"1".equals(raw.trim())) {
      throw new IllegalArgumentException("Query parameter 'depth' must be 1.");
    }
    return 1;
  }

  static boolean parseRawFlag(Map<String, String> query) {
    var raw = optionalBool(query, "raw");
    if (raw
        && (!Strings.isBlank(query.get("start_line"))
            || !Strings.isBlank(query.get("line_count")))) {
      throw new IllegalArgumentException(
          "Query parameter 'raw' cannot be combined with 'start_line' or 'line_count'.");
    }
    return raw;
  }

  static Boolean optionalBooleanField(Map<String, Object> body, String key) {
    var raw = body.get(key);
    if (raw == null) {
      return null;
    }
    if (raw instanceof Boolean b) {
      return b;
    }
    throw new IllegalArgumentException("Field '" + key + "' must be a boolean.");
  }

  static Integer optionalIntField(Map<String, Object> body, String key) {
    var raw = body.get(key);
    if (raw == null) {
      return null;
    }
    if (raw instanceof Integer i) {
      return i;
    }
    throw new IllegalArgumentException("Field '" + key + "' must be an integer.");
  }

  static int resolveExpectedRevision(HttpExchange exchange, Map<String, Object> body) {
    var fieldRev = optionalIntField(body, "expected_revision");
    var resolved = resolveOptionalExpectedRevision(exchange, fieldRev, 0);
    if (resolved == null) {
      throw new IllegalArgumentException("expected_revision (or If-Match header) is required.");
    }
    return resolved;
  }

  static Integer optionalExpectedRevision(HttpExchange exchange, Map<String, String> query) {
    var raw = query.get("expected_revision");
    var queryRev = Strings.isBlank(raw) ? null : parseIntWithMin(raw, "expected_revision", 1);
    return resolveOptionalExpectedRevision(exchange, queryRev, 1);
  }

  private static Integer resolveOptionalExpectedRevision(
      HttpExchange exchange, Integer explicitRev, int min) {
    var ifMatch = exchange.getRequestHeaders().getFirst("If-Match");
    if (!Strings.isBlank(ifMatch)) {
      var trimmed = ifMatch.trim();
      var cleaned =
          trimmed.length() >= 2 && trimmed.startsWith("\"") && trimmed.endsWith("\"")
              ? trimmed.substring(1, trimmed.length() - 1)
              : trimmed;
      var headerRev = parseIntWithMin(cleaned, "If-Match", min);
      if (explicitRev != null && !explicitRev.equals(headerRev)) {
        throw new IllegalArgumentException("If-Match header disagrees with expected_revision.");
      }
      return headerRev;
    }
    return explicitRev;
  }

  static boolean isAdmin(MessagingRouter.Stores stores, String personId) {
    return stores.fdes().byId(personId).map(f -> "admin".equals(f.role())).orElse(false);
  }

  static void requireWritableScope(
      MessagingRouter.Stores stores, String personId, KnowledgePath.Scope scope, String channelId) {
    if (scope == KnowledgePath.Scope.CHANNEL) {
      if (Strings.isBlank(channelId)) {
        throw new IllegalArgumentException("channel_id is required for channel scope.");
      }
      stores.channels().members(personId, channelId);
    }
  }

  static ApiResponse conflictResponse(KnowledgeTypes.RevisionConflictException conflict, long seq) {
    var payload = new LinkedHashMap<String, Object>();
    payload.put(
        "error", new ApiError(ErrorCode.CONFLICT.code(), conflict.getMessage(), null).toMap());
    payload.put("current_revision", conflict.currentRevision());
    payload.put("updated_by", conflict.updatedBy());
    if (!Strings.isBlank(conflict.updatedByName())) {
      payload.put("updated_by_name", conflict.updatedByName());
    }
    payload.put("updated_at", DateTimeUtils.format(conflict.updatedAt()));
    return MessagingViews.at(
        new ApiResponse(409, ApiJson.withSchema(payload), Map.of(), null), seq);
  }

  private static int parseIntWithMin(String raw, String key, int min) {
    try {
      var parsed = Integer.parseInt(raw.trim());
      if (parsed < min) {
        throw new IllegalArgumentException("'" + key + "' must be at least " + min + ".");
      }
      return parsed;
    } catch (NumberFormatException bad) {
      throw new IllegalArgumentException("'" + key + "' must be an integer.");
    }
  }
}
