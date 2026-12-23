/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.ClaimedTriggerRun;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedTrigger;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateTriggerSpec;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RoutineDeskThread;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent store for multi-triggers ({@code routine_triggers}) attached to a company routine /
 * agent: supports {@code schedule}, {@code event}, {@code webhook}, and {@code manual} rules, due
 * schedule claiming, constant-time webhook secret verification, and channel-scoped event matching.
 */
public final class RoutineTriggerStore {

  private static final String ROUTINE_COLS = RoutineSupport.ROUTINE_COLS;
  static final String TRIGGER_COLS =
      """
      t.id, t.routine_id, t.kind, t.enabled, t.schedule_cron, t.timezone, t.next_run_at,
      t.event_type, t.event_channel_id, t.event_stage, t.webhook_secret_hash,
      t.precheck_command, t.prompt_override, t.created_at, t.updated_at""";

  private static final String ACTIVE_RUN_EXISTS =
      "EXISTS (SELECT 1 FROM routine_runs rr WHERE rr.routine_id = r.id"
          + " AND rr.status IN ('queued', 'running', 'waiting_approval'))";

  private final Sqlite db;
  private final MessagingAccess access;
  private final InstantSource clock;

  public RoutineTriggerStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.access = new MessagingAccess(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Looks up one trigger row directly by its id (used by trusted server workers). */
  public Optional<RoutineTrigger> findById(String triggerId) {
    if (Strings.isBlank(triggerId)) {
      return Optional.empty();
    }
    return db.read(() -> loadTriggerInTx(triggerId.trim()));
  }

  /**
   * Returns whether any thread id in {@code candidateThreadIds} was created or targeted by a run of
   * {@code routineId} (covers both {@code NEW_THREAD} and {@code REUSE_THREAD} routines).
   */
  public boolean belongsToRoutineThread(String routineId, Collection<String> candidateThreadIds) {
    if (Strings.isBlank(routineId) || candidateThreadIds == null || candidateThreadIds.isEmpty()) {
      return false;
    }
    var ids = candidateThreadIds.stream().filter(id -> !Strings.isBlank(id)).distinct().toList();
    if (ids.isEmpty()) {
      return false;
    }
    var placeholders = new StringBuilder();
    var params = new Object[ids.size() + 1];
    params[0] = routineId;
    for (var i = 0; i < ids.size(); i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 2);
      params[i + 1] = ids.get(i);
    }
    return db.read(
        () ->
            db.queryOne(
                    "SELECT 1 FROM routine_runs WHERE routine_id = ?1 AND thread_id IN ("
                        + placeholders
                        + ") LIMIT 1",
                    row -> 1,
                    params)
                .isPresent());
  }

  /** Lists all triggers attached to a routine visible to {@code personId}. */
  public Positioned<List<RoutineTrigger>> listForRoutine(String personId, String routineIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    return db.read(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          var list =
              db.query(
                  "SELECT "
                      + TRIGGER_COLS
                      + " FROM routine_triggers t WHERE t.routine_id = ?1"
                      + " ORDER BY t.created_at ASC, t.id ASC",
                  RoutineTriggerStore::mapTrigger,
                  routine.id());
          return new Positioned<>(list, StreamLog.position(db));
        });
  }

  /** Attaches a new trigger rule to a routine visible to {@code personId} (owner or admin only). */
  public Positioned<CreatedTrigger> create(
      String personId, String routineIdOrSlug, CreateTriggerSpec spec, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    Objects.requireNonNull(spec, "spec");
    var kind = Objects.requireNonNull(spec.kind(), "kind");
    var zone = RoutineSupport.validateZone(spec.timezone());
    var cron = validateRuleCron(kind, spec.scheduleCron(), zone);
    var eventType = validateEventType(kind, spec.eventType());
    var eventStage = optionalEventStage(kind, eventType, spec.eventStage());
    var precheck =
        RoutineSupport.optionalBoundedText(
            spec.precheckCommand(), "precheck_command", RoutineSupport.MAX_PRECHECK_CHARS);
    var promptOverride =
        RoutineSupport.optionalBoundedText(
            spec.promptOverride(), "prompt_override", RoutineSupport.MAX_PROMPT_CHARS);
    var rawSecret = kind == TriggerRuleKind.WEBHOOK ? Secrets.mint("whsec") : null;
    var secretHash = RoutineSupport.hashSecret(rawSecret);
    var now = clock.instant();
    var nextRunAt = computeTriggerNextRun(spec.enabled(), kind, cron, zone, now);
    var id = Ids.newId().toString();

    return db.transaction(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
          var eventChannelId =
              resolveEventChannelInTx(kind, spec.eventChannelId(), routine, personId);
          db.execute(
              """
              INSERT INTO routine_triggers (
                  id, routine_id, kind, enabled, schedule_cron, timezone, next_run_at,
                  event_type, event_channel_id, event_stage, webhook_secret_hash,
                  precheck_command, prompt_override, created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?14)""",
              id,
              routine.id(),
              kind.wire(),
              spec.enabled() ? 1 : 0,
              cron,
              zone.getId(),
              nextRunAt,
              eventType,
              eventChannelId,
              eventStage,
              secretHash,
              precheck,
              promptOverride,
              now);
          var inserted = loadTriggerInTx(id).orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(routine.channelId()), "routine", routine.id(), now);
          if (routine.threadId() != null) {
            RoutineDeskThread.announceChangedInTx(db, routine.threadId(), now);
          }
          return new Positioned<>(new CreatedTrigger(inserted, rawSecret), StreamLog.position(db));
        });
  }

  /** Updates an attached trigger belonging to a routine visible to {@code personId}. */
  public Positioned<RoutineTrigger> update(
      String personId,
      String routineIdOrSlug,
      String triggerId,
      UpdateTriggerSpec spec,
      boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    Strings.requireNonBlank(triggerId, "Trigger id");
    Objects.requireNonNull(spec, "spec");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
          var current =
              loadRoutineTriggerInTx(routine.id(), triggerId)
                  .orElseThrow(MessagingNotFoundException::trigger);
          var enabled = spec.enabled() != null ? spec.enabled() : current.enabled();
          var zone =
              RoutineSupport.validateZone(
                  spec.timezone() != null ? spec.timezone() : current.timezone());
          var cronInput =
              spec.scheduleCron() != null ? spec.scheduleCron() : current.scheduleCron();
          var cron = validateRuleCron(current.kind(), cronInput, zone);
          var eventType =
              validateEventType(
                  current.kind(),
                  spec.eventType() != null ? spec.eventType() : current.eventType());
          var eventStage =
              optionalEventStage(
                  current.kind(),
                  eventType,
                  spec.eventStage() != null ? spec.eventStage() : current.eventStage());
          var eventChannelId =
              spec.eventChannelId() != null
                  ? resolveEventChannelInTx(
                      current.kind(), spec.eventChannelId(), routine, personId)
                  : current.eventChannelId();
          var precheck =
              spec.precheckCommand() != null
                  ? RoutineSupport.optionalBoundedText(
                      spec.precheckCommand(), "precheck_command", RoutineSupport.MAX_PRECHECK_CHARS)
                  : current.precheckCommand();
          var promptOverride =
              spec.promptOverride() != null
                  ? RoutineSupport.optionalBoundedText(
                      spec.promptOverride(), "prompt_override", RoutineSupport.MAX_PROMPT_CHARS)
                  : current.promptOverride();
          var nextRunAt = computeTriggerNextRun(enabled, current.kind(), cron, zone, now);
          db.execute(
              """
              UPDATE routine_triggers
              SET enabled = ?2, schedule_cron = ?3, timezone = ?4, next_run_at = ?5,
                  event_type = ?6, event_channel_id = ?7, event_stage = ?8,
                  precheck_command = ?9, prompt_override = ?10, updated_at = ?11
              WHERE id = ?1""",
              current.id(),
              enabled ? 1 : 0,
              cron,
              zone.getId(),
              nextRunAt,
              eventType,
              eventChannelId,
              eventStage,
              precheck,
              promptOverride,
              now);
          var updated = loadTriggerInTx(current.id()).orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(routine.channelId()), "routine", routine.id(), now);
          if (routine.threadId() != null) {
            RoutineDeskThread.announceChangedInTx(db, routine.threadId(), now);
          }
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /** Deletes an attached trigger belonging to a routine visible to {@code personId}. */
  public long delete(String personId, String routineIdOrSlug, String triggerId, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    Strings.requireNonBlank(triggerId, "Trigger id");
    return db.transaction(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
          var current =
              loadRoutineTriggerInTx(routine.id(), triggerId)
                  .orElseThrow(MessagingNotFoundException::trigger);
          var now = clock.instant();
          db.execute("DELETE FROM routine_triggers WHERE id = ?1", current.id());
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(routine.channelId()), "routine", routine.id(), now);
          if (routine.threadId() != null) {
            RoutineDeskThread.announceChangedInTx(db, routine.threadId(), now);
          }
          return StreamLog.position(db);
        });
  }

  /**
   * Atomically claims up to {@code maxBatch} due scheduled triggers whose parent routine is enabled
   * and has no active run, advancing each trigger's {@code next_run_at}.
   */
  public List<ClaimedTriggerRun> claimDueScheduled(Instant now, int maxBatch) {
    Objects.requireNonNull(now, "now");
    var limit = Math.max(1, maxBatch);
    return db.transaction(
        () -> {
          RoutineSupport.reconcileStaleRunsInTx(db, now);
          var due =
              db.query(
                  "SELECT "
                      + TRIGGER_COLS
                      + " FROM routine_triggers t"
                      + " JOIN routines r ON r.id = t.routine_id"
                      + " WHERE t.enabled = 1 AND t.kind = 'schedule'"
                      + "   AND t.next_run_at IS NOT NULL AND t.next_run_at <= ?1"
                      + "   AND r.enabled = 1"
                      + "   AND NOT "
                      + ACTIVE_RUN_EXISTS
                      + " ORDER BY t.next_run_at ASC, t.id ASC LIMIT ?2",
                  RoutineTriggerStore::mapTrigger,
                  now,
                  limit);
          var companyPaused = DatabaseCatalog.isAgentsPaused(db);
          var claimed = new ArrayList<ClaimedTriggerRun>(due.size());
          for (var trigger : due) {
            var nextRun =
                CronSchedule.parse(trigger.scheduleCron(), ZoneId.of(trigger.timezone()))
                    .nextAfter(now);
            db.execute(
                "UPDATE routine_triggers SET next_run_at = ?2, updated_at = ?3 WHERE id = ?1",
                trigger.id(),
                nextRun,
                now);
            if (companyPaused || hasActiveRunInTx(trigger.routineId())) {
              RoutineDeskThread.announceRunUpdateInTx(db, trigger.routineId(), now);
              continue;
            }
            var routine = loadRoutineInTx(trigger.routineId()).orElse(null);
            if (routine == null
                || !routine.enabled()
                || RoutineSupport.checkDailyBudgetExceeded(db, routine, now).isPresent()) {
              RoutineDeskThread.announceRunUpdateInTx(db, trigger.routineId(), now);
              continue;
            }
            db.execute(
                "UPDATE routines SET last_run_at = ?2, updated_at = ?2 WHERE id = ?1",
                routine.id(),
                now);
            var run =
                RoutineSupport.insertRunInTx(db, routine.id(), "schedule:" + trigger.id(), now);
            RoutineDeskThread.announceRunUpdateInTx(db, routine.id(), now);
            var updatedTrigger = loadTriggerInTx(trigger.id()).orElse(trigger);
            claimed.add(new ClaimedTriggerRun(routine, run, updatedTrigger));
          }
          return List.copyOf(claimed);
        });
  }

  /**
   * Returns whether {@code triggerId} refers to an enabled webhook trigger on an enabled routine.
   */
  public boolean hasWebhookTrigger(String triggerId) {
    if (Strings.isBlank(triggerId)) {
      return false;
    }
    return db.read(
        () ->
            db.queryOne(
                    "SELECT 1 FROM routine_triggers t"
                        + " JOIN routines r ON r.id = t.routine_id"
                        + " WHERE t.id = ?1 AND t.kind = 'webhook' AND t.enabled = 1"
                        + "   AND t.webhook_secret_hash IS NOT NULL AND r.enabled = 1",
                    row -> 1,
                    triggerId)
                .isPresent());
  }

  /** Constant-time verification of a webhook trigger's {@code X-Sail-Webhook-Secret}. */
  public boolean verifyWebhookSecret(String triggerId, String providedSecret) {
    if (Strings.isBlank(triggerId) || Strings.isBlank(providedSecret)) {
      return false;
    }
    var storedHash =
        db.read(
            () ->
                db.queryOne(
                    "SELECT t.webhook_secret_hash FROM routine_triggers t"
                        + " JOIN routines r ON r.id = t.routine_id"
                        + " WHERE t.id = ?1 AND t.kind = 'webhook' AND t.enabled = 1"
                        + "   AND t.webhook_secret_hash IS NOT NULL AND r.enabled = 1",
                    row -> row.text(0),
                    triggerId));
    return storedHash.isPresent() && RoutineSupport.secretMatches(storedHash.get(), providedSecret);
  }

  /** Atomically claims a webhook trigger execution when both trigger and routine are enabled. */
  public Optional<ClaimedTriggerRun> claimWebhookTrigger(String triggerId, Instant now) {
    return claimSingleTrigger(
        triggerId, TriggerRuleKind.WEBHOOK, "webhook:" + triggerId, false, now);
  }

  /** Atomically claims an event trigger execution when both trigger and routine are enabled. */
  public Optional<ClaimedTriggerRun> claimEventTrigger(
      String triggerId, String eventSource, Instant now) {
    return claimSingleTrigger(triggerId, TriggerRuleKind.EVENT, eventSource, true, now);
  }

  /** Lists enabled event triggers matching {@code eventType} on {@code channelId}. */
  public List<MatchedEventTrigger> matchingEventTriggers(String eventType, String channelId) {
    if (Strings.isBlank(eventType) || Strings.isBlank(channelId)) {
      return List.of();
    }
    return db.read(
        () ->
            db.query(
                "SELECT "
                    + TRIGGER_COLS
                    + ", "
                    + ROUTINE_COLS
                    + " FROM routine_triggers t"
                    + " JOIN routines r ON r.id = t.routine_id"
                    + " JOIN channels c ON c.id = r.channel_id"
                    + " LEFT JOIN channels ec ON ec.id = t.event_channel_id"
                    + " WHERE t.enabled = 1 AND t.kind = 'event' AND t.event_type = ?1"
                    + "   AND COALESCE(t.event_channel_id, r.channel_id) = ?2"
                    + "   AND r.enabled = 1 AND c.agents_paused = 0 AND c.archived_at IS NULL"
                    + "   AND (SELECT agents_paused FROM catalog) = 0"
                    + "   AND (ec.id IS NULL OR (ec.agents_paused = 0 AND ec.archived_at IS NULL))"
                    + " ORDER BY t.created_at ASC, t.id ASC",
                row -> new MatchedEventTrigger(mapTrigger(row), RoutineSupport.mapRoutine(row, 15)),
                eventType,
                channelId));
  }

  /** Pair of an enabled event trigger and its parent routine. */
  public record MatchedEventTrigger(RoutineTrigger trigger, Routine routine) {}

  private Optional<ClaimedTriggerRun> claimSingleTrigger(
      String triggerId,
      TriggerRuleKind expectedKind,
      String triggerSource,
      boolean skipWhenDailyBudgetExceeded,
      Instant now) {
    Strings.requireNonBlank(triggerId, "Trigger id");
    Objects.requireNonNull(now, "now");
    return db.transaction(
        () -> {
          RoutineSupport.reconcileStaleRunsInTx(db, now);
          var trigger = loadTriggerInTx(triggerId).orElse(null);
          if (trigger == null || !trigger.enabled() || trigger.kind() != expectedKind) {
            return Optional.empty();
          }
          var routine = loadRoutineInTx(trigger.routineId()).orElse(null);
          if (routine == null || !routine.enabled() || hasActiveRunInTx(routine.id())) {
            return Optional.empty();
          }
          if (skipWhenDailyBudgetExceeded
              && RoutineSupport.checkDailyBudgetExceeded(db, routine, now).isPresent()) {
            return Optional.empty();
          }
          db.execute(
              "UPDATE routines SET last_run_at = ?2, updated_at = ?2 WHERE id = ?1",
              routine.id(),
              now);
          var run = RoutineSupport.insertRunInTx(db, routine.id(), triggerSource, now);
          RoutineDeskThread.announceRunUpdateInTx(db, routine.id(), now);
          return Optional.of(new ClaimedTriggerRun(routine, run, trigger));
        });
  }

  private String resolveEventChannelInTx(
      TriggerRuleKind kind, String rawChannelId, Routine routine, String personId) {
    if (kind != TriggerRuleKind.EVENT) {
      if (!Strings.isBlank(rawChannelId)) {
        throw new IllegalArgumentException("event_channel_id is only valid for event triggers.");
      }
      return null;
    }
    var target = Strings.isBlank(rawChannelId) ? routine.channelId() : rawChannelId.trim();
    MessagingLimits.requireChannelId(target);
    access.checkChannelMember(personId, target);
    var ownerInChannel =
        db.queryOne(
                """
                SELECT 1 FROM channel_members m
                JOIN fdes f ON f.id = m.member_id
                WHERE m.channel_id = ?1 AND m.member_id = ?2
                  AND m.left_at IS NULL AND f.status = 'active'""",
                row -> 1,
                target,
                routine.ownerId())
            .isPresent();
    if (!ownerInChannel) {
      throw new IllegalArgumentException(
          "Routine owner must be an active member of event_channel_id.");
    }
    return target;
  }

  private Optional<RoutineTrigger> loadTriggerInTx(String triggerId) {
    return db.queryOne(
        "SELECT " + TRIGGER_COLS + " FROM routine_triggers t WHERE t.id = ?1",
        RoutineTriggerStore::mapTrigger,
        triggerId);
  }

  private Optional<RoutineTrigger> loadRoutineTriggerInTx(String routineId, String triggerId) {
    return db.queryOne(
        "SELECT " + TRIGGER_COLS + " FROM routine_triggers t WHERE t.routine_id = ?1 AND t.id = ?2",
        RoutineTriggerStore::mapTrigger,
        routineId,
        triggerId);
  }

  private static String validateEventType(TriggerRuleKind kind, String rawEventType) {
    if (kind != TriggerRuleKind.EVENT) {
      if (!Strings.isBlank(rawEventType)) {
        throw new IllegalArgumentException("event_type is only valid for event triggers.");
      }
      return null;
    }
    var trimmed = Strings.requireNonBlank(rawEventType, "event_type").trim();
    if (!"thread.added".equals(trimmed) && !"task.changed".equals(trimmed)) {
      throw new IllegalArgumentException(
          "event_type must be \"thread.added\" or \"task.changed\".");
    }
    return trimmed;
  }

  private static String optionalEventStage(
      TriggerRuleKind kind, String eventType, String rawStage) {
    if (Strings.isBlank(rawStage)) {
      return null;
    }
    if (kind != TriggerRuleKind.EVENT || !"task.changed".equals(eventType)) {
      throw new IllegalArgumentException(
          "event_stage is only valid for event triggers on task.changed.");
    }
    return RoutineSupport.optionalBoundedText(
        rawStage, "event_stage", RoutineSupport.MAX_STAGE_CHARS);
  }

  private static String validateRuleCron(TriggerRuleKind kind, String rawCron, ZoneId zone) {
    if (kind != TriggerRuleKind.SCHEDULE) {
      return Strings.isBlank(rawCron) ? null : CronSchedule.parse(rawCron, zone).expression();
    }
    if (Strings.isBlank(rawCron)) {
      throw new IllegalArgumentException("schedule_cron is required for schedule triggers.");
    }
    return CronSchedule.parse(rawCron, zone).expression();
  }

  private static Instant computeTriggerNextRun(
      boolean enabled, TriggerRuleKind kind, String cron, ZoneId zone, Instant now) {
    if (!enabled || kind != TriggerRuleKind.SCHEDULE || cron == null) {
      return null;
    }
    return CronSchedule.parse(cron, zone).nextAfter(now);
  }

  static RoutineTrigger mapTrigger(Sqlite.Row row) {
    return new RoutineTrigger(
        row.text(0),
        row.text(1),
        TriggerRuleKind.of(row.text(2)).orElseThrow(),
        row.integer(3) != 0,
        row.text(4),
        row.text(5),
        row.isNull(6) ? null : row.instant(6),
        row.text(7),
        row.text(8),
        row.text(9),
        !row.isNull(10),
        row.text(11),
        row.text(12),
        row.instant(13),
        row.instant(14));
  }

  private Optional<Routine> loadRoutineInTx(String routineId) {
    return db.queryOne(
        "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
        RoutineSupport::mapRoutine,
        routineId);
  }

  private boolean hasActiveRunInTx(String routineId) {
    return db.queryOne(
            "SELECT 1 FROM routine_runs WHERE routine_id = ?1"
                + " AND status IN ('queued', 'running', 'waiting_approval') LIMIT 1",
            row -> 1,
            routineId)
        .isPresent();
  }
}
