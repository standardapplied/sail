/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.util.List;

/**
 * Thread title updates backing {@code PATCH /v1/threads/{t}} (P1): validates length and characters,
 * enforces visibility and owner/channel-creator/company-admin permission, refuses routine desk
 * threads (whose title follows their routine's name), and atomically broadcasts {@code
 * thread.changed} and personal {@code inbox.changed} without marking the thread unread.
 */
public final class ThreadRename {

  private static final String IS_ACTIVE_ADMIN_SQL =
      "SELECT 1 FROM fdes WHERE id = ?1 AND role = 'admin' AND status = 'active'";

  static final String ACTIVE_INBOX_FOR_THREAD_SQL =
      "SELECT id FROM inbox_items WHERE thread_id = ?1 AND state != 'done'"
          + " ORDER BY person_id ASC, id ASC";

  private static final String REFRESH_TASK_TEXT_FOR_THREAD_SQL =
      """
      UPDATE inbox_items
      SET text = CASE cause
          WHEN '%s' THEN (SELECT %s FROM threads t WHERE t.id = inbox_items.thread_id)
          WHEN '%s' THEN (SELECT %s FROM threads t WHERE t.id = inbox_items.thread_id)
          ELSE text
      END
      WHERE thread_id = ?1 AND state != 'done' AND cause IN ('%s', '%s')"""
          .formatted(
              InboxItems.Cause.REVIEW.wire(),
              InboxItems.taskText("?2", "?3"),
              InboxItems.Cause.NEEDS.wire(),
              InboxItems.taskText("?4", "?5"),
              InboxItems.Cause.REVIEW.wire(),
              InboxItems.Cause.NEEDS.wire());

  private ThreadRename() {}

  /**
   * Renames {@code threadId} for {@code personId} to {@code title} ({@code null} or blank clears it
   * back to untitled {@code ""}). Returns the full {@link ThreadStore.ThreadDetail} at the
   * transaction's stream position so the HTTP response matches {@code GET /v1/threads/{t}}.
   */
  public static Positioned<ThreadStore.ThreadDetail> rename(
      ThreadStore threads, String personId, String threadId, String title) {
    return rename(threads.db, threads.streamLog, threads.access, personId, threadId, title);
  }

  static Positioned<ThreadStore.ThreadDetail> rename(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String threadId,
      String title) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    var checked = MessagingLimits.requireTitle(title);
    var nextTitle = checked.isBlank() ? "" : checked;
    return db.transaction(
        () -> {
          var current = access.requireThread(personId, threadId);
          var channelAccess = access.requireChannelMember(personId, current.channelId());
          var allowed =
              current.ownerId().equals(personId)
                  || channelAccess.createdBy().equals(personId)
                  || isActiveAdmin(db, personId);
          if (!allowed) {
            throw new MessagingRefusedException(
                "Only the thread's owner, channel creator, or an admin can rename this thread.");
          }
          if (current.routine() != null) {
            throw new MessagingConflictException(
                "This thread is a company agent's desk: rename the agent to change its title.");
          }
          if (nextTitle.equals(current.title())) {
            db.execute(
                "UPDATE threads SET auto_title = 0 WHERE id = ?1 AND auto_title != 0", threadId);
            return new Positioned<>(detailOf(db, current), streamLog.position());
          }
          var now = DateTimeUtils.now();
          db.execute(
              "UPDATE threads SET title = ?1, auto_title = 0 WHERE id = ?2", nextTitle, threadId);
          var updated = current.withTitle(nextTitle);
          ThreadQueue.announceThreadChangedWithQueue(db, streamLog, access, updated, now);
          refreshInboxForTitleInTx(db, streamLog, threadId, now);
          return new Positioned<>(detailOf(db, updated), streamLog.position());
        });
  }

  /**
   * Auto-titles a thread created with {@code auto_title = 1} from its first {@code text} message
   * inside the active write transaction (AD2). Returns {@code true} iff {@code threads.title} was
   * updated; callers must broadcast {@code thread.changed} and then call {@link
   * #refreshInboxForTitleInTx} so event ordering matches {@link #rename}.
   */
  static boolean autoTitleInTx(Sqlite db, String threadId, String text) {
    var derived = ThreadTitles.fromFirstMessage(text);
    if (derived.isEmpty()) {
      return false;
    }
    db.execute(
        "UPDATE threads SET title = ?1, auto_title = 0"
            + " WHERE id = ?2 AND auto_title = 1 AND title = ''",
        derived,
        threadId);
    return db.changes() > 0;
  }

  /**
   * Refreshes task-derived {@code text} for active review/wait inbox items and emits personal
   * {@code inbox.changed} for every active inbox item on {@code threadId} so Inbox rows pick up the
   * new {@code thread_title} without a re-read (P1).
   */
  static void refreshInboxForTitleInTx(Sqlite db, StreamLog log, String threadId, Instant at) {
    var ids = db.query(ACTIVE_INBOX_FOR_THREAD_SQL, row -> row.text(0), threadId);
    if (ids.isEmpty()) {
      return;
    }
    db.execute(
        REFRESH_TASK_TEXT_FOR_THREAD_SQL,
        threadId,
        InboxItems.TaskItem.REVIEW.untitled(),
        InboxItems.TaskItem.REVIEW.titled(),
        InboxItems.TaskItem.WAIT.untitled(),
        InboxItems.TaskItem.WAIT.titled());
    var told =
        InboxItems.loadByIds(db, ids).stream()
            .map(loaded -> InboxItems.Told.refreshed(loaded.personId(), loaded.item()))
            .toList();
    InboxItems.tell(db, log, told, at);
  }

  private static ThreadStore.ThreadDetail detailOf(Sqlite db, ThreadStore.Thread thread) {
    var people =
        thread.task() == null
            ? List.<TaskBoard.PersonName>of()
            : TaskBoard.resolvePeople(db, TaskBoard.personIdsOf(thread, thread.task()));
    return new ThreadStore.ThreadDetail(thread, people);
  }

  private static boolean isActiveAdmin(Sqlite db, String personId) {
    return db.queryOne(IS_ACTIVE_ADMIN_SQL, row -> row.integer(0), personId).isPresent();
  }
}
