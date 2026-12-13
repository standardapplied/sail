/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * A person's inbox as they read it and the two things they do to it, snooze an item and mark it
 * done; everything else in it the server writes ({@link InboxItems}) as threads change. Every read
 * and write answers only items whose thread the person sees now, so another's item, one gone and
 * one of a thread taken from them are the same absence.
 *
 * <p>Items are in descending order of {@code (open, at, id)}: open ones first, then snoozed ones,
 * each the latest first, two of the same millisecond by id, greater first. A snooze until an
 * instant ends by a pass each minute ({@link #wake()}); a read never writes, so a read may show an
 * item snoozed up to a minute past its instant.
 */
public final class InboxStore {

  /** A page of the inbox and how many of the person's items are open, read in one snapshot. */
  public record InboxPage(List<InboxItem> items, Optional<String> nextToken, long open) {

    public InboxPage {
      items = List.copyOf(items);
    }
  }

  /** An item as it is after a change, and how many of its person's items are then open. */
  public record Snoozed(InboxItem item, long open) {}

  /** The id of an item that is gone, and how many of its person's items are then open. */
  public record Done(String id, long open) {}

  /** Why {@link #done} refuses an agent's ask. */
  static final String ANSWERED_IN_THREAD = "Answer this in the thread, or snooze it.";

  private static final String ORDER = "ORDER BY i.open DESC, i.at DESC, i.id DESC";

  static final String FIRST_PAGE_SQL =
      "SELECT "
          + InboxItems.columns("i.")
          + " FROM inbox_items i "
          + InboxItems.SEEN
          + " "
          + ORDER
          + " LIMIT ?2";

  static final String BEFORE_PAGE_SQL =
      "SELECT "
          + InboxItems.columns("i.")
          + " FROM inbox_items i "
          + InboxItems.SEEN
          + " AND (i.open, i.at, i.id) < (?2, ?3, ?4) "
          + ORDER
          + " LIMIT ?5";

  static final String ITEM_SQL =
      "SELECT "
          + InboxItems.columns("i.")
          + " FROM inbox_items i "
          + InboxItems.SEEN
          + " AND i.id = ?2";

  static final String SNOOZE_SQL =
      "UPDATE inbox_items SET snoozed_until = ?2, snoozed_to_reply = ?3 WHERE id = ?1";

  static final String DONE_SQL = "DELETE FROM inbox_items WHERE id = ?1";

  /**
   * Opens the items whose snooze has ended by {@code ?1}, the earliest first, at most {@code ?2}.
   */
  static final String WAKE_SQL =
      """
      UPDATE inbox_items SET snoozed_until = NULL
      WHERE id IN (SELECT id
                   FROM inbox_items
                   WHERE snoozed_until IS NOT NULL AND snoozed_until <= ?1
                   ORDER BY snoozed_until ASC, id ASC
                   LIMIT ?2)
      RETURNING %s"""
          .formatted(InboxItems.columns(""));

  private final Sqlite db;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public InboxStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public Positioned<InboxPage> page(String personId, String beforeToken, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var before =
        beforeToken == null ? null : PageToken.decodePosition(PageToken.Scope.INBOX, beforeToken);
    return db.read(
        () -> {
          var position = streamLog.position();
          var rows =
              before == null
                  ? db.query(FIRST_PAGE_SQL, InboxItems::map, personId, pageLimit + 1)
                  : db.query(
                      BEFORE_PAGE_SQL,
                      InboxItems::map,
                      personId,
                      before.order(),
                      before.millis(),
                      before.id(),
                      pageLimit + 1);
          var hasMore = rows.size() > pageLimit;
          var page = hasMore ? rows.subList(0, pageLimit) : rows;
          var next = hasMore ? Optional.of(tokenAfter(page.getLast())) : Optional.<String>empty();
          return new Positioned<>(
              new InboxPage(page, next, InboxItems.openCount(db, personId)), position);
        });
  }

  /**
   * Snoozes {@code personId}'s item {@code itemId} until {@code until}, an instant to come or the
   * next reply in its thread ({@link InboxItem.NextReply}). Snoozing it as it is snoozed writes
   * nothing.
   */
  public Positioned<Snoozed> snooze(String personId, String itemId, InboxItem.Snooze until) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireInboxItemId(itemId);
    Objects.requireNonNull(until, "until");
    if (until instanceof InboxItem.Until(var at) && !at.isAfter(now())) {
      throw new IllegalArgumentException("until must be in the future.");
    }
    return db.transaction(
        () -> {
          var item = requireItem(personId, itemId);
          if (until.equals(item.snoozed())) {
            return new Positioned<>(
                new Snoozed(item, InboxItems.openCount(db, personId)), streamLog.position());
          }
          db.execute(
              SNOOZE_SQL,
              itemId,
              until instanceof InboxItem.Until(var at) ? at : null,
              until instanceof InboxItem.NextReply ? 1 : 0);
          var snoozed = item.snoozedAs(until);
          var counts =
              InboxItems.tell(
                  db,
                  streamLog,
                  List.of(InboxItems.Told.changed(personId, snoozed, item.open())),
                  now());
          return new Positioned<>(new Snoozed(snoozed, counts.get(personId)), streamLog.position());
        });
  }

  /**
   * Takes {@code personId}'s item {@code itemId} out of their inbox. What made it stays as it is:
   * the task of a review or a wait is as it was. An agent's ask ({@link InboxItem.Kind#asks}) is
   * refused: it goes when it is answered or withdrawn in its thread, and is snoozed until then.
   */
  public Positioned<Done> done(String personId, String itemId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireInboxItemId(itemId);
    return db.transaction(
        () -> {
          var item = requireItem(personId, itemId);
          if (item.kind().asks()) {
            throw new MessagingConflictException(ANSWERED_IN_THREAD);
          }
          db.execute(DONE_SQL, itemId);
          var counts =
              InboxItems.tell(
                  db,
                  streamLog,
                  List.of(
                      InboxItems.Told.removed(
                          personId, itemId, item.channelId(), item.threadId(), item.open())),
                  now());
          return new Positioned<>(new Done(itemId, counts.get(personId)), streamLog.position());
        });
  }

  /**
   * Opens up to {@link MessagingLimits#INBOX_WAKE_BATCH} items whose snooze ended by now, telling
   * each person; answers how many.
   */
  public int wake() {
    return db.transaction(
        () -> {
          var now = now();
          var told =
              db.query(
                  WAKE_SQL,
                  row -> InboxItems.Told.changed(row.text(10), InboxItems.map(row), false),
                  now,
                  MessagingLimits.INBOX_WAKE_BATCH);
          InboxItems.tell(db, streamLog, told, now);
          return told.size();
        });
  }

  private InboxItem requireItem(String personId, String itemId) {
    return db.queryOne(ITEM_SQL, InboxItems::map, personId, itemId)
        .orElseThrow(MessagingNotFoundException::inboxItem);
  }

  private Instant now() {
    return clock.instant().truncatedTo(ChronoUnit.MILLIS);
  }

  private static String tokenAfter(InboxItem item) {
    return PageToken.encodePosition(
        PageToken.Scope.INBOX,
        new PageToken.Position(
            item.open() ? 1L : 0L, DateTimeUtils.toMillis(item.at()), item.id()));
  }
}
