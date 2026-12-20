/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Structured JSON detail builders and readers for Inbox approval cards (K3a) and {@code
 * agent_paused} Inbox items (K3e).
 */
public final class ApprovalDetail {

  private static final String ASK_DETAIL_SQL =
      "SELECT detail FROM messages WHERE thread_id = ?1 AND seq = ?2 AND kind = 'ask'";

  private ApprovalDetail() {}

  /**
   * Serializes the optional structured {@code approval} map into the top-level JSON stored in
   * {@code inbox_items.detail}, or {@code null} when absent.
   */
  public static String approvalInboxDetailJson(Map<String, Object> approval) {
    if (approval == null || approval.isEmpty()) {
      return null;
    }
    return YamlUtil.dumpJson(Map.of("approval", approval));
  }

  /** Serializes structured {@code agent_paused} fields into {@code inbox_items.detail}. */
  public static String agentPausedDetailJson(
      String routineId, String routineName, int consecutiveFailures, String pausedReason) {
    var detail = new LinkedHashMap<String, Object>();
    detail.put("routine_id", Strings.requireNonBlank(routineId, "routine_id"));
    if (!Strings.isBlank(routineName)) {
      detail.put("routine_name", routineName);
    }
    detail.put("consecutive_failures", Math.max(0, consecutiveFailures));
    if (!Strings.isBlank(pausedReason)) {
      detail.put("paused_reason", pausedReason);
    }
    return YamlUtil.dumpJson(detail);
  }

  /** Extracts {@code routine_id} from an {@code agent_paused} inbox item's detail JSON. */
  public static Optional<String> pausedRoutineId(String detailJson) {
    if (Strings.isBlank(detailJson)) {
      return Optional.empty();
    }
    try {
      var map = YamlUtil.parseJsonLine(detailJson, MessagingLimits.DETAIL_MAX);
      return map.get("routine_id") instanceof String id && !id.isBlank()
          ? Optional.of(id)
          : Optional.empty();
    } catch (IllegalArgumentException malformed) {
      return Optional.empty();
    }
  }

  /** Reads the structured {@code ask.approval} map from ask message {@code (threadId, askSeq)}. */
  @SuppressWarnings("unchecked")
  public static Optional<Map<String, Object>> approvalOfAsk(
      Sqlite db, String threadId, long askSeq) {
    Objects.requireNonNull(db, "db");
    return db.read(
        () -> {
          var raw = db.queryOne(ASK_DETAIL_SQL, row -> row.text(0), threadId, askSeq).orElse(null);
          if (Strings.isBlank(raw)) {
            return Optional.empty();
          }
          var detail = YamlUtil.parseJsonLine(raw, MessagingLimits.DETAIL_MAX);
          if (!(detail.get("ask") instanceof Map<?, ?> ask)) {
            return Optional.empty();
          }
          if (!(ask.get("approval") instanceof Map<?, ?> approval)) {
            return Optional.empty();
          }
          return Optional.of(new LinkedHashMap<>((Map<String, Object>) approval));
        });
  }
}
