/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.YamlUtil;
import java.util.HashSet;
import java.util.List;

/**
 * Validation, cycle detection and persistence for {@code task_waits} edges between tasks on one
 * channel's board.
 */
final class TaskWaits {

  static final String VALID_TARGETS_SQL =
      """
      SELECT k.thread_id
      FROM thread_tasks k
      JOIN threads t ON t.id = k.thread_id
      WHERE k.thread_id IN (SELECT value FROM json_each(?1))
        AND k.channel_id = ?2
        AND t.visibility = 'channel'""";

  static final String CYCLE_SQL =
      """
      WITH RECURSIVE reach(id) AS (
          SELECT value FROM json_each(?1)
          UNION
          SELECT w.waits_for FROM task_waits w JOIN reach r ON w.thread_id = r.id
      )
      SELECT 1 FROM reach WHERE id = ?2 LIMIT 1""";

  static final String UNDONE_WAITS_SQL =
      """
      SELECT 1
      FROM task_waits w
      JOIN thread_tasks dep ON dep.thread_id = w.waits_for
      WHERE w.thread_id = ?1 AND dep.stage <> 'done'
      LIMIT 1""";

  static final String HAS_WAITERS_SQL = "SELECT 1 FROM task_waits WHERE waits_for = ?1 LIMIT 1";

  private TaskWaits() {}

  static List<String> cleanEdge(String threadId, List<String> waitsFor) {
    if (waitsFor == null) {
      return null;
    }
    if (waitsFor.size() > MessagingLimits.TASK_WAITS_MAX) {
      throw new IllegalArgumentException(
          "A task can wait for at most " + MessagingLimits.TASK_WAITS_MAX + " others.");
    }
    var seen = new HashSet<String>();
    for (var target : waitsFor) {
      MessagingLimits.requireThreadId(target);
      if (target.equals(threadId)) {
        throw new IllegalArgumentException("A task cannot wait for itself.");
      }
      if (!seen.add(target)) {
        throw new IllegalArgumentException("Duplicate thread id '" + target + "' in waits_for.");
      }
    }
    return waitsFor.stream().sorted().toList();
  }

  static void validateForThread(
      Sqlite db, ThreadStore.Thread thread, List<String> sortedWaits, boolean checkCycles) {
    if (sortedWaits.isEmpty()) {
      return;
    }
    if (thread.visibility() == ThreadStore.Visibility.RESTRICTED) {
      throw new IllegalArgumentException("A restricted thread's task waits for nothing.");
    }
    var json = YamlUtil.dumpJson(sortedWaits);
    var valid =
        new HashSet<>(db.query(VALID_TARGETS_SQL, row -> row.text(0), json, thread.channelId()));
    for (var target : sortedWaits) {
      if (!valid.contains(target)) {
        throw new IllegalArgumentException(
            "Thread '" + target + "' is not a task on this channel's board.");
      }
    }
    if (checkCycles
        && db.queryOne(CYCLE_SQL, row -> row.integer(0), json, thread.id()).isPresent()) {
      throw new MessagingConflictException("That would make the tasks wait for each other.");
    }
  }

  static void replace(Sqlite db, String threadId, List<String> sortedWaits, boolean hadPrior) {
    if (hadPrior) {
      db.execute("DELETE FROM task_waits WHERE thread_id = ?1", threadId);
    }
    for (var target : sortedWaits) {
      db.execute("INSERT INTO task_waits (thread_id, waits_for) VALUES (?1, ?2)", threadId, target);
    }
  }

  static void requireAllDone(Sqlite db, String threadId) {
    if (db.queryOne(UNDONE_WAITS_SQL, row -> row.integer(0), threadId).isPresent()) {
      throw new MessagingConflictException("This task waits for others that are not done.");
    }
  }

  static void requireNoWaiters(Sqlite db, String threadId) {
    if (db.queryOne(HAS_WAITERS_SQL, row -> row.integer(0), threadId).isPresent()) {
      throw new MessagingConflictException("Other tasks wait for this one.");
    }
  }
}
