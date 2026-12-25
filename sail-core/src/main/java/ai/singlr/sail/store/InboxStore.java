/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * A person's inbox as they read it and what they do to it: snooze an item, mark it done, or reopen
 * it; everything else in it the server writes ({@link InboxItems}) as threads change. Every read
 * and write answers only items whose thread the person sees now, so another's item, one gone and
 * one of a thread taken from them are the same absence.
 *
 * <p>Active items ({@link Filter#ACTIVE}) are in descending order of {@code (open, at, id)}: open
 * ones first, then snoozed ones, each the latest first, two of the same millisecond by id, greater
 * first. Done items ({@link Filter#DONE}) are retained for {@link
 * MessagingLimits#INBOX_DONE_RETENTION} (up to the newest {@link MessagingLimits#INBOX_DONE_MAX}
 * per person) and paged newest {@code (done_at, id)} first. A snooze until an instant ends by a
 * pass each minute ({@link #wake()}); a read never writes, so a read may show an item snoozed up to
 * a minute past its instant.
 */
public final class InboxStore {

  /** Which slice of a person's inbox {@link #page} reads. */
  public enum Filter {
    ACTIVE,
    DONE,
    NEEDS_YOU
  }

  /**
   * A page of the inbox and how many of the person's items are open and need them, read in one
   * snapshot.
   */
  public record InboxPage(
      List<InboxItem> items, Optional<String> nextToken, long open, long needsYou) {

    public InboxPage {
      items = List.copyOf(items);
    }
  }

  /**
   * An item as it is after a change, and how many of its person's items are then open and need
   * them.
   */
  public record Counted(InboxItem item, long open, long needsYou) {}

  /** Why {@link #done} refuses an agent's ask. */
  static final String ANSWERED_IN_THREAD = "Answer this in the thread, or snooze it.";

  static final String REVIEW_ENDED = "This task is no longer waiting for your review.";
  static final String WAITS_ENDED = "This task is no longer waiting on you.";
  static final String NEWER_ITEM_EXISTS = "A newer item for this thread is already in your inbox.";

  private static final String ACTIVE_ORDER = "ORDER BY i.open DESC, i.at DESC, i.id DESC";
  private static final String NEEDS_YOU_ORDER = "ORDER BY i.at DESC, i.id DESC";
  private static final String DONE_ORDER = "ORDER BY i.done_at DESC, i.id DESC";

  static final String FIRST_PAGE_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.state != 'done' "
          + ACTIVE_ORDER
          + " LIMIT ?2";

  static final String BEFORE_PAGE_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.state != 'done'"
          + " AND (i.open, i.at, i.id) < (?2, ?3, ?4) "
          + ACTIVE_ORDER
          + " LIMIT ?5";

  static final String NEEDS_YOU_FIRST_PAGE_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.state != 'done' AND i.open = 1 AND i.kind != '"
          + InboxItem.Kind.REVIEW.wire()
          + "' "
          + NEEDS_YOU_ORDER
          + " LIMIT ?2";

  static final String NEEDS_YOU_BEFORE_PAGE_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.state != 'done' AND i.open = 1 AND i.kind != '"
          + InboxItem.Kind.REVIEW.wire()
          + "' AND (i.at, i.id) < (?2, ?3) "
          + NEEDS_YOU_ORDER
          + " LIMIT ?4";

  static final String DONE_FIRST_PAGE_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.state = 'done' AND i.done_at >= ?2 "
          + DONE_ORDER
          + " LIMIT ?3";

  static final String DONE_BEFORE_PAGE_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.state = 'done' AND i.done_at >= ?2"
          + " AND (i.done_at, i.id) < (?3, ?4) "
          + DONE_ORDER
          + " LIMIT ?5";

  static final String FIRST_PAGE_CHANNEL_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.channel_id = ?2 AND i.state != 'done' "
          + ACTIVE_ORDER
          + " LIMIT ?3";

  static final String NEEDS_YOU_FIRST_PAGE_CHANNEL_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.channel_id = ?2 AND i.state != 'done' AND i.open = 1 AND i.kind != '"
          + InboxItem.Kind.REVIEW.wire()
          + "' "
          + NEEDS_YOU_ORDER
          + " LIMIT ?3";

  static final String DONE_FIRST_PAGE_CHANNEL_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.channel_id = ?2 AND i.state = 'done' AND i.done_at >= ?3 "
          + DONE_ORDER
          + " LIMIT ?4";

  static final String CHANNEL_COUNTS_SQL = InboxItems.COUNTS_SQL + " AND i.channel_id = ?2";

  static final String ITEM_SQL =
      "SELECT "
          + InboxItems.selectColumns()
          + " FROM inbox_items i "
          + InboxItems.SEEN_ITEMS
          + " AND i.id = ?2";

  static final String SNOOZE_SQL =
      "UPDATE inbox_items SET state = 'snoozed', snoozed_until = ?2, snoozed_to_reply = ?3,"
          + " done_at = NULL WHERE id = ?1";

  static final String DONE_SQL =
      "UPDATE inbox_items SET state = 'done', snoozed_until = NULL, snoozed_to_reply = 0,"
          + " done_at = ?2 WHERE id = ?1";

  static final String REOPEN_SQL =
      "UPDATE inbox_items SET state = 'open', snoozed_until = NULL, snoozed_to_reply = 0,"
          + " done_at = NULL WHERE id = ?1";

  static final String PRUNE_EXPIRED_DONE_SQL =
      "DELETE FROM inbox_items WHERE person_id = ?1 AND state = 'done' AND done_at < ?2";

  static final String PRUNE_EXCESS_DONE_SQL =
      """
      DELETE FROM inbox_items
      WHERE id IN (SELECT id
                   FROM inbox_items
                   WHERE person_id = ?1 AND state = 'done' AND id <> ?2
                   ORDER BY done_at DESC, id DESC
                   LIMIT -1 OFFSET ?3)""";

  private static final String TASK_REVIEW_ALIVE_SQL =
      "SELECT 1 FROM thread_tasks WHERE thread_id = ?1 AND stage = 'in_review'"
          + " AND accountable = ?2";

  private static final String TASK_WAITS_ALIVE_SQL =
      "SELECT 1 FROM thread_tasks WHERE thread_id = ?1 AND needs = ?2";

  private static final String ACTIVE_CAUSE_EXISTS_SQL =
      "SELECT 1 FROM inbox_items"
          + " WHERE person_id = ?1 AND thread_id = ?2 AND cause = ?3 AND ask_seq = 0"
          + " AND state != 'done' AND id <> ?4";

  /**
   * Opens the items whose snooze has ended by {@code ?1}, the earliest first, at most {@code ?2}.
   */
  static final String WAKE_SQL =
      """
      UPDATE inbox_items SET state = 'open', snoozed_until = NULL
      WHERE id IN (SELECT id
                   FROM inbox_items
                   WHERE snoozed_until IS NOT NULL AND snoozed_until <= ?1
                   ORDER BY snoozed_until ASC, id ASC
                   LIMIT ?2)
      RETURNING id""";

  private static final String AGENT_PAUSED_SQL =
      """
      INSERT INTO inbox_items
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text, detail,
           at)
      SELECT ?1, ?2, t.id, t.channel_id, '%s', 0, '%s', NULL, ?4, ?5, ?6
      FROM threads t
      WHERE t.id = ?3 AND %s
      ON CONFLICT (person_id, thread_id, cause, ask_seq) WHERE state != 'done' DO UPDATE
      SET message_seq = NULL, text = excluded.text, detail = excluded.detail, at = excluded.at,
          state = 'open', snoozed_until = NULL, snoozed_to_reply = 0, done_at = NULL
      RETURNING id"""
          .formatted(
              InboxItems.Cause.AGENT_PAUSED.wire(),
              InboxItem.Kind.AGENT_PAUSED.wire(),
              MessagingAccess.acts("?2"));

  private static final String AGENT_PAUSED_ALIVE_SQL =
      "SELECT 1 FROM routines WHERE id = ?1 AND enabled = 0 AND paused_reason IS NOT NULL";

  private static final String RESOLVE_AGENT_PAUSED_SQL =
      """
      UPDATE inbox_items
      SET state = 'done', done_at = ?2, snoozed_until = NULL, snoozed_to_reply = 0
      WHERE cause = 'agent_paused'
        AND state != 'done'
        AND json_extract(detail, '$.routine_id') = ?1
      RETURNING id, person_id, channel_id, thread_id, open, kind""";

  private static final String ALERT_SQL =
      """
      INSERT INTO inbox_items
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text, at)
      SELECT ?1, ?2, t.id, t.channel_id, '%s', 0, '%s', NULL, ?4, ?5
      FROM threads t
      WHERE t.id = ?3 AND %s
      ON CONFLICT (person_id, thread_id, cause, ask_seq) WHERE state != 'done' DO UPDATE
      SET message_seq = NULL, text = excluded.text, at = excluded.at,
          state = 'open', snoozed_until = NULL, snoozed_to_reply = 0, done_at = NULL
      RETURNING id"""
          .formatted(
              InboxItems.Cause.MENTION.wire(),
              InboxItem.Kind.MENTION.wire(),
              MessagingAccess.acts("?2"));

  private final Sqlite db;
  private final StreamLog streamLog;
  private final InstantSource clock;

  public InboxStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public Positioned<InboxPage> page(String personId, String beforeToken, Integer limit) {
    return page(personId, Filter.ACTIVE, beforeToken, limit);
  }

  /**
   * Reads up to {@code limit} visible inbox items scoped strictly to {@code channelId} (filtering
   * in SQL before {@code LIMIT}) together with exact channel-scoped {@code open} and {@code
   * needsYou} counts.
   */
  public Positioned<InboxPage> pageInChannel(
      String personId, String channelId, Filter filter, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Objects.requireNonNull(filter, "filter");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var cutoff = doneCutoff(now());
    return db.read(
        () -> {
          var position = streamLog.position();
          var rows =
              switch (filter) {
                case ACTIVE ->
                    db.query(
                        FIRST_PAGE_CHANNEL_SQL, InboxItems::map, personId, channelId, pageLimit);
                case NEEDS_YOU ->
                    db.query(
                        NEEDS_YOU_FIRST_PAGE_CHANNEL_SQL,
                        InboxItems::map,
                        personId,
                        channelId,
                        pageLimit);
                case DONE ->
                    db.query(
                        DONE_FIRST_PAGE_CHANNEL_SQL,
                        InboxItems::map,
                        personId,
                        channelId,
                        cutoff,
                        pageLimit);
              };
          var counts =
              db.queryOne(
                      CHANNEL_COUNTS_SQL,
                      row -> new InboxItems.Counts(row.integer(0), row.integer(1)),
                      personId,
                      channelId)
                  .orElse(InboxItems.Counts.ZERO);
          return new Positioned<>(
              new InboxPage(rows, Optional.empty(), counts.open(), counts.needsYou()), position);
        });
  }

  public Positioned<InboxPage> page(
      String personId, Filter filter, String beforeToken, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(filter, "filter");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var scope =
        switch (filter) {
          case ACTIVE -> PageToken.Scope.INBOX;
          case DONE -> PageToken.Scope.INBOX_DONE;
          case NEEDS_YOU -> PageToken.Scope.INBOX_NEEDS_YOU;
        };
    var before = beforeToken == null ? null : PageToken.decodePosition(scope, beforeToken);
    var cutoff = doneCutoff(now());
    return db.read(
        () -> {
          var position = streamLog.position();
          var rows =
              switch (filter) {
                case ACTIVE ->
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
                case NEEDS_YOU ->
                    before == null
                        ? db.query(
                            NEEDS_YOU_FIRST_PAGE_SQL, InboxItems::map, personId, pageLimit + 1)
                        : db.query(
                            NEEDS_YOU_BEFORE_PAGE_SQL,
                            InboxItems::map,
                            personId,
                            before.millis(),
                            before.id(),
                            pageLimit + 1);
                case DONE ->
                    before == null
                        ? db.query(
                            DONE_FIRST_PAGE_SQL, InboxItems::map, personId, cutoff, pageLimit + 1)
                        : db.query(
                            DONE_BEFORE_PAGE_SQL,
                            InboxItems::map,
                            personId,
                            cutoff,
                            before.millis(),
                            before.id(),
                            pageLimit + 1);
              };
          var hasMore = rows.size() > pageLimit;
          var page = hasMore ? rows.subList(0, pageLimit) : rows;
          var next =
              hasMore ? Optional.of(tokenAfter(filter, page.getLast())) : Optional.<String>empty();
          var counts = InboxItems.counts(db, personId);
          return new Positioned<>(
              new InboxPage(page, next, counts.open(), counts.needsYou()), position);
        });
  }

  /**
   * Snoozes {@code personId}'s active item {@code itemId} until {@code until}, an instant to come
   * or the next reply in its thread ({@link InboxItem.NextReply}). Snoozing it as it is snoozed
   * writes nothing.
   */
  public Positioned<Counted> snooze(String personId, String itemId, InboxItem.Snooze until) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireInboxItemId(itemId);
    Objects.requireNonNull(until, "until");
    if (until instanceof InboxItem.Until(var at) && !at.isAfter(now())) {
      throw new IllegalArgumentException("until must be in the future.");
    }
    return db.transaction(
        () -> {
          var item = requireItem(personId, itemId, now());
          if (item.done()) {
            throw MessagingNotFoundException.inboxItem();
          }
          if (until.equals(item.snoozed())) {
            var counts = InboxItems.counts(db, personId);
            return new Positioned<>(
                new Counted(item, counts.open(), counts.needsYou()), streamLog.position());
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
          var personCounts = counts.get(personId);
          return new Positioned<>(
              new Counted(snoozed, personCounts.open(), personCounts.needsYou()),
              streamLog.position());
        });
  }

  /**
   * Marks {@code personId}'s item {@code itemId} done, keeping it in their Done history for up to
   * {@link MessagingLimits#INBOX_DONE_RETENTION} (newest {@link MessagingLimits#INBOX_DONE_MAX}).
   * Idempotent on an already-done item. An agent's ask ({@link InboxItem.Kind#asks}) is refused: it
   * goes when it is answered or withdrawn in its thread, and is snoozed until then.
   */
  public Positioned<Counted> done(String personId, String itemId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireInboxItemId(itemId);
    return db.transaction(
        () -> {
          var now = now();
          var item = requireItem(personId, itemId, now);
          if (item.done()) {
            var counts = InboxItems.counts(db, personId);
            return new Positioned<>(
                new Counted(item, counts.open(), counts.needsYou()), streamLog.position());
          }
          if (item.kind().asks()) {
            throw new MessagingConflictException(ANSWERED_IN_THREAD);
          }
          db.execute(DONE_SQL, itemId, now);
          db.execute(PRUNE_EXPIRED_DONE_SQL, personId, doneCutoff(now));
          db.execute(PRUNE_EXCESS_DONE_SQL, personId, itemId, MessagingLimits.INBOX_DONE_MAX - 1);
          var doneItem = item.markedDoneAt(now);
          var counts =
              InboxItems.tell(
                  db,
                  streamLog,
                  List.of(InboxItems.Told.changed(personId, doneItem, item.open())),
                  now);
          var personCounts = counts.get(personId);
          return new Positioned<>(
              new Counted(doneItem, personCounts.open(), personCounts.needsYou()),
              streamLog.position());
        });
  }

  /**
   * Reopens {@code personId}'s done or snoozed item {@code itemId}. Idempotent when already open.
   * Refuses with {@link MessagingConflictException} when the item's underlying cause has ended or a
   * newer active item for the same thread and cause is already present.
   */
  public Positioned<Counted> reopen(String personId, String itemId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireInboxItemId(itemId);
    return db.transaction(
        () -> {
          var now = now();
          var item = requireItem(personId, itemId, now);
          if (item.open()) {
            var counts = InboxItems.counts(db, personId);
            return new Positioned<>(
                new Counted(item, counts.open(), counts.needsYou()), streamLog.position());
          }
          if (item.done()) {
            verifyCauseAlive(personId, item);
          }
          db.execute(REOPEN_SQL, itemId);
          var reopened = item.reopened();
          var counts =
              InboxItems.tell(
                  db, streamLog, List.of(InboxItems.Told.changed(personId, reopened, false)), now);
          var personCounts = counts.get(personId);
          return new Positioned<>(
              new Counted(reopened, personCounts.open(), personCounts.needsYou()),
              streamLog.position());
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
          var ids = db.query(WAKE_SQL, row -> row.text(0), now, MessagingLimits.INBOX_WAKE_BATCH);
          var told =
              InboxItems.loadByIds(db, ids).stream()
                  .map(loaded -> InboxItems.Told.changed(loaded.personId(), loaded.item(), false))
                  .toList();
          InboxItems.tell(db, streamLog, told, now);
          return told.size();
        });
  }

  /**
   * Posts a structured {@code agent_paused} inbox alert for {@code personId} scoped to {@code
   * threadId} with {@code routine_id}, {@code routine_name}, {@code consecutive_failures}, and
   * {@code paused_reason} (K3e), without colliding with real {@code mention} items on the thread.
   */
  public Optional<InboxItem> postAgentPaused(
      String personId,
      String threadId,
      String routineId,
      String routineName,
      int consecutiveFailures,
      String pausedReason,
      String text) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    Strings.requireNonBlank(routineId, "Routine id");
    var preview = MessagingLimits.preview(Strings.requireNonBlank(text, "Alert text").trim());
    var detail =
        ApprovalDetail.agentPausedDetailJson(
            routineId, routineName, consecutiveFailures, pausedReason);
    return db.transaction(
        () -> {
          var now = now();
          var minted = Ids.newId().toString();
          var id =
              db.queryOne(
                  AGENT_PAUSED_SQL,
                  row -> row.text(0),
                  minted,
                  personId,
                  threadId,
                  preview,
                  detail,
                  now);
          if (id.isEmpty()) {
            return Optional.empty();
          }
          var item = InboxItems.loadOne(db, id.get());
          var told =
              item.id().equals(minted)
                  ? InboxItems.Told.added(personId, item)
                  : InboxItems.Told.replaced(personId, item);
          InboxItems.tell(db, streamLog, List.of(told), now);
          return Optional.of(item);
        });
  }

  /**
   * Marks every open or snoozed {@code agent_paused} inbox item for {@code routineId} as {@code
   * done} inside the caller's active write transaction and emits personal {@code inbox.removed}.
   */
  public static void resolveAgentPausedInTx(Sqlite db, String routineId, Instant at) {
    if (Strings.isBlank(routineId)) {
      return;
    }
    var resolved =
        db.query(
            RESOLVE_AGENT_PAUSED_SQL,
            row ->
                InboxItems.Told.removed(
                    row.text(1),
                    row.text(0),
                    row.text(2),
                    row.text(3),
                    row.integer(4) != 0,
                    InboxItems.isNeedsYouKind(row.text(5))),
            routineId,
            at);
    if (!resolved.isEmpty()) {
      InboxItems.tell(db, new StreamLog(db, db.streamListener()), resolved, at);
    }
  }

  /**
   * Posts a durable system alert into {@code personId}'s inbox scoped to {@code threadId} (such as
   * an auto-paused routine notice), returning empty when {@code personId} no longer acts in the
   * thread.
   */
  public Optional<InboxItem> postAlert(String personId, String threadId, String text) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    var preview = MessagingLimits.preview(Strings.requireNonBlank(text, "Alert text").trim());
    return db.transaction(
        () -> {
          var now = now();
          var minted = Ids.newId().toString();
          var id =
              db.queryOne(ALERT_SQL, row -> row.text(0), minted, personId, threadId, preview, now);
          if (id.isEmpty()) {
            return Optional.empty();
          }
          var item = InboxItems.loadOne(db, id.get());
          var told =
              item.id().equals(minted)
                  ? InboxItems.Told.added(personId, item)
                  : InboxItems.Told.replaced(personId, item);
          InboxItems.tell(db, streamLog, List.of(told), now);
          return Optional.of(item);
        });
  }

  private InboxItem requireItem(String personId, String itemId, Instant now) {
    var item =
        db.queryOne(ITEM_SQL, InboxItems::map, personId, itemId)
            .orElseThrow(MessagingNotFoundException::inboxItem);
    if (item.done() && item.doneAt().isBefore(doneCutoff(now))) {
      throw MessagingNotFoundException.inboxItem();
    }
    return item;
  }

  private void verifyCauseAlive(String personId, InboxItem item) {
    var cause =
        switch (item.kind()) {
          case REVIEW -> {
            if (db.queryOne(TASK_REVIEW_ALIVE_SQL, row -> row.integer(0), item.threadId(), personId)
                .isEmpty()) {
              throw new MessagingConflictException(REVIEW_ENDED);
            }
            yield InboxItems.Cause.REVIEW;
          }
          case WAITS -> {
            if (db.queryOne(TASK_WAITS_ALIVE_SQL, row -> row.integer(0), item.threadId(), personId)
                .isEmpty()) {
              throw new MessagingConflictException(WAITS_ENDED);
            }
            yield InboxItems.Cause.NEEDS;
          }
          case MENTION -> InboxItems.Cause.MENTION;
          case AGENT_PAUSED -> {
            var routineId = ApprovalDetail.pausedRoutineId(item.detail()).orElse(null);
            if (routineId == null
                || db.queryOne(AGENT_PAUSED_ALIVE_SQL, row -> row.integer(0), routineId)
                    .isEmpty()) {
              throw new MessagingConflictException("This agent has already been resumed.");
            }
            yield InboxItems.Cause.AGENT_PAUSED;
          }
          case ASK, APPROVAL -> throw new MessagingConflictException(ANSWERED_IN_THREAD);
        };
    if (db.queryOne(
            ACTIVE_CAUSE_EXISTS_SQL,
            row -> row.integer(0),
            personId,
            item.threadId(),
            cause.wire(),
            item.id())
        .isPresent()) {
      throw new MessagingConflictException(NEWER_ITEM_EXISTS);
    }
  }

  /** Returns the caller's current open {@code needs_you} inbox count (for push badges). */
  public long needsYouCount(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(() -> InboxItems.counts(db, personId).needsYou());
  }

  private Instant now() {
    return clock.instant().truncatedTo(ChronoUnit.MILLIS);
  }

  private static Instant doneCutoff(Instant now) {
    return now.minus(MessagingLimits.INBOX_DONE_RETENTION);
  }

  private static String tokenAfter(Filter filter, InboxItem item) {
    return switch (filter) {
      case DONE ->
          PageToken.encodePosition(
              PageToken.Scope.INBOX_DONE,
              new PageToken.Position(0L, DateTimeUtils.toMillis(item.doneAt()), item.id()));
      case NEEDS_YOU ->
          PageToken.encodePosition(
              PageToken.Scope.INBOX_NEEDS_YOU,
              new PageToken.Position(0L, DateTimeUtils.toMillis(item.at()), item.id()));
      case ACTIVE ->
          PageToken.encodePosition(
              PageToken.Scope.INBOX,
              new PageToken.Position(
                  item.open() ? 1L : 0L, DateTimeUtils.toMillis(item.at()), item.id()));
    };
  }
}
