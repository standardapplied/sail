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

  private static final String ALL_ON_BOARD = "k.board_order >= ?1";

  private static final String MINE_ON_BOARD =
      ALL_ON_BOARD + " AND (k.accountable = ?2 OR k.claimant = ?2)";

  private static final String BOARD_ORDER =
      "ORDER BY k.board_order DESC, k.stage_at DESC, k.thread_id DESC";

  private static final String BEFORE_KEY =
      " AND (k.board_order, k.stage_at, k.thread_id) < (?3, ?4, ?5)";

  static final String BOARD_FIRST_PAGE_SQL =
      MessagingAccess.boardSeen(ON_THE_BOARD, BOARD_ORDER + " LIMIT ?3");

  static final String BOARD_BEFORE_PAGE_SQL =
      MessagingAccess.boardSeen(ON_THE_BOARD + BEFORE_KEY, BOARD_ORDER + " LIMIT ?6");

  static final String ALL_TASKS_FIRST_PAGE_SQL =
      MessagingAccess.boardSeen(ALL_ON_BOARD, BOARD_ORDER + " LIMIT ?3");

  static final String ALL_TASKS_BEFORE_PAGE_SQL =
      MessagingAccess.boardSeen(ALL_ON_BOARD + BEFORE_KEY, BOARD_ORDER + " LIMIT ?6");

  static final String MINE_TASKS_FIRST_PAGE_SQL =
      MessagingAccess.boardSeen(MINE_ON_BOARD, BOARD_ORDER + " LIMIT ?3");

  static final String MINE_TASKS_BEFORE_PAGE_SQL =
      MessagingAccess.boardSeen(MINE_ON_BOARD + BEFORE_KEY, BOARD_ORDER + " LIMIT ?6");

  /**
   * Count of open tasks ({@code board_order > 0}) visible to person {@code ?1} where they are
   * accountable or the current claimant, driving from the two open-task partial indexes.
   */
  static final String OPEN_COUNT_SQL =
      """
      SELECT COUNT(*) FROM (
          SELECT k.thread_id
          FROM thread_tasks k
          WHERE k.accountable = ?1 AND k.board_order > 0
          UNION ALL
          SELECT k.thread_id
          FROM thread_tasks k
          WHERE k.claimant = ?1 AND k.accountable <> ?1 AND k.board_order > 0
      ) open_tasks
      CROSS JOIN threads t ON t.id = open_tasks.thread_id
      JOIN channel_members m
        ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL
      WHERE """
          + MessagingAccess.visible("?1");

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
          return new Positioned<>(pageOf(rows, pageLimit, PageToken.Scope.BOARD), position);
        });
  }

  /**
   * Tasks across all channels {@code personId} is an active member of, optionally filtered to those
   * where {@code personId} is accountable or the current claimant.
   */
  public Positioned<BoardPage> tasks(
      String personId, String beforeToken, Integer limit, boolean mine) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var before =
        beforeToken == null ? null : PageToken.decodePosition(PageToken.Scope.TASKS, beforeToken);
    var firstSql = mine ? MINE_TASKS_FIRST_PAGE_SQL : ALL_TASKS_FIRST_PAGE_SQL;
    var beforeSql = mine ? MINE_TASKS_BEFORE_PAGE_SQL : ALL_TASKS_BEFORE_PAGE_SQL;
    return db.read(
        () -> {
          var position = streamLog.position();
          var rows =
              before == null
                  ? db.query(firstSql, TaskBoard::mapCard, 0L, personId, pageLimit + 1)
                  : db.query(
                      beforeSql,
                      TaskBoard::mapCard,
                      0L,
                      personId,
                      before.order(),
                      before.millis(),
                      before.id(),
                      pageLimit + 1);
          return new Positioned<>(pageOf(rows, pageLimit, PageToken.Scope.TASKS), position);
        });
  }

  private static BoardPage pageOf(List<Placed> rows, int pageLimit, PageToken.Scope scope) {
    var hasMore = rows.size() > pageLimit;
    var page = hasMore ? rows.subList(0, pageLimit) : rows;
    var next =
        hasMore
            ? Optional.of(PageToken.encodePosition(scope, page.getLast().position()))
            : Optional.<String>empty();
    return new BoardPage(page.stream().map(Placed::card).toList(), next);
  }

  private static Placed mapCard(Sqlite.Row row) {
    return new Placed(
        new Card(ThreadStore.mapThread(row), MessagingAccess.parseParticipants(row.text(38))),
        row.integer(39));
  }
}
