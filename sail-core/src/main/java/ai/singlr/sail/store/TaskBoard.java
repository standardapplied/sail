/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * A channel's board as one person reads it: every task of the channel whose thread they see but
 * those dropped, in one query a page that drives from the channel's tasks and never walks its
 * threads. Cards are in descending order of {@code (board_order, stage_at, thread_id)}: {@code
 * ready}, then {@code in_progress}, {@code in_review} and {@code done}, and within a stage the one
 * that entered it last first, two that entered it in the same millisecond by thread id, greater
 * first.
 */
public final class TaskBoard {

  /** A task's thread and the tasks it waits for that are not done as this page was read. */
  public record Card(ThreadStore.Thread thread, List<String> blockedBy) {}

  public record BoardPage(List<Card> cards, Optional<String> nextToken) {}

  private record Placed(Card card, long order) {

    PageToken.Position position() {
      return new PageToken.Position(
          order, DateTimeUtils.toMillis(card.thread().task().stageAt()), card.thread().id());
    }
  }

  private static final String ON_THE_BOARD = "k.channel_id = ?1 AND k.board_order IS NOT NULL";

  private static final String BOARD_ORDER =
      "ORDER BY k.board_order DESC, k.stage_at DESC, k.thread_id DESC";

  static final String BOARD_FIRST_PAGE_SQL =
      MessagingAccess.boardSeen(ON_THE_BOARD, BOARD_ORDER + " LIMIT ?3");

  static final String BOARD_BEFORE_PAGE_SQL =
      MessagingAccess.boardSeen(
          ON_THE_BOARD + " AND (k.board_order, k.stage_at, k.thread_id) < (?3, ?4, ?5)",
          BOARD_ORDER + " LIMIT ?6");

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
    var before =
        beforeToken == null ? null : PageToken.decodePosition(PageToken.Scope.BOARD, beforeToken);
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var rows =
              before == null
                  ? db.query(
                      BOARD_FIRST_PAGE_SQL, TaskBoard::mapCard, channelId, personId, pageLimit + 1)
                  : db.query(
                      BOARD_BEFORE_PAGE_SQL,
                      TaskBoard::mapCard,
                      channelId,
                      personId,
                      before.order(),
                      before.millis(),
                      before.id(),
                      pageLimit + 1);
          var hasMore = rows.size() > pageLimit;
          var page = hasMore ? rows.subList(0, pageLimit) : rows;
          var next =
              hasMore
                  ? Optional.of(
                      PageToken.encodePosition(PageToken.Scope.BOARD, page.getLast().position()))
                  : Optional.<String>empty();
          return new Positioned<>(
              new BoardPage(page.stream().map(Placed::card).toList(), next), position);
        });
  }

  private static Placed mapCard(Sqlite.Row row) {
    return new Placed(
        new Card(ThreadStore.mapThread(row), MessagingAccess.parseParticipants(row.text(36))),
        row.integer(37));
  }
}
