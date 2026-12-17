/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.store.WakeStore.FailureOutcome;
import ai.singlr.sail.traces.ColdTraceStore;
import java.time.Duration;
import java.time.Instant;

/**
 * Lease-fenced terminal settlement for executed wakes: fences all side effects on lease ownership,
 * closes/releases the exact claimed turn, updates routine failure tracking with 3-failure
 * auto-pause Inbox alerts, enqueues {@code child_settled} parent wakes when the parent channel is
 * active and has an attached agent, and finishes cold traces best-effort.
 */
final class WakeSettlement {

  private static final double MICRO_USD_PER_USD = 1_000_000.0;

  private final WakeStores stores;
  private final int autoPauseThreshold;

  WakeSettlement(WakeStores stores, int autoPauseThreshold) {
    this.stores = stores;
    this.autoPauseThreshold = autoPauseThreshold;
  }

  void settle(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      String runId,
      String leaseOwner,
      TurnStore.Claimed turn,
      ColdTraceStore.TraceRecord trace,
      WakeExecutor.WakeOutcome outcome) {
    var now = stores.clock().instant();
    switch (outcome.result()) {
      case DONE -> settleDone(wake, thread, routine, leaseOwner, turn, trace, outcome, now);
      case SUSPENDED_ON_APPROVAL ->
          settleSuspended(wake, thread, routine, leaseOwner, turn, trace, outcome, now);
      case TRANSIENT_FAILURE ->
          settleFailure(wake, thread, routine, runId, leaseOwner, turn, trace, outcome, now, true);
      case HARD_FAILURE ->
          settleFailure(wake, thread, routine, runId, leaseOwner, turn, trace, outcome, now, false);
    }
  }

  void failActiveRoutineRun(String runId, String errorMsg, Instant now) {
    if (runId == null || stores.routines() == null) {
      return;
    }
    stores.routines().completeActiveRun(runId, RunStatus.FAILED, 0L, null, errorMsg, now);
  }

  void recordRoutineHardFailure(Routine routine, ThreadStore.Thread thread, String reason) {
    if (routine == null || stores.routines() == null) {
      return;
    }
    var failure = stores.routines().recordHardFailure(routine.id(), reason, autoPauseThreshold);
    if (failure.isEmpty() || !failure.get().autoPaused() || stores.inbox() == null) {
      return;
    }
    var updated = failure.get().routine();
    var recipient = !Strings.isBlank(updated.ownerId()) ? updated.ownerId() : thread.ownerId();
    var alert =
        updated.name()
            + " paused after "
            + failure.get().consecutiveFailures()
            + " failures: "
            + reason
            + ". Resume or inspect trace.";
    stores.inbox().postAlert(recipient, thread.id(), alert);
  }

  private void settleDone(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      String leaseOwner,
      TurnStore.Claimed turn,
      ColdTraceStore.TraceRecord trace,
      WakeExecutor.WakeOutcome outcome,
      Instant now) {
    if (!stores.wakes().markDone(wake.id(), leaseOwner)) {
      stores.turns().releaseTurn(turn.threadId(), turn.turn(), turn.wakeId(), now);
      finishTraceBestEffort(trace, "lease_lost", outcome);
      return;
    }
    var durationMs = Math.max(0L, Duration.between(turn.since(), now).toMillis());
    var usage =
        new TurnStore.Usage(
            outcome.tokensIn(),
            outcome.tokensOut(),
            outcome.costMicroUsd() / MICRO_USD_PER_USD,
            durationMs);
    stores
        .turns()
        .closedTurn(
            turn.threadId(),
            turn.turn(),
            turn.wakeId(),
            turn.session(),
            outcome.lastChatItemSeq(),
            usage,
            now);
    if (routine != null && stores.routines() != null) {
      stores.routines().recordRunSuccess(routine.id());
    }
    ChildSettlement.enqueueIfNeeded(stores.threads(), stores.wakes(), thread, "done", now);
    finishTraceBestEffort(trace, "done", outcome);
  }

  private void settleSuspended(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      String leaseOwner,
      TurnStore.Claimed turn,
      ColdTraceStore.TraceRecord trace,
      WakeExecutor.WakeOutcome outcome,
      Instant now) {
    if (!stores.wakes().markDone(wake.id(), leaseOwner)) {
      stores.turns().releaseTurn(turn.threadId(), turn.turn(), turn.wakeId(), now);
      finishTraceBestEffort(trace, "lease_lost", outcome);
      return;
    }
    if (routine != null && stores.routines() != null) {
      stores.routines().markWaitingApproval(thread.id());
    }
    finishTraceBestEffort(trace, "suspended_on_approval", outcome);
  }

  private void settleFailure(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      String runId,
      String leaseOwner,
      TurnStore.Claimed turn,
      ColdTraceStore.TraceRecord trace,
      WakeExecutor.WakeOutcome outcome,
      Instant now,
      boolean transientRetryable) {
    var errorMsg =
        Strings.isBlank(outcome.error()) ? "Wake execution failed." : outcome.error().trim();
    var failResult = stores.wakes().markFailed(wake.id(), leaseOwner, errorMsg, transientRetryable);
    if (failResult.outcome() == FailureOutcome.NOT_OWNED) {
      stores.turns().releaseTurn(turn.threadId(), turn.turn(), turn.wakeId(), now);
      finishTraceBestEffort(trace, "lease_lost", outcome);
      return;
    }
    stores.turns().releaseTurn(turn.threadId(), turn.turn(), turn.wakeId(), now);
    if (failResult.outcome() == FailureOutcome.DEAD_LETTER) {
      failActiveRoutineRun(runId, errorMsg, now);
      recordRoutineHardFailure(routine, thread, errorMsg);
      ChildSettlement.enqueueIfNeeded(stores.threads(), stores.wakes(), thread, "failed", now);
    }
    finishTraceBestEffort(trace, transientRetryable ? "transient_failure" : "failed", outcome);
  }

  private void finishTraceBestEffort(
      ColdTraceStore.TraceRecord trace, String status, WakeExecutor.WakeOutcome outcome) {
    if (trace == null || stores.traces() == null) {
      return;
    }
    try {
      if (!Strings.isBlank(outcome.taskOutcome())) {
        stores
            .traces()
            .recordReward(
                trace.traceId(),
                new ColdTraceStore.RewardUpdate(null, null, null, outcome.taskOutcome()));
      }
      stores
          .traces()
          .finishRun(
              trace.traceId(),
              status,
              outcome.tokensIn(),
              outcome.tokensOut(),
              outcome.costMicroUsd());
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
  }
}
