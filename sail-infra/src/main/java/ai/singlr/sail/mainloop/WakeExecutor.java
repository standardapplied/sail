/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.util.Map;
import java.util.Objects;

/**
 * Execution seam invoked by {@link WakeWorker} after precheck passes and a proactive turn opens.
 */
@FunctionalInterface
public interface WakeExecutor {

  /** Outcome classification returned by a wake execution. */
  enum WakeResult {
    DONE,
    SUSPENDED_ON_APPROVAL,
    TRANSIENT_FAILURE,
    HARD_FAILURE
  }

  /** Context passed to {@link #execute} once the proactive turn and cold trace are opened. */
  record WakeContext(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      TurnStore.Claimed turn,
      ColdTraceStore.TraceRecord trace,
      Map<String, Object> payload) {

    public WakeContext {
      Objects.requireNonNull(wake, "wake");
      Objects.requireNonNull(thread, "thread");
      Objects.requireNonNull(turn, "turn");
      payload = payload == null ? Map.of() : Map.copyOf(payload);
    }
  }

  /** Structured result of one wake execution. */
  record WakeOutcome(
      WakeResult result,
      String error,
      long tokensIn,
      long tokensOut,
      long costMicroUsd,
      String taskOutcome,
      long lastChatItemSeq,
      String replyText,
      boolean direct,
      boolean performedSideEffect,
      long steps) {

    public WakeOutcome {
      Objects.requireNonNull(result, "result");
      tokensIn = Math.max(0L, tokensIn);
      tokensOut = Math.max(0L, tokensOut);
      costMicroUsd = Math.max(0L, costMicroUsd);
      lastChatItemSeq = Math.max(0L, lastChatItemSeq);
      steps = Math.max(0L, steps);
    }

    public WakeOutcome(
        WakeResult result,
        String error,
        long tokensIn,
        long tokensOut,
        long costMicroUsd,
        String taskOutcome,
        long lastChatItemSeq,
        String replyText,
        boolean direct,
        boolean performedSideEffect) {
      this(
          result,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          lastChatItemSeq,
          replyText,
          direct,
          performedSideEffect,
          0L);
    }

    public WakeOutcome(
        WakeResult result,
        String error,
        long tokensIn,
        long tokensOut,
        long costMicroUsd,
        String taskOutcome,
        long lastChatItemSeq,
        String replyText,
        boolean direct) {
      this(
          result,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          lastChatItemSeq,
          replyText,
          direct,
          false,
          0L);
    }

    public WakeOutcome withPerformedSideEffect(boolean sideEffect) {
      return new WakeOutcome(
          result,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          lastChatItemSeq,
          replyText,
          direct,
          sideEffect,
          steps);
    }

    public WakeOutcome withSteps(long toolSteps) {
      return new WakeOutcome(
          result,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          lastChatItemSeq,
          replyText,
          direct,
          performedSideEffect,
          Math.max(0L, toolSteps));
    }

    public WakeOutcome(
        WakeResult result,
        String error,
        long tokensIn,
        long tokensOut,
        long costMicroUsd,
        String taskOutcome,
        long lastChatItemSeq) {
      this(
          result,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          lastChatItemSeq,
          null,
          false,
          false,
          0L);
    }

    public static WakeOutcome done() {
      return new WakeOutcome(WakeResult.DONE, null, 0L, 0L, 0L, null, 0L, null, false);
    }

    public static WakeOutcome done(
        long tokensIn, long tokensOut, long costMicroUsd, String taskOutcome) {
      return new WakeOutcome(
          WakeResult.DONE, null, tokensIn, tokensOut, costMicroUsd, taskOutcome, 0L, null, false);
    }

    public static WakeOutcome doneDirect(
        long tokensIn, long tokensOut, long costMicroUsd, String taskOutcome, String replyText) {
      return doneDirect(tokensIn, tokensOut, costMicroUsd, taskOutcome, replyText, 0L);
    }

    public static WakeOutcome doneDirect(
        long tokensIn,
        long tokensOut,
        long costMicroUsd,
        String taskOutcome,
        String replyText,
        long steps) {
      return new WakeOutcome(
          WakeResult.DONE,
          null,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          0L,
          replyText,
          true,
          false,
          steps);
    }

    public static WakeOutcome suspendedOnApproval() {
      return new WakeOutcome(
          WakeResult.SUSPENDED_ON_APPROVAL, null, 0L, 0L, 0L, null, 0L, null, false);
    }

    public static WakeOutcome suspendedDirectOnApproval(
        long tokensIn, long tokensOut, long costMicroUsd) {
      return new WakeOutcome(
          WakeResult.SUSPENDED_ON_APPROVAL,
          null,
          tokensIn,
          tokensOut,
          costMicroUsd,
          null,
          0L,
          null,
          true);
    }

    public static WakeOutcome transientFailure(String error) {
      return transientFailure(error, 0L, 0L, 0L);
    }

    public static WakeOutcome transientFailure(
        String error, long tokensIn, long tokensOut, long costMicroUsd) {
      return new WakeOutcome(
          WakeResult.TRANSIENT_FAILURE,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          null,
          0L,
          null,
          false);
    }

    public static WakeOutcome hardFailure(String error) {
      return hardFailure(error, 0L, 0L, 0L, null);
    }

    public static WakeOutcome hardFailure(
        String error, long tokensIn, long tokensOut, long costMicroUsd, String taskOutcome) {
      return new WakeOutcome(
          WakeResult.HARD_FAILURE,
          error,
          tokensIn,
          tokensOut,
          costMicroUsd,
          taskOutcome,
          0L,
          null,
          false);
    }
  }

  /** Executes the wake inside its claimed proactive turn and returns its outcome. */
  WakeOutcome execute(WakeContext context);
}
