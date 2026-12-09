/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.List;
import java.util.Objects;

/**
 * Tasks and the channel board over SQLite. Every write runs in one {@code BEGIN IMMEDIATE}
 * transaction, settles any due claim lapse on that task first so expiry is decided by the clock
 * rather than by whether the periodic pass has run, and appends its {@link StreamLog} event
 * atomically.
 *
 * <p>Reads never write: between a claim's lapse deadline and the next {@link #lapse()} pass (or the
 * next write on that task), a read may still show {@code in_progress}.
 *
 * <p>Nothing is written to tasks when a person leaves a channel or a restricted thread. A claimant
 * who left can no longer renew, so their claim lapses at its bound; an accountable person who no
 * longer acts in the thread may be replaced or have the task taken off the board by anyone who can
 * post in the thread.
 */
public final class TaskStore {

  /**
   * Partial change for {@link #put}: {@code null} on any component means the field was not sent.
   * For {@code needs}, {@link MessagingLimits#TASK_NEEDS_NOBODY} clears the person waited on.
   */
  public record Change(
      Task.Stage stage,
      String accountable,
      String needs,
      List<String> waitsFor,
      Task.Limit limit,
      String claimToken) {}

  public record Claimed(
      ThreadStore.Thread thread, String token, Instant lapsesAt, boolean created, long seq) {}

  private record ClaimState(String token, String clientId, Instant lapsesAt) {}

  private record Active(Task task, ClaimState claim, boolean lapsed) {}

  private static final String CLAIM_STATE_SQL =
      "SELECT claim_token, claim_client_id, claim_lapses_at FROM thread_tasks WHERE thread_id = ?1";

  private static final String MEMBER_NAME_SQL =
      "SELECT name FROM channel_members WHERE channel_id = ?1 AND member_id = ?2";

  private static final String INSERT_TASK_SQL =
      """
      INSERT INTO thread_tasks
          (thread_id, channel_id, stage, accountable, needs, limit_cents, limit_seconds)
      VALUES (?1, ?2, 'ready', ?3, ?4, ?5, ?6)""";

  private static final String UPDATE_TASK_SQL =
      """
      UPDATE thread_tasks
      SET stage = ?1, accountable = ?2, needs = ?3, limit_cents = ?4, limit_seconds = ?5,
          claimant = ?6, claim_token = ?7, claim_client_id = ?8, claimed_at = ?9,
          claim_lapses_at = ?10
      WHERE thread_id = ?11""";

  private static final String CLAIM_READY_SQL =
      """
      UPDATE thread_tasks
      SET stage = 'in_progress', claimant = ?1, claim_token = ?2, claim_client_id = ?3,
          claimed_at = ?4, claim_lapses_at = ?5
      WHERE thread_id = ?6 AND stage = 'ready'""";

  private static final String TAKE_OVER_SQL =
      """
      UPDATE thread_tasks
      SET claimant = ?1, claim_token = ?2, claim_client_id = ?3,
          claimed_at = ?4, claim_lapses_at = ?5
      WHERE thread_id = ?6 AND stage = 'in_progress'""";

  private static final String RENEW_CLAIM_SQL =
      """
      UPDATE thread_tasks
      SET claim_lapses_at = ?1
      WHERE thread_id = ?2 AND claimant = ?3 AND claim_token = ?4""";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final TaskChange rules;
  private final InstantSource clock;

  public TaskStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.rules = new TaskChange(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public Created<ThreadStore.Thread> put(String personId, String threadId, Change change) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    Objects.requireNonNull(change, "change");
    if (change.accountable() != null) {
      MessagingLimits.requirePersonId(change.accountable(), "Accountable");
    }
    if (change.needs() != null && !MessagingLimits.TASK_NEEDS_NOBODY.equals(change.needs())) {
      MessagingLimits.requirePersonId(change.needs(), "Needs");
    }
    if (change.claimToken() != null) {
      MessagingLimits.requireClaimToken(change.claimToken());
    }
    var sortedWaits = TaskWaits.cleanEdge(threadId, change.waitsFor());
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var now = now();
          if (thread.task() == null) {
            return createTask(personId, thread, change, sortedWaits, now);
          }
          var active = settleLapse(thread, now);
          return updateTask(personId, thread, active, change, sortedWaits, now);
        });
  }

  public Positioned<ThreadStore.Thread> remove(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.task() == null) {
            return new Positioned<>(thread, streamLog.position());
          }
          var now = now();
          var active = settleLapse(thread, now);
          var task = active.task();
          if (!personId.equals(task.accountable())
              && rules.actsInThread(threadId, task.accountable())) {
            throw new MessagingRefusedException(
                "Only the accountable person takes the task off the board.");
          }
          TaskWaits.requireNoWaiters(db, threadId);
          db.execute("DELETE FROM thread_tasks WHERE thread_id = ?1", threadId);
          streamLog.append(
              audienceOf(thread),
              StreamLog.EventType.TASK_REMOVED,
              MessagingObjects.taskObject(task),
              now);
          var updated =
              active.lapsed() ? access.requireThread(personId, threadId) : thread.withTask(null);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  public Claimed claim(String personId, String threadId, String clientId, boolean takeOver) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClientId(clientId);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.task() == null) {
            throw new MessagingConflictException("This thread is not on the board.");
          }
          var now = now();
          var active = settleLapse(thread, now);
          var task = active.task();
          var claim = active.claim();
          if (takeOver && !personId.equals(task.accountable())) {
            throw new MessagingRefusedException("Only the accountable person takes a task over.");
          }
          if (claim != null
              && personId.equals(task.claimant())
              && clientId.equals(claim.clientId())) {
            return new Claimed(
                thread, claim.token(), claim.lapsesAt(), false, streamLog.position());
          }
          var token = Ids.newId().toString();
          var lapsesAt = now.plus(MessagingLimits.TASK_CLAIM_LAPSE);
          if (takeOver) {
            if (task.stage() != Task.Stage.IN_PROGRESS) {
              throw new MessagingConflictException("Nobody holds this task: claim it.");
            }
            db.execute(TAKE_OVER_SQL, personId, token, clientId, now, lapsesAt, threadId);
          } else {
            requireClaimable(thread, task);
            db.execute(CLAIM_READY_SQL, personId, token, clientId, now, lapsesAt, threadId);
          }
          var updatedTask =
              new Task(
                  Task.Stage.IN_PROGRESS,
                  task.accountable(),
                  task.needs(),
                  personId,
                  now,
                  task.waitsFor(),
                  task.limit());
          appendChanged(thread, updatedTask, now);
          var updatedThread =
              active.lapsed()
                  ? access.requireThread(personId, threadId)
                  : thread.withTask(updatedTask);
          return new Claimed(updatedThread, token, lapsesAt, true, streamLog.position());
        });
  }

  public Claimed renew(String personId, String threadId, String token) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClaimToken(token);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.task() == null) {
            throw new MessagingConflictException("The claim was lost.");
          }
          var now = now();
          var active = settleLapse(thread, now);
          requireLiveToken(personId, active, token);
          var lapsesAt = now.plus(MessagingLimits.TASK_CLAIM_LAPSE);
          db.execute(RENEW_CLAIM_SQL, lapsesAt, threadId, personId, token);
          return new Claimed(thread, token, lapsesAt, false, streamLog.position());
        });
  }

  public Positioned<ThreadStore.Thread> release(String personId, String threadId, String token) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClaimToken(token);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.task() == null) {
            throw new MessagingConflictException("The claim was lost.");
          }
          var now = now();
          var active = settleLapse(thread, now);
          requireLiveToken(personId, active, token);
          db.execute(TaskLapse.CLEAR_CLAIM_SQL, threadId);
          var task = active.task();
          var released =
              new Task(
                  Task.Stage.READY,
                  task.accountable(),
                  task.needs(),
                  null,
                  null,
                  task.waitsFor(),
                  task.limit());
          appendChanged(thread, released, now);
          return new Positioned<>(thread.withTask(released), streamLog.position());
        });
  }

  public int lapse() {
    return db.transaction(() -> TaskLapse.lapseBatch(db, streamLog, now()));
  }

  private Created<ThreadStore.Thread> createTask(
      String personId,
      ThreadStore.Thread thread,
      Change change,
      List<String> sortedWaits,
      Instant now) {
    if (change.stage() != null && change.stage() != Task.Stage.READY) {
      throw new MessagingConflictException("A thread goes on the board as ready.");
    }
    if (change.claimToken() != null) {
      throw new MessagingConflictException("The claim was lost.");
    }
    var accountable = change.accountable() == null ? personId : change.accountable();
    if (change.accountable() != null) {
      rules.requireActs(thread.id(), accountable);
    }
    var needs =
        change.needs() == null || MessagingLimits.TASK_NEEDS_NOBODY.equals(change.needs())
            ? null
            : change.needs();
    if (needs != null) {
      rules.requireActs(thread.id(), needs);
    }
    var waits = sortedWaits == null ? List.<String>of() : sortedWaits;
    TaskWaits.validateForThread(db, thread, waits, false);
    var limit = change.limit();
    db.execute(
        INSERT_TASK_SQL,
        thread.id(),
        thread.channelId(),
        accountable,
        needs,
        limit == null ? null : limit.cents(),
        limit == null ? null : limit.seconds());
    TaskWaits.replace(db, thread.id(), waits, false);
    var created = new Task(Task.Stage.READY, accountable, needs, null, null, waits, limit);
    appendChanged(thread, created, now);
    return new Created<>(thread.withTask(created), true, streamLog.position());
  }

  private Created<ThreadStore.Thread> updateTask(
      String personId,
      ThreadStore.Thread thread,
      Active active,
      Change change,
      List<String> sortedWaits,
      Instant now) {
    var task = active.task();
    if (change.claimToken() != null) {
      requireLiveToken(personId, active, change.claimToken());
    }
    var by =
        new TaskChange.Authority(change.claimToken() != null, personId.equals(task.accountable()));
    var next = rules.next(thread, task, change, sortedWaits, by);
    if (!next.equals(task)) {
      store(thread.id(), task, next, active.claim(), now);
      appendChanged(thread, next, now);
    }
    var result =
        active.lapsed() ? access.requireThread(personId, thread.id()) : thread.withTask(next);
    return new Created<>(result, false, streamLog.position());
  }

  /**
   * Writes {@code next} over {@code task}. A claim the task keeps restarts its bound when the task
   * stops waiting on a person, since it could not lapse while it did.
   */
  private void store(String threadId, Task task, Task next, ClaimState claim, Instant now) {
    var keepsClaim = next.claimant() != null;
    var restarts = task.needs() != null && next.needs() == null;
    db.execute(
        UPDATE_TASK_SQL,
        next.stage().wire(),
        next.accountable(),
        next.needs(),
        next.limit() == null ? null : next.limit().cents(),
        next.limit() == null ? null : next.limit().seconds(),
        next.claimant(),
        keepsClaim ? claim.token() : null,
        keepsClaim ? claim.clientId() : null,
        next.claimedAt(),
        !keepsClaim
            ? null
            : restarts ? now.plus(MessagingLimits.TASK_CLAIM_LAPSE) : claim.lapsesAt(),
        threadId);
    if (!next.waitsFor().equals(task.waitsFor())) {
      TaskWaits.replace(db, threadId, next.waitsFor(), !task.waitsFor().isEmpty());
    }
  }

  private void requireClaimable(ThreadStore.Thread thread, Task task) {
    if (task.stage() == Task.Stage.IN_PROGRESS) {
      var holder =
          db.queryOne(MEMBER_NAME_SQL, row -> row.text(0), thread.channelId(), task.claimant())
              .orElse(task.claimant());
      throw new MessagingConflictException(holder + " holds this task.");
    }
    if (task.stage() != Task.Stage.READY) {
      throw new MessagingConflictException(
          "A task that is " + task.stage().wire() + " cannot be claimed.");
    }
    if (!task.waitsFor().isEmpty()) {
      TaskWaits.requireAllDone(db, thread.id());
    }
  }

  private Active settleLapse(ThreadStore.Thread thread, Instant now) {
    var task = thread.task();
    if (task.stage() != Task.Stage.IN_PROGRESS) {
      return new Active(task, null, false);
    }
    var claim =
        db.queryOne(
                CLAIM_STATE_SQL,
                row -> new ClaimState(row.text(0), row.text(1), row.instant(2)),
                thread.id())
            .orElseThrow();
    if (task.needs() == null && !now.isBefore(claim.lapsesAt())) {
      var ready =
          TaskLapse.lapseOne(
              db,
              streamLog,
              thread.id(),
              thread.channelId(),
              thread.last().seq(),
              restrictedTo(thread),
              task,
              now);
      return new Active(ready, null, true);
    }
    return new Active(task, claim, false);
  }

  private void appendChanged(ThreadStore.Thread thread, Task task, Instant now) {
    streamLog.append(
        audienceOf(thread),
        StreamLog.EventType.TASK_CHANGED,
        MessagingObjects.taskObject(task),
        now);
  }

  private Instant now() {
    return clock.instant().truncatedTo(ChronoUnit.MILLIS);
  }

  private static void requireLiveToken(String personId, Active active, String token) {
    if (active.claim() == null
        || !personId.equals(active.task().claimant())
        || !token.equals(active.claim().token())) {
      throw new MessagingConflictException("The claim was lost.");
    }
  }

  private static StreamLog.Audience audienceOf(ThreadStore.Thread thread) {
    return StreamLog.Audience.thread(thread.channelId(), thread.id(), restrictedTo(thread));
  }

  private static List<String> restrictedTo(ThreadStore.Thread thread) {
    return thread.visibility() == ThreadStore.Visibility.RESTRICTED ? thread.participants() : null;
  }
}
