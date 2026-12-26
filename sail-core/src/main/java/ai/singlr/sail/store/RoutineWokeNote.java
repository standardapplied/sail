/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Proactive routine {@code routine_woke} divider-note writer (K3f). */
public final class RoutineWokeNote {

  private static final String WAKE_LOOKUP_SQL =
      "SELECT trigger_kind, coalesce_key, payload_json FROM agent_wakes WHERE id = ?1";

  private static final String THREAD_SCOPE_SQL =
      """
      SELECT t.channel_id,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END,
             t.last_seq
      FROM threads t
      WHERE t.id = ?1""";

  private static final String WOKE_EXISTS_SQL =
      "SELECT 1 FROM messages WHERE thread_id = ?1 AND client_id = ?2";

  private RoutineWokeNote() {}

  /** Builds the {@code messages.detail} JSON for a {@code routine_woke} divider note (K3f, O1). */
  public static String detailJson(
      String routineId, String runId, String triggerKind, String triggerId, String triggerLabel) {
    return detailJson(routineId, runId, triggerKind, triggerId, triggerLabel, null);
  }

  /** Builds the {@code messages.detail} JSON for a {@code routine_woke} divider note (K3f, O1). */
  public static String detailJson(
      String routineId,
      String runId,
      String triggerKind,
      String triggerId,
      String triggerLabel,
      QuietChecks.Summary quietBefore) {
    var detail = new LinkedHashMap<String, Object>();
    detail.put("reason", "routine_woke");
    if (!Strings.isBlank(routineId)) {
      detail.put("routine_id", routineId);
    }
    if (!Strings.isBlank(runId)) {
      detail.put("run_id", runId);
    }
    if (!Strings.isBlank(triggerKind)) {
      detail.put("trigger_kind", triggerKind);
    }
    if (!Strings.isBlank(triggerId)) {
      detail.put("trigger_id", triggerId);
    }
    if (!Strings.isBlank(triggerLabel)) {
      detail.put("trigger_label", triggerLabel);
    }
    if (quietBefore != null && quietBefore.count() > 0 && quietBefore.since() != null) {
      var quiet = new LinkedHashMap<String, Object>();
      quiet.put("count", quietBefore.count());
      quiet.put("since", DateTimeUtils.format(quietBefore.since()));
      detail.put("quiet_before", quiet);
    }
    return YamlUtil.dumpJson(detail);
  }

  /** Human-readable fallback text for a {@code routine_woke} divider note (K3f). */
  public static String text(String triggerKind, String triggerLabel) {
    var kind = Strings.isBlank(triggerKind) ? "schedule" : triggerKind;
    var base =
        switch (kind) {
          case "schedule" -> "Woke on schedule";
          case "event" -> "Woke on event";
          case "webhook" -> "Woke on webhook";
          case "manual" -> "Woke on manual";
          default -> "Woke on " + kind;
        };
    return Strings.isBlank(triggerLabel) ? base : base + ", " + triggerLabel;
  }

  /**
   * Idempotently writes one {@code routine_woke} note into {@code threadId} inside the caller's
   * active write transaction before a proactive routine run's first visible message (K3f). Skips
   * non-routine wakes and follow-up {@code ask_answered:}/{@code child_settled:} wakes.
   */
  public static boolean ensureInTx(
      Sqlite db,
      StreamLog streamLog,
      String threadId,
      String agent,
      String wakeIdWithAttempt,
      Instant at) {
    if (Strings.isBlank(wakeIdWithAttempt)) {
      return false;
    }
    var hash = wakeIdWithAttempt.indexOf('#');
    var wakeId = hash > 0 ? wakeIdWithAttempt.substring(0, hash) : wakeIdWithAttempt;
    record WakeRow(String triggerKind, String coalesceKey, String payloadJson) {}
    var wake =
        db.queryOne(
                WAKE_LOOKUP_SQL, row -> new WakeRow(row.text(0), row.text(1), row.text(2)), wakeId)
            .orElse(null);
    if (wake == null
        || "child_settled".equals(wake.triggerKind())
        || (wake.coalesceKey() != null
            && (wake.coalesceKey().startsWith("ask_answered:")
                || wake.coalesceKey().startsWith("mention:")))) {
      return false;
    }
    Map<String, Object> payload;
    try {
      payload = YamlUtil.parseJsonLine(wake.payloadJson(), MessagingLimits.DETAIL_MAX);
    } catch (IllegalArgumentException malformed) {
      return false;
    }
    var routineId = payload.get("routine_id") instanceof String s && !s.isBlank() ? s : null;
    var runId = payload.get("run_id") instanceof String s && !s.isBlank() ? s : null;
    if (routineId == null || runId == null) {
      return false;
    }
    var clientId = "woke:" + runId;
    if (db.queryOne(WOKE_EXISTS_SQL, row -> row.integer(0), threadId, clientId).isPresent()) {
      return false;
    }
    var triggerKind =
        payload.get("trigger_kind") instanceof String s && !s.isBlank() ? s : wake.triggerKind();
    var triggerId = payload.get("trigger_id") instanceof String s && !s.isBlank() ? s : null;
    var triggerLabel = payload.get("trigger_label") instanceof String s && !s.isBlank() ? s : null;
    record Scope(StreamLog.Audience audience, long lastSeq) {}
    var scope =
        db.queryOne(
                THREAD_SCOPE_SQL,
                row ->
                    new Scope(
                        StreamLog.Audience.thread(
                            row.text(0),
                            threadId,
                            row.isNull(1) ? null : MessagingAccess.parseParticipants(row.text(1))),
                        row.integer(2)),
                threadId)
            .orElse(null);
    if (scope == null) {
      return false;
    }
    var quietBefore = QuietChecks.beforeRunInTx(db, routineId, runId);
    var nextSeq = scope.lastSeq() + 1L;
    var note =
        new ThreadMessages.Message(
            new MessageId(threadId, nextSeq),
            clientId,
            threadId,
            nextSeq,
            agent,
            at,
            ThreadMessages.MessageKind.NOTE,
            text(triggerKind, triggerLabel),
            List.of(),
            null,
            null,
            null,
            null,
            detailJson(routineId, runId, triggerKind, triggerId, triggerLabel, quietBefore),
            0L);
    // Callers (TurnStore.closeOpenInTx, TurnStore.closeDirectInTx, AskStore.opened) announce
    // counts.changed once at the end of the transaction after all primary events.
    MessageWrite.into(db, streamLog, scope.audience(), note, List.of(), false, "");
    QuietChecks.markWokeInTx(db, routineId, runId, threadId, at, quietBefore != null);
    return true;
  }

  /**
   * Returns whether {@code wakeIdWithAttempt} is a proactive wake configured with {@code
   * silent_on_noop = true}, used to keep quiet check-only runs from writing empty {@code steps}
   * rows (K3f/K3g).
   */
  static boolean isSilentOnNoopWakeInTx(Sqlite db, String wakeIdWithAttempt) {
    if (Strings.isBlank(wakeIdWithAttempt)) {
      return false;
    }
    var hash = wakeIdWithAttempt.indexOf('#');
    var wakeId = hash > 0 ? wakeIdWithAttempt.substring(0, hash) : wakeIdWithAttempt;
    var payloadJson =
        db.queryOne(
                "SELECT payload_json FROM agent_wakes WHERE id = ?1", row -> row.text(0), wakeId)
            .orElse(null);
    if (Strings.isBlank(payloadJson)) {
      return false;
    }
    try {
      var payload = YamlUtil.parseJsonLine(payloadJson, MessagingLimits.DETAIL_MAX);
      return Boolean.TRUE.equals(payload.get("silent_on_noop"));
    } catch (IllegalArgumentException malformed) {
      return false;
    }
  }
}
