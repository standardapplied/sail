/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import java.time.Instant;
import java.util.Arrays;
import java.util.Optional;

/** Value types and enums for scheduled, webhook, and manual routines. */
public final class RoutineTypes {

  private RoutineTypes() {}

  /** Execution runtime backing a routine / company agent. */
  public enum RuntimeKind {
    HARNESS("harness"),
    HELIOS("helios");

    private final String wire;

    RuntimeKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<RuntimeKind> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Routine-level Cloak PII redaction mode (subordinate to an explicit thread override). */
  public enum CloakMode {
    INHERIT("inherit"),
    ON("on"),
    OFF("off");

    private final String wire;

    CloakMode(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<CloakMode> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Trigger kind supported on attached {@link RoutineTrigger} rows. */
  public enum TriggerRuleKind {
    SCHEDULE("schedule"),
    EVENT("event"),
    WEBHOOK("webhook"),
    MANUAL("manual");

    private final String wire;

    TriggerRuleKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<TriggerRuleKind> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** How a routine is triggered. */
  public enum TriggerKind {
    SCHEDULE("schedule"),
    WEBHOOK("webhook"),
    MANUAL("manual");

    private final String wire;

    TriggerKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<TriggerKind> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Whether each routine run opens a fresh thread or posts into a reused thread. */
  public enum ThreadMode {
    NEW_THREAD("new_thread"),
    REUSE_THREAD("reuse_thread");

    private final String wire;

    ThreadMode(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<ThreadMode> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }

    /**
     * Default thread mode when omitted: continuous ({@code schedule}, {@code manual}) agents reuse
     * one pinned thread and workspace, while per-event ({@code webhook}) agents open an isolated
     * thread per call.
     */
    public static ThreadMode defaultFor(TriggerKind triggerKind) {
      return triggerKind == TriggerKind.WEBHOOK ? NEW_THREAD : REUSE_THREAD;
    }
  }

  /** Which agent actions during a routine run require human inbox approval. */
  public enum ApprovalPolicy {
    AUTO("auto"),
    ASK_BLUEPRINT("ask_blueprint"),
    ASK_OUTBOUND("ask_outbound"),
    ASK_ALL("ask_all");

    private final String wire;

    ApprovalPolicy(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<ApprovalPolicy> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Lifecycle status of one routine execution. */
  public enum RunStatus {
    QUEUED("queued"),
    RUNNING("running"),
    WAITING_APPROVAL("waiting_approval"),
    COMPLETED("completed"),
    NOOP("noop"),
    SKIPPED_PRECHECK("skipped_precheck"),
    FAILED("failed"),
    BUDGET_EXCEEDED("budget_exceeded"),
    CANCELLED("cancelled");

    private final String wire;

    RunStatus(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    /** Whether this status occupies the routine's single concurrency slot. */
    public boolean active() {
      return this == QUEUED || this == RUNNING || this == WAITING_APPROVAL;
    }

    public static Optional<RunStatus> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Stored routine definition (never exposes webhook secret hash or plaintext). */
  public record Routine(
      String id,
      String slug,
      String name,
      String description,
      boolean enabled,
      TriggerKind triggerKind,
      String scheduleCron,
      String timezone,
      boolean hasWebhookSecret,
      String channelId,
      String ownerId,
      String agent,
      String prompt,
      ThreadMode threadMode,
      String threadId,
      long budgetCents,
      ApprovalPolicy approvalPolicy,
      Instant nextRunAt,
      Instant lastRunAt,
      String createdBy,
      Instant createdAt,
      Instant updatedAt,
      String precheckCommand,
      boolean silentOnNoop,
      int consecutiveFailures,
      String pausedReason,
      RuntimeKind runtimeKind,
      String model,
      CloakMode cloakMode,
      String instructionsMd,
      long dailyBudgetCents,
      Instant pausedAt,
      String pausedBy,
      String updatedBy,
      String updatedByName,
      String channelName) {

    public Routine(
        String id,
        String slug,
        String name,
        String description,
        boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        boolean hasWebhookSecret,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        String threadId,
        long budgetCents,
        ApprovalPolicy approvalPolicy,
        Instant nextRunAt,
        Instant lastRunAt,
        String createdBy,
        Instant createdAt,
        Instant updatedAt,
        String precheckCommand,
        boolean silentOnNoop,
        int consecutiveFailures,
        String pausedReason,
        RuntimeKind runtimeKind,
        String model,
        CloakMode cloakMode,
        String instructionsMd,
        long dailyBudgetCents,
        Instant pausedAt,
        String pausedBy) {
      this(
          id,
          slug,
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          hasWebhookSecret,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          threadId,
          budgetCents,
          approvalPolicy,
          nextRunAt,
          lastRunAt,
          createdBy,
          createdAt,
          updatedAt,
          precheckCommand,
          silentOnNoop,
          consecutiveFailures,
          pausedReason,
          runtimeKind,
          model,
          cloakMode,
          instructionsMd,
          dailyBudgetCents,
          pausedAt,
          pausedBy,
          null,
          null,
          null);
    }

    public Routine(
        String id,
        String slug,
        String name,
        String description,
        boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        boolean hasWebhookSecret,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        String threadId,
        long budgetCents,
        ApprovalPolicy approvalPolicy,
        Instant nextRunAt,
        Instant lastRunAt,
        String createdBy,
        Instant createdAt,
        Instant updatedAt,
        String precheckCommand,
        boolean silentOnNoop,
        int consecutiveFailures,
        String pausedReason,
        RuntimeKind runtimeKind,
        String model,
        CloakMode cloakMode,
        String instructionsMd,
        long dailyBudgetCents) {
      this(
          id,
          slug,
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          hasWebhookSecret,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          threadId,
          budgetCents,
          approvalPolicy,
          nextRunAt,
          lastRunAt,
          createdBy,
          createdAt,
          updatedAt,
          precheckCommand,
          silentOnNoop,
          consecutiveFailures,
          pausedReason,
          runtimeKind,
          model,
          cloakMode,
          instructionsMd,
          dailyBudgetCents,
          null,
          null);
    }

    public Routine(
        String id,
        String slug,
        String name,
        String description,
        boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        boolean hasWebhookSecret,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        String threadId,
        long budgetCents,
        ApprovalPolicy approvalPolicy,
        Instant nextRunAt,
        Instant lastRunAt,
        String createdBy,
        Instant createdAt,
        Instant updatedAt,
        String precheckCommand,
        boolean silentOnNoop,
        int consecutiveFailures,
        String pausedReason) {
      this(
          id,
          slug,
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          hasWebhookSecret,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          threadId,
          budgetCents,
          approvalPolicy,
          nextRunAt,
          lastRunAt,
          createdBy,
          createdAt,
          updatedAt,
          precheckCommand,
          silentOnNoop,
          consecutiveFailures,
          pausedReason,
          RuntimeKind.HARNESS,
          null,
          CloakMode.INHERIT,
          null,
          0L,
          null,
          null);
    }
  }

  /** One keyset-paged slice of routine runs ordered newest first (S3). */
  public record RunPage(java.util.List<RoutineRun> runs, Optional<String> next) {
    public RunPage {
      runs = java.util.List.copyOf(runs);
    }
  }

  /** Attached trigger rule belonging to a routine / company agent. */
  public record RoutineTrigger(
      String id,
      String routineId,
      TriggerRuleKind kind,
      boolean enabled,
      String scheduleCron,
      String timezone,
      Instant nextRunAt,
      String eventType,
      String eventChannelId,
      String eventStage,
      boolean hasWebhookSecret,
      String precheckCommand,
      String promptOverride,
      Instant createdAt,
      Instant updatedAt) {}

  /** Result of creating a trigger, carrying the one-time plaintext webhook secret when minted. */
  public record CreatedTrigger(RoutineTrigger trigger, String webhookSecret, boolean created) {

    public CreatedTrigger(RoutineTrigger trigger, String webhookSecret) {
      this(trigger, webhookSecret, true);
    }
  }

  /** Validated input to attach a trigger to a routine. */
  public record CreateTriggerSpec(
      TriggerRuleKind kind,
      boolean enabled,
      String scheduleCron,
      String timezone,
      String eventType,
      String eventChannelId,
      String eventStage,
      String precheckCommand,
      String promptOverride,
      String clientId) {

    public CreateTriggerSpec(
        TriggerRuleKind kind,
        boolean enabled,
        String scheduleCron,
        String timezone,
        String eventType,
        String eventChannelId,
        String eventStage,
        String precheckCommand,
        String promptOverride) {
      this(
          kind,
          enabled,
          scheduleCron,
          timezone,
          eventType,
          eventChannelId,
          eventStage,
          precheckCommand,
          promptOverride,
          null);
    }
  }

  /** Validated input to update an attached trigger. */
  public record UpdateTriggerSpec(
      Boolean enabled,
      String scheduleCron,
      String timezone,
      String eventType,
      String eventChannelId,
      String eventStage,
      String precheckCommand,
      String promptOverride,
      boolean clearEventStage,
      boolean clearPromptOverride) {

    public UpdateTriggerSpec(
        Boolean enabled,
        String scheduleCron,
        String timezone,
        String eventType,
        String eventChannelId,
        String eventStage,
        String precheckCommand,
        String promptOverride) {
      this(
          enabled,
          scheduleCron,
          timezone,
          eventType,
          eventChannelId,
          eventStage,
          precheckCommand,
          promptOverride,
          false,
          false);
    }
  }

  /** Atomically claimed trigger execution paired with its parent routine and run row. */
  public record ClaimedTriggerRun(Routine routine, RoutineRun run, RoutineTrigger trigger) {}

  /** Outcome of recording a hard failure on a routine, including whether it auto-paused. */
  public record HardFailureResult(int consecutiveFailures, boolean autoPaused, Routine routine) {}

  /** Result of creating a routine, carrying the one-time plaintext webhook secret when minted. */
  public record CreatedRoutine(Routine routine, String webhookSecret, boolean created) {

    public CreatedRoutine(Routine routine, String webhookSecret) {
      this(routine, webhookSecret, true);
    }
  }

  /** Stored execution record for one routine run. */
  public record RoutineRun(
      String id,
      String routineId,
      String triggerSource,
      String threadId,
      RunStatus status,
      long costCents,
      String summary,
      String error,
      Instant startedAt,
      Instant endedAt,
      String billingSource) {

    public RoutineRun(
        String id,
        String routineId,
        String triggerSource,
        String threadId,
        RunStatus status,
        long costCents,
        String summary,
        String error,
        Instant startedAt,
        Instant endedAt) {
      this(
          id,
          routineId,
          triggerSource,
          threadId,
          status,
          costCents,
          summary,
          error,
          startedAt,
          endedAt,
          null);
    }
  }

  /** Atomically claimed routine and its freshly opened run row. */
  public record ClaimedRun(Routine routine, RoutineRun run) {}

  /** Active run metadata for a thread, used for approval policy and budget enforcement. */
  public record ActiveRun(
      String runId,
      String routineId,
      long budgetCents,
      ApprovalPolicy approvalPolicy,
      long costCents,
      String triggerSource) {

    public ActiveRun(
        String runId,
        String routineId,
        long budgetCents,
        ApprovalPolicy approvalPolicy,
        long costCents) {
      this(runId, routineId, budgetCents, approvalPolicy, costCents, null);
    }

    /**
     * Whether this active run was triggered by an owner-controlled schedule or manually by the
     * routine owner themselves. External webhook/event runs and runs triggered manually by a
     * different user (such as an admin) return {@code false}.
     */
    public boolean isOwnerTriggered(String ownerId) {
      if (triggerSource == null) {
        return false;
      }
      if ("schedule".equals(triggerSource) || triggerSource.startsWith("schedule:")) {
        return true;
      }
      return ownerId != null && ("manual:" + ownerId).equals(triggerSource);
    }
  }

  /** Validated input to create a new routine. */
  public record CreateSpec(
      String slug,
      String name,
      String description,
      boolean enabled,
      TriggerKind triggerKind,
      String scheduleCron,
      String timezone,
      String channelId,
      String ownerId,
      String agent,
      String prompt,
      ThreadMode threadMode,
      long budgetCents,
      ApprovalPolicy approvalPolicy,
      String precheckCommand,
      Boolean silentOnNoop,
      RuntimeKind runtimeKind,
      String model,
      CloakMode cloakMode,
      String instructionsMd,
      Long dailyBudgetCents,
      String clientId) {

    public CreateSpec(
        String slug,
        String name,
        String description,
        boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        long budgetCents,
        ApprovalPolicy approvalPolicy,
        String precheckCommand,
        Boolean silentOnNoop,
        RuntimeKind runtimeKind,
        String model,
        CloakMode cloakMode,
        String instructionsMd,
        Long dailyBudgetCents) {
      this(
          slug,
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          budgetCents,
          approvalPolicy,
          precheckCommand,
          silentOnNoop,
          runtimeKind,
          model,
          cloakMode,
          instructionsMd,
          dailyBudgetCents,
          null);
    }

    public CreateSpec(
        String slug,
        String name,
        String description,
        boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        long budgetCents,
        ApprovalPolicy approvalPolicy) {
      this(
          slug,
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          budgetCents,
          approvalPolicy,
          null,
          null,
          null,
          null,
          null,
          null,
          null);
    }

    public CreateSpec(
        String slug,
        String name,
        String description,
        boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        long budgetCents,
        ApprovalPolicy approvalPolicy,
        String precheckCommand,
        Boolean silentOnNoop) {
      this(
          slug,
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          budgetCents,
          approvalPolicy,
          precheckCommand,
          silentOnNoop,
          null,
          null,
          null,
          null,
          null);
    }
  }

  /** Validated input to update an existing routine. */
  public record UpdateSpec(
      String name,
      String description,
      Boolean enabled,
      TriggerKind triggerKind,
      String scheduleCron,
      String timezone,
      String channelId,
      String ownerId,
      String agent,
      String prompt,
      ThreadMode threadMode,
      Long budgetCents,
      ApprovalPolicy approvalPolicy,
      String precheckCommand,
      Boolean silentOnNoop,
      RuntimeKind runtimeKind,
      String model,
      CloakMode cloakMode,
      String instructionsMd,
      Long dailyBudgetCents,
      Instant expectedUpdatedAt) {

    public UpdateSpec(
        String name,
        String description,
        Boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        Long budgetCents,
        ApprovalPolicy approvalPolicy,
        String precheckCommand,
        Boolean silentOnNoop,
        RuntimeKind runtimeKind,
        String model,
        CloakMode cloakMode,
        String instructionsMd,
        Long dailyBudgetCents) {
      this(
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          budgetCents,
          approvalPolicy,
          precheckCommand,
          silentOnNoop,
          runtimeKind,
          model,
          cloakMode,
          instructionsMd,
          dailyBudgetCents,
          null);
    }

    public UpdateSpec(
        String name,
        String description,
        Boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        Long budgetCents,
        ApprovalPolicy approvalPolicy) {
      this(
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          budgetCents,
          approvalPolicy,
          null,
          null,
          null,
          null,
          null,
          null,
          null);
    }

    public UpdateSpec(
        String name,
        String description,
        Boolean enabled,
        TriggerKind triggerKind,
        String scheduleCron,
        String timezone,
        String channelId,
        String ownerId,
        String agent,
        String prompt,
        ThreadMode threadMode,
        Long budgetCents,
        ApprovalPolicy approvalPolicy,
        String precheckCommand,
        Boolean silentOnNoop) {
      this(
          name,
          description,
          enabled,
          triggerKind,
          scheduleCron,
          timezone,
          channelId,
          ownerId,
          agent,
          prompt,
          threadMode,
          budgetCents,
          approvalPolicy,
          precheckCommand,
          silentOnNoop,
          null,
          null,
          null,
          null,
          null);
    }
  }
}
