/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.store.TurnStore;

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

  void onAskWithdrawn(String threadId);

  void onTurnClosed(String threadId, TurnStore.Usage usage);

  void onTurnFailed(String threadId, String reason);

  default boolean isChannelPaused(String channelId) {
    return false;
  }

  default boolean prepareTurn(String channelId, String container, String harness, boolean force) {
    return false;
  }
}
