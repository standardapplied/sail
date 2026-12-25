/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Objects;

/**
 * Emits personal {@link StreamLog.EventType#COUNTS_CHANGED} ({@code { "running", "tasks_open" }})
 * events inside write transactions whenever a person's server-computed {@code running} or {@code
 * tasks_open} count changes (K5e).
 */
final class CountsChanged {

  record Counts(long running, long runningTurns, long tasksOpen) {}

  private record ViewerCounts(String personId, Counts counts) {}

  static final String COUNTS_FOR_PERSON_SQL =
      "SELECT ("
          + ThreadStore.RUNNING_COUNT_SQL
          + "), ("
          + ThreadStore.RUNNING_TURNS_COUNT_SQL
          + "), ("
          + TaskBoard.OPEN_COUNT_SQL
          + ") FROM fdes WHERE id = ?1 AND status = 'active'";

  static final String TURN_CHANGE_VIEWERS_SQL =
      "SELECT om.member_id, ("
          + ThreadStore.RUNNING_COUNT_SQL.replace("?1", "om.member_id")
          + "), ("
          + ThreadStore.RUNNING_TURNS_COUNT_SQL.replace("?1", "om.member_id")
          + "), ("
          + TaskBoard.OPEN_COUNT_SQL.replace("?1", "om.member_id")
          + ") FROM threads ot"
          + " JOIN channel_members om ON om.channel_id = ot.channel_id AND om.left_at IS NULL"
          + " JOIN channels oc ON oc.id = ot.channel_id AND oc.archived_at IS NULL"
          + " JOIN fdes ofd ON ofd.id = om.member_id AND ofd.status = 'active'"
          + " WHERE ot.id = ?1"
          + "   AND (ot.visibility = 'channel'"
          + "        OR EXISTS (SELECT 1 FROM thread_participants op"
          + "                   WHERE op.thread_id = ot.id AND op.member_id = om.member_id))"
          + " ORDER BY om.member_id ASC";

  static final String COMPUTER_OWNER_SQL =
      "SELECT ot.owner_id, ("
          + ThreadStore.RUNNING_COUNT_SQL.replace("?1", "ot.owner_id")
          + "), ("
          + ThreadStore.RUNNING_TURNS_COUNT_SQL.replace("?1", "ot.owner_id")
          + "), ("
          + TaskBoard.OPEN_COUNT_SQL.replace("?1", "ot.owner_id")
          + ") FROM threads ot"
          + " JOIN channel_members om"
          + "   ON om.channel_id = ot.channel_id AND om.member_id = ot.owner_id AND om.left_at IS NULL"
          + " JOIN channels oc ON oc.id = ot.channel_id AND oc.archived_at IS NULL"
          + " JOIN fdes ofd ON ofd.id = ot.owner_id AND ofd.status = 'active'"
          + " WHERE ot.id = ?1"
          + "   AND NOT EXISTS ("
          + "       SELECT 1 FROM thread_turns ou"
          + "       WHERE ou.thread_id = ot.id AND ou.ended_at IS NULL)";

  private CountsChanged() {}

  static Counts of(Sqlite db, String personId) {
    return db.queryOne(
            COUNTS_FOR_PERSON_SQL,
            row -> new Counts(row.integer(0), row.integer(1), row.integer(2)),
            personId)
        .orElse(null);
  }

  static Map<String, Counts> snapshot(Sqlite db, Collection<String> personIds) {
    var out = new LinkedHashMap<String, Counts>();
    for (var personId : personIds) {
      if (personId != null && !out.containsKey(personId)) {
        var counts = of(db, personId);
        if (counts != null) {
          out.put(personId, counts);
        }
      }
    }
    return out;
  }

  static void announceFlips(
      Sqlite db, StreamLog streamLog, Map<String, Counts> before, Instant at) {
    for (var entry : before.entrySet()) {
      var after = of(db, entry.getKey());
      if (after != null && !after.equals(entry.getValue())) {
        append(streamLog, entry.getKey(), after, at);
      }
    }
  }

  static void announceForTurnChange(Sqlite db, StreamLog streamLog, String threadId, Instant at) {
    var viewers =
        db.query(
            TURN_CHANGE_VIEWERS_SQL,
            row ->
                new ViewerCounts(
                    row.text(0), new Counts(row.integer(1), row.integer(2), row.integer(3))),
            threadId);
    for (var viewer : viewers) {
      append(streamLog, viewer.personId(), viewer.counts(), at);
    }
  }

  static void announceForComputerChange(
      Sqlite db, StreamLog streamLog, String threadId, Instant at) {
    db.queryOne(
            COMPUTER_OWNER_SQL,
            row ->
                new ViewerCounts(
                    row.text(0), new Counts(row.integer(1), row.integer(2), row.integer(3))),
            threadId)
        .ifPresent(owner -> append(streamLog, owner.personId(), owner.counts(), at));
  }

  static final String COUNTS_IF_VISIBLE_SQL =
      "SELECT ("
          + ThreadStore.RUNNING_COUNT_SQL.replace("?1", "?2")
          + "), ("
          + ThreadStore.RUNNING_TURNS_COUNT_SQL.replace("?1", "?2")
          + "), ("
          + TaskBoard.OPEN_COUNT_SQL.replace("?1", "?2")
          + ") FROM threads ot"
          + " JOIN channel_members om"
          + "   ON om.channel_id = ot.channel_id AND om.member_id = ?2 AND om.left_at IS NULL"
          + " JOIN channels oc ON oc.id = ot.channel_id AND oc.archived_at IS NULL"
          + " JOIN fdes ofd ON ofd.id = ?2 AND ofd.status = 'active'"
          + " WHERE ot.id = ?1"
          + "   AND (ot.visibility = 'channel'"
          + "        OR EXISTS (SELECT 1 FROM thread_participants op"
          + "                   WHERE op.thread_id = ot.id AND op.member_id = ?2))";

  static void announceForTaskChange(
      Sqlite db, StreamLog streamLog, String threadId, Task before, Task after, Instant at) {
    var candidates = new LinkedHashSet<String>();
    addTaskPeople(before, candidates);
    addTaskPeople(after, candidates);
    for (var personId : candidates) {
      if (holdsOpen(before, personId) != holdsOpen(after, personId)) {
        db.queryOne(
                COUNTS_IF_VISIBLE_SQL,
                row -> new Counts(row.integer(0), row.integer(1), row.integer(2)),
                threadId,
                personId)
            .ifPresent(counts -> append(streamLog, personId, counts, at));
      }
    }
  }

  static boolean threadAffectsPersonCounts(ThreadStore.Thread thread, String personId) {
    return thread.turnOpen()
        || (thread.ownerId().equals(personId)
            && thread.computer() != null
            && thread.computer().state().up())
        || (thread.task() != null && holdsOpen(thread.task(), personId));
  }

  private static void addTaskPeople(Task task, LinkedHashSet<String> target) {
    if (task == null) {
      return;
    }
    if (task.accountable() != null) {
      target.add(task.accountable());
    }
    if (task.claimant() != null) {
      target.add(task.claimant());
    }
  }

  private static boolean holdsOpen(Task task, String personId) {
    return task != null
        && isOpen(task.stage())
        && (Objects.equals(personId, task.accountable())
            || Objects.equals(personId, task.claimant()));
  }

  private static boolean isOpen(Task.Stage stage) {
    return stage == Task.Stage.READY
        || stage == Task.Stage.IN_PROGRESS
        || stage == Task.Stage.IN_REVIEW;
  }

  private static void append(StreamLog streamLog, String personId, Counts counts, Instant at) {
    var body = new LinkedHashMap<String, Object>();
    body.put("running", counts.running());
    body.put("running_turns", counts.runningTurns());
    body.put("tasks_open", counts.tasksOpen());
    streamLog.append(
        StreamLog.Audience.personOnly(personId), StreamLog.EventType.COUNTS_CHANGED, body, at);
  }
}
