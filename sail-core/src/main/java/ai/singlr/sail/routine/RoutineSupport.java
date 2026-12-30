/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CloakMode;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.RuntimeKind;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RoutineDeskThread;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.WakeStore;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.DateTimeException;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.Optional;

/** Validation and SQLite row mapping helpers for {@link RoutineStore}. */
final class RoutineSupport {

  static final int MAX_PROMPT_CHARS = 32_000;
  static final int MAX_INSTRUCTIONS_CHARS = 32_000;
  static final int MAX_MODEL_CHARS = 128;
  static final int MAX_STAGE_CHARS = 64;
  static final int MAX_NAME_CHARS = 128;
  static final int MAX_DESCRIPTION_CHARS = 1024;
  static final int MAX_PRECHECK_CHARS = 4_096;
  static final int MAX_PAUSED_REASON_CHARS = 512;
  static final int MAX_RUNS_LIMIT = 200;
  static final long MAX_BUDGET_CENTS = 100_000_000L;

  static final String ROUTINE_COLS =
      """
      r.id, r.slug, r.name, r.description, r.enabled, r.trigger_kind, r.schedule_cron,
      r.timezone, r.webhook_secret_hash, r.channel_id, r.owner_id, r.agent, r.prompt,
      r.thread_mode, r.thread_id, r.budget_cents, r.approval_policy, r.next_run_at,
      r.last_run_at, r.created_by, r.created_at, r.updated_at, r.precheck_command,
      r.silent_on_noop, r.consecutive_failures, r.paused_reason, r.runtime_kind,
      r.model, r.cloak_mode, r.instructions_md, r.daily_budget_cents,
      r.paused_at, r.paused_by, r.updated_by,
      COALESCE(
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.id = r.updated_by),
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.handle = r.updated_by)),
      (SELECT ch.name FROM channels ch WHERE ch.id = r.channel_id)""";

  static final String CRON_REMEDY =
      "Use a 5-field cron expression: minute hour day month weekday (for example, '0 9 * * 1-5').";
  static final String TIMEZONE_REMEDY =
      "Use an IANA timezone name (for example, 'UTC' or 'America/New_York').";
  private static final String SLUG_REMEDY =
      "Use lowercase letters, digits, and hyphens (for example, 'morning-triage').";
  private static final Duration RUN_SAFETY_TTL = Duration.ofHours(2);
  private static final Duration ORPHAN_GRACE = Duration.ofMinutes(2);

  private RoutineSupport() {}

  static String requireSlug(String slug) {
    if (!StageSkill.isName(slug)) {
      throw FieldsRefused.of(
          "slug",
          "Agent slug '"
              + slug
              + "' must be 1 to 64 lowercase letters, digits, and hyphens, with no hyphen first,"
              + " last, or next to another.",
          SLUG_REMEDY);
    }
    if (Harnesses.names().contains(slug)) {
      throw FieldsRefused.of(
          "slug",
          "Slug '" + slug + "' is reserved for a built-in coding harness.",
          "Choose a slug other than built-in agent names like '" + slug + "'.");
    }
    return slug;
  }

  static String requireBoundedText(String raw, String field, int maxChars) {
    return FieldsRefused.naming(
        field,
        "Enter 1 to " + maxChars + " characters for " + field + ".",
        () -> {
          var trimmed = Strings.requireNonBlank(raw, field).trim();
          if (trimmed.length() > maxChars) {
            throw new IllegalArgumentException(
                field + " must be at most " + maxChars + " characters.");
          }
          return trimmed;
        });
  }

  static String boundedOptional(String raw, String field, int maxChars) {
    if (raw == null) {
      return "";
    }
    var trimmed = raw.trim();
    if (trimmed.length() > maxChars) {
      throw FieldsRefused.of(
          field,
          field + " must be at most " + maxChars + " characters.",
          "Keep " + field + " to at most " + maxChars + " characters.");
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
      throw FieldsRefused.of("timezone", "Invalid timezone '" + name + "'.", TIMEZONE_REMEDY);
    }
  }

  static String validateCron(TriggerKind kind, String rawCron, ZoneId zone) {
    if (kind != TriggerKind.SCHEDULE) {
      return Strings.isBlank(rawCron)
          ? null
          : FieldsRefused.naming(
              "schedule_cron", CRON_REMEDY, () -> CronSchedule.parse(rawCron, zone).expression());
    }
    if (Strings.isBlank(rawCron)) {
      throw FieldsRefused.of(
          "schedule_cron", "schedule_cron is required for scheduled agents.", CRON_REMEDY);
    }
    return FieldsRefused.naming(
        "schedule_cron", CRON_REMEDY, () -> CronSchedule.parse(rawCron, zone).expression());
  }

  static Instant computeNextRun(
      boolean enabled, TriggerKind kind, String cron, ZoneId zone, Instant now) {
    if (!enabled || kind != TriggerKind.SCHEDULE || cron == null) {
      return null;
    }
    return CronSchedule.parse(cron, zone).nextAfter(now);
  }

  static void requireNonNegative(long value, String field) {
    if (value < 0 || value > MAX_BUDGET_CENTS) {
      throw FieldsRefused.of(
          field,
          field + " must be between 0 and " + MAX_BUDGET_CENTS + ".",
          "Enter a value between 0 (unlimited) and " + MAX_BUDGET_CENTS + " cents.");
    }
  }

  static String optionalBoundedText(String raw, String field, int maxChars) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var trimmed = raw.trim();
    if (trimmed.length() > maxChars) {
      throw FieldsRefused.of(
          field,
          field + " must be at most " + maxChars + " characters.",
          "Keep " + field + " to at most " + maxChars + " characters.");
    }
    return trimmed;
  }

  static void requireOwnerOrAdmin(String actorId, String ownerId, boolean isAdmin) {
    if (!isAdmin && !actorId.equals(ownerId)) {
      throw new MessagingRefusedException(
          "Only the agent owner or an admin may manage this agent.");
    }
  }

  static void requireOwnerAssignment(String actorId, String ownerId, boolean isAdmin) {
    if (!isAdmin && !actorId.equals(ownerId)) {
      throw new MessagingRefusedException("Only an admin may assign an agent to another owner.");
    }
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
    return mapRoutine(row, 0);
  }

  static Routine mapRoutine(Sqlite.Row row, int o) {
    return new Routine(
        row.text(o),
        row.text(o + 1),
        row.text(o + 2),
        row.text(o + 3),
        row.integer(o + 4) != 0,
        TriggerKind.of(row.text(o + 5)).orElseThrow(),
        row.text(o + 6),
        row.text(o + 7),
        !row.isNull(o + 8),
        row.text(o + 9),
        row.text(o + 10),
        row.text(o + 11),
        row.text(o + 12),
        ThreadMode.of(row.text(o + 13)).orElseThrow(),
        row.text(o + 14),
        row.integer(o + 15),
        ApprovalPolicy.of(row.text(o + 16)).orElseThrow(),
        row.isNull(o + 17) ? null : row.instant(o + 17),
        row.isNull(o + 18) ? null : row.instant(o + 18),
        row.text(o + 19),
        row.instant(o + 20),
        row.instant(o + 21),
        row.text(o + 22),
        row.integer(o + 23) != 0,
        (int) row.integer(o + 24),
        row.text(o + 25),
        RuntimeKind.of(row.text(o + 26)).orElse(RuntimeKind.HARNESS),
        row.text(o + 27),
        CloakMode.of(row.text(o + 28)).orElse(CloakMode.INHERIT),
        row.text(o + 29),
        row.integer(o + 30),
        row.isNull(o + 31) ? null : row.instant(o + 31),
        row.text(o + 32),
        row.text(o + 33),
        row.text(o + 34),
        row.text(o + 35));
  }

  static Optional<Routine> findVisibleInTx(Sqlite db, String personId, String idOrSlug) {
    return db.queryOne(
        "SELECT "
            + ROUTINE_COLS
            + " FROM routines r"
            + " JOIN channels c ON c.id = r.channel_id AND c.archived_at IS NULL"
            + " JOIN channel_members m"
            + "   ON m.channel_id = r.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
            + " WHERE r.id = ?2 OR r.slug = ?2"
            + " ORDER BY (r.id = ?2) DESC, r.id ASC LIMIT 1",
        RoutineSupport::mapRoutine,
        personId,
        idOrSlug);
  }

  static void reconcileStaleRunsInTx(Sqlite db, Instant now) {
    var ttlCutoff = now.minus(RUN_SAFETY_TTL);
    var graceCutoff = now.minus(ORPHAN_GRACE);
    var staleWhere =
        """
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
          )""";
    var affected =
        db.query(
            "SELECT DISTINCT routine_id FROM routine_runs " + staleWhere,
            row -> row.text(0),
            now,
            ttlCutoff,
            graceCutoff);
    if (affected.isEmpty()) {
      return;
    }
    db.execute(
        """
        UPDATE routine_runs
        SET status = 'failed',
            error = 'Agent run timed out or orphaned without an active turn.',
            ended_at = ?1
        """
            + staleWhere,
        now,
        ttlCutoff,
        graceCutoff);
    for (var routineId : affected) {
      RoutineDeskThread.announceRunUpdateInTx(db, routineId, now);
    }
  }

  static RoutineRun insertRunInTx(
      Sqlite db, String routineId, String triggerSource, Instant startedAt) {
    return insertRunInTx(db, routineId, triggerSource, startedAt, null);
  }

  static RoutineRun insertRunInTx(
      Sqlite db, String routineId, String triggerSource, Instant startedAt, String billingSource) {
    var runId = Ids.newId().toString();
    db.execute(
        """
        INSERT INTO routine_runs (
            id, routine_id, trigger_source, thread_id, status, cost_cents, summary, error,
            started_at, ended_at, billing_source)
        VALUES (?1, ?2, ?3, NULL, 'running', 0, NULL, NULL, ?4, NULL, ?5)""",
        runId,
        routineId,
        triggerSource,
        startedAt,
        billingSource);
    return new RoutineRun(
        runId,
        routineId,
        triggerSource,
        null,
        RunStatus.RUNNING,
        0L,
        null,
        null,
        startedAt,
        null,
        billingSource);
  }

  static Optional<String> checkDailyBudgetExceeded(Sqlite db, Routine routine, Instant now) {
    var dayStart =
        LocalDate.ofInstant(now, ZoneOffset.UTC).atStartOfDay(ZoneOffset.UTC).toInstant();
    if (routine.dailyBudgetCents() > 0L) {
      var routineSpent =
          db.queryOne(
                  "SELECT COALESCE(SUM(cost_cents), 0) FROM routine_runs"
                      + " WHERE routine_id = ?1 AND started_at >= ?2"
                      + "   AND (billing_source IS NULL OR billing_source != 'subscription')",
                  row -> row.integer(0),
                  routine.id(),
                  dayStart)
              .orElse(0L);
      if (routineSpent >= routine.dailyBudgetCents()) {
        return Optional.of(
            "Agent daily budget reached ("
                + routineSpent
                + " / "
                + routine.dailyBudgetCents()
                + " cents).");
      }
    }
    var companyCap =
        db.queryOne("SELECT daily_budget_cents FROM catalog", row -> row.integer(0)).orElse(0L);
    if (companyCap > 0L) {
      var companySpent =
          db.queryOne(
                  "SELECT COALESCE(SUM(cost_cents), 0) FROM routine_runs"
                      + " WHERE started_at >= ?1"
                      + "   AND (billing_source IS NULL OR billing_source != 'subscription')",
                  row -> row.integer(0),
                  dayStart)
              .orElse(0L);
      if (companySpent >= companyCap) {
        return Optional.of(
            "Company daily budget reached (" + companySpent + " / " + companyCap + " cents).");
      }
    }
    return Optional.empty();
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
        row.isNull(9) ? null : row.instant(9),
        row.text(10));
  }

  static WakeStore.TriggerKind mapWakeTriggerKind(String triggerSource) {
    if (triggerSource == null) {
      return WakeStore.TriggerKind.MANUAL;
    }
    if (triggerSource.startsWith("schedule")) {
      return WakeStore.TriggerKind.SCHEDULE;
    }
    if (triggerSource.startsWith("webhook")) {
      return WakeStore.TriggerKind.WEBHOOK;
    }
    if (triggerSource.startsWith("event")) {
      return WakeStore.TriggerKind.EVENT;
    }
    return WakeStore.TriggerKind.MANUAL;
  }

  static String triggerLabel(
      WakeStore.TriggerKind wakeKind, Routine routine, RoutineTrigger trigger) {
    return switch (wakeKind) {
      case SCHEDULE -> {
        var cron = trigger != null ? trigger.scheduleCron() : routine.scheduleCron();
        var tz = trigger != null ? trigger.timezone() : routine.timezone();
        yield Strings.isBlank(cron)
            ? "Scheduled check"
            : cron + (Strings.isBlank(tz) ? "" : " " + tz);
      }
      case EVENT -> {
        if (trigger != null && !Strings.isBlank(trigger.eventType())) {
          yield Strings.isBlank(trigger.eventStage())
              ? trigger.eventType()
              : trigger.eventType() + " (" + trigger.eventStage() + ")";
        }
        yield "Channel event";
      }
      case WEBHOOK -> "Incoming webhook";
      case MANUAL -> "Manual run";
      case CHILD_SETTLED -> "Sub-thread settled";
    };
  }
}
