/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Sqlite;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.DateTimeException;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.util.Optional;

/** Validation and SQLite row mapping helpers for {@link RoutineStore}. */
final class RoutineSupport {

  static final int MAX_PROMPT_CHARS = 32_000;
  static final int MAX_NAME_CHARS = 128;
  static final int MAX_DESCRIPTION_CHARS = 1024;
  static final int MAX_PRECHECK_CHARS = 4_096;
  static final int MAX_PAUSED_REASON_CHARS = 512;
  static final int MAX_RUNS_LIMIT = 200;

  static final String ROUTINE_COLS =
      """
      r.id, r.slug, r.name, r.description, r.enabled, r.trigger_kind, r.schedule_cron,
      r.timezone, r.webhook_secret_hash, r.channel_id, r.owner_id, r.agent, r.prompt,
      r.thread_mode, r.thread_id, r.budget_cents, r.approval_policy, r.next_run_at,
      r.last_run_at, r.created_by, r.created_at, r.updated_at, r.precheck_command,
      r.silent_on_noop, r.consecutive_failures, r.paused_reason""";

  private static final Duration RUN_SAFETY_TTL = Duration.ofHours(2);
  private static final Duration ORPHAN_GRACE = Duration.ofMinutes(2);

  private RoutineSupport() {}

  static String requireSlug(String slug) {
    StageSkill.requireName(slug);
    return slug;
  }

  static String requireBoundedText(String raw, String field, int maxChars) {
    var trimmed = Strings.requireNonBlank(raw, field).trim();
    if (trimmed.length() > maxChars) {
      throw new IllegalArgumentException(field + " must be at most " + maxChars + " characters.");
    }
    return trimmed;
  }

  static String boundedOptional(String raw, String field, int maxChars) {
    if (raw == null) {
      return "";
    }
    var trimmed = raw.trim();
    if (trimmed.length() > maxChars) {
      throw new IllegalArgumentException(field + " must be at most " + maxChars + " characters.");
    }
    return trimmed;
  }

  static String optionalPrecheck(String raw) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var trimmed = raw.trim();
    if (trimmed.length() > MAX_PRECHECK_CHARS) {
      throw new IllegalArgumentException(
          "precheck_command must be at most " + MAX_PRECHECK_CHARS + " characters.");
    }
    return trimmed;
  }

  static String boundedPausedReason(String raw) {
    if (Strings.isBlank(raw)) {
      return "Repeated failures.";
    }
    var trimmed = raw.trim();
    return trimmed.length() <= MAX_PAUSED_REASON_CHARS
        ? trimmed
        : trimmed.substring(0, MAX_PAUSED_REASON_CHARS);
  }

  static ZoneId validateZone(String raw) {
    var name = Strings.isBlank(raw) ? "UTC" : raw.trim();
    try {
      return ZoneId.of(name);
    } catch (DateTimeException e) {
      throw new IllegalArgumentException("Invalid timezone '" + name + "'.", e);
    }
  }

  static String validateCron(TriggerKind kind, String rawCron, ZoneId zone) {
    if (kind != TriggerKind.SCHEDULE) {
      return Strings.isBlank(rawCron) ? null : CronSchedule.parse(rawCron, zone).expression();
    }
    if (Strings.isBlank(rawCron)) {
      throw new IllegalArgumentException("schedule_cron is required for scheduled routines.");
    }
    return CronSchedule.parse(rawCron, zone).expression();
  }

  static Instant computeNextRun(
      boolean enabled, TriggerKind kind, String cron, ZoneId zone, Instant now) {
    if (!enabled || kind != TriggerKind.SCHEDULE || cron == null) {
      return null;
    }
    return CronSchedule.parse(cron, zone).nextAfter(now);
  }

  static void requireBudget(long budgetCents) {
    if (budgetCents < 0) {
      throw new IllegalArgumentException("budget_cents must be non-negative.");
    }
  }

  static void requireOwnerOrAdmin(String actorId, String ownerId, boolean isAdmin) {
    if (!isAdmin && !actorId.equals(ownerId)) {
      throw new MessagingRefusedException(
          "Only the routine owner or an admin may manage this routine.");
    }
  }

  static void requireOwnerAssignment(String actorId, String ownerId, boolean isAdmin) {
    if (!isAdmin && !actorId.equals(ownerId)) {
      throw new MessagingRefusedException("Only an admin may assign a routine to another owner.");
    }
  }

  static ThreadMode defaultThreadMode(ThreadMode mode) {
    return mode != null ? mode : ThreadMode.NEW_THREAD;
  }

  static ApprovalPolicy defaultApproval(ApprovalPolicy policy) {
    return policy != null ? policy : ApprovalPolicy.ASK_OUTBOUND;
  }

  static String mintWebhookSecret(TriggerKind kind) {
    return kind == TriggerKind.WEBHOOK ? Secrets.mint("whsec") : null;
  }

  static String hashSecret(String rawSecret) {
    return rawSecret != null ? Secrets.hash(rawSecret) : null;
  }

  static boolean secretMatches(String storedHash, String providedSecret) {
    var actualHash = Secrets.hash(providedSecret);
    return MessageDigest.isEqual(
        storedHash.getBytes(StandardCharsets.UTF_8), actualHash.getBytes(StandardCharsets.UTF_8));
  }

  static Routine mapRoutine(Sqlite.Row row) {
    return new Routine(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.integer(4) != 0,
        TriggerKind.of(row.text(5)).orElseThrow(),
        row.text(6),
        row.text(7),
        !row.isNull(8),
        row.text(9),
        row.text(10),
        row.text(11),
        row.text(12),
        ThreadMode.of(row.text(13)).orElseThrow(),
        row.text(14),
        row.integer(15),
        ApprovalPolicy.of(row.text(16)).orElseThrow(),
        row.isNull(17) ? null : row.instant(17),
        row.isNull(18) ? null : row.instant(18),
        row.text(19),
        row.instant(20),
        row.instant(21),
        row.text(22),
        row.integer(23) != 0,
        (int) row.integer(24),
        row.text(25));
  }

  static Optional<Routine> findVisibleInTx(Sqlite db, String personId, String idOrSlug) {
    return db.queryOne(
        "SELECT "
            + ROUTINE_COLS
            + " FROM routines r"
            + " JOIN channel_members m"
            + "   ON m.channel_id = r.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
            + " WHERE r.id = ?2 OR r.slug = ?2",
        RoutineSupport::mapRoutine,
        personId,
        idOrSlug);
  }

  static void reconcileStaleRunsInTx(Sqlite db, Instant now) {
    var ttlCutoff = now.minus(RUN_SAFETY_TTL);
    var graceCutoff = now.minus(ORPHAN_GRACE);
    db.execute(
        """
        UPDATE routine_runs
        SET status = 'failed',
            error = 'Routine run timed out or orphaned without an active turn.',
            ended_at = ?1
        WHERE status IN ('queued', 'running', 'waiting_approval')
          AND (
            (status IN ('queued', 'running') AND started_at <= ?2)
            OR (thread_id IS NOT NULL
                AND started_at <= ?3
                AND NOT EXISTS (
                    SELECT 1 FROM thread_turns tt
                    WHERE tt.thread_id = routine_runs.thread_id AND tt.ended_at IS NULL)
                AND NOT EXISTS (
                    SELECT 1 FROM agent_wakes w
                    WHERE w.thread_id = routine_runs.thread_id
                      AND w.status IN ('pending', 'running'))
                AND ((status = 'waiting_approval'
                      AND NOT EXISTS (
                          SELECT 1 FROM threads t
                          WHERE t.id = routine_runs.thread_id
                            AND t.open_ask_to IS NOT NULL))
                     OR (status != 'waiting_approval'
                         AND NOT EXISTS (
                             SELECT 1 FROM messages m
                             JOIN thread_agents ta ON ta.thread_id = m.thread_id
                             WHERE m.thread_id = routine_runs.thread_id
                               AND m.kind = 'text'
                               AND m.seq > ta.handed))))
          )""",
        now,
        ttlCutoff,
        graceCutoff);
  }

  static RoutineRun insertRunInTx(
      Sqlite db, String routineId, String triggerSource, Instant startedAt) {
    var runId = Ids.newId().toString();
    db.execute(
        """
        INSERT INTO routine_runs (
            id, routine_id, trigger_source, thread_id, status, cost_cents, summary, error,
            started_at, ended_at)
        VALUES (?1, ?2, ?3, NULL, 'running', 0, NULL, NULL, ?4, NULL)""",
        runId,
        routineId,
        triggerSource,
        startedAt);
    return new RoutineRun(
        runId, routineId, triggerSource, null, RunStatus.RUNNING, 0L, null, null, startedAt, null);
  }

  static RoutineRun mapRun(Sqlite.Row row) {
    return new RoutineRun(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        RunStatus.of(row.text(4)).orElseThrow(),
        row.integer(5),
        row.text(6),
        row.text(7),
        row.instant(8),
        row.isNull(9) ? null : row.instant(9));
  }
}
