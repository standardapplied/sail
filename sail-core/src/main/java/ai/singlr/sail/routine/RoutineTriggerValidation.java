/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedTrigger;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.RoutineDeskThread;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.time.ZoneId;
import java.util.Objects;

/**
 * Parses, pre-validates, and transactionally inserts {@link CreateTriggerSpec} for {@link
 * RoutineTriggerStore#create} and atomic {@link RoutineCreateValidation#createWithTrigger}.
 */
public final class RoutineTriggerValidation {

  private RoutineTriggerValidation() {}

  /** Normalized trigger fields produced by {@link #parseCreate} and {@link #validateCreate}. */
  public record ValidatedTriggerCreate(
      TriggerRuleKind kind,
      boolean enabled,
      String cron,
      ZoneId zone,
      String eventType,
      String eventChannelId,
      String eventStage,
      String precheckCommand,
      String promptOverride) {}

  /**
   * Validates {@code spec} for a trigger to be attached to a routine in {@code routineChannelId}
   * owned by {@code ownerId} without writing to the database, returning the normalized fields
   * (including the resolved {@code eventChannelId}) so host-side actions fail fast before
   * requesting Inbox approval.
   */
  public static ValidatedTriggerCreate validateCreate(
      RoutineTriggerStore triggers,
      String personId,
      String ownerId,
      String routineChannelId,
      CreateTriggerSpec spec) {
    Objects.requireNonNull(triggers, "triggers");
    MessagingLimits.requirePersonId(ownerId, "owner_id");
    MessagingLimits.requireChannelId(routineChannelId);
    var v = parseCreate(personId, spec);
    var resolvedChannel =
        triggers.db.read(
            () ->
                resolveEventChannelInTx(
                    triggers.db,
                    v.kind(),
                    v.eventChannelId(),
                    routineChannelId,
                    ownerId,
                    personId));
    return new ValidatedTriggerCreate(
        v.kind(),
        v.enabled(),
        v.cron(),
        v.zone(),
        v.eventType(),
        resolvedChannel,
        v.eventStage(),
        v.precheckCommand(),
        v.promptOverride());
  }

  static ValidatedTriggerCreate parseCreate(String personId, CreateTriggerSpec spec) {
    MessagingLimits.requirePersonId(personId, "Person id");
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
    return new ValidatedTriggerCreate(
        kind,
        spec.enabled(),
        cron,
        zone,
        eventType,
        spec.eventChannelId(),
        eventStage,
        precheck,
        promptOverride);
  }

  static CreatedTrigger insertInTx(
      Sqlite db, String personId, Routine routine, ValidatedTriggerCreate v, Instant now) {
    var rawSecret = v.kind() == TriggerRuleKind.WEBHOOK ? Secrets.mint("whsec") : null;
    var secretHash = RoutineSupport.hashSecret(rawSecret);
    var nextRunAt = computeTriggerNextRun(v.enabled(), v.kind(), v.cron(), v.zone(), now);
    var id = Ids.newId().toString();
    var eventChannelId =
        resolveEventChannelInTx(
            db, v.kind(), v.eventChannelId(), routine.channelId(), routine.ownerId(), personId);
    db.execute(
        """
        INSERT INTO routine_triggers (
            id, routine_id, kind, enabled, schedule_cron, timezone, next_run_at,
            event_type, event_channel_id, event_stage, webhook_secret_hash,
            precheck_command, prompt_override, created_at, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?14)""",
        id,
        routine.id(),
        v.kind().wire(),
        v.enabled() ? 1 : 0,
        v.cron(),
        v.zone().getId(),
        nextRunAt,
        v.eventType(),
        eventChannelId,
        v.eventStage(),
        secretHash,
        v.precheckCommand(),
        v.promptOverride(),
        now);
    var inserted =
        db.queryOne(
                "SELECT "
                    + RoutineTriggerStore.TRIGGER_COLS
                    + " FROM routine_triggers t WHERE t.id = ?1",
                RoutineTriggerStore::mapTrigger,
                id)
            .orElseThrow();
    StreamLog.foundationChanged(
        db, StreamLog.Audience.channel(routine.channelId()), "routine", routine.id(), now);
    if (routine.threadId() != null) {
      RoutineDeskThread.announceChangedInTx(db, routine.threadId(), now);
    }
    return new CreatedTrigger(inserted, rawSecret);
  }

  static String resolveEventChannelInTx(
      Sqlite db,
      TriggerRuleKind kind,
      String rawChannelId,
      String routineChannelId,
      String ownerId,
      String personId) {
    if (kind != TriggerRuleKind.EVENT) {
      if (!Strings.isBlank(rawChannelId)) {
        throw new IllegalArgumentException("event_channel_id is only valid for event triggers.");
      }
      return null;
    }
    var target = Strings.isBlank(rawChannelId) ? routineChannelId : rawChannelId.trim();
    MessagingLimits.requireChannelId(target);
    new MessagingAccess(db).checkChannelMember(personId, target);
    var ownerInChannel =
        db.queryOne(
                """
                SELECT 1 FROM channel_members m
                JOIN fdes f ON f.id = m.member_id
                WHERE m.channel_id = ?1 AND m.member_id = ?2
                  AND m.left_at IS NULL AND f.status = 'active'""",
                row -> 1,
                target,
                ownerId)
            .isPresent();
    if (!ownerInChannel) {
      throw new IllegalArgumentException(
          "Routine owner must be an active member of event_channel_id.");
    }
    return target;
  }

  static String validateEventType(TriggerRuleKind kind, String rawEventType) {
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

  static String optionalEventStage(TriggerRuleKind kind, String eventType, String rawStage) {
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

  static String validateRuleCron(TriggerRuleKind kind, String rawCron, ZoneId zone) {
    if (kind != TriggerRuleKind.SCHEDULE) {
      return Strings.isBlank(rawCron) ? null : CronSchedule.parse(rawCron, zone).expression();
    }
    if (Strings.isBlank(rawCron)) {
      throw new IllegalArgumentException("schedule_cron is required for schedule triggers.");
    }
    return CronSchedule.parse(rawCron, zone).expression();
  }

  static Instant computeTriggerNextRun(
      boolean enabled, TriggerRuleKind kind, String cron, ZoneId zone, Instant now) {
    if (!enabled || kind != TriggerRuleKind.SCHEDULE || cron == null) {
      return null;
    }
    return CronSchedule.parse(cron, zone).nextAfter(now);
  }
}
