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
 * has at most one item a thread for each cause, and one for each ask: a later mention in a thread
 * replaces the earlier and opens it again.
 */
final class InboxItems {

  /** Why an item is in an inbox, which decides what ends it. */
  enum Cause {
    ASK("ask"),
    NEEDS("needs"),
    REVIEW("review"),
    MENTION("mention");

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

  /**
   * One thing a person is told of their inbox, without the count it is sent with, and what it did
   * to that count: {@code opened} is the open items it added, or less one for each it took away.
   */
  record Told(
      String personId,
      StreamLog.EventType type,
      String channelId,
      String threadId,
      Map<String, Object> object,
      long opened) {

    static Told added(String personId, InboxItem item) {
      return about(personId, StreamLog.EventType.INBOX_ADDED, item, 1L);
    }

    /** {@code item} as it is now, which was open before when {@code wasOpen}. */
    static Told changed(String personId, InboxItem item, boolean wasOpen) {
      return about(
          personId,
          StreamLog.EventType.INBOX_CHANGED,
          item,
          (item.open() ? 1L : 0L) - (wasOpen ? 1L : 0L));
    }

    /**
     * A mention replaced by a later one, open again. Whether it was open before is not read back,
     * so it says it opened nothing; {@link #tell} reads what an event opened only of one that
     * another to the same person follows in the same call, and a mention is its person's only one.
     */
    static Told replaced(String personId, InboxItem item) {
      return about(personId, StreamLog.EventType.INBOX_CHANGED, item, 0L);
    }

    static Told removed(
        String personId, String id, String channelId, String threadId, boolean wasOpen) {
      return new Told(
          personId,
          StreamLog.EventType.INBOX_REMOVED,
          channelId,
          threadId,
          MessagingObjects.inboxRemovedObject(id),
          wasOpen ? -1L : 0L);
    }

    private static Told about(
        String personId, StreamLog.EventType type, InboxItem item, long opened) {
      return new Told(
          personId,
          type,
          item.channelId(),
          item.threadId(),
          MessagingObjects.inboxObject(item),
          opened);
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
          "snoozed_until",
          "snoozed_to_reply",
          "person_id");

  /** The columns an item is read by ({@link #map}), each after {@code prefix}, and its person's. */
  static String columns(String prefix) {
    return COLUMNS.stream().map(column -> prefix + column).collect(Collectors.joining(", "));
  }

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

  static final String OPEN_COUNT_SQL =
      "SELECT COUNT(*) FROM inbox_items i " + SEEN + " AND i.open = 1";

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
      RETURNING text"""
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
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text, options, at)
      SELECT ?1, ?2, t.id, t.channel_id, ?4, ?5, ?6, ?7, ?8, ?9, ?10
      FROM threads t
      WHERE t.id = ?3 AND %s
      RETURNING id"""
          .formatted(MessagingAccess.acts("?2"));

  /**
   * A mention of each person {@code ?5} pairs with a new id ({@code [person, id]}) who acts in
   * thread {@code ?1}, replacing an earlier mention of them there and opening it again.
   */
  static final String MENTION_SQL =
      """
      INSERT INTO inbox_items
          (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq, text, at)
      SELECT json_extract(j.value, '$[1]'), json_extract(j.value, '$[0]'), t.id, t.channel_id,
             '%s', 0, '%s', ?2, ?3, ?4
      FROM threads t, json_each(?5) j
      WHERE t.id = ?1 AND %s
      ON CONFLICT (person_id, thread_id, cause, ask_seq) DO UPDATE
      SET message_seq = excluded.message_seq, text = excluded.text, at = excluded.at,
          snoozed_until = NULL, snoozed_to_reply = 0
      RETURNING id, person_id"""
          .formatted(
              Cause.MENTION.wire(),
              InboxItem.Kind.MENTION.wire(),
              MessagingAccess.acts("json_extract(j.value, '$[0]')"));

  static final String DELETE_CAUSE_SQL =
      "DELETE FROM inbox_items"
          + " WHERE person_id = ?1 AND thread_id = ?2 AND cause = ?3 AND ask_seq = ?4"
          + " RETURNING id, channel_id, open";

  /**
   * The person {@code ?1}'s mention in thread {@code ?2} that their read to seq {@code ?3} reads.
   */
  static final String READ_SQL =
      "DELETE FROM inbox_items"
          + " WHERE person_id = ?1 AND thread_id = ?2 AND cause = '"
          + Cause.MENTION.wire()
          + "' AND ask_seq = 0"
          + " AND message_seq <= ?3"
          + " RETURNING id, channel_id, open";

  /**
   * The person {@code ?1}'s mentions in channel {@code ?2} that their read of it up to stream
   * position {@code ?3} reads: those whose message was told at or below it.
   */
  static final String CHANNEL_READ_SQL =
      """
      DELETE FROM inbox_items
      WHERE person_id = ?1 AND channel_id = ?2 AND cause = '%s'
        AND (SELECT m.event
             FROM messages m
             WHERE m.thread_id = inbox_items.thread_id AND m.seq = inbox_items.message_seq) <= ?3
      RETURNING id, thread_id, open"""
          .formatted(Cause.MENTION.wire());

  static final String LOST_CHANNEL_SQL =
      "DELETE FROM inbox_items WHERE person_id = ?1 AND channel_id = ?2 RETURNING id, thread_id, open";

  static final String LOST_THREAD_SQL =
      "DELETE FROM inbox_items WHERE person_id = ?1 AND thread_id = ?2 RETURNING id, channel_id, open";

  /** Opens every item of thread {@code ?1} snoozed to the next reply of anyone but its person. */
  static final String REPLIED_SQL =
      "UPDATE inbox_items SET snoozed_to_reply = 0"
          + " WHERE thread_id = ?1 AND snoozed_to_reply = 1 AND person_id <> ?2"
          + " RETURNING "
          + columns("");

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
      List<String> options) {
    var approval = approves(options);
    var item =
        new InboxItem(
            Ids.newId().toString(),
            approval ? InboxItem.Kind.APPROVAL : InboxItem.Kind.ASK,
            ask.threadId(),
            channelId,
            ask.id(),
            MessagingLimits.preview(question),
            approval ? options : List.of(),
            ask.at(),
            null);
    insert(db, log, to, Cause.ASK, ask.seq(), item);
  }

  /** The ask at {@code askSeq} was answered or withdrawn: the person it asked is asked no more. */
  static void askClosed(
      Sqlite db, StreamLog log, String to, String threadId, long askSeq, Instant at) {
    deleteCause(db, log, to, threadId, Cause.ASK, askSeq, at);
  }

  /**
   * Each person {@code message} mentions, but its author and any agent, who acts in its thread,
   * holds one mention there: the first is added, a later one replaces it.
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
    var told =
        db.query(
            MENTION_SQL,
            row -> {
              var id = row.text(0);
              var person = row.text(1);
              var item =
                  new InboxItem(
                      id,
                      InboxItem.Kind.MENTION,
                      message.threadId(),
                      channelId,
                      message.id(),
                      text,
                      List.of(),
                      message.at(),
                      null);
              return id.equals(minted.get(person))
                  ? Told.added(person, item)
                  : Told.replaced(person, item);
            },
            message.threadId(),
            message.seq(),
            text,
            message.at(),
            YamlUtil.dumpJson(pairs));
    tell(db, log, told, message.at());
  }

  /**
   * A reply by {@code authorId}, a person's or an agent's message, opens every item of its thread
   * snoozed to the next reply.
   */
  static void replied(Sqlite db, StreamLog log, String threadId, String authorId, Instant at) {
    var told =
        db.query(
            REPLIED_SQL, row -> Told.changed(row.text(10), map(row), false), threadId, authorId);
    tell(db, log, told, at);
  }

  /**
   * {@code personId} read thread {@code threadId} to {@code seq}: a mention there they read goes.
   */
  static void read(
      Sqlite db, StreamLog log, String personId, String threadId, long seq, Instant at) {
    var told =
        db.query(
            READ_SQL,
            row -> Told.removed(personId, row.text(0), row.text(1), threadId, row.integer(2) != 0),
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
            row -> Told.removed(personId, row.text(0), channelId, row.text(1), row.integer(2) != 0),
            personId,
            channelId,
            upTo);
    tell(db, log, told, at);
  }

  /**
   * {@code personId} no longer sees the threads of channel {@code channelId}, or only thread {@code
   * threadId} when it is not null: every item of theirs there goes. Appended after the event that
   * takes the channel or the thread from them, so a stream that drops what it holds of that scope
   * on it still tells them.
   */
  static void lost(
      Sqlite db, StreamLog log, String personId, String channelId, String threadId, Instant at) {
    var told =
        threadId == null
            ? db.query(
                LOST_CHANNEL_SQL,
                row ->
                    Told.removed(
                        personId, row.text(0), channelId, row.text(1), row.integer(2) != 0),
                personId,
                channelId)
            : db.query(
                LOST_THREAD_SQL,
                row ->
                    Told.removed(personId, row.text(0), row.text(1), threadId, row.integer(2) != 0),
                personId,
                threadId);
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
  static Map<String, Long> tell(Sqlite db, StreamLog log, List<Told> told, Instant at) {
    var counts = new HashMap<String, Long>();
    for (var each : told) {
      counts.computeIfAbsent(each.personId(), person -> openCount(db, person));
    }
    var stepping = new HashMap<>(counts);
    var leaves = new long[told.size()];
    for (var i = told.size() - 1; i >= 0; i--) {
      var each = told.get(i);
      leaves[i] = stepping.get(each.personId());
      stepping.put(each.personId(), leaves[i] - each.opened());
    }
    for (var i = 0; i < told.size(); i++) {
      var each = told.get(i);
      log.append(
          StreamLog.Audience.person(each.channelId(), each.threadId(), each.personId()),
          each.type(),
          MessagingObjects.withInboxOpen(each.object(), leaves[i]),
          at);
    }
    return counts;
  }

  /** How many of {@code personId}'s items are open, of those whose thread they see now. */
  static long openCount(Sqlite db, String personId) {
    return db.queryOne(OPEN_COUNT_SQL, row -> row.integer(0), personId).orElseThrow();
  }

  static InboxItem map(Sqlite.Row row) {
    var threadId = row.text(2);
    var options = row.text(6);
    var until = row.instant(8);
    InboxItem.Snooze snoozed =
        until != null
            ? new InboxItem.Until(until)
            : row.integer(9) != 0 ? new InboxItem.NextReply() : null;
    return new InboxItem(
        row.text(0),
        InboxItem.Kind.of(row.text(1)).orElseThrow(),
        threadId,
        row.text(3),
        row.isNull(4) ? null : new MessageId(threadId, row.integer(4)),
        row.text(5),
        options == null ? List.of() : List.of(options.split(",")),
        row.instant(7),
        snoozed);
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
        .ifPresent(
            text ->
                tell(
                    db,
                    log,
                    List.of(
                        Told.added(
                            has,
                            new InboxItem(
                                id,
                                task.kind(),
                                thread.id(),
                                thread.channelId(),
                                null,
                                text,
                                List.of(),
                                at,
                                null))),
                    at));
  }

  /**
   * Makes {@code item}, an ask's, {@code personId}'s when they act in its thread, and tells them.
   */
  private static void insert(
      Sqlite db, StreamLog log, String personId, Cause cause, long askSeq, InboxItem item) {
    var made =
        db.queryOne(
            INSERT_SQL,
            row -> row.text(0),
            item.id(),
            personId,
            item.threadId(),
            cause.wire(),
            askSeq,
            item.kind().wire(),
            item.message().seq(),
            item.text(),
            item.options().isEmpty() ? null : String.join(",", item.options()),
            item.at());
    if (made.isPresent()) {
      tell(db, log, List.of(Told.added(personId, item)), item.at());
    }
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
            row -> Told.removed(personId, row.text(0), row.text(1), threadId, row.integer(2) != 0),
            personId,
            threadId,
            cause.wire(),
            askSeq);
    tell(db, log, told, at);
  }
}
