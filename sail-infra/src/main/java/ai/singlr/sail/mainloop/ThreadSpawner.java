/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.store.ThreadStore;
import java.util.List;
import java.util.Objects;

/**
 * Seam for spawning a child thread under an existing parent thread. Decouples {@link
 * SailCompanyActions} from {@link ThreadStore} schema changes so production callers plug directly
 * into {@code ThreadStore.createChild}.
 */
@FunctionalInterface
public interface ThreadSpawner {

  /** Hard invariant: agents cannot spawn deeper than depth 2 (root=0, child=1, grandchild=2). */
  int MAX_SPAWN_DEPTH = 2;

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
   * Default adapter over {@link ThreadStore#createThread} enforcing {@link #MAX_SPAWN_DEPTH},
   * channel membership via {@code creatorId}, and preserving restricted parent thread visibility
   * and participants so spawning from a restricted thread never widens its audience.
   */
  static ThreadSpawner overThreadStore(ThreadStore threads, int parentSpawnDepth) {
    Objects.requireNonNull(threads, "threads");
    return (channelId, parentThreadId, title, prompt, agent, runtime, creatorId) -> {
      var nextDepth = parentSpawnDepth + 1;
      if (nextDepth > MAX_SPAWN_DEPTH) {
        throw new IllegalStateException(
            "Maximum spawn depth (" + MAX_SPAWN_DEPTH + ") exceeded for parent " + parentThreadId);
      }
      var parent = threads.thread(creatorId, parentThreadId).value();
      var visibility = parent.visibility();
      var created =
          threads
              .createThread(
                  creatorId,
                  channelId,
                  "spawn-" + Ids.newId(),
                  title,
                  prompt,
                  visibility,
                  List.of(),
                  agent)
              .value();
      if (visibility == ThreadStore.Visibility.RESTRICTED && parent.participants() != null) {
        for (var participant : parent.participants()) {
          if (!creatorId.equals(participant)) {
            threads.addParticipant(creatorId, created.id(), participant);
          }
        }
      }
      return new SpawnedThread(
          created.id(), channelId, parentThreadId, title, prompt, agent, runtime, nextDepth);
    };
  }
}
