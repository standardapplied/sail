/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChatStore;

/** Test helper for reading the active thread chat session from {@link ThreadBench}. */
final class ThreadChatSessions {

  private ThreadChatSessions() {}

  static ChatStore.Chat openOf(ThreadBench bench, String threadId) {
    return ChatStore.ThreadSessions.openAll(bench.chat.store, threadId).getFirst();
  }
}
