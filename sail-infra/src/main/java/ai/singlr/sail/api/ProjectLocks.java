/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.locks.ReentrantLock;

/**
 * One piece of work on a project at a time: a read of its template, a verb on it or a resize of its
 * workspaces, each under the project's own lock, which the thread that holds it may take again.
 */
final class ProjectLocks {

  private final Map<String, ReentrantLock> locks = new ConcurrentHashMap<>();

  /** Runs {@code work} once no other work of {@code project} runs. */
  void locked(String project, Runnable work) {
    var lock = locks.computeIfAbsent(project, held -> new ReentrantLock());
    lock.lock();
    try {
      work.run();
    } finally {
      lock.unlock();
    }
  }

  /**
   * Runs {@code work} now when no other thread's work of {@code project} runs, and answers whether
   * it did: work that must not wait behind a long one, and has another turn coming.
   */
  boolean lockedIfFree(String project, Runnable work) {
    var lock = locks.computeIfAbsent(project, held -> new ReentrantLock());
    if (!lock.tryLock()) {
      return false;
    }
    try {
      work.run();
      return true;
    } finally {
      lock.unlock();
    }
  }
}
