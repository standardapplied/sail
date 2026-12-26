/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import java.time.Instant;
import java.util.List;
import java.util.Optional;

/**
 * The one way a message is written into a thread that exists: a person's post ({@link
 * ThreadMessages#postMessage}) and what an agent's turn leaves ({@link TurnStore}) are the same
 * three writes.
 */
final class MessageWrite {

  private record NoteThread(String channelId, long lastSeq, List<String> restrictedTo) {}

  private static final String NOTE_THREAD_SQL =
      """
      SELECT t.channel_id, t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END
      FROM threads t
      WHERE t.id = ?1""";

  private MessageWrite() {}

  /**
   * Appends one Sail {@code note} inside an already-open write transaction using the thread's own
   * audience (never widening restricted threads). Returns empty when the thread does not exist or
   * {@code requiredChannelId} is non-null and does not match the thread's channel.
   */
  static Optional<ThreadMessages.Message> noteInTx(
      Sqlite db,
      StreamLog streamLog,
      String threadId,
      String authorId,
      String text,
      String detailJson,
      Instant now,
      String requiredChannelId) {
    return noteInTx(
        db, streamLog, threadId, authorId, text, detailJson, now, requiredChannelId, true);
  }

  static Optional<ThreadMessages.Message> noteInTx(
      Sqlite db,
      StreamLog streamLog,
      String threadId,
      String authorId,
      String text,
      String detailJson,
      Instant now,
      String requiredChannelId,
      boolean announceUnread) {
    var thread =
        db.queryOne(
                NOTE_THREAD_SQL,
                row ->
                    new NoteThread(
                        row.text(0),
                        row.integer(1),
                        row.isNull(2) ? null : MessagingAccess.parseParticipants(row.text(2))),
                threadId)
            .orElse(null);
    if (thread == null
        || (requiredChannelId != null && !requiredChannelId.equals(thread.channelId()))) {
      return Optional.empty();
    }
    var nextSeq = thread.lastSeq() + 1L;
    var message =
        new ThreadMessages.Message(
            new MessageId(threadId, nextSeq),
            Ids.newId().toString(),
            threadId,
            nextSeq,
            authorId,
            now,
            ThreadMessages.MessageKind.NOTE,
            text,
            List.of(),
            null,
            null,
            null,
            null,
            detailJson,
            0L);
    var audience = StreamLog.Audience.thread(thread.channelId(), threadId, thread.restrictedTo());
    return Optional.of(into(db, streamLog, audience, message, List.of(), announceUnread, ""));
  }

  /**
   * Appends {@code message}'s {@code message.added} for {@code audience}, moves its thread's {@code
   * last} and {@code activity} to it (a message with no text keeps the preview the thread had) and
   * inserts its row; returns the message as it was told, at the event's position, which is its
   * {@code event} and the thread's new {@code activity}. A person's or an agent's message opens
   * every inbox item of the thread snoozed to the next reply of someone but its person; a {@code
   * note}, Sail's or the harness's words about the thread, is no reply and opens none. Whoever acts
   * for a person writes that person's read state beside it; an agent has none.
   */
  static ThreadMessages.Message into(
      Sqlite db,
      StreamLog streamLog,
      StreamLog.Audience audience,
      ThreadMessages.Message message,
      List<String> targetAgents) {
    return into(db, streamLog, audience, message, targetAgents, true, "");
  }

  static ThreadMessages.Message into(
      Sqlite db,
      StreamLog streamLog,
      StreamLog.Audience audience,
      ThreadMessages.Message message,
      List<String> targetAgents,
      boolean announceUnread,
      String excludeAuthorId) {
    var flippedViewers =
        announceUnread
            ? CountsChanged.readViewersOfRootThread(db, message.threadId(), excludeAuthorId)
            : List.<String>of();
    var preview = message.text() == null ? null : MessagingLimits.preview(message.text());
    var activity =
        streamLog.appendMoving(
            audience,
            StreamLog.EventType.MESSAGE_ADDED,
            event -> MessagingObjects.messageObject(message.at(event)),
            message.at());
    db.execute(
        ThreadStore.UPDATE_THREAD_LAST_SQL,
        message.seq(),
        message.authorId(),
        preview,
        message.at(),
        activity,
        message.threadId());
    db.execute(
        ThreadMessages.INSERT_MESSAGE_SQL,
        message.threadId(),
        message.seq(),
        message.authorId(),
        message.kind().wire(),
        message.text(),
        message.clientId(),
        message.replyWhen() == null ? null : message.replyWhen().wire(),
        message.at(),
        activity,
        Mentions.encode(message.mentions()),
        message.turn(),
        message.steps(),
        message.seconds(),
        message.detail(),
        Mentions.encode(targetAgents),
        message.directed() == null ? null : (message.directed() ? 1 : 0),
        MessageRefs.encode(message.refs()));
    if (message.kind() != ThreadMessages.MessageKind.NOTE) {
      InboxItems.replied(db, streamLog, message.threadId(), message.authorId(), message.at());
    }
    if (!flippedViewers.isEmpty()) {
      CountsChanged.announceForPeople(db, streamLog, flippedViewers, message.at());
    }
    return message.at(activity);
  }

  /**
   * Advances {@code personId}'s thread read row and channel {@code unread_above} bound for {@code
   * message}, which they just wrote, and takes from their inbox the mention there it reads. Shared
   * by {@link ThreadMessages#postMessage} and {@link AskStore#answered}.
   */
  static void markReadByAuthor(
      Sqlite db, StreamLog streamLog, String channelId, ThreadMessages.Message message) {
    var personId = message.authorId();
    db.execute(ThreadStore.UPSERT_THREAD_READ_SQL, message.threadId(), personId, message.seq());
    db.execute(ThreadStore.ADVANCE_UNREAD_ABOVE_SQL, channelId, personId, message.event());
    InboxItems.read(db, streamLog, personId, message.threadId(), message.seq(), message.at());
  }

  /**
   * A message reads its thread for its author. When that read more than the message itself, their
   * other devices are told as a read of the thread tells them, with what their channel is now; when
   * they had read to the end, the shared {@code message.added} they wrote says all there is.
   */
  static void tellAuthorsDevicesTheyRead(
      MessagingAccess access, StreamLog streamLog, String personId, String threadId, Instant now) {
    var read = access.requireThread(personId, threadId);
    var payload =
        ThreadQueue.enrichForPerson(
            access.db(), access, personId, read, MessagingObjects.threadObject(read, true));
    streamLog.append(
        StreamLog.Audience.person(read.channelId(), threadId, personId),
        StreamLog.EventType.THREAD_READ,
        MessagingObjects.withChannel(
            payload, read.channelId(), access.channelUnread(read.channelId(), personId)),
        now);
  }

  static boolean samePosted(
      ThreadMessages.Message prior,
      String text,
      ThreadMessages.ReplyWhen when,
      List<String> mentions,
      List<MessageRefs.Ref> refs,
      String detailJson) {
    return java.util.Objects.equals(prior.text(), text)
        && prior.replyWhen() == when
        && prior.mentions().equals(mentions)
        && prior.refs().equals(refs)
        && java.util.Objects.equals(prior.detail(), detailJson);
  }
}
