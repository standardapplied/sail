/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.WakeStore;
import java.time.Duration;
import java.util.function.BooleanSupplier;

/**
 * Claimed-wake execution pipeline (routine loading, zero-token precheck gating, skipped-run
 * finalization, and unexpected-error lease cleanup) backing {@link WakeWorker}.
 */
final class WakeClaimHandler {

  private final WakeStores stores;
  private final PrecheckRunner precheckRunner;
  private final WakeDispatch dispatch;
  private final BooleanSupplier closing;

  WakeClaimHandler(
      WakeStores stores,
      PrecheckRunner precheckRunner,
      WakeDispatch dispatch,
      BooleanSupplier closing) {
    this.stores = stores;
    this.precheckRunner = precheckRunner;
    this.dispatch = dispatch;
    this.closing = closing;
  }

  void handle(WakeStore.Wake wake, String workerLeaseOwner) {
    String runId = null;
    try {
      var payload = WakeDispatch.parsePayload(wake.payloadJson());
      var routineId = WakeDispatch.stringField(payload, "routine_id", null);
      runId = WakeDispatch.stringField(payload, "run_id", null);
      Routine routine =
          routineId != null && stores.routines() != null
              ? stores.routines().findById(routineId).orElse(null)
              : null;
      if (routine != null && !routine.enabled()) {
        if (stores.wakes().markSkippedPrecheck(wake.id(), workerLeaseOwner, "Routine disabled")) {
          completeSkippedRun(runId, RunStatus.CANCELLED, "Skipped: routine disabled.");
        }
        return;
      }
      var precheckCommand = resolveTrustedPrecheck(wake, routine, payload);
      if (!Strings.isBlank(precheckCommand)) {
        var thread = stores.threads().findShared(wake.threadId()).orElse(null);
        var check = precheckRunner.run(thread, precheckCommand);
        if (closing.getAsBoolean() || Thread.currentThread().isInterrupted()) {
          stores
              .wakes()
              .reschedule(
                  wake.id(),
                  workerLeaseOwner,
                  Duration.ofSeconds(1),
                  "Interrupted during precheck");
          return;
        }
        if (!check.shouldWake()) {
          if (stores.wakes().markSkippedPrecheck(wake.id(), workerLeaseOwner, check.summary())) {
            completeSkippedRun(
                runId, RunStatus.SKIPPED_PRECHECK, "Skipped precheck: " + check.summary());
          }
          return;
        }
      }
      dispatch.executeClaimed(wake, routine, payload, workerLeaseOwner);
    } catch (Throwable failure) {
      safeFailLease(wake.id(), runId, workerLeaseOwner, failure);
      if (failure instanceof Error err) {
        throw err;
      }
    }
  }

  private String resolveTrustedPrecheck(
      WakeStore.Wake wake, Routine routine, java.util.Map<String, Object> payload) {
    if (routine == null
        || wake.triggerKind() == WakeStore.TriggerKind.CHILD_SETTLED
        || (wake.coalesceKey() != null
            && (wake.coalesceKey().startsWith("ask_answered:")
                || wake.coalesceKey().startsWith("mention:")))) {
      return null;
    }
    var triggerId = WakeDispatch.stringField(payload, "trigger_id", null);
    if (triggerId != null && stores.triggers() != null) {
      var triggerOpt = stores.triggers().findById(triggerId);
      if (triggerOpt.isPresent()) {
        var trigger = triggerOpt.get();
        if (trigger.routineId().equals(routine.id())
            && trigger.enabled()
            && !Strings.isBlank(trigger.precheckCommand())) {
          return trigger.precheckCommand();
        }
      }
    }
    return routine.precheckCommand();
  }

  private void completeSkippedRun(String runId, RunStatus status, String summary) {
    if (runId != null && stores.routines() != null) {
      stores
          .routines()
          .completeActiveRun(runId, status, 0L, summary, null, stores.clock().instant());
    }
  }

  private void safeFailLease(
      String wakeId, String runId, String workerLeaseOwner, Throwable failure) {
    var msg =
        Strings.isBlank(failure.getMessage())
            ? failure.getClass().getSimpleName()
            : failure.getMessage();
    try {
      var res = stores.wakes().markFailed(wakeId, workerLeaseOwner, msg, false);
      if (res.outcome() == WakeStore.FailureOutcome.DEAD_LETTER
          && runId != null
          && stores.routines() != null) {
        stores
            .routines()
            .completeActiveRun(runId, RunStatus.FAILED, 0L, null, msg, stores.clock().instant());
      }
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
  }
}
