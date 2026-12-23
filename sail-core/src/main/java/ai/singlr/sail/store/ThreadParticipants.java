/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.util.List;

/** Thread participant membership mutations backing {@link ThreadStore}. */
final class ThreadParticipants {

  private static final String KEEP_READ_OF_RESTRICTED_SQL =
      MessagingAccess.keepReads("t.id = ?1 AND t.visibility = 'restricted'");

  private ThreadParticipants() {}

  static Positioned<ThreadStore.Thread> addParticipant(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String threadId,
      String memberToAddId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(memberToAddId, "Member id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var isMember =
              db.queryOne(
                      "SELECT 1 FROM channel_members"
                          + " WHERE channel_id = ?1 AND member_id = ?2 AND left_at IS NULL",
                      row -> row.integer(0),
                      thread.channelId(),
                      memberToAddId)
                  .isPresent();
          if (!isMember) {
            throw new IllegalArgumentException(
                "Person '" + memberToAddId + "' is not a current member of the channel.");
          }
          if (thread.participants().contains(memberToAddId)) {
            return new Positioned<>(thread, streamLog.position());
          }
          if (thread.crossChannelScope()) {
            throw new MessagingConflictException(
                "This thread holds cross-channel agent access and must stay private to its owner.");
          }
          var updated =
              thread.withParticipants(
                  ChannelAgents.addSorted(thread.participants(), memberToAddId));
          var now = DateTimeUtils.now();
          if (thread.visibility() == ThreadStore.Visibility.RESTRICTED) {
            return new Positioned<>(
                addRestrictedParticipant(db, streamLog, access, updated, memberToAddId, now),
                streamLog.position());
          }
          var since =
              streamLog.append(
                  StreamLog.Audience.thread(thread.channelId(), threadId, null),
                  StreamLog.EventType.THREAD_CHANGED,
                  ThreadQueue.enrichShared(
                      db, access, updated, MessagingObjects.threadObject(updated, false)),
                  now);
          db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, memberToAddId, since);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  private static ThreadStore.Thread addRestrictedParticipant(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      ThreadStore.Thread updated,
      String memberToAddId,
      Instant now) {
    var trackNeedsYou = memberToAddId.equals(effectiveNeeds(updated));
    var beforeNeedsYou =
        trackNeedsYou && access.channelNeedsYou(updated.channelId(), memberToAddId);
    var beforeCounts =
        CountsChanged.threadAffectsPersonCounts(updated, memberToAddId)
            ? CountsChanged.snapshot(db, List.of(memberToAddId))
            : java.util.Map.<String, CountsChanged.Counts>of();
    var since =
        streamLog.appendMoving(
            StreamLog.Audience.thread(updated.channelId(), updated.id(), updated.participants()),
            StreamLog.EventType.THREAD_CHANGED,
            seq ->
                ThreadQueue.enrichShared(
                    db,
                    access,
                    updated.withActivity(seq),
                    MessagingObjects.threadObject(updated.withActivity(seq), false)),
            now);
    var moved = updated.withActivity(since);
    db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, updated.id(), memberToAddId, since);
    db.execute("UPDATE threads SET activity = ?1 WHERE id = ?2", since, updated.id());
    var forAdded = forParticipant(db, moved, memberToAddId);
    streamLog.append(
        StreamLog.Audience.person(updated.channelId(), updated.id(), memberToAddId),
        StreamLog.EventType.THREAD_ADDED,
        ThreadQueue.enrichForPerson(
            db, access, memberToAddId, forAdded, MessagingObjects.threadObject(forAdded, true)),
        now);
    if (trackNeedsYou) {
      access.announceNeedsYouFlip(
          streamLog, updated.channelId(), memberToAddId, beforeNeedsYou, now);
    }
    if (moved.parentThreadId() != null) {
      ThreadHierarchy.announceParentForPersonInTx(
          db, streamLog, access, memberToAddId, moved.parentThreadId(), now);
    }
    if (!beforeCounts.isEmpty()) {
      CountsChanged.announceFlips(db, streamLog, beforeCounts, now);
    }
    return moved;
  }

  static Positioned<ThreadStore.Thread> removeParticipant(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String threadId,
      String memberToRemoveId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(memberToRemoveId, "Member id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.ownerId().equals(memberToRemoveId)) {
            throw new MessagingConflictException("Cannot remove the owner of a thread.");
          }
          var trackNeedsYou =
              thread.visibility() == ThreadStore.Visibility.RESTRICTED
                  && memberToRemoveId.equals(effectiveNeeds(thread));
          var beforeNeedsYou =
              trackNeedsYou && access.channelNeedsYou(thread.channelId(), memberToRemoveId);
          var beforeCounts =
              thread.visibility() == ThreadStore.Visibility.RESTRICTED
                      && CountsChanged.threadAffectsPersonCounts(thread, memberToRemoveId)
                  ? CountsChanged.snapshot(db, List.of(memberToRemoveId))
                  : java.util.Map.<String, CountsChanged.Counts>of();
          db.execute(KEEP_READ_OF_RESTRICTED_SQL, threadId, memberToRemoveId);
          db.execute(
              "DELETE FROM thread_participants WHERE thread_id = ?1 AND member_id = ?2",
              threadId,
              memberToRemoveId);
          if (db.changes() == 0) {
            return new Positioned<>(thread, streamLog.position());
          }
          var updated = thread.withParticipants(participantsOf(db, threadId));
          var now = DateTimeUtils.now();
          ThreadQueue.announceThreadChangedWithQueue(db, streamLog, access, updated, now);
          if (thread.visibility() == ThreadStore.Visibility.RESTRICTED) {
            streamLog.append(
                StreamLog.Audience.person(thread.channelId(), threadId, memberToRemoveId),
                StreamLog.EventType.THREAD_REMOVED,
                MessagingObjects.withChannel(
                    MessagingObjects.threadObject(updated, false),
                    thread.channelId(),
                    access.channelUnread(thread.channelId(), memberToRemoveId)),
                now);
            InboxItems.lost(db, streamLog, memberToRemoveId, thread.channelId(), threadId, now);
            if (trackNeedsYou) {
              access.announceNeedsYouFlip(
                  streamLog, thread.channelId(), memberToRemoveId, beforeNeedsYou, now);
            }
            if (updated.parentThreadId() != null) {
              ThreadHierarchy.announceParentForPersonInTx(
                  db, streamLog, access, memberToRemoveId, updated.parentThreadId(), now);
            }
            if (!beforeCounts.isEmpty()) {
              CountsChanged.announceFlips(db, streamLog, beforeCounts, now);
            }
          }
          return new Positioned<>(updated, streamLog.position());
        });
  }

  private static String effectiveNeeds(ThreadStore.Thread thread) {
    if (thread.ask() != null) {
      return thread.ask().to();
    }
    return thread.task() != null ? thread.task().needs() : null;
  }

  private static List<String> participantsOf(Sqlite db, String threadId) {
    return db.query(
        "SELECT member_id FROM thread_participants WHERE thread_id = ?1 ORDER BY member_id ASC",
        row -> row.text(0),
        threadId);
  }

  private static ThreadStore.Thread forParticipant(
      Sqlite db, ThreadStore.Thread moved, String personId) {
    return db.queryOne(
            "SELECT seq, done_at IS NOT NULL FROM thread_reads"
                + " WHERE thread_id = ?1 AND person_id = ?2",
            row -> moved.withLastReadSeq(row.integer(0)).withDone(row.integer(1) != 0),
            moved.id(),
            personId)
        .orElseGet(() -> moved.withLastReadSeq(0L).withDone(false));
  }
}
