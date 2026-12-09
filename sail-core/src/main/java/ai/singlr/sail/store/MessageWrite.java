/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * The one way a message is written into a thread that exists: a person's post ({@link
 * ThreadStore#postMessage}) and what an agent's turn leaves ({@link TurnStore}) are the same three
 * writes.
 */
final class MessageWrite {

  private MessageWrite() {}

  /**
   * Appends {@code message}'s {@code message.added} for {@code audience}, moves its thread's {@code
   * last} and {@code activity} to it (a message with no text keeps the preview the thread had) and
   * inserts its row; returns the message as it was told, at the event's position, which is its
   * {@code event} and the thread's new {@code activity}. Whoever acts for a person writes that
   * person's read state beside it; an agent has none.
   */
  static ThreadStore.Message into(
      Sqlite db, StreamLog streamLog, StreamLog.Audience audience, ThreadStore.Message message) {
    var preview = message.text() == null ? null : MessagingLimits.preview(message.text());
    var activity =
        streamLog.appendMoving(
            audience,
            StreamLog.EventType.MESSAGE_ADDED,
            event -> StreamLog.messageObject(message.at(event)),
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
        ThreadStore.INSERT_MESSAGE_SQL,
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
        message.seconds());
    return message.at(activity);
  }
}
