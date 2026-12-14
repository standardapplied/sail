/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Strict request-body parser for task endpoints, in {@link MessagingRequest}'s style and on its
 * field readers.
 */
final class TaskRequest {

  private static final Set<String> PUT_TASK_FIELDS =
      Set.of("stage", "accountable", "needs", "waits_for", "limit", "claim_token");
  private static final Set<String> CLAIM_FIELDS = Set.of("client_id", "take_over");
  private static final Set<String> CLAIM_TOKEN_FIELDS = Set.of("claim_token");
  private static final Set<String> LIMIT_FIELDS = Set.of("usd", "seconds");
  private static final BigDecimal MAX_USD = BigDecimal.valueOf(100_000L);

  record Claim(String clientId, boolean takeOver) {}

  private TaskRequest() {}

  static Claim claim(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CLAIM_FIELDS);
    return new Claim(
        MessagingRequest.requireString(body, "client_id"), optionalBoolean(body, "take_over"));
  }

  /** The claim's token, which a person may leave out: their claim is theirs by who they are. */
  static String claimToken(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CLAIM_TOKEN_FIELDS);
    return MessagingRequest.optionalString(body, "claim_token");
  }

  static TaskStore.Change putTask(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, PUT_TASK_FIELDS);
    return new TaskStore.Change(
        optionalStage(body),
        MessagingRequest.optionalString(body, "accountable"),
        MessagingRequest.optionalString(body, "needs"),
        optionalWaitsFor(body),
        optionalLimit(body),
        MessagingRequest.optionalString(body, "claim_token"));
  }

  static boolean mine(Map<String, String> query) {
    if (!query.containsKey("mine")) {
      return false;
    }
    var raw = query.get("mine");
    if ("true".equals(raw)) {
      return true;
    }
    if ("false".equals(raw)) {
      return false;
    }
    throw new IllegalArgumentException("mine must be \"true\" or \"false\".");
  }

  private static boolean optionalBoolean(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return false;
    }
    if (raw instanceof Boolean flag) {
      return flag;
    }
    throw new IllegalArgumentException(field + " must be a boolean.");
  }

  private static Task.Stage optionalStage(Map<String, Object> body) {
    var raw = body.get("stage");
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof String word)) {
      throw invalidStage();
    }
    return Task.Stage.of(word).orElseThrow(TaskRequest::invalidStage);
  }

  private static List<String> optionalWaitsFor(Map<String, Object> body) {
    var raw = body.get("waits_for");
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException("waits_for must be a list of thread ids.");
    }
    var ids = new ArrayList<String>(list.size());
    for (var item : list) {
      if (!(item instanceof String value)) {
        throw new IllegalArgumentException("waits_for must be a list of thread ids.");
      }
      ids.add(value);
    }
    return List.copyOf(ids);
  }

  private static Task.Limit optionalLimit(Map<String, Object> body) {
    var raw = body.get("limit");
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof Map<?, ?> rawMap)) {
      throw new IllegalArgumentException("limit must be an object with usd and seconds.");
    }
    MessagingRequest.rejectUnknown(rawMap, LIMIT_FIELDS);
    var cents = requireUsdCents(rawMap.get("usd"));
    var seconds = requireLimitSeconds(rawMap.get("seconds"));
    return new Task.Limit(cents, seconds);
  }

  private static long requireUsdCents(Object raw) {
    if (raw == null) {
      throw new IllegalArgumentException("limit.usd is required.");
    }
    var amount = toBigDecimal(raw);
    if (amount.compareTo(BigDecimal.ZERO) <= 0) {
      throw new IllegalArgumentException("limit.usd must be greater than 0.");
    }
    if (amount.stripTrailingZeros().scale() > 2) {
      throw new IllegalArgumentException("limit.usd must have at most 2 decimal places.");
    }
    if (amount.compareTo(MAX_USD) > 0) {
      throw new IllegalArgumentException("limit.usd must be at most 100000.");
    }
    return amount.movePointRight(2).longValueExact();
  }

  private static BigDecimal toBigDecimal(Object raw) {
    if (!(raw instanceof Number number)) {
      throw new IllegalArgumentException("limit.usd must be a number.");
    }
    try {
      return new BigDecimal(number.toString());
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException("limit.usd must be a finite number.", e);
    }
  }

  private static long requireLimitSeconds(Object raw) {
    if (raw == null) {
      throw new IllegalArgumentException("limit.seconds is required.");
    }
    if (raw instanceof Integer || raw instanceof Long) {
      return ((Number) raw).longValue();
    }
    throw new IllegalArgumentException("limit.seconds must be an integer.");
  }

  private static IllegalArgumentException invalidStage() {
    return new IllegalArgumentException(
        "stage must be \"ready\", \"in_progress\", \"in_review\", \"done\", or \"dropped\".");
  }
}
