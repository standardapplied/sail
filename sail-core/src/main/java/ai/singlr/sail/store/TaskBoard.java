/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * A channel's board as one person reads it: every task of the channel whose thread they see, in one
 * query a page that drives from the channel's tasks and never walks its threads.
 */
public final class TaskBoard {

  /** A task's thread and the tasks it waits for that are not done as this page was read. */
  public record Card(ThreadStore.Thread thread, List<String> blockedBy) {}

  public record BoardPage(List<Card> cards, Optional<String> nextToken) {}

  static final String BOARD_FIRST_PAGE_SQL =
      MessagingAccess.boardSeen("k.channel_id = ?1", "ORDER BY k.thread_id DESC LIMIT ?3");

  static final String BOARD_BEFORE_PAGE_SQL =
      MessagingAccess.boardSeen(
          "k.channel_id = ?1 AND k.thread_id < ?3", "ORDER BY k.thread_id DESC LIMIT ?4");

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public TaskBoard(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
  }

  public Positioned<BoardPage> page(
      String personId, String channelId, String beforeToken, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var beforeId = beforeToken == null ? null : PageToken.decodeId(beforeToken);
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var rows =
              beforeId == null
                  ? db.query(
                      BOARD_FIRST_PAGE_SQL, TaskBoard::mapCard, channelId, personId, pageLimit + 1)
                  : db.query(
                      BOARD_BEFORE_PAGE_SQL,
                      TaskBoard::mapCard,
                      channelId,
                      personId,
                      beforeId,
                      pageLimit + 1);
          var hasMore = rows.size() > pageLimit;
          var page = hasMore ? rows.subList(0, pageLimit) : rows;
          var next =
              hasMore
                  ? Optional.of(PageToken.encodeId(page.getLast().thread().id()))
                  : Optional.<String>empty();
          return new Positioned<>(new BoardPage(List.copyOf(page), next), position);
        });
  }

  private static Card mapCard(Sqlite.Row row) {
    return new Card(ThreadStore.mapThread(row), MessagingAccess.parseParticipants(row.text(27)));
  }
}
