/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.ActiveRun;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.ClaimedRun;
import ai.singlr.sail.routine.RoutineTypes.CloakMode;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.CreatedRoutine;
import ai.singlr.sail.routine.RoutineTypes.HardFailureResult;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.RuntimeKind;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateSpec;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingConflictException;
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
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent store for company routines and their execution history, enforcing channel membership
 * visibility, single-flight concurrency per routine, and constant-time webhook secret verification.
 */
public final class RoutineStore {

  /** Default consecutive hard failure count before a routine is auto-paused. */
  public static final int DEFAULT_AUTO_PAUSE_THRESHOLD = 3;

  private static final String ROUTINE_COLS = RoutineSupport.ROUTINE_COLS;

  static final String RUN_COLS =
      """
      id, routine_id, trigger_source, thread_id, status, cost_cents, summary, error,
      started_at, ended_at, billing_source""";

  private static final String ACTIVE_RUN_EXISTS =
      "EXISTS (SELECT 1 FROM routine_runs rr WHERE rr.routine_id = r.id"
          + " AND rr.status IN ('queued', 'running', 'waiting_approval'))";

  final Sqlite db;
  private final MessagingAccess access;
  private final InstantSource clock;

  public RoutineStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.access = new MessagingAccess(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Lists all routines in channels where {@code personId} is an active member alongside the stream
   * cursor of the same read snapshot.
   */
  public Positioned<List<Routine>> listForPerson(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + ROUTINE_COLS
                      + " FROM routines r"
                      + " JOIN channel_members m"
                      + "   ON m.channel_id = r.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
                      + " ORDER BY r.name ASC, r.id ASC",
                  RoutineSupport::mapRoutine,
                  personId);
          return new Positioned<>(list, position);
        });
  }

  /** Finds a routine by id or slug if {@code personId} is an active member of its channel. */
  public Optional<Routine> findForPerson(String personId, String idOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    return db.read(() -> RoutineSupport.findVisibleInTx(db, personId, idOrSlug));
  }

  /** Host-internal lookup of a routine by id without person-specific channel filtering. */
  public Optional<Routine> findById(String routineId) {
    Strings.requireNonBlank(routineId, "Routine id");
    return db.read(
        () ->
            db.queryOne(
                "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                RoutineSupport::mapRoutine,
                routineId));
  }

  /** Returns whether {@code id} is an enabled webhook routine with a stored secret hash. */
  public boolean hasWebhookRoutine(String id) {
    if (Strings.isBlank(id)) {
      return false;
    }
    return db.read(
        () ->
            db.queryOne(
                    "SELECT 1 FROM routines"
                        + " WHERE id = ?1 AND enabled = 1 AND trigger_kind = 'webhook'"
                        + "   AND webhook_secret_hash IS NOT NULL",
                    row -> 1,
                    id)
                .isPresent());
  }

  /** Looks up a single routine run by id (for refreshing status after synchronous dispatch). */
  public Optional<RoutineRun> findRunById(String runId) {
    Strings.requireNonBlank(runId, "Run id");
    return db.read(
        () ->
            db.queryOne(
                "SELECT " + RUN_COLS + " FROM routine_runs WHERE id = ?1",
                RoutineSupport::mapRun,
                runId));
  }

  /**
   * Creates a new routine alongside the stream cursor of the same write transaction; non-admins may
   * only set {@code owner_id} to themselves. Mints a one-time webhook secret when {@code
   * triggerKind == WEBHOOK}.
   */
  public Positioned<CreatedRoutine> create(String personId, CreateSpec spec, boolean isAdmin) {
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
    var threadMode = Objects.requireNonNullElse(spec.threadMode(), ThreadMode.NEW_THREAD);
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

    var now = clock.instant();
    var nextRunAt =
        RoutineSupport.computeNextRun(spec.enabled(), triggerKind, scheduleCron, timezone, now);
    var rawSecret = RoutineSupport.mintWebhookSecret(triggerKind);
    var secretHash = RoutineSupport.hashSecret(rawSecret);
    var id = Ids.newId().toString();

    return db.transaction(
        () -> {
          access.checkChannelMember(personId, spec.channelId());
          if (!isActiveMemberInTx(spec.channelId(), ownerId)) {
            throw new IllegalArgumentException(
                "Routine owner must be an active member of the target channel.");
          }
          if (db.queryOne("SELECT 1 FROM routines WHERE slug = ?1", row -> 1, slug).isPresent()) {
            throw new MessagingConflictException("Routine slug '" + slug + "' already exists.");
          }
          var deskThreadId =
              threadMode == ThreadMode.REUSE_THREAD
                  ? RoutineDeskThread.createInTx(
                      db, spec.channelId(), ownerId, agent, id, slug, name, now)
                  : null;
          var pausedAt = spec.enabled() ? null : now;
          var pausedBy = spec.enabled() ? null : personId;
          db.execute(
              """
              INSERT INTO routines (
                  id, slug, name, description, enabled, trigger_kind, schedule_cron, timezone,
                  webhook_secret_hash, channel_id, owner_id, agent, prompt, thread_mode,
                  thread_id, budget_cents, approval_policy, next_run_at, last_run_at,
                  created_by, created_at, updated_at, precheck_command, silent_on_noop,
                  runtime_kind, model, cloak_mode, instructions_md, daily_budget_cents,
                  paused_at, paused_by)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15,
                      ?16, ?17, ?18, NULL, ?19, ?20, ?20, ?21, ?22, ?23, ?24, ?25, ?26, ?27,
                      ?28, ?29)""",
              id,
              slug,
              name,
              description,
              spec.enabled() ? 1 : 0,
              triggerKind.wire(),
              scheduleCron,
              timezone.getId(),
              secretHash,
              spec.channelId(),
              ownerId,
              agent,
              prompt,
              threadMode.wire(),
              deskThreadId,
              spec.budgetCents(),
              policy.wire(),
              nextRunAt,
              personId,
              now,
              precheckCommand,
              silentOnNoop ? 1 : 0,
              runtimeKind.wire(),
              model,
              cloakMode.wire(),
              instructionsMd,
              dailyBudgetCents,
              pausedAt,
              pausedBy);
          var inserted =
              db.queryOne(
                      "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      id)
                  .orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(inserted.channelId()), "routine", inserted.id(), now);
          return new Positioned<>(new CreatedRoutine(inserted, rawSecret), StreamLog.position(db));
        });
  }

  /**
   * Updates an existing routine visible to {@code personId} alongside the stream cursor of the same
   * write transaction; requires ownership or admin privilege, forbids non-admins from reassigning
   * {@code owner_id}, and refuses switching non-webhook routines to {@code webhook}.
   */
  public Positioned<Routine> update(
      String personId, String idOrSlug, UpdateSpec spec, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    Objects.requireNonNull(spec, "spec");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var current =
              RoutineSupport.findVisibleInTx(db, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, current.ownerId(), isAdmin);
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
            throw new IllegalArgumentException(
                "Cannot switch an existing routine to trigger_kind 'webhook'; create a new"
                    + " webhook routine to mint its secret.");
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
          if (!isActiveMemberInTx(channelId, ownerId)) {
            throw new IllegalArgumentException(
                "Routine owner must be an active member of the target channel.");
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
          var nextRunAt =
              RoutineSupport.computeNextRun(enabled, triggerKind, scheduleCron, timezone, now);
          var consecutiveFailures = reEnabled ? 0 : current.consecutiveFailures();
          var pausedReason = reEnabled ? null : current.pausedReason();
          var newlyPaused = !enabled && current.enabled();
          var pausedAt = reEnabled ? null : (newlyPaused ? now : current.pausedAt());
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
                    db, channelId, ownerId, agent, current.id(), current.slug(), name, now);
          }

          db.execute(
              """
              UPDATE routines
              SET name = ?2, description = ?3, enabled = ?4, trigger_kind = ?5,
                  schedule_cron = ?6, timezone = ?7, channel_id = ?8, owner_id = ?9,
                  agent = ?10, prompt = ?11, thread_mode = ?12, thread_id = ?13,
                  budget_cents = ?14, approval_policy = ?15, next_run_at = ?16, updated_at = ?17,
                  precheck_command = ?18, silent_on_noop = ?19,
                  consecutive_failures = ?20, paused_reason = ?21,
                  runtime_kind = ?22, model = ?23, cloak_mode = ?24,
                  instructions_md = ?25, daily_budget_cents = ?26,
                  paused_at = ?27, paused_by = ?28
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
              now,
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
                      "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      current.id())
                  .orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId), "routine", updated.id(), now);
          if (!channelId.equals(current.channelId())) {
            StreamLog.foundationChanged(
                db, StreamLog.Audience.channel(current.channelId()), "routine", updated.id(), now);
          }
          if (reEnabled) {
            InboxStore.resolveAgentPausedInTx(db, updated.id(), now);
          }
          if (detachedOldThreadId != null) {
            RoutineDeskThread.announceChangedInTx(db, detachedOldThreadId, now);
          }
          if (updated.threadId() != null && updated.threadId().equals(current.threadId())) {
            if (!Objects.equals(name, current.name())
                || !Objects.equals(ownerId, current.ownerId())) {
              RoutineDeskThread.syncMetadataInTx(db, updated.threadId(), name, ownerId, now);
            } else if (updated.enabled() != current.enabled()
                || !Objects.equals(updated.nextRunAt(), current.nextRunAt())
                || updated.triggerKind() != current.triggerKind()) {
              RoutineDeskThread.announceChangedInTx(db, updated.threadId(), now);
            }
          }
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /**
   * Deletes a routine visible to {@code personId} and returns the stream cursor of the same write
   * transaction; requires ownership or admin privilege.
   */
  public long delete(String personId, String idOrSlug, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    return db.transaction(
        () -> {
          var current =
              RoutineSupport.findVisibleInTx(db, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, current.ownerId(), isAdmin);
          var now = clock.instant();
          InboxStore.resolveAgentPausedInTx(db, current.id(), now);
          var detachedThreads = RoutineDeskThread.detachDeletedRoutineInTx(db, current.id(), now);
          db.execute("DELETE FROM routines WHERE id = ?1", current.id());
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(current.channelId()), "routine", current.id(), now);
          if (current.threadId() != null && !detachedThreads.contains(current.threadId())) {
            RoutineDeskThread.announceChangedInTx(db, current.threadId(), now);
          }
          return StreamLog.position(db);
        });
  }

  /**
   * Atomically claims a visible routine for a manual trigger; requires ownership or admin
   * privilege. Returns empty when another run is already active.
   */
  public Optional<ClaimedRun> claimManual(
      String personId, String idOrSlug, boolean isAdmin, Instant now) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    Objects.requireNonNull(now, "now");
    var routine =
        findForPerson(personId, idOrSlug).orElseThrow(MessagingNotFoundException::routine);
    RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
    return claimTriggered(routine.id(), "manual:" + personId, false, now);
  }

  /** Lists recent runs of a routine visible to {@code personId}. */
  public List<RoutineRun> listRunsForPerson(String personId, String idOrSlug, int limit) {
    return RoutineSummaries.listRunsPageForPerson(db, personId, idOrSlug, null, limit)
        .value()
        .runs();
  }

  /** Constant-time verification of {@code providedSecret} against the routine's stored SHA-256. */
  public boolean verifyWebhookSecret(String routineId, String providedSecret) {
    if (Strings.isBlank(routineId) || Strings.isBlank(providedSecret)) {
      return false;
    }
    var storedHash =
        db.read(
            () ->
                db.queryOne(
                    "SELECT webhook_secret_hash FROM routines"
                        + " WHERE id = ?1 AND enabled = 1 AND trigger_kind = 'webhook'"
                        + "   AND webhook_secret_hash IS NOT NULL",
                    row -> row.text(0),
                    routineId));
    if (storedHash.isEmpty()) {
      return false;
    }
    return RoutineSupport.secretMatches(storedHash.get(), providedSecret);
  }

  /**
   * Atomically claims up to {@code maxBatch} due scheduled routines with no active run, advancing
   * each routine's {@code next_run_at} and inserting a {@code running} row in {@code routine_runs}.
   */
  public List<ClaimedRun> claimDue(Instant now, int maxBatch) {
    Objects.requireNonNull(now, "now");
    var limit = Math.max(1, maxBatch);
    return db.transaction(
        () -> {
          RoutineSupport.reconcileStaleRunsInTx(db, now);
          var due =
              db.query(
                  "SELECT "
                      + ROUTINE_COLS
                      + " FROM routines r"
                      + " WHERE r.enabled = 1 AND r.trigger_kind = 'schedule'"
                      + "   AND r.next_run_at IS NOT NULL AND r.next_run_at <= ?1"
                      + "   AND NOT "
                      + ACTIVE_RUN_EXISTS
                      + " ORDER BY r.next_run_at ASC, r.id ASC LIMIT ?2",
                  RoutineSupport::mapRoutine,
                  now,
                  limit);
          var companyPaused = DatabaseCatalog.isAgentsPaused(db);
          var claimed = new ArrayList<ClaimedRun>(due.size());
          for (var routine : due) {
            var nextRun =
                CronSchedule.parse(routine.scheduleCron(), ZoneId.of(routine.timezone()))
                    .nextAfter(now);
            if (companyPaused
                || RoutineSupport.checkDailyBudgetExceeded(db, routine, now).isPresent()) {
              db.execute(
                  "UPDATE routines SET next_run_at = ?2, updated_at = ?3 WHERE id = ?1",
                  routine.id(),
                  nextRun,
                  now);
              RoutineDeskThread.announceRunUpdateInTx(db, routine.id(), now);
              continue;
            }
            db.execute(
                "UPDATE routines SET last_run_at = ?2, next_run_at = ?3, updated_at = ?2"
                    + " WHERE id = ?1",
                routine.id(),
                now,
                nextRun);
            var run = RoutineSupport.insertRunInTx(db, routine.id(), "schedule", now);
            RoutineDeskThread.announceRunUpdateInTx(db, routine.id(), now);
            var updated =
                db.queryOne(
                        "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                        RoutineSupport::mapRoutine,
                        routine.id())
                    .orElseThrow();
            claimed.add(new ClaimedRun(updated, run));
          }
          return List.copyOf(claimed);
        });
  }

  /**
   * Atomically claims a routine for a manual or webhook trigger. Returns empty when another run is
   * already active (concurrency = 1 per routine).
   */
  public Optional<ClaimedRun> claimTriggered(
      String routineId, String triggerSource, boolean requireEnabled, Instant now) {
    Strings.requireNonBlank(routineId, "Routine id");
    Strings.requireNonBlank(triggerSource, "triggerSource");
    Objects.requireNonNull(now, "now");
    return db.transaction(
        () -> {
          RoutineSupport.reconcileStaleRunsInTx(db, now);
          var routine =
              db.queryOne(
                      "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      routineId)
                  .orElseThrow(MessagingNotFoundException::routine);
          if (requireEnabled && !routine.enabled()) {
            throw new MessagingConflictException("Routine is disabled.");
          }
          if ("webhook".equals(triggerSource) && routine.triggerKind() != TriggerKind.WEBHOOK) {
            throw new MessagingConflictException("Routine is not configured for webhook triggers.");
          }
          var activeCount =
              db.queryOne(
                      "SELECT COUNT(*) FROM routine_runs"
                          + " WHERE routine_id = ?1"
                          + "   AND status IN ('queued', 'running', 'waiting_approval')",
                      row -> row.integer(0),
                      routineId)
                  .orElse(0L);
          if (activeCount > 0) {
            return Optional.empty();
          }
          db.execute(
              "UPDATE routines SET last_run_at = ?2, updated_at = ?2 WHERE id = ?1",
              routineId,
              now);
          var run = RoutineSupport.insertRunInTx(db, routineId, triggerSource, now);
          RoutineDeskThread.announceRunUpdateInTx(db, routineId, now);
          var updated =
              db.queryOne(
                      "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      routineId)
                  .orElseThrow();
          return Optional.of(new ClaimedRun(updated, run));
        });
  }

  /** Links a created or reused thread to a routine run (and saves it on the routine if reusing). */
  public void attachThread(String runId, String routineId, String threadId, boolean saveOnRoutine) {
    db.transaction(
        () -> {
          db.execute("UPDATE routine_runs SET thread_id = ?2 WHERE id = ?1", runId, threadId);
          if (saveOnRoutine) {
            db.execute(
                "UPDATE routines SET thread_id = ?2"
                    + " WHERE id = ?1 AND (thread_id IS NULL OR thread_id != ?2)",
                routineId,
                threadId);
            if (db.changes() > 0) {
              RoutineDeskThread.announceChangedInTx(db, threadId, clock.instant());
            }
          }
        });
  }

  /** Transitions an active run for {@code threadId} to {@code waiting_approval}. */
  public void markWaitingApproval(String threadId) {
    var now = clock.instant();
    db.transaction(
        () -> {
          db.execute(
              "UPDATE routine_runs SET status = 'waiting_approval'"
                  + " WHERE thread_id = ?1 AND status = 'running'",
              threadId);
          if (db.changes() > 0) {
            RoutineDeskThread.announceRunUpdateForThreadInTx(db, threadId, now);
          }
        });
  }

  /** Transitions a {@code waiting_approval} run for {@code threadId} back to {@code running}. */
  public void markResumed(String threadId) {
    var now = clock.instant();
    db.transaction(
        () -> {
          db.execute(
              "UPDATE routine_runs SET status = 'running'"
                  + " WHERE thread_id = ?1 AND status = 'waiting_approval'",
              threadId);
          if (db.changes() > 0) {
            RoutineDeskThread.announceRunUpdateForThreadInTx(db, threadId, now);
          }
        });
  }

  /** Finishes a run with a terminal status, cost, optional summary, and optional error. */
  public void completeRun(
      String runId,
      RunStatus status,
      long costCents,
      String summary,
      String error,
      Instant endedAt) {
    db.transaction(
        () -> {
          db.execute(
              "UPDATE routine_runs"
                  + " SET status = ?2, cost_cents = ?3, summary = ?4, error = ?5, ended_at = ?6"
                  + " WHERE id = ?1",
              runId,
              status.wire(),
              Math.max(0L, costCents),
              summary,
              error,
              endedAt);
          if (db.changes() > 0) {
            RoutineDeskThread.announceRunUpdateForRunInTx(db, runId, endedAt);
          }
        });
  }

  /**
   * Completes {@code runId} only while it is still active ({@code queued}, {@code running}, or
   * {@code waiting_approval}) so a stale worker never overwrites an already-terminal run.
   */
  public boolean completeActiveRun(
      String runId,
      RunStatus status,
      long costCents,
      String summary,
      String error,
      Instant endedAt) {
    return db.transaction(
        () -> {
          db.execute(
              "UPDATE routine_runs"
                  + " SET status = ?2, cost_cents = ?3, summary = ?4, error = ?5, ended_at = ?6"
                  + " WHERE id = ?1 AND status IN ('queued', 'running', 'waiting_approval')",
              runId,
              status.wire(),
              Math.max(0L, costCents),
              summary,
              error,
              endedAt);
          if (db.changes() > 0) {
            RoutineDeskThread.announceRunUpdateForRunInTx(db, runId, endedAt);
            return true;
          }
          return false;
        });
  }

  /**
   * Fails stale active runs on server boot before the routine scheduler starts, so no routine stays
   * wedged in {@code queued}, {@code running}, or orphaned {@code waiting_approval} after a crash.
   * Preserves runs backed by pending/running durable wakes or threads awaiting a durable ask.
   */
  public int recoverStaleRuns(Instant now) {
    Objects.requireNonNull(now, "now");
    return db.transaction(
        () -> {
          db.execute(
              """
              UPDATE routine_runs
              SET status = 'failed', error = 'Interrupted by server restart.', ended_at = ?1
              WHERE (status IN ('queued', 'running')
                     AND (thread_id IS NULL
                          OR NOT EXISTS (
                              SELECT 1 FROM agent_wakes w
                              WHERE w.thread_id = routine_runs.thread_id
                                AND w.status IN ('pending', 'running'))))
                 OR (status = 'waiting_approval'
                     AND (thread_id IS NULL
                          OR (NOT EXISTS (
                                  SELECT 1 FROM thread_turns tt
                                  WHERE tt.thread_id = routine_runs.thread_id
                                    AND tt.ended_at IS NULL)
                              AND NOT EXISTS (
                                  SELECT 1 FROM threads t
                                  WHERE t.id = routine_runs.thread_id
                                    AND t.open_ask_to IS NOT NULL))))""",
              now);
          return db.changes();
        });
  }

  /** Fails any active run bound to {@code threadId} when its turn could not start or was cut. */
  public void failActiveRunForThread(String threadId, String reason, Instant endedAt) {
    if (Strings.isBlank(threadId)) {
      return;
    }
    var message = Strings.isBlank(reason) ? "Agent turn failed to start." : reason;
    db.transaction(
        () -> {
          db.execute(
              """
              UPDATE routine_runs
              SET status = 'failed', error = ?2, ended_at = ?3
              WHERE thread_id = ?1
                AND status IN ('queued', 'running', 'waiting_approval')""",
              threadId,
              message,
              endedAt);
          if (db.changes() > 0) {
            RoutineDeskThread.announceRunUpdateForThreadInTx(db, threadId, endedAt);
          }
        });
  }

  /** Looks up the active routine run (if any) bound to {@code threadId}. */
  public Optional<ActiveRun> activeRunForThread(String threadId) {
    if (Strings.isBlank(threadId)) {
      return Optional.empty();
    }
    return db.read(
        () ->
            db.queryOne(
                """
                SELECT rr.id, rr.routine_id, r.budget_cents, r.approval_policy, rr.cost_cents,
                       rr.trigger_source
                FROM routine_runs rr
                JOIN routines r ON r.id = rr.routine_id
                WHERE rr.thread_id = ?1
                  AND rr.status IN ('queued', 'running', 'waiting_approval')
                ORDER BY rr.started_at DESC
                LIMIT 1""",
                row ->
                    new ActiveRun(
                        row.text(0),
                        row.text(1),
                        row.integer(2),
                        ApprovalPolicy.of(row.text(3)).orElse(ApprovalPolicy.ASK_OUTBOUND),
                        row.integer(4),
                        row.text(5)),
                threadId));
  }

  /**
   * Records {@code billingSource} ({@code "subscription"} or {@code "api_key"}) on {@code runId}.
   */
  public void setRunBillingSource(String runId, String billingSource) {
    if (Strings.isBlank(runId) || Strings.isBlank(billingSource)) {
      return;
    }
    db.transaction(
        () ->
            db.execute(
                "UPDATE routine_runs SET billing_source = ?2 WHERE id = ?1", runId, billingSource));
  }

  /**
   * Finishes the active run for {@code threadId}, recording optional {@code billingSource}; when
   * {@code billingSource} is {@code "subscription"}, dollar cost stays {@code 0} and API dollar
   * budget caps are not tripped. When {@code wroteVisible} is {@code false} and the routine has
   * {@code silent_on_noop} enabled, records status {@code noop} instead of {@code completed}.
   */
  public Optional<Long> finishTurnForThread(
      String threadId,
      long addedCents,
      String billingSource,
      boolean wroteVisible,
      Instant endedAt) {
    return db.transaction(
        () -> {
          var active =
              db.queryOne(
                  """
                  SELECT rr.id, rr.routine_id, r.budget_cents, rr.cost_cents, rr.billing_source,
                         r.silent_on_noop
                  FROM routine_runs rr
                  JOIN routines r ON r.id = rr.routine_id
                  WHERE rr.thread_id = ?1
                    AND rr.status IN ('queued', 'running', 'waiting_approval')
                  ORDER BY rr.started_at DESC
                  LIMIT 1""",
                  row ->
                      new Object[] {
                        new ActiveRun(
                            row.text(0),
                            row.text(1),
                            row.integer(2),
                            ApprovalPolicy.ASK_OUTBOUND,
                            row.integer(3)),
                        row.text(4),
                        row.integer(5) != 0
                      },
                  threadId);
          if (active.isEmpty()) {
            return Optional.empty();
          }
          var current = (ActiveRun) active.get()[0];
          var existingBilling = (String) active.get()[1];
          var silentOnNoop = Boolean.TRUE.equals(active.get()[2]);
          var effectiveBilling = Strings.isBlank(billingSource) ? existingBilling : billingSource;
          var subscription = "subscription".equals(effectiveBilling);
          var totalCost = subscription ? 0L : current.costCents() + Math.max(0L, addedCents);
          if (!subscription && totalCost > current.budgetCents()) {
            db.execute(
                "UPDATE routine_runs SET status = 'budget_exceeded', cost_cents = ?2,"
                    + " error = ?3, ended_at = ?4, billing_source = COALESCE(?5, billing_source)"
                    + " WHERE id = ?1",
                current.runId(),
                totalCost,
                "Budget cap of " + current.budgetCents() + " cents exceeded.",
                endedAt,
                effectiveBilling);
            RoutineDeskThread.announceRunUpdateInTx(db, current.routineId(), endedAt);
            return Optional.of(current.budgetCents());
          }
          var finalStatus = (!wroteVisible && silentOnNoop) ? RunStatus.NOOP : RunStatus.COMPLETED;
          db.execute(
              "UPDATE routine_runs SET status = ?2, cost_cents = ?3, ended_at = ?4,"
                  + " billing_source = COALESCE(?5, billing_source)"
                  + " WHERE id = ?1",
              current.runId(),
              finalStatus.wire(),
              totalCost,
              endedAt,
              effectiveBilling);
          db.execute(
              "UPDATE routines SET consecutive_failures = 0, paused_reason = NULL,"
                  + " paused_at = NULL, paused_by = NULL WHERE id = ?1 AND enabled = 1",
              current.routineId());
          RoutineDeskThread.announceRunUpdateInTx(db, current.routineId(), endedAt);
          return Optional.empty();
        });
  }

  /**
   * Re-enables a paused or disabled routine, resets {@code consecutive_failures} and {@code
   * paused_reason}, recomputes {@code next_run_at} when scheduled, and emits {@code
   * foundations.changed}.
   */
  public Positioned<Routine> resume(String personId, String idOrSlug, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Routine id");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var current =
              RoutineSupport.findVisibleInTx(db, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, current.ownerId(), isAdmin);
          if (current.enabled()
              && current.consecutiveFailures() == 0
              && current.pausedReason() == null
              && current.pausedAt() == null
              && current.pausedBy() == null) {
            return new Positioned<>(current, StreamLog.position(db));
          }
          var nextRunAt =
              RoutineSupport.computeNextRun(
                  true,
                  current.triggerKind(),
                  current.scheduleCron(),
                  ZoneId.of(current.timezone()),
                  now);
          db.execute(
              "UPDATE routines SET enabled = 1, consecutive_failures = 0, paused_reason = NULL,"
                  + " paused_at = NULL, paused_by = NULL, next_run_at = ?2, updated_at = ?3"
                  + " WHERE id = ?1",
              current.id(),
              nextRunAt,
              now);
          var updated =
              db.queryOne(
                      "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      current.id())
                  .orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(updated.channelId()), "routine", updated.id(), now);
          if (updated.threadId() != null) {
            RoutineDeskThread.announceChangedInTx(db, updated.threadId(), now);
          }
          InboxStore.resolveAgentPausedInTx(db, updated.id(), now);
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /**
   * Returns whether either company-wide {@code catalog.agents_paused = 1} or {@code channelId} has
   * {@code agents_paused = 1}.
   */
  public boolean isChannelPaused(String channelId) {
    return db.read(
        () ->
            db.queryOne(
                    "SELECT CASE WHEN (SELECT agents_paused FROM catalog) != 0 THEN 1"
                        + " ELSE COALESCE((SELECT agents_paused FROM channels WHERE id = ?1), 0)"
                        + " END",
                    row -> row.integer(0) != 0,
                    channelId)
                .orElse(false));
  }

  /** Returns whether the company-wide {@code catalog.agents_paused} switch is enabled. */
  public boolean isCompanyPaused() {
    return db.read(() -> DatabaseCatalog.isAgentsPaused(db));
  }

  /** Returns whether {@code personId} is an active member of {@code channelId} and active FDE. */
  public boolean isActiveMember(String channelId, String personId) {
    if (Strings.isBlank(personId)) {
      return false;
    }
    return db.read(() -> isActiveMemberInTx(channelId, personId));
  }

  /**
   * Resets consecutive failure tracking after a routine completes a run cleanly, emitting {@code
   * foundations.changed} when stored failure state actually cleared.
   */
  public void recordRunSuccess(String routineId) {
    Strings.requireNonBlank(routineId, "Routine id");
    db.transaction(
        () -> {
          var channelId =
              db.queryOne(
                  "SELECT channel_id FROM routines"
                      + " WHERE id = ?1 AND enabled = 1"
                      + "   AND (consecutive_failures > 0 OR paused_reason IS NOT NULL"
                      + "     OR paused_at IS NOT NULL OR paused_by IS NOT NULL)",
                  row -> row.text(0),
                  routineId);
          if (channelId.isEmpty()) {
            return;
          }
          var now = clock.instant();
          db.execute(
              "UPDATE routines SET consecutive_failures = 0, paused_reason = NULL,"
                  + " paused_at = NULL, paused_by = NULL, updated_at = ?2"
                  + " WHERE id = ?1 AND enabled = 1",
              routineId,
              now);
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId.get()), "routine", routineId, now);
          InboxStore.resolveAgentPausedInTx(db, routineId, now);
        });
  }

  /**
   * Increments {@code consecutive_failures} for {@code routineId}; once it reaches {@code
   * autoPauseThreshold} (default {@value #DEFAULT_AUTO_PAUSE_THRESHOLD}), disables the routine with
   * {@code paused_reason} and returns {@code autoPaused = true} so the caller posts an Inbox alert.
   */
  public Optional<HardFailureResult> recordHardFailure(
      String routineId, String reason, int autoPauseThreshold) {
    Strings.requireNonBlank(routineId, "Routine id");
    if (autoPauseThreshold < 1) {
      throw new IllegalArgumentException(
          "autoPauseThreshold must be at least 1: " + autoPauseThreshold);
    }
    var cleanReason = RoutineSupport.boundedPausedReason(reason);
    return db.transaction(
        () -> {
          var currentOpt =
              db.queryOne(
                  "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                  RoutineSupport::mapRoutine,
                  routineId);
          if (currentOpt.isEmpty()) {
            return Optional.empty();
          }
          var current = currentOpt.get();
          var now = clock.instant();
          var nextFailures = current.consecutiveFailures() + 1;
          var shouldAutoPause = current.enabled() && nextFailures >= autoPauseThreshold;
          var nextEnabled = shouldAutoPause ? 0 : (current.enabled() ? 1 : 0);
          var nextPausedReason =
              shouldAutoPause
                  ? cleanReason
                  : (current.pausedReason() != null
                      ? current.pausedReason()
                      : (nextFailures >= autoPauseThreshold ? cleanReason : null));
          var nextRunAt = shouldAutoPause ? null : current.nextRunAt();
          var nextPausedAt = shouldAutoPause ? now : current.pausedAt();
          var nextPausedBy = shouldAutoPause ? null : current.pausedBy();
          db.execute(
              "UPDATE routines"
                  + " SET consecutive_failures = ?2, enabled = ?3, paused_reason = ?4,"
                  + "     next_run_at = ?5, updated_at = ?6, paused_at = ?7, paused_by = ?8"
                  + " WHERE id = ?1",
              routineId,
              nextFailures,
              nextEnabled,
              nextPausedReason,
              nextRunAt,
              now,
              nextPausedAt,
              nextPausedBy);
          var updated =
              db.queryOne(
                      "SELECT " + ROUTINE_COLS + " FROM routines r WHERE r.id = ?1",
                      RoutineSupport::mapRoutine,
                      routineId)
                  .orElseThrow();
          if (shouldAutoPause) {
            StreamLog.foundationChanged(
                db, StreamLog.Audience.channel(updated.channelId()), "routine", updated.id(), now);
            if (updated.threadId() != null) {
              RoutineDeskThread.announceChangedInTx(db, updated.threadId(), now);
            }
          }
          return Optional.of(new HardFailureResult(nextFailures, shouldAutoPause, updated));
        });
  }

  private boolean isActiveMemberInTx(String channelId, String personId) {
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
