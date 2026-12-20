/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.store.TurnStore;

/**
 * Turn lifecycle callback seam bridging {@code ThreadTurns} / {@code ChannelTurnPolicy} with live
 * main-loop orchestration (scoped {@link SailCompanySocket} open/close, {@code child_settled}
 * parent wakes, durable company-ask resumption, and proactive wake turn completion).
 */
public interface TurnLifecycle {

  /** No-op lifecycle used when main-loop orchestration is not mounted. */
  TurnLifecycle NOOP = new TurnLifecycle() {};

  /** Called immediately before handing a turn prompt to {@code session} in {@code container}. */
  default void onTurnStarting(String threadId, String session, String container) {}

  /** Returns whether {@code threadId}'s active company socket recorded a pending Inbox approval. */
  default boolean hasPendingApproval(String threadId) {
    return false;
  }

  /**
   * Returns whether {@code threadId}'s active company socket executed a mutating company action.
   */
  default boolean performedSideEffect(String threadId) {
    return false;
  }

  /** Returns whether a proactive wake worker is actively awaiting {@code threadId}'s turn. */
  default boolean isAwaitingProactive(String threadId) {
    return false;
  }

  /** Called when an open turn pauses on a human Inbox ask or approval request. */
  default void onAskOpened(String threadId) {}

  /** Called when a human answers an ask on {@code threadId}; used to resume suspended wakes. */
  default void onAskAnswered(String threadId) {}

  /**
   * Called when a human answers an ask on {@code threadId}, carrying an optional single-use
   * company-action {@code approvedKey} when a company permission request was allowed.
   */
  default void onAskAnswered(String threadId, String approvedKey) {
    onAskAnswered(threadId);
  }

  /**
   * Called when a human answers an ask on {@code threadId}, optionally carrying an {@code
   * editedKey}/{@code editedText} override approved via {@code Edit first} for {@code post_message}
   * (K3c).
   */
  default void onAskAnswered(
      String threadId, String approvedKey, String editedKey, String editedText) {
    onAskAnswered(threadId, approvedKey);
  }

  /**
   * Enqueues a wake for a Company Agent ({@code routine}) mentioned or active in a channel thread
   * (K4e), returning {@code true} when queued for dual-runtime execution.
   */
  default boolean onCompanyAgentMentioned(
      Routine routine, TurnStore.Waiting waiting, long handedTo, String prompt) {
    return false;
  }

  /** Called after a turn completes normally and commits its folded messages and usage. */
  default void onTurnClosed(
      String threadId, String session, long lastItemSeq, TurnStore.Usage usage) {}

  /** Called when a running turn is cut, crashed, or interrupted ({@code ended == null}). */
  default void onTurnCut(String threadId, String session, String reason) {
    onTurnFailed(threadId, session, reason);
  }

  /** Called when starting or executing a turn fails before normal turn closure. */
  default void onTurnFailed(String threadId, String reason) {}

  /** Session-fenced failure callback so a stale turn never closes a newer turn's company socket. */
  default void onTurnFailed(String threadId, String session, String reason) {
    onTurnFailed(threadId, reason);
  }
}
