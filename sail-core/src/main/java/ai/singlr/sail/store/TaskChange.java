/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.List;
import java.util.Objects;

/**
 * What a change to a task that is on the board may be: each field asked for is checked against who
 * asks, in one order, and the task after the change is answered whole or the change is refused. A
 * field asked to be what it already is changes nothing and needs no authority.
 */
final class TaskChange {

  /**
   * As whom a person changes a task: its accountable person, and its claimant when they sent the
   * live claim's token.
   */
  record Authority(boolean claimant, boolean accountable) {}

  private static final String PERSON_ACTS_SQL =
      "SELECT " + MessagingAccess.acts("?2") + " FROM threads t WHERE t.id = ?1";

  private final Sqlite db;

  TaskChange(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  Task next(
      ThreadStore.Thread thread,
      Task task,
      TaskStore.Change change,
      List<String> sortedWaits,
      Authority by) {
    var accountable = handedTo(thread, task, change.accountable(), by);
    var waits = waitedFor(thread, task, sortedWaits, by);
    var limit = limited(task, change.limit(), by);
    var stage = moved(task, change.stage(), by);
    var needs = needed(thread, task, stage, change.needs(), by);
    var keepsClaim = stage == Task.Stage.IN_PROGRESS;
    return new Task(
        stage,
        accountable,
        needs,
        keepsClaim ? task.claimant() : null,
        keepsClaim ? task.claimedAt() : null,
        waits,
        limit);
  }

  private String handedTo(ThreadStore.Thread thread, Task task, String asked, Authority by) {
    if (asked == null || asked.equals(task.accountable())) {
      return task.accountable();
    }
    if (!by.accountable() && actsInThread(thread.id(), task.accountable())) {
      throw new MessagingRefusedException(
          "Only the accountable person hands the task to someone else.");
    }
    requireActs(thread.id(), asked);
    return asked;
  }

  private List<String> waitedFor(
      ThreadStore.Thread thread, Task task, List<String> asked, Authority by) {
    if (asked == null || asked.equals(task.waitsFor())) {
      return task.waitsFor();
    }
    if (!by.accountable()) {
      throw new MessagingRefusedException(
          "Only the accountable person changes what the task waits for.");
    }
    TaskWaits.validateForThread(db, thread, asked, true);
    return asked;
  }

  private static Task.Limit limited(Task task, Task.Limit asked, Authority by) {
    if (asked == null || asked.equals(task.limit())) {
      return task.limit();
    }
    if (!by.accountable()) {
      throw new MessagingRefusedException("Only the accountable person changes the task's limit.");
    }
    return asked;
  }

  private static Task.Stage moved(Task task, Task.Stage asked, Authority by) {
    if (asked == null) {
      return task.stage();
    }
    task.stage().checkMove(asked, by.claimant(), by.accountable());
    return asked;
  }

  /**
   * Whom the task waits on after the change: nobody once it is done or dropped, else the person
   * asked for, who must act in the thread.
   */
  private String needed(
      ThreadStore.Thread thread, Task task, Task.Stage stage, String asked, Authority by) {
    var closed = stage == Task.Stage.DONE || stage == Task.Stage.DROPPED;
    var requested = MessagingLimits.TASK_NEEDS_NOBODY.equals(asked) ? null : asked;
    var differs = asked != null && !Objects.equals(requested, task.needs());
    if (differs && !by.claimant() && !by.accountable()) {
      throw new MessagingRefusedException(
          "Only the claimant or the accountable person says who the task waits on.");
    }
    if (requested != null && closed) {
      throw new MessagingConflictException("A task that is " + stage.wire() + " waits on nobody.");
    }
    if (differs && requested != null) {
      requireActs(thread.id(), requested);
    }
    return closed || differs ? requested : task.needs();
  }

  void requireActs(String threadId, String personId) {
    if (!actsInThread(threadId, personId)) {
      throw new IllegalArgumentException("Person '" + personId + "' cannot see this thread.");
    }
  }

  boolean actsInThread(String threadId, String personId) {
    return db.queryOne(PERSON_ACTS_SQL, row -> row.integer(0), threadId, personId).orElse(0L) != 0L;
  }
}
