/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.SlugSuggestions;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CloakMode;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedRoutine;
import ai.singlr.sail.routine.RoutineTypes.CreatedTrigger;
import ai.singlr.sail.routine.RoutineTypes.RuntimeKind;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RoutineDeskThread;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.time.ZoneId;
import java.util.Objects;

/**
 * Parses, pre-validates, and transactionally inserts {@link CreateSpec} (and optional attached
 * {@link CreateTriggerSpec}) for {@link RoutineStore#create} and host-side actions such as
 * conversational company agent creation.
 */
public final class RoutineCreateValidation {

  private RoutineCreateValidation() {}

  /** Normalized routine creation fields produced by {@link #parseCreate}. */
  public record ValidatedCreate(
      String slug,
      String name,
      String description,
      boolean enabled,
      TriggerKind triggerKind,
      String scheduleCron,
      ZoneId timezone,
      String channelId,
      String ownerId,
      String agent,
      String prompt,
      ThreadMode threadMode,
      ApprovalPolicy policy,
      long budgetCents,
      String precheckCommand,
      boolean silentOnNoop,
      RuntimeKind runtimeKind,
      String model,
      CloakMode cloakMode,
      String instructionsMd,
      long dailyBudgetCents,
      String clientId) {}

  /** Atomic creation result containing the created routine and optional attached trigger. */
  public record CreatedRoutineWithTrigger(CreatedRoutine routine, CreatedTrigger trigger) {}

  /**
   * Validates {@code spec} for creation by {@code personId} without writing to the database
   * (including channel membership, owner assignment, and slug availability), returning the
   * normalized fields so host-side actions can fail fast and canonicalize before requesting human
   * Inbox approval.
   */
  public static ValidatedCreate validateCreate(
      RoutineStore routines, String personId, CreateSpec spec, boolean isAdmin) {
    Objects.requireNonNull(routines, "routines");
    var v = parseCreate(personId, spec, isAdmin);
    var db = routines.db;
    db.read(
        () -> {
          checkRoutinePrerequisitesInTx(db, personId, v);
          return null;
        });
    return v;
  }

  /**
   * Atomically creates a routine (and optional desk thread) plus an optional attached trigger in a
   * single SQLite transaction, rolling back cleanly with zero orphaned threads or stream events if
   * any step fails.
   */
  public static Positioned<CreatedRoutineWithTrigger> createWithTrigger(
      RoutineStore routines,
      RoutineTriggerStore triggers,
      String personId,
      CreateSpec routineSpec,
      CreateTriggerSpec triggerSpec,
      boolean isAdmin) {
    Objects.requireNonNull(routines, "routines");
    var v = parseCreate(personId, routineSpec, isAdmin);
    RoutineTriggerValidation.ValidatedTriggerCreate vt = null;
    if (triggerSpec != null) {
      Objects.requireNonNull(triggers, "triggers");
      vt = RoutineTriggerValidation.parseCreate(personId, triggerSpec);
    }
    var validatedTrigger = vt;
    var now = routines.clock.instant();
    return routines.db.transaction(
        () -> {
          var createdRoutine = insertRoutineInTx(routines.db, personId, v, now);
          CreatedTrigger createdTrigger = null;
          if (validatedTrigger != null) {
            createdTrigger =
                RoutineTriggerValidation.insertInTx(
                    routines.db, personId, createdRoutine.routine(), validatedTrigger, now);
          }
          return new Positioned<>(
              new CreatedRoutineWithTrigger(createdRoutine, createdTrigger),
              StreamLog.position(routines.db));
        });
  }

  static CreatedRoutine insertRoutineInTx(
      Sqlite db, String personId, ValidatedCreate v, Instant now) {
    if (v.clientId() != null) {
      var existing =
          db.queryOne(
              "SELECT "
                  + RoutineSupport.ROUTINE_COLS
                  + " FROM routines r WHERE r.created_by = ?1 AND r.client_id = ?2",
              RoutineSupport::mapRoutine,
              personId,
              v.clientId());
      if (existing.isPresent()) {
        new MessagingAccess(db).checkChannelMember(personId, existing.get().channelId());
        if (!matchesCreate(existing.get(), v)) {
          throw new MessagingConflictException(
              "Client id '" + v.clientId() + "' was already used for another agent.",
              "client_id",
              "Use a new client_id to create a different agent.");
        }
        return new CreatedRoutine(existing.get(), null, false);
      }
    }
    checkRoutinePrerequisitesInTx(db, personId, v);
    var nextRunAt =
        RoutineSupport.computeNextRun(
            v.enabled(), v.triggerKind(), v.scheduleCron(), v.timezone(), now);
    var rawSecret = RoutineSupport.mintWebhookSecret(v.triggerKind());
    var secretHash = RoutineSupport.hashSecret(rawSecret);
    var id = Ids.newId().toString();
    var deskThreadId =
        v.threadMode() == ThreadMode.REUSE_THREAD
            ? RoutineDeskThread.createInTx(
                db, v.channelId(), v.ownerId(), v.agent(), id, v.slug(), v.name(), now)
            : null;
    var pausedAt = v.enabled() ? null : now;
    var pausedBy = v.enabled() ? null : personId;
    db.execute(
        """
        INSERT INTO routines (
            id, slug, name, description, enabled, trigger_kind, schedule_cron, timezone,
            webhook_secret_hash, channel_id, owner_id, agent, prompt, thread_mode,
            thread_id, budget_cents, approval_policy, next_run_at, last_run_at,
            created_by, updated_by, created_at, updated_at, precheck_command, silent_on_noop,
            runtime_kind, model, cloak_mode, instructions_md, daily_budget_cents,
            paused_at, paused_by, client_id)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15,
                ?16, ?17, ?18, NULL, ?19, ?19, ?20, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?27,
                ?28, ?29, ?30)""",
        id,
        v.slug(),
        v.name(),
        v.description(),
        v.enabled() ? 1 : 0,
        v.triggerKind().wire(),
        v.scheduleCron(),
        v.timezone().getId(),
        secretHash,
        v.channelId(),
        v.ownerId(),
        v.agent(),
        v.prompt(),
        v.threadMode().wire(),
        deskThreadId,
        v.budgetCents(),
        v.policy().wire(),
        nextRunAt,
        personId,
        now,
        v.precheckCommand(),
        v.silentOnNoop() ? 1 : 0,
        v.runtimeKind().wire(),
        v.model(),
        v.cloakMode().wire(),
        v.instructionsMd(),
        v.dailyBudgetCents(),
        pausedAt,
        pausedBy,
        v.clientId());
    var inserted =
        db.queryOne(
                "SELECT " + RoutineSupport.ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                RoutineSupport::mapRoutine,
                id)
            .orElseThrow();
    StreamLog.foundationChanged(
        db, StreamLog.Audience.channel(inserted.channelId()), "routine", inserted.id(), now);
    return new CreatedRoutine(inserted, rawSecret, true);
  }

  private static boolean matchesCreate(RoutineTypes.Routine existing, ValidatedCreate v) {
    return Objects.equals(existing.slug(), v.slug())
        && Objects.equals(existing.name(), v.name())
        && Objects.equals(existing.description(), v.description())
        && existing.enabled() == v.enabled()
        && existing.triggerKind() == v.triggerKind()
        && Objects.equals(existing.scheduleCron(), v.scheduleCron())
        && Objects.equals(existing.timezone(), v.timezone().getId())
        && Objects.equals(existing.channelId(), v.channelId())
        && Objects.equals(existing.ownerId(), v.ownerId())
        && Objects.equals(existing.agent(), v.agent())
        && Objects.equals(existing.prompt(), v.prompt())
        && existing.threadMode() == v.threadMode()
        && existing.budgetCents() == v.budgetCents()
        && existing.approvalPolicy() == v.policy()
        && Objects.equals(existing.precheckCommand(), v.precheckCommand())
        && existing.silentOnNoop() == v.silentOnNoop()
        && existing.runtimeKind() == v.runtimeKind()
        && Objects.equals(existing.model(), v.model())
        && existing.cloakMode() == v.cloakMode()
        && Objects.equals(existing.instructionsMd(), v.instructionsMd())
        && existing.dailyBudgetCents() == v.dailyBudgetCents();
  }

  private static void checkRoutinePrerequisitesInTx(Sqlite db, String personId, ValidatedCreate v) {
    new MessagingAccess(db).checkChannelMember(personId, v.channelId());
    if (db.queryOne(
            "SELECT 1 FROM channel_members"
                + " WHERE channel_id = ?1 AND member_id = ?2 AND left_at IS NULL",
            row -> 1,
            v.channelId(),
            v.ownerId())
        .isEmpty()) {
      throw FieldsRefused.of(
          "owner_id",
          "Agent owner must be an active member of the target channel.",
          "Choose an active member of the target channel as the owner.");
    }
    if (slugExistsInTx(db, v.slug())) {
      throw new MessagingConflictException(
          "Agent slug '" + v.slug() + "' already exists.",
          "slug",
          SlugSuggestions.tryFree(
              v.slug(), StageSkill.MAX_NAME_LENGTH, candidate -> slugExistsInTx(db, candidate)));
    }
  }

  private static boolean slugExistsInTx(Sqlite db, String slug) {
    return db.queryOne("SELECT 1 FROM routines WHERE slug = ?1", row -> 1, slug).isPresent();
  }

  static ValidatedCreate parseCreate(String personId, CreateSpec spec, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(spec, "spec");
    var slug = RoutineSupport.requireSlug(spec.slug());
    var name =
        RoutineSupport.requireBoundedText(spec.name(), "name", RoutineSupport.MAX_NAME_CHARS);
    var description =
        RoutineSupport.boundedOptional(
            spec.description(), "description", RoutineSupport.MAX_DESCRIPTION_CHARS);
    var triggerKind = Objects.requireNonNull(spec.triggerKind(), "trigger_kind");
    var timezone = RoutineSupport.validateZone(spec.timezone());
    var scheduleCron = RoutineSupport.validateCron(triggerKind, spec.scheduleCron(), timezone);
    var agent = Strings.requireNonBlank(spec.agent(), "agent").trim();
    var prompt =
        RoutineSupport.requireBoundedText(spec.prompt(), "prompt", RoutineSupport.MAX_PROMPT_CHARS);
    var threadMode =
        Objects.requireNonNullElse(spec.threadMode(), ThreadMode.defaultFor(triggerKind));
    var policy = Objects.requireNonNullElse(spec.approvalPolicy(), ApprovalPolicy.ASK_OUTBOUND);
    RoutineSupport.requireNonNegative(spec.budgetCents(), "budget_cents");
    var precheckCommand =
        RoutineSupport.optionalBoundedText(
            spec.precheckCommand(), "precheck_command", RoutineSupport.MAX_PRECHECK_CHARS);
    var silentOnNoop = spec.silentOnNoop() == null || spec.silentOnNoop();
    var runtimeKind = Objects.requireNonNullElse(spec.runtimeKind(), RuntimeKind.HARNESS);
    var model =
        RoutineSupport.optionalBoundedText(spec.model(), "model", RoutineSupport.MAX_MODEL_CHARS);
    var cloakMode = Objects.requireNonNullElse(spec.cloakMode(), CloakMode.INHERIT);
    var instructionsMd =
        RoutineSupport.optionalBoundedText(
            spec.instructionsMd(), "instructions_md", RoutineSupport.MAX_INSTRUCTIONS_CHARS);
    var dailyBudgetCents = spec.dailyBudgetCents() == null ? 0L : spec.dailyBudgetCents();
    RoutineSupport.requireNonNegative(dailyBudgetCents, "daily_budget_cents");
    var ownerId = Strings.isBlank(spec.ownerId()) ? personId : spec.ownerId();
    MessagingLimits.requirePersonId(ownerId, "owner_id");
    RoutineSupport.requireOwnerAssignment(personId, ownerId, isAdmin);
    MessagingLimits.requireChannelId(spec.channelId());
    var clientId =
        Strings.isBlank(spec.clientId()) ? null : MessagingLimits.requireClientId(spec.clientId());
    return new ValidatedCreate(
        slug,
        name,
        description,
        spec.enabled(),
        triggerKind,
        scheduleCron,
        timezone,
        spec.channelId(),
        ownerId,
        agent,
        prompt,
        threadMode,
        policy,
        spec.budgetCents(),
        precheckCommand,
        silentOnNoop,
        runtimeKind,
        model,
        cloakMode,
        instructionsMd,
        dailyBudgetCents,
        clientId);
  }
}
