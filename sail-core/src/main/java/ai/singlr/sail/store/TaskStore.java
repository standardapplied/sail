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
 * transaction, settles a due lapse of an agent's claim on that task first so expiry is decided by
 * the clock rather than by whether the periodic pass has run, and appends its {@link StreamLog}
 * event atomically.
 *
 * <p>A claim is a person's or an agent's ({@link Claimer}). A person's has no bound: it ends only
 * when they move or release it or the accountable person takes the task over or back, and they
 * write to it as its claimant with its token or without, the claimant being who they are. An
 * agent's lapses when it goes quiet, and only its token writes to it. Reads never write: between an
 * agent's claim's lapse deadline and the next {@link #lapse()} pass (or the next write on that
 * task), a read may still show {@code in_progress}.
 *
 * <p>A write that puts a task in review, or says whom it waits on, puts it in that person's inbox
 * ({@link InboxItems#task}), and one that ends either takes it out.
 *
 * <p>Nothing is written to tasks when a person leaves a channel or a restricted thread. A person
 * who left still holds their claim until the accountable person takes the task over or back (an
 * agent's claim lapses at its bound); an accountable person who no longer acts in the thread may be
 * replaced or have the task taken off the board by anyone who can post in the thread.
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

  /**
   * Who takes a claim. Every caller of the HTTP routes is a {@code PERSON}; an {@code AGENT}'s
   * claim is the one that lapses and is fenced by its token.
   */
  public enum Claimer {
    PERSON,
    AGENT
  }

  /** A claim as its claimant is told it; {@code lapsesAt} is null for a claim with no bound. */
  public record Claimed(
      ThreadStore.Thread thread, String token, Instant lapsesAt, boolean created, long seq) {}

  private record ClaimState(String token, String clientId, Instant lapsesAt) {}

  private record Active(Task task, ClaimState claim, boolean lapsed) {}

  private static final String CLAIM_LOST = "The claim was lost.";
  private static final String NOT_ON_BOARD = "This thread is not on the board.";
  private static final String NOBODY_HOLDS = "Nobody holds this task: claim it.";

  private static final String CLAIM_STATE_SQL =
      "SELECT claim_token, claim_client_id, claim_lapses_at FROM thread_tasks WHERE thread_id = ?1";

  private static final String INSERT_TASK_SQL =
      """
      INSERT INTO thread_tasks
          (thread_id, channel_id, stage, stage_at, accountable, needs, limit_cents, limit_seconds)
      VALUES (?1, ?2, 'ready', ?3, ?4, ?5, ?6, ?7)""";

  private static final String UPDATE_TASK_SQL =
      """
      UPDATE thread_tasks
      SET stage = ?1, stage_at = ?2, accountable = ?3, needs = ?4, limit_cents = ?5,
          limit_seconds = ?6, claimant = ?7, claim_token = ?8, claim_client_id = ?9,
          claimed_at = ?10, claim_lapses_at = ?11
      WHERE thread_id = ?12""";

  private static final String CLAIM_READY_SQL =
      """
      UPDATE thread_tasks
      SET stage = 'in_progress', stage_at = ?4, claimant = ?1, claim_token = ?2,
          claim_client_id = ?3, claimed_at = ?4, claim_lapses_at = ?5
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
    requireTokenShape(change.claimToken());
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

  /**
   * Takes the task off the board, refused while a task that is neither done nor dropped waits for
   * it. A done or dropped one that waits for it waits for it no more, and is told so by a {@code
   * task.changed} of its own after this task's {@code task.removed}.
   */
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
          var settledWaiters = TaskWaits.waiters(db, threadId);
          var beforeNeedsYou =
              thread.ask() == null && task.needs() != null
                  ? ChannelNeedsYou.snapshot(db, thread.channelId(), List.of(task.needs()))
                  : java.util.Map.<String, Boolean>of();
          db.execute("DELETE FROM thread_tasks WHERE thread_id = ?1", threadId);
          streamLog.append(
              audienceOf(thread),
              StreamLog.EventType.TASK_REMOVED,
              MessagingObjects.taskObject(task),
              now);
          for (var waiter : settledWaiters) {
            db.queryOne(MessagingAccess.THREAD_SHARED_SQL, ThreadStore::mapThread, waiter)
                .ifPresent(waiting -> appendChanged(waiting, waiting.task(), now));
          }
          InboxItems.task(db, streamLog, thread, task, null, personId, now);
          if (!beforeNeedsYou.isEmpty()) {
            ChannelNeedsYou.announceFlips(db, streamLog, thread.channelId(), beforeNeedsYou, now);
          }
          CountsChanged.announceForTaskChange(db, streamLog, threadId, task, null, now);
          var updated =
              active.lapsed() ? access.requireThread(personId, threadId) : thread.withTask(null);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  public Claimed claim(
      String personId, String threadId, String clientId, boolean takeOver, Claimer claimer) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClientId(clientId);
    Objects.requireNonNull(claimer, "claimer");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.task() == null) {
            throw new MessagingConflictException(NOT_ON_BOARD);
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
          var lapsesAt =
              claimer == Claimer.AGENT ? now.plus(MessagingLimits.TASK_CLAIM_LAPSE) : null;
          Task updatedTask;
          if (takeOver) {
            if (task.stage() != Task.Stage.IN_PROGRESS) {
              throw new MessagingConflictException(NOBODY_HOLDS);
            }
            db.execute(TAKE_OVER_SQL, personId, token, clientId, now, lapsesAt, threadId);
            updatedTask = task.movedTo(Task.Stage.IN_PROGRESS, task.stageAt(), personId, now);
          } else {
            requireClaimable(thread, task);
            db.execute(CLAIM_READY_SQL, personId, token, clientId, now, lapsesAt, threadId);
            updatedTask = task.movedTo(Task.Stage.IN_PROGRESS, now, personId, now);
          }
          appendChanged(thread, updatedTask, now);
          CountsChanged.announceForTaskChange(db, streamLog, threadId, task, updatedTask, now);
          var updatedThread =
              active.lapsed()
                  ? access.requireThread(personId, threadId)
                  : thread.withTask(updatedTask);
          return new Claimed(updatedThread, token, lapsesAt, true, streamLog.position());
        });
  }

  /**
   * Its claimant is still at work. An agent's claim's bound starts again; a person's claim has
   * none, so it writes nothing and answers the thread.
   */
  public Claimed renew(String personId, String threadId, String token) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    requireTokenShape(token);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var now = now();
          var claim = held(personId, thread, now, token).claim();
          if (claim.lapsesAt() == null) {
            return new Claimed(thread, claim.token(), null, false, streamLog.position());
          }
          var lapsesAt = now.plus(MessagingLimits.TASK_CLAIM_LAPSE);
          db.execute(RENEW_CLAIM_SQL, lapsesAt, threadId, personId, claim.token());
          return new Claimed(thread, claim.token(), lapsesAt, false, streamLog.position());
        });
  }

  public Positioned<ThreadStore.Thread> release(String personId, String threadId, String token) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    requireTokenShape(token);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var now = now();
          var task = held(personId, thread, now, token).task();
          db.execute(TaskLapse.CLEAR_CLAIM_SQL, threadId, now);
          var released = task.movedTo(Task.Stage.READY, now, null, null);
          appendChanged(thread, released, now);
          CountsChanged.announceForTaskChange(db, streamLog, threadId, task, released, now);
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
      throw new MessagingConflictException(CLAIM_LOST);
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
    var beforeNeedsYou =
        thread.ask() == null && needs != null
            ? ChannelNeedsYou.snapshot(db, thread.channelId(), List.of(needs))
            : java.util.Map.<String, Boolean>of();
    var limit = change.limit();
    db.execute(
        INSERT_TASK_SQL,
        thread.id(),
        thread.channelId(),
        now,
        accountable,
        needs,
        limit == null ? null : limit.cents(),
        limit == null ? null : limit.seconds());
    TaskWaits.replace(db, thread.id(), waits, false);
    var created = new Task(Task.Stage.READY, now, accountable, needs, null, null, waits, limit);
    appendChanged(thread, created, now);
    InboxItems.task(db, streamLog, thread, null, created, personId, now);
    if (!beforeNeedsYou.isEmpty()) {
      ChannelNeedsYou.announceFlips(db, streamLog, thread.channelId(), beforeNeedsYou, now);
    }
    CountsChanged.announceForTaskChange(db, streamLog, thread.id(), null, created, now);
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
    var asClaimant =
        change.claimToken() != null
            || personId.equals(task.claimant()) && active.claim().lapsesAt() == null;
    var by = new TaskChange.Authority(asClaimant, personId.equals(task.accountable()));
    var next = rules.next(thread, task, change, sortedWaits, by, now);
    if (!next.equals(task)) {
      var needsChanged = thread.ask() == null && !Objects.equals(task.needs(), next.needs());
      var beforeNeedsYou =
          needsChanged
              ? ChannelNeedsYou.snapshot(
                  db, thread.channelId(), java.util.Arrays.asList(task.needs(), next.needs()))
              : java.util.Map.<String, Boolean>of();
      store(thread.id(), task, next, active.claim(), now);
      appendChanged(thread, next, now);
      InboxItems.task(db, streamLog, thread, task, next, personId, now);
      if (!beforeNeedsYou.isEmpty()) {
        ChannelNeedsYou.announceFlips(db, streamLog, thread.channelId(), beforeNeedsYou, now);
      }
      CountsChanged.announceForTaskChange(db, streamLog, thread.id(), task, next, now);
    }
    var result =
        active.lapsed() ? access.requireThread(personId, thread.id()) : thread.withTask(next);
    return new Created<>(result, false, streamLog.position());
  }

  /**
   * Writes {@code next} over {@code task}. A claim with a bound that the task keeps restarts it
   * when the task stops waiting on a person, since it could not lapse while it did.
   */
  private void store(String threadId, Task task, Task next, ClaimState claim, Instant now) {
    var keepsClaim = next.claimant() != null;
    var restarts =
        keepsClaim && task.needs() != null && next.needs() == null && claim.lapsesAt() != null;
    db.execute(
        UPDATE_TASK_SQL,
        next.stage().wire(),
        next.stageAt(),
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
      throw new MessagingConflictException(rules.holds(thread, task));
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
    if (task.needs() == null && claim.lapsesAt() != null && !now.isBefore(claim.lapsesAt())) {
      var ready =
          TaskLapse.lapseOne(
              db,
              streamLog,
              thread.id(),
              thread.channelId(),
              thread.last().seq(),
              restrictedTo(thread),
              task,
              thread.ask() == null ? null : thread.ask().to(),
              now);
      return new Active(ready, null, true);
    }
    return new Active(task, claim, false);
  }

  private void appendChanged(ThreadStore.Thread thread, Task task, Instant now) {
    var people = TaskBoard.resolvePeople(db, TaskBoard.personIdsOf(thread, task));
    streamLog.append(
        audienceOf(thread),
        StreamLog.EventType.TASK_CHANGED,
        MessagingObjects.withPeople(MessagingObjects.taskObject(task), people),
        now);
  }

  private Instant now() {
    return clock.instant().truncatedTo(ChronoUnit.MILLIS);
  }

  /**
   * The task and its live claim, which the caller holds: by its token when they send one, and
   * otherwise by being its claimant, which only a claim with no bound (a person's) allows.
   */
  private Active held(String personId, ThreadStore.Thread thread, Instant now, String token) {
    if (thread.task() == null) {
      throw new MessagingConflictException(token == null ? NOT_ON_BOARD : CLAIM_LOST);
    }
    var active = settleLapse(thread, now);
    if (token != null) {
      requireLiveToken(personId, active, token);
      return active;
    }
    if (active.claim() == null) {
      throw new MessagingConflictException("Nobody holds this task.");
    }
    if (!personId.equals(active.task().claimant())) {
      throw new MessagingConflictException(rules.holds(thread, active.task()));
    }
    if (active.claim().lapsesAt() != null) {
      throw new IllegalArgumentException("A claim that lapses is written to with its claim_token.");
    }
    return active;
  }

  /** Refuses a token that is not the live claim's, or a caller who is not its claimant. */
  private static void requireLiveToken(String personId, Active active, String token) {
    if (active.claim() == null
        || !personId.equals(active.task().claimant())
        || !token.equals(active.claim().token())) {
      throw new MessagingConflictException(CLAIM_LOST);
    }
  }

  private static void requireTokenShape(String token) {
    if (token != null) {
      MessagingLimits.requireClaimToken(token);
    }
  }

  private static StreamLog.Audience audienceOf(ThreadStore.Thread thread) {
    return StreamLog.Audience.thread(thread.channelId(), thread.id(), restrictedTo(thread));
  }

  private static List<String> restrictedTo(ThreadStore.Thread thread) {
    return thread.visibility() == ThreadStore.Visibility.RESTRICTED ? thread.participants() : null;
  }
}
