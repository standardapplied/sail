/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harnesses;
import java.time.Instant;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/**
 * The writes that keep each person's inbox true to what happens in the threads they see. Each runs
 * inside the transaction of the change that causes it and tells the person alone, by an {@code
 * inbox.*} event of their own carrying their count of open items as the transaction leaves it.
 *
 * <p>An item is made only for a person who acts in its thread ({@link MessagingAccess#acts}), so
 * never for an agent, and goes in the same transaction that takes the thread from them. A person
 * has at most one active item a thread for each cause, and one for each ask: a later mention in a
 * thread replaces an earlier active one and opens it again.
 */
final class InboxItems {

  /** Why an item is in an inbox, which decides what ends it. */
  enum Cause {
    ASK("ask"),
    NEEDS("needs"),
    REVIEW("review"),
    MENTION("mention"),
    AGENT_PAUSED("agent_paused");

    private final String wire;

    Cause(String wire) {
      this.wire = wire;
    }

    String wire() {
      return wire;
    }
  }

  /**
   * An item a task makes: a review for its accountable person while it is in review, a wait for the
   * person it needs. Its text is {@code titled} followed by the thread's title, or {@code untitled}
   * for a thread with none.
   */
  record TaskItem(Cause cause, InboxItem.Kind kind, String untitled, String titled) {

    static final TaskItem REVIEW =
        new TaskItem(
            Cause.REVIEW,
            InboxItem.Kind.REVIEW,
            "A task is ready for your review.",
            "Ready for your review: ");

    static final TaskItem WAIT =
        new TaskItem(Cause.NEEDS, InboxItem.Kind.WAITS, "A task waits on you.", "Waits on you: ");
  }

  /** An inbox item loaded with its owning person id. */
  record Loaded(String personId, InboxItem item) {}

  /** Open and needs-you counts for one person's inbox, read in a single snapshot query. */
  record Counts(long open, long needsYou) {
    static final Counts ZERO = new Counts(0L, 0L);
  }

  /**
   * One thing a person is told of their inbox, without the counts it is sent with, and what it did
   * to those counts: {@code opened} is the open items it added (or -1 taken away), and {@code
   * needsYouOpened} is the same delta for needs-you items ({@link InboxItem.Kind#needsYou}).
   */
  record Told(
      String personId,
      StreamLog.EventType type,
      String channelId,
      String threadId,
      Map<String, Object> object,
      long opened,
      long needsYouOpened,
      boolean silent) {

    static Told added(String personId, InboxItem item) {
      return about(
          personId, StreamLog.EventType.INBOX_ADDED, item, 1L, item.kind().needsYou() ? 1L : 0L);
    }

    /** {@code item} as it is now, which was open before when {@code wasOpen}. */
    static Told changed(String personId, InboxItem item, boolean wasOpen) {
      var delta = (item.open() ? 1L : 0L) - (wasOpen ? 1L : 0L);
      return about(
          personId,
          StreamLog.EventType.INBOX_CHANGED,
          item,
          delta,
          item.kind().needsYou() ? delta : 0L);
    }

    /**
     * A mention replaced by a later one, open again. Whether it was open before is not read back,
     * so it says it opened nothing; {@link #tell} reads what an event opened only of one that
     * another to the same person follows in the same call, and a mention is its person's only one.
     */
    static Told replaced(String personId, InboxItem item) {
      return about(personId, StreamLog.EventType.INBOX_CHANGED, item, 0L, 0L);
    }

    /**
     * Metadata-only refresh (for example a thread rename) whose state and open counts did not
     * change: emitted on the SSE stream so inbox rows update live, marked silent so APNs push and
     * badge-count reconciliation do not re-alert or withdraw.
     */
    static Told refreshed(String personId, InboxItem item) {
      return new Told(
          personId,
          StreamLog.EventType.INBOX_CHANGED,
          item.channelId(),
          item.threadId(),
          MessagingObjects.inboxObject(item),
          0L,
          0L,
          true);
    }

    static Told removed(
        String personId,
        String id,
        String channelId,
        String threadId,
        boolean wasOpen,
        boolean wasNeedsYou) {
      return new Told(
          personId,
          StreamLog.EventType.INBOX_REMOVED,
          channelId,
          threadId,
          MessagingObjects.inboxRemovedObject(id),
          wasOpen ? -1L : 0L,
          wasOpen && wasNeedsYou ? -1L : 0L,
          false);
    }

    private static Told about(
        String personId,
        StreamLog.EventType type,
        InboxItem item,
        long opened,
        long needsYouOpened) {
      return new Told(
          personId,
          type,
          item.channelId(),
          item.threadId(),
          MessagingObjects.inboxObject(item),
          opened,
          needsYouOpened,
          false);
    }
  }

  private static final List<String> COLUMNS =
      List.of(
          "id",
          "kind",
          "thread_id",
          "channel_id",
          "message_seq",
          "text",
          "options",
          "at",
          "state",
          "snoozed_until",
          "snoozed_to_reply",
          "done_at",
          "person_id");

  private static final String THREAD_AND_READ_COLUMNS =
      ", t.title, (t.activity > COALESCE(m.read_through, 0) AND "
          + MessagingAccess.unread("i.person_id", "COALESCE(m.read_through, 0)")
          + "), i.detail, msg.author_id, msg.detail";

  /**
   * PK lookup onto the ask/approval message so inbox items carry {@code by} and {@code summary}
   * matching {@code thread.ask} (Q3) with zero scans or temp B-trees.
   */
  static final String MESSAGE_JOIN =
      " LEFT JOIN messages msg"
          + " ON msg.thread_id = i.thread_id AND msg.seq = i.message_seq"
          + " AND i.kind IN ('ask', 'approval') ";

  /**
   * The columns an item is read by ({@link #map}), including {@code t.title} and per-person {@code
   * unread} computed with the same {@code read_through} and {@code thread_reads} rules as {@link
   * ThreadStore}.
   */
  static String selectColumns() {
    return COLUMNS.stream().map(column -> "i." + column).collect(Collectors.joining(", "))
        + THREAD_AND_READ_COLUMNS;
  }

  private static final String MEMBER_JOIN =
      "LEFT JOIN channel_members m ON m.channel_id = t.channel_id AND m.member_id = i.person_id";

  /**
   * Whether the person {@code ?1} names sees item {@code i}'s thread now: every read of an inbox
   * carries it beside its own person, so no text of a thread they no longer see is ever answered.
   */
  static final String SEEN =
      """
      JOIN threads t ON t.id = i.thread_id
      JOIN channel_members m
        ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL
      WHERE i.person_id = ?1 AND %s"""
          .formatted(MessagingAccess.visible("?1"));

  /** Same visibility predicate as {@link #SEEN}, adding {@link #MESSAGE_JOIN} for item reads. */
  static final String SEEN_ITEMS =
      """
      JOIN threads t ON t.id = i.thread_id
      JOIN channel_members m
        ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL
      """
          + MESSAGE_JOIN
          + "WHERE i.person_id = ?1 AND "
          + MessagingAccess.visible("?1");

  static final String OPEN_COUNT_SQL =
      "SELECT COUNT(*) FROM inbox_items i " + SEEN + " AND i.state != 'done' AND i.open = 1";

  static final String NEEDS_YOU_COUNT_SQL =
      OPEN_COUNT_SQL + " AND i.kind != '" + InboxItem.Kind.REVIEW.wire() + "'";

  static final String COUNTS_SQL =
      "SELECT COUNT(*), COALESCE(SUM(CASE WHEN i.kind != '"
          + InboxItem.Kind.REVIEW.wire()
          + "' THEN 1 ELSE 0 END), 0) FROM inbox_items i "
          + SEEN
          + " AND i.state != 'done' AND i.open = 1";

  private static final String BY_ID_SQL =
      "SELECT "
          + selectColumns()
          + " FROM inbox_items i JOIN threads t ON t.id = i.thread_id "
          + MEMBER_JOIN
          + MESSAGE_JOIN
          + " WHERE i.id = ?1";

  /**
   * A task's item's text from thread {@code t}'s title, the SQL expressions {@code untitled} and
   * {@code titled} its two parts: the one rule of it, for a task's item made now and for those made
   * when the inbox was first stored.
   */
  static String taskText(String untitled, String titled) {
    return "CASE WHEN trim(t.title, char(9, 10, 11, 12, 13, 32)) = '' THEN %s ELSE %s || t.title END"
        .formatted(untitled, titled);
  }

  /**
   * Whether an agent's ask whose decisions are {@code options} asks leave to act, an approval
   * picked from them, rather than a question answered in the thread, whose one decision is {@code
   * answer}: the one rule of it, as {@link #approvesSql} reads it of a stored ask.
   */
  static boolean approves(List<String> options) {
    return !options.contains(ChatWire.Decision.ANSWER.wire());
  }

  /** {@link #approves} of the ask detail the SQL expression {@code detail} holds. */
  static String approvesSql(String detail) {
    return "NOT EXISTS (SELECT 1 FROM json_each(%s, '$.ask.options') WHERE value = '%s')"
        .formatted(detail, ChatWire.Decision.ANSWER.wire());
  }

  static final String TASK_INSERT_SQL =
      """
      INSERT INTO inbox_items
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, text, at)
      SELECT ?1, ?2, t.id, t.channel_id, ?3, 0, ?4, %s, ?7
      FROM threads t
      WHERE t.id = ?8 AND %s
      RETURNING id"""
          .formatted(taskText("?5", "?6"), MessagingAccess.acts("?2"));

  /**
   * A new item's id, a canonical UUID made in SQL: random, of version 4, for the items {@link
   * #BACKFILL} makes inside the migration, where no Java runs.
   */
  private static final String NEW_ID_SQL =
      "lower(printf('%s-%s-4%s-%s%s-%s', hex(randomblob(4)), hex(randomblob(2)),"
          + " substr(hex(randomblob(2)), 2), substr('89ab', 1 + (random() & 3), 1),"
          + " substr(hex(randomblob(2)), 2), hex(randomblob(6))))";

  private static String taskBackfill(TaskItem task, String person, String where) {
    return """
        INSERT INTO inbox_items
            (id, person_id, thread_id, channel_id, cause, ask_seq, kind, text, at)
        SELECT %s, %s, t.id, t.channel_id, '%s', 0, '%s', %s, k.stage_at
        FROM thread_tasks k
        CROSS JOIN threads t ON t.id = k.thread_id
        WHERE %s AND %s"""
        .formatted(
            NEW_ID_SQL,
            person,
            task.cause().wire(),
            task.kind().wire(),
            taskText(quoted(task.untitled()), quoted(task.titled())),
            where,
            MessagingAccess.acts(person));
  }

  private static String quoted(String text) {
    return "'" + text.replace("'", "''") + "'";
  }

  /**
   * What the inbox holds once it is first stored, by the rules an item is made by now, for whoever
   * acts in its thread then, and told to no one: each ask still open in its thread's open turn, for
   * the person it asks; each task in review, for its accountable person; each task that waits on a
   * person, for them. Who made a task's change is not kept, so its own maker gets it too.
   */
  static final List<String> BACKFILL =
      List.of(
          """
          INSERT INTO inbox_items
              (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text,
               options, at)
          SELECT %1$s, json_extract(m.detail, '$.ask.to'), t.id, t.channel_id, '%2$s', m.seq,
                 CASE WHEN %3$s THEN '%4$s' ELSE '%5$s' END, m.seq,
                 substr(COALESCE(json_extract(m.detail, '$.ask.question'), ''), 1, %6$d),
                 CASE WHEN %3$s
                      THEN (SELECT group_concat(o.value) FROM json_each(m.detail, '$.ask.options') o)
                 END,
                 m.at
          FROM thread_turns u
          CROSS JOIN threads t ON t.id = u.thread_id
          JOIN messages m ON m.thread_id = u.thread_id AND m.seq > u.handed_to AND m.turn = u.turn
          WHERE u.ended_at IS NULL AND %7$s AND %8$s"""
              .formatted(
                  NEW_ID_SQL,
                  Cause.ASK.wire(),
                  approvesSql("m.detail"),
                  InboxItem.Kind.APPROVAL.wire(),
                  InboxItem.Kind.ASK.wire(),
                  MessagingLimits.THREAD_PREVIEW_MAX,
                  AskDetail.open("m"),
                  MessagingAccess.acts("json_extract(m.detail, '$.ask.to')")),
          taskBackfill(TaskItem.REVIEW, "k.accountable", "k.stage = 'in_review'"),
          taskBackfill(TaskItem.WAIT, "k.needs", "k.needs IS NOT NULL"));

  /**
   * An item for the person {@code ?2} names in thread {@code ?3}, made only while they act in it.
   */
  static final String INSERT_SQL =
      """
      INSERT INTO inbox_items
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text, options,
           detail, at)
      SELECT ?1, ?2, t.id, t.channel_id, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11
      FROM threads t
      WHERE t.id = ?3 AND %s
      RETURNING id"""
          .formatted(MessagingAccess.acts("?2"));

  /**
   * A mention of each person {@code ?5} pairs with a new id ({@code [person, id]}) who acts in
   * thread {@code ?1}, replacing an earlier active mention of them there and opening it again.
   */
  static final String MENTION_SQL =
      """
      INSERT INTO inbox_items
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text, at)
      SELECT json_extract(j.value, '$[1]'), json_extract(j.value, '$[0]'), t.id, t.channel_id,
             '%s', 0, '%s', ?2, ?3, ?4
      FROM threads t, json_each(?5) j
      WHERE t.id = ?1 AND %s
      ON CONFLICT (person_id, thread_id, cause, ask_seq) WHERE state != 'done' DO UPDATE
      SET message_seq = excluded.message_seq, text = excluded.text, at = excluded.at,
          state = 'open', snoozed_until = NULL, snoozed_to_reply = 0, done_at = NULL
      RETURNING id"""
          .formatted(
              Cause.MENTION.wire(),
              InboxItem.Kind.MENTION.wire(),
              MessagingAccess.acts("json_extract(j.value, '$[0]')"));

  static final String DELETE_CAUSE_SQL =
      "DELETE FROM inbox_items"
          + " WHERE person_id = ?1 AND thread_id = ?2 AND cause = ?3 AND ask_seq = ?4"
          + " AND state != 'done'"
          + " RETURNING id, channel_id, open, kind";

  /**
   * The person {@code ?1}'s active mention in thread {@code ?2} that their read to seq {@code ?3}
   * reads.
   */
  static final String READ_SQL =
      "DELETE FROM inbox_items"
          + " WHERE person_id = ?1 AND thread_id = ?2 AND cause = '"
          + Cause.MENTION.wire()
          + "' AND ask_seq = 0 AND state != 'done'"
          + " AND message_seq <= ?3"
          + " RETURNING id, channel_id, open, kind";

  /**
   * The person {@code ?1}'s active mentions in channel {@code ?2} that their read of it up to
   * stream position {@code ?3} reads: those whose message was told at or below it.
   */
  static final String CHANNEL_READ_SQL =
      """
      DELETE FROM inbox_items
      WHERE person_id = ?1 AND channel_id = ?2 AND cause = '%s' AND state != 'done'
        AND (SELECT m.event
             FROM messages m
             WHERE m.thread_id = inbox_items.thread_id AND m.seq = inbox_items.message_seq) <= ?3
      RETURNING id, thread_id, open, kind"""
          .formatted(Cause.MENTION.wire());

  static final String LOST_CHANNEL_SQL =
      "DELETE FROM inbox_items WHERE person_id = ?1 AND channel_id = ?2"
          + " RETURNING id, thread_id, open, state, kind";

  static final String LOST_THREAD_SQL =
      "DELETE FROM inbox_items WHERE person_id = ?1 AND channel_id = ?2 AND thread_id = ?3"
          + " RETURNING id, channel_id, open, state, kind";

  static final String LOST_ARCHIVED_CHANNEL_SQL =
      "DELETE FROM inbox_items WHERE channel_id = ?1"
          + " RETURNING person_id, id, thread_id, open, state, kind";

  /** Opens every item of thread {@code ?1} snoozed to the next reply of anyone but its person. */
  static final String REPLIED_SQL =
      "UPDATE inbox_items SET state = 'open', snoozed_to_reply = 0"
          + " WHERE thread_id = ?1 AND snoozed_to_reply = 1 AND person_id <> ?2"
          + " RETURNING id";

  private InboxItems() {}

  /**
   * An agent's open {@code ask} of the person {@code to}: an approval when it asks leave for a tool
   * or a plan, with the decisions it offers to pick from, and an ask when it asks a question, which
   * is answered in the thread.
   */
  static void asked(
      Sqlite db,
      StreamLog log,
      ThreadMessages.Message ask,
      String channelId,
      String to,
      String question,
      List<String> options,
      String detailJson) {
    var approval = approves(options);
    var id = Ids.newId().toString();
    var kind = approval ? InboxItem.Kind.APPROVAL : InboxItem.Kind.ASK;
    var text = MessagingLimits.preview(question);
    var storedOptions = approval ? String.join(",", options) : null;
    var made =
        db.queryOne(
            INSERT_SQL,
            row -> row.text(0),
            id,
            to,
            ask.threadId(),
            Cause.ASK.wire(),
            ask.seq(),
            kind.wire(),
            ask.seq(),
            text,
            storedOptions,
            detailJson,
            ask.at());
    if (made.isPresent()) {
      var item = loadOne(db, id);
      tell(db, log, List.of(Told.added(to, item)), ask.at());
    }
  }

  /** The ask at {@code askSeq} was answered or withdrawn: the person it asked is asked no more. */
  static void askClosed(
      Sqlite db, StreamLog log, String to, String threadId, long askSeq, Instant at) {
    deleteCause(db, log, to, threadId, Cause.ASK, askSeq, at);
  }

  /**
   * Each person {@code message} mentions, but its author and any agent, who acts in its thread,
   * holds one active mention there: the first is added, a later one replaces it.
   */
  static void mentioned(
      Sqlite db, StreamLog log, ThreadMessages.Message message, String channelId) {
    var minted = new LinkedHashMap<String, String>();
    for (var person : message.mentions()) {
      if (!person.equals(message.authorId()) && !Harnesses.names().contains(person)) {
        minted.put(person, Ids.newId().toString());
      }
    }
    if (minted.isEmpty()) {
      return;
    }
    var pairs = minted.entrySet().stream().map(e -> List.of(e.getKey(), e.getValue())).toList();
    var text = MessagingLimits.preview(message.text());
    var ids =
        db.query(
            MENTION_SQL,
            row -> row.text(0),
            message.threadId(),
            message.seq(),
            text,
            message.at(),
            YamlUtil.dumpJson(pairs));
    var told =
        loadByIds(db, ids).stream()
            .map(
                loaded ->
                    loaded.item().id().equals(minted.get(loaded.personId()))
                        ? Told.added(loaded.personId(), loaded.item())
                        : Told.replaced(loaded.personId(), loaded.item()))
            .toList();
    tell(db, log, told, message.at());
  }

  /**
   * A reply by {@code authorId}, a person's or an agent's message, opens every item of its thread
   * snoozed to the next reply.
   */
  static void replied(Sqlite db, StreamLog log, String threadId, String authorId, Instant at) {
    var ids = db.query(REPLIED_SQL, row -> row.text(0), threadId, authorId);
    var told =
        loadByIds(db, ids).stream()
            .map(loaded -> Told.changed(loaded.personId(), loaded.item(), false))
            .toList();
    tell(db, log, told, at);
  }

  /**
   * {@code personId} read thread {@code threadId} to {@code seq}: an active mention there they read
   * goes.
   */
  static void read(
      Sqlite db, StreamLog log, String personId, String threadId, long seq, Instant at) {
    var told =
        db.query(
            READ_SQL,
            row ->
                Told.removed(
                    personId,
                    row.text(0),
                    row.text(1),
                    threadId,
                    row.integer(2) != 0,
                    isNeedsYouKind(row.text(3))),
            personId,
            threadId,
            seq);
    tell(db, log, told, at);
  }

  /** {@code personId} read channel {@code channelId} up to {@code upTo}: what it reads goes. */
  static void channelRead(
      Sqlite db, StreamLog log, String personId, String channelId, long upTo, Instant at) {
    var told =
        db.query(
            CHANNEL_READ_SQL,
            row ->
                Told.removed(
                    personId,
                    row.text(0),
                    channelId,
                    row.text(1),
                    row.integer(2) != 0,
                    isNeedsYouKind(row.text(3))),
            personId,
            channelId,
            upTo);
    tell(db, log, told, at);
  }

  /**
   * {@code personId} no longer sees the threads of channel {@code channelId}, or only thread {@code
   * threadId} when it is not null: every item of theirs there goes. Appended after the event that
   * takes the channel or the thread from them, so a stream that drops what it holds of that scope
   * on it still tells them; already-done items are deleted silently without emitting {@code
   * inbox.removed}.
   */
  static void lost(
      Sqlite db, StreamLog log, String personId, String channelId, String threadId, Instant at) {
    var told =
        (threadId == null
                ? db.query(
                    LOST_CHANNEL_SQL,
                    row ->
                        InboxItem.State.DONE.wire().equals(row.text(3))
                            ? null
                            : Told.removed(
                                personId,
                                row.text(0),
                                channelId,
                                row.text(1),
                                row.integer(2) != 0,
                                isNeedsYouKind(row.text(4))),
                    personId,
                    channelId)
                : db.query(
                    LOST_THREAD_SQL,
                    row ->
                        InboxItem.State.DONE.wire().equals(row.text(3))
                            ? null
                            : Told.removed(
                                personId,
                                row.text(0),
                                row.text(1),
                                threadId,
                                row.integer(2) != 0,
                                isNeedsYouKind(row.text(4))),
                    personId,
                    channelId,
                    threadId))
            .stream().filter(Objects::nonNull).toList();
    tell(db, log, told, at);
  }

  /**
   * Channel {@code channelId} was archived: every member's inbox items in it are removed, emitting
   * {@code inbox.removed} for each non-done item with updated counts.
   */
  static void lostChannel(Sqlite db, StreamLog log, String channelId, Instant at) {
    var told =
        db
            .query(
                LOST_ARCHIVED_CHANNEL_SQL,
                row ->
                    InboxItem.State.DONE.wire().equals(row.text(4))
                        ? null
                        : Told.removed(
                            row.text(0),
                            row.text(1),
                            channelId,
                            row.text(2),
                            row.integer(3) != 0,
                            isNeedsYouKind(row.text(5))),
                channelId)
            .stream()
            .filter(Objects::nonNull)
            .toList();
    tell(db, log, told, at);
  }

  /**
   * A change of the task of {@code thread} from {@code before} to {@code after} (either null off
   * the board) made by {@code by}: its accountable person reviews it while it is in review, and the
   * person it needs is waited on, each unless they made the change themselves.
   */
  static void task(
      Sqlite db,
      StreamLog log,
      ThreadStore.Thread thread,
      Task before,
      Task after,
      String by,
      Instant at) {
    settle(db, log, thread, TaskItem.REVIEW, reviewer(before), reviewer(after), by, at);
    settle(
        db,
        log,
        thread,
        TaskItem.WAIT,
        before == null ? null : before.needs(),
        after == null ? null : after.needs(),
        by,
        at);
  }

  /**
   * Tells each person what {@code told} says of their inbox, in its order, each event with their
   * count of open items as that event leaves it: counted once a person, after every change, and
   * stepped back through what each later event opened. Answers each person's count as it now
   * stands.
   */
  static Map<String, Counts> tell(Sqlite db, StreamLog log, List<Told> told, Instant at) {
    var counts = new HashMap<String, Counts>();
    for (var each : told) {
      counts.computeIfAbsent(each.personId(), person -> counts(db, person));
    }
    var stepping = new HashMap<>(counts);
    var leaves = new Counts[told.size()];
    for (var i = told.size() - 1; i >= 0; i--) {
      var each = told.get(i);
      var current = stepping.get(each.personId());
      leaves[i] = current;
      stepping.put(
          each.personId(),
          new Counts(current.open() - each.opened(), current.needsYou() - each.needsYouOpened()));
    }
    for (var i = 0; i < told.size(); i++) {
      var each = told.get(i);
      log.append(
          StreamLog.Audience.person(each.channelId(), each.threadId(), each.personId()),
          each.type(),
          MessagingObjects.withInboxCounts(each.object(), leaves[i].open(), leaves[i].needsYou()),
          at,
          each.silent());
    }
    return counts;
  }

  /**
   * How many of {@code personId}'s items are open (and needs-you), of those whose thread they see
   * now.
   */
  static Counts counts(Sqlite db, String personId) {
    return db.queryOne(COUNTS_SQL, row -> new Counts(row.integer(0), row.integer(1)), personId)
        .orElseThrow();
  }

  /** How many of {@code personId}'s items are open, of those whose thread they see now. */
  static long openCount(Sqlite db, String personId) {
    return db.queryOne(OPEN_COUNT_SQL, row -> row.integer(0), personId).orElseThrow();
  }

  static boolean isNeedsYouKind(String wire) {
    return !InboxItem.Kind.REVIEW.wire().equals(wire);
  }

  /** Loads one inbox item by id with its thread title and per-person unread state. */
  static InboxItem loadOne(Sqlite db, String id) {
    return db.queryOne(BY_ID_SQL, InboxItems::map, id).orElseThrow();
  }

  /**
   * Loads inbox items by {@code ids} in a single PK-lookup query with their thread titles and
   * per-person unread state, preserving {@code ids}'s order.
   */
  static List<Loaded> loadByIds(Sqlite db, List<String> ids) {
    if (ids.isEmpty()) {
      return List.of();
    }
    var placeholders = ids.stream().map(ignored -> "?").collect(Collectors.joining(", "));
    var sql =
        "SELECT "
            + selectColumns()
            + " FROM inbox_items i JOIN threads t ON t.id = i.thread_id "
            + MEMBER_JOIN
            + MESSAGE_JOIN
            + " WHERE i.id IN ("
            + placeholders
            + ")";
    var byId = new HashMap<String, Loaded>(ids.size());
    db.query(
        sql,
        row -> {
          var loaded = new Loaded(row.text(12), map(row));
          byId.put(loaded.item().id(), loaded);
          return Boolean.TRUE;
        },
        ids.toArray());
    return ids.stream().map(byId::get).filter(Objects::nonNull).toList();
  }

  static InboxItem map(Sqlite.Row row) {
    return InboxItem.fromRow(row);
  }

  private static String reviewer(Task task) {
    return task != null && task.stage() == Task.Stage.IN_REVIEW ? task.accountable() : null;
  }

  /**
   * Moves the item of {@code task}'s kind from {@code had} to {@code has} when they differ: the one
   * had goes, and the one who has it gets it, when they act in the thread, unless they are {@code
   * by}. Its text is made from the thread's title as it stands ({@link #taskText}).
   */
  private static void settle(
      Sqlite db,
      StreamLog log,
      ThreadStore.Thread thread,
      TaskItem task,
      String had,
      String has,
      String by,
      Instant at) {
    if (Objects.equals(had, has)) {
      return;
    }
    if (had != null) {
      deleteCause(db, log, had, thread.id(), task.cause(), 0L, at);
    }
    if (has == null || has.equals(by)) {
      return;
    }
    var id = Ids.newId().toString();
    db.queryOne(
            TASK_INSERT_SQL,
            row -> row.text(0),
            id,
            has,
            task.cause().wire(),
            task.kind().wire(),
            task.untitled(),
            task.titled(),
            at,
            thread.id())
        .ifPresent(madeId -> tell(db, log, List.of(Told.added(has, loadOne(db, madeId))), at));
  }

  private static void deleteCause(
      Sqlite db,
      StreamLog log,
      String personId,
      String threadId,
      Cause cause,
      long askSeq,
      Instant at) {
    var told =
        db.query(
            DELETE_CAUSE_SQL,
            row ->
                Told.removed(
                    personId,
                    row.text(0),
                    row.text(1),
                    threadId,
                    row.integer(2) != 0,
                    isNeedsYouKind(row.text(3))),
            personId,
            threadId,
            cause.wire(),
            askSeq);
    tell(db, log, told, at);
  }
}
