/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.store.TurnStore;
import java.util.List;

/**
 * Policy seam for thread agent turns: checks channel pause state, materializes channel skills and
 * MCP config into the target container before launch, decides whether a harness permission or plan
 * request is auto-approved, denied, or surfaced as a human ask + inbox approval, and observes ask
 * and turn lifecycle transitions for active routine runs.
 */
interface TurnPolicy {

  /** Outcome of evaluating a harness permission or plan request. */
  enum Decision {
    ALLOW,
    DENY,
    ASK_INBOX
  }

  /** Default policy preserving standard thread behavior: every request goes to the human inbox. */
  TurnPolicy DEFAULT =
      new TurnPolicy() {
        @Override
        public Decision decide(String threadId, ChatItem.Request request) {
          return Decision.ASK_INBOX;
        }

        @Override
        public void onAskOpened(String threadId) {}

        @Override
        public void onAskAnswered(String threadId) {}

        @Override
        public void onAskWithdrawn(String threadId) {}

        @Override
        public void onTurnClosed(String threadId, TurnStore.Usage usage) {}

        @Override
        public void onTurnFailed(String threadId, String reason) {}
      };

  Decision decide(String threadId, ChatItem.Request request);

  void onAskOpened(String threadId);

  void onAskAnswered(String threadId);

  default void onAskAnswered(
      String threadId, String approvedKey, String editedKey, String editedText) {
    onAskAnswered(threadId);
  }

  void onAskWithdrawn(String threadId);

  void onTurnClosed(String threadId, TurnStore.Usage usage);

  void onTurnFailed(String threadId, String reason);

  default boolean isChannelPaused(String channelId) {
    return false;
  }

  /**
   * Routes a waiting Company Agent (routine) turn through the main-loop dual-runtime wake pipeline
   * (K4e), returning {@code true} when handed off (or terminally refused by budget) so the caller
   * advances {@code thread_agents.handed}.
   */
  default boolean dispatchCompanyAgentTurn(TurnStore.Waiting waiting, long handedTo) {
    return false;
  }

  /**
   * Formats waiting messages into the prompt handed to an agent turn, expanding any attached R2
   * structured references off SQLite write locks.
   */
  default String formatBatch(
      TurnStore.Waiting waiting, List<TurnStore.WaitingMessage> messages, String container) {
    return ThreadWorkspaces.batch(messages);
  }

  default boolean prepareTurn(String channelId, String container, String harness, boolean force) {
    return false;
  }

  default boolean prepareTurn(
      String threadId,
      String channelId,
      String project,
      String workspace,
      String harness,
      boolean force) {
    return prepareTurn(channelId, project + "-" + workspace, harness, force);
  }

  default void onTurnStarting(String threadId, String session, String container) {}

  default boolean hasPendingApproval(String threadId) {
    return false;
  }

  default void onTurnClosed(
      String threadId,
      String session,
      long lastItemSeq,
      TurnStore.Usage usage,
      boolean wroteVisible) {
    onTurnClosed(threadId, usage);
  }

  default void onTurnCut(String threadId, String session, String reason) {
    onTurnFailed(threadId, session, reason);
  }

  /**
   * Re-seeds the running container (local or remote) for {@code threadId} with its owner's latest
   * persisted subscription credentials (U1).
   */
  default void seedThreadPersonAuth(String threadId) {}

  /**
   * Ensures {@code sail-person-auth} is attached and seeded on an already-running local container
   * before launching a sign-in PTY (U1).
   */
  default void ensureLocalSignInAuthMount(String container, String personId) {}

  /**
   * Fallback local capture for a guided sign-in PTY that exited 0 without durable capture already
   * reflected in {@link ai.singlr.sail.store.AgentAuthStore} (U1).
   */
  default boolean captureLocalSignInAuth(String container, String personId, String harness) {
    return false;
  }

  default void onTurnFailed(String threadId, String session, String reason) {
    onTurnFailed(threadId, reason);
  }
}
