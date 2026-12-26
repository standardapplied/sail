/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.util.List;

/**
 * Shared claim-lapse settlement used by both {@link TaskStore}'s per-write settle and its periodic
 * {@link TaskStore#lapse()} pass: clears the claim, posts one {@code note} message through {@link
 * MessageWrite#into}, Sail's own words ({@link MessageStore#SAIL_AUTHOR}), never the claimant's,
 * and appends one {@code task.changed} event. Only an agent's claim has a bound, so only it lapses.
 */
final class TaskLapse {

  static final String LAPSE_NOTE = "The claim on this task lapsed: it is ready again.";

  static final String CLEAR_CLAIM_SQL =
      """
      UPDATE thread_tasks
      SET stage = 'ready', stage_at = ?2, claimant = NULL, claim_token = NULL,
          claim_client_id = NULL, claimed_at = NULL, claim_lapses_at = NULL
      WHERE thread_id = ?1""";

  static final String DUE_CLAIMS_SQL =
      """
      SELECT k.thread_id, k.channel_id, k.stage_at, k.accountable, k.needs,
             k.claimant, k.limit_cents, k.limit_seconds,
             (SELECT group_concat(w.waits_for)
              FROM task_waits w
              WHERE w.thread_id = k.thread_id),
             t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END,
             (SELECT json_extract(o.detail, '$.ask.to')
              FROM thread_turns u
              JOIN messages o
                ON o.thread_id = u.thread_id AND o.seq > u.handed_to AND o.turn = u.turn
               AND %s
              WHERE u.thread_id = k.thread_id AND u.ended_at IS NULL
              ORDER BY o.seq ASC
              LIMIT 1)
      FROM thread_tasks k
      CROSS JOIN threads t ON t.id = k.thread_id
      WHERE k.claim_lapses_at IS NOT NULL
        AND k.needs IS NULL
        AND k.claim_lapses_at <= ?1
      ORDER BY k.claim_lapses_at ASC, k.thread_id ASC
      LIMIT ?2"""
          .formatted(AskDetail.open("o"));

  private record DueClaim(
      String threadId,
      String channelId,
      Task task,
      long lastSeq,
      List<String> restrictedTo,
      String openAskTo) {}

  private TaskLapse() {}

  static Task lapseOne(
      Sqlite db,
      StreamLog streamLog,
      String threadId,
      String channelId,
      long lastSeq,
      List<String> restrictedTo,
      Task task,
      String openAskTo,
      Instant now) {
    db.execute(CLEAR_CLAIM_SQL, threadId, now);
    var audience = StreamLog.Audience.thread(channelId, threadId, restrictedTo);
    var nextSeq = lastSeq + 1L;
    var note =
        new ThreadMessages.Message(
            new MessageId(threadId, nextSeq),
            Ids.newId().toString(),
            threadId,
            nextSeq,
            Actor.SYSTEM_HANDLE,
            now,
            ThreadMessages.MessageKind.NOTE,
            LAPSE_NOTE,
            List.of(),
            null,
            null,
            null,
            null,
            null,
            0L);
    var flippedViewers = CountsChanged.readViewersOfRootThread(db, threadId, "");
    MessageWrite.into(db, streamLog, audience, note, List.of(), false, "");
    var ready = task.movedTo(Task.Stage.READY, now, null, null);
    var people = TaskBoard.resolvePeople(db, TaskBoard.personIdsOf(ready, openAskTo));
    streamLog.append(
        audience,
        StreamLog.EventType.TASK_CHANGED,
        MessagingObjects.withPeople(MessagingObjects.taskObject(ready), people),
        now);
    CountsChanged.announceForTaskChangeAndPeople(
        db, streamLog, threadId, task, ready, flippedViewers, now);
    return ready;
  }

  static int lapseBatch(Sqlite db, StreamLog streamLog, Instant now) {
    var due = db.query(DUE_CLAIMS_SQL, TaskLapse::mapDue, now, MessagingLimits.TASK_LAPSE_BATCH);
    for (var claim : due) {
      lapseOne(
          db,
          streamLog,
          claim.threadId(),
          claim.channelId(),
          claim.lastSeq(),
          claim.restrictedTo(),
          claim.task(),
          claim.openAskTo(),
          now);
    }
    return due.size();
  }

  private static DueClaim mapDue(Sqlite.Row row) {
    var limit = row.isNull(6) ? null : new Task.Limit(row.integer(6), row.integer(7));
    var task =
        new Task(
            Task.Stage.IN_PROGRESS,
            row.instant(2),
            row.text(3),
            row.text(4),
            row.text(5),
            null,
            MessagingAccess.parseParticipants(row.text(8)),
            limit);
    var restrictedTo = row.isNull(10) ? null : MessagingAccess.parseParticipants(row.text(10));
    return new DueClaim(row.text(0), row.text(1), task, row.integer(9), restrictedTo, row.text(11));
  }
}
