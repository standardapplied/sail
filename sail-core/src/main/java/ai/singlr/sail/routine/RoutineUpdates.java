/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateSpec;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.PreconditionConflictException;
import ai.singlr.sail.store.RoutineDeskThread;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.Objects;

/**
 * Transactional update logic for {@link RoutineStore#update}, enforcing optimistic concurrency
 * ({@code expected_updated_at} / {@code If-Match}), monotonic {@code updated_at}, {@code
 * updated_by} attribution, and desk-thread synchronization.
 */
final class RoutineUpdates {

  private RoutineUpdates() {}

  static Positioned<Routine> update(
      Sqlite db,
      MessagingAccess access,
      InstantSource clock,
      String personId,
      String idOrSlug,
      UpdateSpec spec,
      boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Agent id");
    Objects.requireNonNull(spec, "spec");
    var now = clock.instant().truncatedTo(ChronoUnit.MILLIS);
    return db.transaction(
        () -> {
          var current =
              RoutineSupport.findVisibleInTx(db, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, current.ownerId(), isAdmin);
          if (spec.expectedUpdatedAt() != null
              && !current.updatedAt().equals(spec.expectedUpdatedAt())) {
            throw new PreconditionConflictException(
                "Agent '"
                    + current.slug()
                    + "' was updated at "
                    + current.updatedAt()
                    + " (expected "
                    + spec.expectedUpdatedAt()
                    + ").",
                null,
                current.updatedBy(),
                current.updatedByName(),
                current.updatedAt(),
                StreamLog.position(db));
          }
          var name =
              spec.name() != null
                  ? RoutineSupport.requireBoundedText(
                      spec.name(), "name", RoutineSupport.MAX_NAME_CHARS)
                  : current.name();
          var description =
              spec.description() != null
                  ? RoutineSupport.boundedOptional(
                      spec.description(), "description", RoutineSupport.MAX_DESCRIPTION_CHARS)
                  : current.description();
          var enabled = spec.enabled() != null ? spec.enabled() : current.enabled();
          var triggerKind = spec.triggerKind() != null ? spec.triggerKind() : current.triggerKind();
          if (triggerKind == TriggerKind.WEBHOOK && !current.hasWebhookSecret()) {
            throw FieldsRefused.of(
                "trigger_kind",
                "Cannot switch an existing agent to trigger_kind 'webhook'; create a new"
                    + " webhook agent to mint its secret.",
                "Add a webhook trigger instead, or create a new agent with trigger_kind"
                    + " 'webhook'.");
          }
          var timezone =
              RoutineSupport.validateZone(
                  spec.timezone() != null ? spec.timezone() : current.timezone());
          var cronInput =
              spec.scheduleCron() != null ? spec.scheduleCron() : current.scheduleCron();
          var scheduleCron = RoutineSupport.validateCron(triggerKind, cronInput, timezone);
          var channelId = spec.channelId() != null ? spec.channelId() : current.channelId();
          MessagingLimits.requireChannelId(channelId);
          if (!channelId.equals(current.channelId())) {
            access.checkChannelMember(personId, channelId);
          }
          var ownerId = spec.ownerId() != null ? spec.ownerId() : current.ownerId();
          if (Strings.isBlank(ownerId)) {
            ownerId = personId;
          }
          MessagingLimits.requirePersonId(ownerId, "owner_id");
          if (spec.ownerId() != null) {
            RoutineSupport.requireOwnerAssignment(personId, ownerId, isAdmin);
          }
          if (!isActiveMemberInTx(db, channelId, ownerId)) {
            throw FieldsRefused.of(
                "owner_id",
                "Agent owner must be an active member of the target channel.",
                "Choose an active member of the target channel as the owner.");
          }
          var agent =
              spec.agent() != null
                  ? Strings.requireNonBlank(spec.agent(), "agent").trim()
                  : current.agent();
          var prompt =
              spec.prompt() != null
                  ? RoutineSupport.requireBoundedText(
                      spec.prompt(), "prompt", RoutineSupport.MAX_PROMPT_CHARS)
                  : current.prompt();
          var threadMode = spec.threadMode() != null ? spec.threadMode() : current.threadMode();
          var budget = spec.budgetCents() != null ? spec.budgetCents() : current.budgetCents();
          RoutineSupport.requireNonNegative(budget, "budget_cents");
          var policy =
              spec.approvalPolicy() != null ? spec.approvalPolicy() : current.approvalPolicy();
          var precheckCommand =
              spec.precheckCommand() != null
                  ? RoutineSupport.optionalBoundedText(
                      spec.precheckCommand(), "precheck_command", RoutineSupport.MAX_PRECHECK_CHARS)
                  : current.precheckCommand();
          var silentOnNoop =
              spec.silentOnNoop() != null ? spec.silentOnNoop() : current.silentOnNoop();
          var runtimeKind = spec.runtimeKind() != null ? spec.runtimeKind() : current.runtimeKind();
          var model =
              spec.model() != null
                  ? RoutineSupport.optionalBoundedText(
                      spec.model(), "model", RoutineSupport.MAX_MODEL_CHARS)
                  : current.model();
          var cloakMode = spec.cloakMode() != null ? spec.cloakMode() : current.cloakMode();
          var instructionsMd =
              spec.instructionsMd() != null
                  ? RoutineSupport.optionalBoundedText(
                      spec.instructionsMd(),
                      "instructions_md",
                      RoutineSupport.MAX_INSTRUCTIONS_CHARS)
                  : current.instructionsMd();
          var dailyBudgetCents =
              spec.dailyBudgetCents() != null
                  ? spec.dailyBudgetCents()
                  : current.dailyBudgetCents();
          RoutineSupport.requireNonNegative(dailyBudgetCents, "daily_budget_cents");
          var reEnabled = enabled && !current.enabled();
          if (Objects.equals(name, current.name())
              && Objects.equals(description, current.description())
              && enabled == current.enabled()
              && triggerKind == current.triggerKind()
              && Objects.equals(scheduleCron, current.scheduleCron())
              && Objects.equals(timezone.getId(), current.timezone())
              && Objects.equals(channelId, current.channelId())
              && Objects.equals(ownerId, current.ownerId())
              && Objects.equals(agent, current.agent())
              && Objects.equals(prompt, current.prompt())
              && threadMode == current.threadMode()
              && budget == current.budgetCents()
              && policy == current.approvalPolicy()
              && Objects.equals(precheckCommand, current.precheckCommand())
              && silentOnNoop == current.silentOnNoop()
              && runtimeKind == current.runtimeKind()
              && Objects.equals(model, current.model())
              && cloakMode == current.cloakMode()
              && Objects.equals(instructionsMd, current.instructionsMd())
              && dailyBudgetCents == current.dailyBudgetCents()) {
            return new Positioned<>(current, StreamLog.position(db));
          }
          var writeAt = now.isAfter(current.updatedAt()) ? now : current.updatedAt().plusMillis(1);
          var nextRunAt =
              RoutineSupport.computeNextRun(enabled, triggerKind, scheduleCron, timezone, writeAt);
          var consecutiveFailures = reEnabled ? 0 : current.consecutiveFailures();
          var pausedReason = reEnabled ? null : current.pausedReason();
          var newlyPaused = !enabled && current.enabled();
          var pausedAt = reEnabled ? null : (newlyPaused ? writeAt : current.pausedAt());
          var pausedBy = reEnabled ? null : (newlyPaused ? personId : current.pausedBy());
          var nextThreadId = current.threadId();
          var detachedOldThreadId = (String) null;
          if (threadMode == ThreadMode.NEW_THREAD && current.threadId() != null) {
            detachedOldThreadId = current.threadId();
            nextThreadId = null;
          } else if (threadMode == ThreadMode.REUSE_THREAD
              && (current.threadId() == null || !channelId.equals(current.channelId()))) {
            detachedOldThreadId = current.threadId();
            nextThreadId =
                RoutineDeskThread.createInTx(
                    db, channelId, ownerId, agent, current.id(), current.slug(), name, writeAt);
          }

          db.execute(
              """
              UPDATE routines
              SET name = ?2, description = ?3, enabled = ?4, trigger_kind = ?5,
                  schedule_cron = ?6, timezone = ?7, channel_id = ?8, owner_id = ?9,
                  agent = ?10, prompt = ?11, thread_mode = ?12, thread_id = ?13,
                  budget_cents = ?14, approval_policy = ?15, next_run_at = ?16,
                  updated_by = ?17, updated_at = ?18,
                  precheck_command = ?19, silent_on_noop = ?20,
                  consecutive_failures = ?21, paused_reason = ?22,
                  runtime_kind = ?23, model = ?24, cloak_mode = ?25,
                  instructions_md = ?26, daily_budget_cents = ?27,
                  paused_at = ?28, paused_by = ?29
              WHERE id = ?1""",
              current.id(),
              name,
              description,
              enabled ? 1 : 0,
              triggerKind.wire(),
              scheduleCron,
              timezone.getId(),
              channelId,
              ownerId,
              agent,
              prompt,
              threadMode.wire(),
              nextThreadId,
              budget,
              policy.wire(),
              nextRunAt,
              personId,
              writeAt,
              precheckCommand,
              silentOnNoop ? 1 : 0,
              consecutiveFailures,
              pausedReason,
              runtimeKind.wire(),
              model,
              cloakMode.wire(),
              instructionsMd,
              dailyBudgetCents,
              pausedAt,
              pausedBy);
          var updated =
              db.queryOne(
                      "SELECT " + RoutineSupport.ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      current.id())
                  .orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId), "routine", updated.id(), writeAt);
          if (!channelId.equals(current.channelId())) {
            StreamLog.foundationChanged(
                db,
                StreamLog.Audience.channel(current.channelId()),
                "routine",
                updated.id(),
                writeAt);
          }
          if (reEnabled) {
            InboxStore.resolveAgentPausedInTx(db, updated.id(), writeAt);
          }
          if (detachedOldThreadId != null) {
            RoutineDeskThread.announceChangedInTx(db, detachedOldThreadId, writeAt);
          }
          if (updated.threadId() != null && updated.threadId().equals(current.threadId())) {
            if (!Objects.equals(name, current.name())
                || !Objects.equals(ownerId, current.ownerId())) {
              RoutineDeskThread.syncMetadataInTx(db, updated.threadId(), name, ownerId, writeAt);
            } else if (updated.enabled() != current.enabled()
                || !Objects.equals(updated.nextRunAt(), current.nextRunAt())
                || updated.triggerKind() != current.triggerKind()) {
              RoutineDeskThread.announceChangedInTx(db, updated.threadId(), writeAt);
            }
          }
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  private static boolean isActiveMemberInTx(Sqlite db, String channelId, String personId) {
    return db.queryOne(
            """
            SELECT 1 FROM channel_members m
            JOIN fdes f ON f.id = m.member_id
            WHERE m.channel_id = ?1 AND m.member_id = ?2
              AND m.left_at IS NULL AND f.status = 'active'""",
            row -> 1,
            channelId,
            personId)
        .isPresent();
  }
}
