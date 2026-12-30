/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedTrigger;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingConflictException;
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
      String promptOverride,
      String clientId) {}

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
        v.promptOverride(),
        v.clientId());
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
    var clientId =
        Strings.isBlank(spec.clientId()) ? null : MessagingLimits.requireClientId(spec.clientId());
    return new ValidatedTriggerCreate(
        kind,
        spec.enabled(),
        cron,
        zone,
        eventType,
        spec.eventChannelId(),
        eventStage,
        precheck,
        promptOverride,
        clientId);
  }

  static CreatedTrigger insertInTx(
      Sqlite db, String personId, Routine routine, ValidatedTriggerCreate v, Instant now) {
    var eventChannelId =
        resolveEventChannelInTx(
            db, v.kind(), v.eventChannelId(), routine.channelId(), routine.ownerId(), personId);
    if (v.clientId() != null) {
      var existing =
          db.queryOne(
              "SELECT "
                  + RoutineTriggerStore.TRIGGER_COLS
                  + " FROM routine_triggers t WHERE t.routine_id = ?1 AND t.client_id = ?2",
              RoutineTriggerStore::mapTrigger,
              routine.id(),
              v.clientId());
      if (existing.isPresent()) {
        if (!matchesTriggerCreate(existing.get(), v, eventChannelId)) {
          throw new MessagingConflictException(
              "Client id '" + v.clientId() + "' was already used for another trigger.",
              "client_id",
              "Use a new client_id to create a different trigger.");
        }
        return new CreatedTrigger(existing.get(), null, false);
      }
    }
    var rawSecret = v.kind() == TriggerRuleKind.WEBHOOK ? Secrets.mint("whsec") : null;
    var secretHash = RoutineSupport.hashSecret(rawSecret);
    var nextRunAt = computeTriggerNextRun(v.enabled(), v.kind(), v.cron(), v.zone(), now);
    var id = Ids.newId().toString();
    db.execute(
        """
        INSERT INTO routine_triggers (
            id, routine_id, kind, enabled, schedule_cron, timezone, next_run_at,
            event_type, event_channel_id, event_stage, webhook_secret_hash,
            precheck_command, prompt_override, created_at, updated_at, client_id)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?14, ?15)""",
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
        now,
        v.clientId());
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
    return new CreatedTrigger(inserted, rawSecret, true);
  }

  private static boolean matchesTriggerCreate(
      RoutineTypes.RoutineTrigger existing, ValidatedTriggerCreate v, String eventChannelId) {
    return existing.kind() == v.kind()
        && existing.enabled() == v.enabled()
        && Objects.equals(existing.scheduleCron(), v.cron())
        && Objects.equals(existing.timezone(), v.zone().getId())
        && Objects.equals(existing.eventType(), v.eventType())
        && Objects.equals(existing.eventChannelId(), eventChannelId)
        && Objects.equals(existing.eventStage(), v.eventStage())
        && Objects.equals(existing.precheckCommand(), v.precheckCommand())
        && Objects.equals(existing.promptOverride(), v.promptOverride());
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
        throw FieldsRefused.of(
            "event_channel_id",
            "event_channel_id is only valid for event triggers.",
            "Remove event_channel_id or set kind to 'event'.");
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
      throw FieldsRefused.of(
          "event_channel_id",
          "Agent owner must be an active member of event_channel_id.",
          "Choose a channel where the agent's owner is an active member.");
    }
    return target;
  }

  static String validateEventType(TriggerRuleKind kind, String rawEventType) {
    if (kind != TriggerRuleKind.EVENT) {
      if (!Strings.isBlank(rawEventType)) {
        throw FieldsRefused.of(
            "event_type",
            "event_type is only valid for event triggers.",
            "Remove event_type or set kind to 'event'.");
      }
      return null;
    }
    var trimmed =
        FieldsRefused.naming(
                "event_type",
                "Choose 'thread.added' or 'task.changed'.",
                () -> Strings.requireNonBlank(rawEventType, "event_type"))
            .trim();
    if (!"thread.added".equals(trimmed) && !"task.changed".equals(trimmed)) {
      throw FieldsRefused.of(
          "event_type",
          "event_type must be \"thread.added\" or \"task.changed\".",
          "Choose 'thread.added' or 'task.changed'.");
    }
    return trimmed;
  }

  static String optionalEventStage(TriggerRuleKind kind, String eventType, String rawStage) {
    if (Strings.isBlank(rawStage)) {
      return null;
    }
    if (kind != TriggerRuleKind.EVENT || !"task.changed".equals(eventType)) {
      throw FieldsRefused.of(
          "event_stage",
          "event_stage is only valid for event triggers on task.changed.",
          "Set event_stage only when event_type is 'task.changed'.");
    }
    return RoutineSupport.optionalBoundedText(
        rawStage, "event_stage", RoutineSupport.MAX_STAGE_CHARS);
  }

  static String validateRuleCron(TriggerRuleKind kind, String rawCron, ZoneId zone) {
    if (kind != TriggerRuleKind.SCHEDULE) {
      return Strings.isBlank(rawCron)
          ? null
          : FieldsRefused.naming(
              "schedule_cron",
              RoutineSupport.CRON_REMEDY,
              () -> CronSchedule.parse(rawCron, zone).expression());
    }
    if (Strings.isBlank(rawCron)) {
      throw FieldsRefused.of(
          "schedule_cron",
          "schedule_cron is required for schedule triggers.",
          RoutineSupport.CRON_REMEDY);
    }
    return FieldsRefused.naming(
        "schedule_cron",
        RoutineSupport.CRON_REMEDY,
        () -> CronSchedule.parse(rawCron, zone).expression());
  }

  static Instant computeTriggerNextRun(
      boolean enabled, TriggerRuleKind kind, String cron, ZoneId zone, Instant now) {
    if (!enabled || kind != TriggerRuleKind.SCHEDULE || cron == null) {
      return null;
    }
    return CronSchedule.parse(cron, zone).nextAfter(now);
  }
}
