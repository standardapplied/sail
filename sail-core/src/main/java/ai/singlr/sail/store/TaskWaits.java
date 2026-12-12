/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.YamlUtil;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

/**
 * Validation, cycle detection and persistence for {@code task_waits} edges between tasks on one
 * channel's board.
 */
final class TaskWaits {

  static final String VALID_TARGETS_SQL =
      """
      SELECT k.thread_id, k.stage
      FROM thread_tasks k
      JOIN threads t ON t.id = k.thread_id
      WHERE k.thread_id IN (SELECT value FROM json_each(?1))
        AND k.channel_id = ?2
        AND t.visibility = 'channel'""";

  /** Whether any of the tasks the JSON list {@code ?1} names is dropped. */
  static final String DROPPED_SQL =
      """
      SELECT 1
      FROM thread_tasks
      WHERE thread_id IN (SELECT value FROM json_each(?1)) AND stage = 'dropped'
      LIMIT 1""";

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

  /**
   * Whether a task that is neither done nor dropped waits for task {@code ?1}: such a one keeps it
   * from being dropped or taken off the board.
   */
  static final String HAS_WAITERS_SQL =
      """
      SELECT 1
      FROM task_waits w
      JOIN thread_tasks k ON k.thread_id = w.thread_id
      WHERE w.waits_for = ?1 AND k.stage NOT IN ('done', 'dropped')
      LIMIT 1""";

  static final String WAITERS_SQL =
      "SELECT thread_id FROM task_waits WHERE waits_for = ?1 ORDER BY thread_id";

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
    var stages =
        db
            .query(
                VALID_TARGETS_SQL,
                row -> Map.entry(row.text(0), row.text(1)),
                json,
                thread.channelId())
            .stream()
            .collect(Collectors.toMap(Map.Entry::getKey, Map.Entry::getValue));
    for (var target : sortedWaits) {
      var stage = stages.get(target);
      if (stage == null) {
        throw new IllegalArgumentException(
            "Thread '" + target + "' is not a task on this channel's board.");
      }
      if (Task.Stage.DROPPED.wire().equals(stage)) {
        throw new IllegalArgumentException(
            "Thread '" + target + "' is dropped, so no task waits for it.");
      }
    }
    if (checkCycles
        && db.queryOne(CYCLE_SQL, row -> row.integer(0), json, thread.id()).isPresent()) {
      throw new MessagingConflictException("That would make the tasks wait for each other.");
    }
  }

  /**
   * Refuses a task that is to be ready, in progress or in review while it waits for a dropped one,
   * which would never be done: the person takes it out of what the task waits for first.
   */
  static void requireNoneDropped(Sqlite db, List<String> waitsFor) {
    if (!waitsFor.isEmpty()
        && db.queryOne(DROPPED_SQL, row -> row.integer(0), YamlUtil.dumpJson(waitsFor))
            .isPresent()) {
      throw new MessagingConflictException(
          "This task waits for a dropped task: stop waiting for it first.");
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

  /** The tasks that wait for task {@code threadId}, by thread id. */
  static List<String> waiters(Sqlite db, String threadId) {
    return db.query(WAITERS_SQL, row -> row.text(0), threadId);
  }

  static void requireNoWaiters(Sqlite db, String threadId) {
    if (db.queryOne(HAS_WAITERS_SQL, row -> row.integer(0), threadId).isPresent()) {
      throw new MessagingConflictException("Other tasks wait for this one.");
    }
  }
}
