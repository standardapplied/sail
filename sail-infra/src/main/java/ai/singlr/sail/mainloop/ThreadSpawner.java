/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.util.List;
import java.util.Objects;

/**
 * Seam for spawning a child thread under an existing parent thread. Production callers delegate
 * directly to {@link ThreadStore#createChildWithAgent}.
 */
@FunctionalInterface
public interface ThreadSpawner {

  /** Hard invariant: agents cannot spawn deeper than depth 2 (root=0, child=1, grandchild=2). */
  int MAX_SPAWN_DEPTH = ThreadStore.MAX_SPAWN_DEPTH;

  /** Metadata of a spawned child thread. */
  record SpawnedThread(
      String threadId,
      String channelId,
      String parentThreadId,
      String title,
      String prompt,
      String agent,
      String runtime,
      int spawnDepth) {

    public SpawnedThread {
      Objects.requireNonNull(threadId, "threadId");
      Objects.requireNonNull(channelId, "channelId");
      Objects.requireNonNull(parentThreadId, "parentThreadId");
      Objects.requireNonNull(title, "title");
      Objects.requireNonNull(prompt, "prompt");
      if (spawnDepth < 1 || spawnDepth > MAX_SPAWN_DEPTH) {
        throw new IllegalArgumentException(
            "spawnDepth must be between 1 and " + MAX_SPAWN_DEPTH + ": " + spawnDepth);
      }
    }
  }

  SpawnedThread spawn(
      String channelId,
      String parentThreadId,
      String title,
      String prompt,
      String agent,
      String runtime,
      String creatorId);

  /**
   * Default adapter delegating directly to {@link ThreadStore#createChild}, which enforces caller
   * visibility of the parent, active membership in {@code channelId}, persisted {@code
   * parent_thread_id} + {@code spawn_depth <= MAX_SPAWN_DEPTH}, and restricted parent visibility
   * and participant preservation in one atomic transaction.
   */
  static ThreadSpawner overThreadStore(ThreadStore threads) {
    return overThreadStore(threads, null);
  }

  /**
   * Adapter delegating to {@link ThreadStore#createChild} and, when {@code messages} is provided
   * and {@code prompt} is non-blank, posting the initial prompt message into the spawned child
   * thread as {@code creatorId}.
   */
  static ThreadSpawner overThreadStore(ThreadStore threads, ThreadMessages messages) {
    Objects.requireNonNull(threads, "threads");
    return (channelId, parentThreadId, title, prompt, agent, runtime, creatorId) -> {
      var created = threads.createChild(channelId, parentThreadId, title, creatorId);
      postInitialPrompt(messages, creatorId, created.id(), prompt);
      return new SpawnedThread(
          created.id(),
          created.channelId(),
          created.parentThreadId(),
          created.title(),
          prompt,
          agent,
          runtime,
          created.spawnDepth());
    };
  }

  /**
   * Production adapter delegating to {@link ThreadStore#createChildWithAgent} so agent validation
   * and attachment commit atomically with the child thread in one transaction (never leaving an
   * orphan empty child thread on an invalid or unoffered agent), then posting the initial prompt
   * message as {@code creatorId}.
   */
  static ThreadSpawner overThreadStoreAtomic(ThreadStore threads, ThreadMessages messages) {
    Objects.requireNonNull(threads, "threads");
    return (channelId, parentThreadId, title, prompt, agent, runtime, creatorId) -> {
      var requestedAgent = Strings.isBlank(agent) ? null : agent.trim();
      var created =
          threads.createChildWithAgent(channelId, parentThreadId, title, creatorId, requestedAgent);
      postInitialPrompt(messages, creatorId, created.id(), prompt);
      return new SpawnedThread(
          created.id(),
          created.channelId(),
          created.parentThreadId(),
          created.title(),
          prompt,
          created.agent(),
          runtime,
          created.spawnDepth());
    };
  }

  private static void postInitialPrompt(
      ThreadMessages messages, String creatorId, String threadId, String prompt) {
    if (messages != null && !Strings.isBlank(prompt)) {
      messages.postMessage(
          creatorId,
          threadId,
          "spawn-prompt-" + Ids.newId(),
          prompt,
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of());
    }
  }
}
