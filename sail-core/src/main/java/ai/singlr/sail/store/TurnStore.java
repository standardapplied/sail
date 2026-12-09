/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;

/**
 * Agent turns in threads ({@code thread_turns}): waiting batches, atomic turn claim, chat open and
 * close hooks, settlement queries ({@link #unowned}, {@link #orphans}, {@link #unsent}, {@link
 * #waitingThreads}), step detail lookups and Sail notes. Every write runs in one {@code BEGIN
 * IMMEDIATE} transaction (joining an enclosing one when nested) and shares {@link
 * MessageWrite#into} for message rows.
 */
public final class TurnStore {

  public record WaitingMessage(
      long seq, String authorId, String authorName, String text, boolean mayDirect) {}

  public record Waiting(
      String threadId,
      String channelId,
      String channelName,
      String ownerId,
      String agent,
      long agentHanded,
      List<WaitingMessage> messages) {

    public Waiting {
      messages = List.copyOf(messages);
    }
  }

  public record Claimed(
      String threadId,
      long turn,
      String agent,
      String session,
      long handedFrom,
      long handedTo,
      Instant since) {

    public String turnId() {
      return threadId + "." + turn;
    }
  }

  public record Open(String threadId, long turn, String agent) {

    public String turnId() {
      return threadId + "." + turn;
    }
  }

  public record Usage(Long tokensIn, Long tokensOut, Double costUsd, long durationMs) {}

  public record Closed(String threadId, long turn) {}

  public record Unowned(String session, String threadId) {}

  public record Orphan(String threadId, long turn, boolean neverOpened) {}

  public record StepsOf(String session, long firstItem, long lastItem, long seq) {}

  private record WaitingHeader(
      String threadId,
      String channelId,
      String channelName,
      String ownerId,
      String agent,
      long agentHanded) {}

  private record Unclaimed(String agent, long handedFrom, long handedTo) {}

  private record RawWaiting(long seq, String authorId, String authorName, String text) {}

  private record ClaimState(
      String agent, long agentHanded, boolean hasOpenTurn, long maxTurn, boolean conversation) {}

  private record OpenedRow(
      String threadId,
      String harness,
      boolean ended,
      Long agentHanded,
      Long openTurn,
      String openSession,
      String openAgent,
      Long firstItem,
      long maxTurn) {}

  private record ClosingRow(
      String threadId,
      long turn,
      String agent,
      Long firstItem,
      Instant since,
      String channelId,
      long lastSeq,
      List<String> restrictedTo,
      String ownerName) {}

  private record NoteThread(String channelId, long lastSeq, List<String> restrictedTo) {}

  static final String WAITING_THREAD_SQL =
      """
      SELECT t.id, t.channel_id, c.name, t.owner_id, t.agent, t.agent_handed
      FROM threads t
      JOIN channels c ON c.id = t.channel_id
      WHERE t.id = ?1
        AND t.agent IS NOT NULL
        AND NOT EXISTS (
            SELECT 1 FROM thread_turns u
            WHERE u.thread_id = t.id AND u.ended_at IS NULL)""";

  static final String WAITING_MESSAGES_SQL =
      """
      SELECT m.seq, m.author_id, COALESCE(cm.name, m.author_id), m.text
      FROM messages m
      LEFT JOIN channel_members cm
        ON cm.channel_id = ?2 AND cm.member_id = m.author_id
      WHERE m.thread_id = ?1
        AND m.seq > ?3
        AND m.kind = 'text'
        AND m.turn IS NULL
      ORDER BY m.seq DESC
      LIMIT ?4""";

  static final String CLAIM_THREAD_SQL =
      """
      SELECT t.agent, t.agent_handed,
             EXISTS (
                 SELECT 1 FROM thread_turns u
                 WHERE u.thread_id = t.id AND u.ended_at IS NULL),
             COALESCE(
                 (SELECT MAX(u2.turn) FROM thread_turns u2 WHERE u2.thread_id = t.id), 0),
             EXISTS (
                 SELECT 1 FROM chat_sessions s
                 WHERE s.id = ?2 AND s.thread_id = t.id AND s.harness = ?3
                   AND s.ended_at IS NULL)
      FROM threads t
      WHERE t.id = ?1""";

  static final String CLAIM_AUTHORS_SQL =
      """
      SELECT author_id
      FROM messages
      WHERE thread_id = ?1
        AND seq > ?2
        AND seq <= ?3
        AND kind = 'text'
        AND turn IS NULL
      ORDER BY seq DESC
      LIMIT ?4""";

  static final String OPENED_LOOKUP_SQL =
      """
      SELECT s.thread_id, s.harness, s.ended_at IS NOT NULL, t.agent_handed,
             u.turn, u.session, u.agent, u.first_item,
             COALESCE(
                 (SELECT MAX(u2.turn) FROM thread_turns u2 WHERE u2.thread_id = t.id), 0)
      FROM chat_sessions s
      LEFT JOIN threads t ON t.id = s.thread_id
      LEFT JOIN thread_turns u ON u.thread_id = t.id AND u.ended_at IS NULL
      WHERE s.id = ?1""";

  static final String CLOSED_LOOKUP_SQL =
      """
      SELECT u.thread_id, u.turn, u.agent, u.first_item, u.since,
             t.channel_id, t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN (SELECT group_concat(p.member_id)
                        FROM thread_participants p
                        WHERE p.thread_id = t.id) END,
             COALESCE(NULLIF(f.display_name, ''), f.handle, om.name, t.owner_id)
      FROM thread_turns u
      JOIN threads t ON t.id = u.thread_id
      LEFT JOIN fdes f ON f.id = t.owner_id
      LEFT JOIN channel_members om
        ON om.channel_id = t.channel_id AND om.member_id = t.owner_id
      WHERE u.session = ?1 AND u.ended_at IS NULL""";

  static final String UNOWNED_TURNS_SQL =
      "SELECT u.session, u.thread_id FROM thread_turns u"
          + " JOIN threads t ON t.id = u.thread_id"
          + " WHERE u.ended_at IS NULL"
          + " AND (t.agent IS NULL OR t.agent != u.agent OR NOT "
          + MessagingAccess.OWNER_ACTS
          + ")";

  static final String UNOWNED_CHATS_SQL =
      "SELECT s.id, s.thread_id FROM chat_sessions s"
          + " LEFT JOIN threads t ON t.id = s.thread_id"
          + " WHERE s.thread_id IS NOT NULL AND s.ended_at IS NULL"
          + " AND (t.id IS NULL OR t.agent IS NULL OR t.agent != s.harness OR NOT "
          + MessagingAccess.OWNER_ACTS
          + ")";

  static final String ORPHANS_SQL =
      """
      SELECT u.thread_id, u.turn, u.first_item IS NULL
      FROM thread_turns u
      WHERE u.ended_at IS NULL
        AND NOT EXISTS (SELECT 1 FROM chat_sessions s WHERE s.id = u.session)""";

  static final String UNSENT_SQL =
      """
      SELECT u.thread_id, u.turn, u.agent, u.session, u.handed_from, u.handed_to, u.since
      FROM thread_turns u
      WHERE u.ended_at IS NULL
        AND u.first_item IS NULL
        AND EXISTS (SELECT 1 FROM chat_sessions s WHERE s.id = u.session)""";

  static final String WAITING_THREADS_SQL =
      """
      SELECT t.id
      FROM threads t
      WHERE t.agent IS NOT NULL
        AND t.last_seq > t.agent_handed
        AND NOT EXISTS (
            SELECT 1 FROM thread_turns u
            WHERE u.thread_id = t.id AND u.ended_at IS NULL)
        AND EXISTS (
            SELECT 1 FROM messages m
            WHERE m.thread_id = t.id
              AND m.seq > t.agent_handed
              AND m.kind = 'text'
              AND m.turn IS NULL)""";

  static final String STEPS_OF_SQL =
      """
      SELECT u.session, u.first_item, u.last_item
      FROM messages m
      JOIN thread_turns u ON u.thread_id = m.thread_id AND u.turn = m.turn
      WHERE m.thread_id = ?1
        AND m.seq = ?2
        AND m.kind = 'steps'
        AND m.turn IS NOT NULL
        AND u.first_item IS NOT NULL
        AND u.last_item IS NOT NULL""";

  private static final String NOTE_THREAD_SQL =
      """
      SELECT t.channel_id, t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN (SELECT group_concat(p.member_id)
                        FROM thread_participants p
                        WHERE p.thread_id = t.id) END
      FROM threads t
      WHERE t.id = ?1""";

  private static final String INSERT_TURN_SQL =
      """
      INSERT INTO thread_turns
          (thread_id, turn, agent, session, handed_from, handed_to, first_item, last_item, since)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, NULL, ?8)""";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final ChatStore chats;

  public TurnStore(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.chats = new ChatStore(db);
  }

  /**
   * Reads a thread's unhanded human text messages in one snapshot, present only when the thread has
   * an agent and no open turn. They are the newest {@link MessagingLimits#TURN_WAITING_MAX} whose
   * text fits {@link MessagingLimits#TURN_TEXT_MAX} characters (always at least one), oldest first:
   * what waits beyond that is never handed, so a flood from someone who may not direct cannot keep
   * a later message of someone who may from starting a turn. The direction is checked once per
   * distinct author through {@link MessagingAccess#threadDirect}.
   */
  public Optional<Waiting> waiting(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () -> {
          var header =
              db.queryOne(
                  WAITING_THREAD_SQL,
                  row ->
                      new WaitingHeader(
                          row.text(0),
                          row.text(1),
                          row.text(2),
                          row.text(3),
                          row.text(4),
                          row.integer(5)),
                  threadId);
          if (header.isEmpty()) {
            return Optional.empty();
          }
          var h = header.get();
          var raw =
              db.query(
                  WAITING_MESSAGES_SQL,
                  row -> new RawWaiting(row.integer(0), row.text(1), row.text(2), row.text(3)),
                  threadId,
                  h.channelId(),
                  h.agentHanded(),
                  MessagingLimits.TURN_WAITING_MAX);
          var taken = batchByTextLimit(raw);
          var directByAuthor = new HashMap<String, Boolean>();
          var messages = new ArrayList<WaitingMessage>(taken.size());
          for (var msg : taken) {
            var mayDirect =
                directByAuthor.computeIfAbsent(
                    msg.authorId(), author -> access.mayDirect(author, threadId));
            messages.add(
                new WaitingMessage(
                    msg.seq(), msg.authorId(), msg.authorName(), msg.text(), mayDirect));
          }
          return Optional.of(
              new Waiting(
                  h.threadId(),
                  h.channelId(),
                  h.channelName(),
                  h.ownerId(),
                  h.agent(),
                  h.agentHanded(),
                  messages));
        });
  }

  /**
   * Atomically claims a turn over {@code (handedFrom, handedTo]}: succeeds only if the thread still
   * has {@code agent}, its {@code agent_handed} equals {@code handedFrom}, no turn is open, {@code
   * session} is the thread's open conversation with that agent, and at least one human text message
   * in the range has an author who may direct now.
   */
  public Optional<Claimed> claim(
      String threadId, String agent, String session, long handedFrom, long handedTo) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    Strings.requireNonBlank(session, "Session");
    if (handedFrom < 0) {
      throw new IllegalArgumentException("handedFrom must be at least 0.");
    }
    if (handedTo <= handedFrom) {
      return Optional.empty();
    }
    return db.transaction(
        () -> {
          var state =
              db.queryOne(
                      CLAIM_THREAD_SQL,
                      row ->
                          new ClaimState(
                              row.text(0),
                              row.integer(1),
                              row.integer(2) != 0,
                              row.integer(3),
                              row.integer(4) != 0),
                      threadId,
                      session,
                      agent)
                  .orElse(null);
          if (state == null
              || !agent.equals(state.agent())
              || state.agentHanded() != handedFrom
              || state.hasOpenTurn()
              || !state.conversation()) {
            return Optional.empty();
          }
          var authors =
              db.query(
                  CLAIM_AUTHORS_SQL,
                  row -> row.text(0),
                  threadId,
                  handedFrom,
                  handedTo,
                  MessagingLimits.TURN_WAITING_MAX);
          if (!anyMayDirect(threadId, authors)) {
            return Optional.empty();
          }
          var turn = state.maxTurn() + 1L;
          var now = DateTimeUtils.now();
          db.execute(
              INSERT_TURN_SQL, threadId, turn, agent, session, handedFrom, handedTo, null, now);
          db.execute("UPDATE threads SET agent_handed = ?1 WHERE id = ?2", handedTo, threadId);
          announceThreadChanged(threadId, now);
          return Optional.of(
              new Claimed(threadId, turn, agent, session, handedFrom, handedTo, now));
        });
  }

  /**
   * Undoes an open turn the chat never opened ({@code first_item IS NULL}): the row is deleted, and
   * {@code agent_handed} put back to its {@code handed_from} when the thread still has the turn's
   * agent and has handed it nothing since (an agent taken out and put back reads only what follows
   * its return), with one shared {@code thread.changed}. Returns whether the messages wait again
   * for that agent; false, writing nothing, when the turn is absent, closed or already opened.
   */
  public boolean unclaim(String threadId, long turn) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    return db.transaction(
        () -> {
          var claimed =
              db.queryOne(
                  "DELETE FROM thread_turns"
                      + " WHERE thread_id = ?1 AND turn = ?2"
                      + " AND ended_at IS NULL AND first_item IS NULL"
                      + " RETURNING agent, handed_from, handed_to",
                  row -> new Unclaimed(row.text(0), row.integer(1), row.integer(2)),
                  threadId,
                  turn);
          if (claimed.isEmpty()) {
            return false;
          }
          db.execute(
              "UPDATE threads SET agent_handed = ?1"
                  + " WHERE id = ?2 AND agent = ?3 AND agent_handed = ?4",
              claimed.get().handedFrom(),
              threadId,
              claimed.get().agent(),
              claimed.get().handedTo());
          var waitAgain = db.changes() > 0;
          announceThreadChanged(threadId, DateTimeUtils.now());
          return waitAgain;
        });
  }

  /**
   * Records that chat {@code session} opened a turn at chat item {@code item}: sets {@code
   * first_item} on a claimed turn waiting for it, leaves an already-opened turn untouched, or
   * inserts a self-started open turn of the chat's own harness with {@code handed_from = handed_to
   * = agent_handed} and emits one shared {@code thread.changed}. Returns empty when {@code item <=
   * 0}, the session belongs to no thread, the thread's open turn is another conversation's (an
   * ended conversation whose process still speaks never opens its successor's turn), or the
   * conversation has ended and holds no turn (its process, on its way out, begins none).
   */
  public Optional<Open> opened(String session, long item, Instant at) {
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(at, "at");
    if (item <= 0L) {
      return Optional.empty();
    }
    return db.transaction(
        () -> {
          var found =
              db.queryOne(
                      OPENED_LOOKUP_SQL,
                      row ->
                          new OpenedRow(
                              row.text(0),
                              row.text(1),
                              row.integer(2) != 0,
                              row.isNull(3) ? null : row.integer(3),
                              row.isNull(4) ? null : row.integer(4),
                              row.text(5),
                              row.text(6),
                              row.isNull(7) ? null : row.integer(7),
                              row.integer(8)),
                      session)
                  .orElse(null);
          if (found == null || found.threadId() == null || found.agentHanded() == null) {
            return Optional.empty();
          }
          if (found.openTurn() != null) {
            if (!session.equals(found.openSession())) {
              return Optional.empty();
            }
            if (found.firstItem() == null) {
              db.execute(
                  "UPDATE thread_turns SET first_item = ?1"
                      + " WHERE thread_id = ?2 AND turn = ?3 AND first_item IS NULL",
                  item,
                  found.threadId(),
                  found.openTurn());
            }
            return Optional.of(new Open(found.threadId(), found.openTurn(), found.openAgent()));
          }
          if (found.ended()) {
            return Optional.empty();
          }
          var turn = found.maxTurn() + 1L;
          var agent = found.harness();
          var handed = found.agentHanded();
          db.execute(
              INSERT_TURN_SQL, found.threadId(), turn, agent, session, handed, handed, item, at);
          announceThreadChanged(found.threadId(), at);
          return Optional.of(new Open(found.threadId(), turn, agent));
        });
  }

  /**
   * Closes the open turn of chat {@code session} at chat item {@code item} ({@code usage} null when
   * cut): folds its chat items into agent messages (text, steps, notes in order) through {@link
   * MessageWrite#into}, each under a client id of the server's making, updates the turn row's end
   * and usage columns, and emits one shared {@code thread.changed}. When {@code afterCommit} is
   * non-null, registers it with {@link Sqlite#afterCommit} so it runs only once the enclosing
   * transaction commits.
   */
  public Optional<Closed> closed(
      String session, long item, Usage usage, Instant at, Consumer<Closed> afterCommit) {
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          var open =
              db.queryOne(
                      CLOSED_LOOKUP_SQL,
                      row ->
                          new ClosingRow(
                              row.text(0),
                              row.integer(1),
                              row.text(2),
                              row.isNull(3) ? null : row.integer(3),
                              row.instant(4),
                              row.text(5),
                              row.integer(6),
                              row.isNull(7) ? null : MessagingAccess.parseParticipants(row.text(7)),
                              row.text(8)),
                      session)
                  .orElse(null);
          if (open == null) {
            return Optional.empty();
          }
          var from = open.firstItem() != null ? open.firstItem() : item;
          var folded =
              TurnItems.fold(chats.items(), session, from, item, open.agent(), open.ownerName());
          writeClosedMessages(open, folded, usage, at);
          db.execute(
              "UPDATE thread_turns SET first_item = COALESCE(first_item, ?1), last_item = ?2,"
                  + " ended_at = ?3, steps = ?4, tokens_in = ?5, tokens_out = ?6,"
                  + " cost_usd = ?7, duration_ms = ?8"
                  + " WHERE thread_id = ?9 AND turn = ?10 AND ended_at IS NULL",
              from,
              item,
              at,
              folded.steps(),
              usage == null ? null : usage.tokensIn(),
              usage == null ? null : usage.tokensOut(),
              usage == null ? null : usage.costUsd(),
              usage == null ? null : usage.durationMs(),
              open.threadId(),
              open.turn());
          announceThreadChanged(open.threadId(), at);
          var result = new Closed(open.threadId(), open.turn());
          if (afterCommit != null) {
            db.afterCommit(() -> afterCommit.accept(result));
          }
          return Optional.of(result);
        });
  }

  /**
   * Every open turn and every open thread conversation whose thread no longer has that agent or
   * whose owner no longer acts under {@link MessagingAccess#OWNER_ACTS}, deduplicated in one read.
   */
  public List<Unowned> unowned() {
    return db.read(
        () -> {
          var found = new LinkedHashSet<Unowned>();
          found.addAll(db.query(UNOWNED_TURNS_SQL, row -> new Unowned(row.text(0), row.text(1))));
          found.addAll(db.query(UNOWNED_CHATS_SQL, row -> new Unowned(row.text(0), row.text(1))));
          return List.copyOf(found);
        });
  }

  /**
   * Open turn rows whose {@code chat_sessions} row was erased, each with whether it ever opened.
   */
  public List<Orphan> orphans() {
    return db.read(
        () ->
            db.query(
                ORPHANS_SQL, row -> new Orphan(row.text(0), row.integer(1), row.integer(2) != 0)));
  }

  /** Open turn rows that never saw {@link #opened} whose chat row still exists (asked at start). */
  public List<Claimed> unsent() {
    return db.read(
        () ->
            db.query(
                UNSENT_SQL,
                row ->
                    new Claimed(
                        row.text(0),
                        row.integer(1),
                        row.text(2),
                        row.text(3),
                        row.integer(4),
                        row.integer(5),
                        row.instant(6))));
  }

  /**
   * Closes an orphaned turn that had already opened ({@code first_item IS NOT NULL}) with no
   * messages, {@code steps = 0} and one shared {@code thread.changed}. Does nothing for a turn that
   * never opened, is already closed, or does not exist.
   */
  public void abandon(String threadId, long turn, Instant at) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    Objects.requireNonNull(at, "at");
    db.transaction(
        () -> {
          db.execute(
              "UPDATE thread_turns SET ended_at = ?1, steps = 0"
                  + " WHERE thread_id = ?2 AND turn = ?3"
                  + " AND ended_at IS NULL AND first_item IS NOT NULL",
              at,
              threadId,
              turn);
          if (db.changes() > 0) {
            announceThreadChanged(threadId, at);
          }
        });
  }

  /** Threads with an agent, no open turn, and at least one unhanded human text message. */
  public List<String> waitingThreads() {
    return db.read(() -> db.query(WAITING_THREADS_SQL, row -> row.text(0)));
  }

  /**
   * The chat session, item range and stream position (read in the same snapshot) backing a {@code
   * steps} message the person may read; throws {@link MessagingNotFoundException} when the caller
   * cannot access the thread, and returns empty when the message is absent or not a {@code steps}
   * message of a closed turn.
   */
  public Optional<StepsOf> stepsOf(String personId, String threadId, long messageSeq) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(messageSeq, "Message seq");
    return db.read(
        () -> {
          access.requireThreadAccess(personId, threadId);
          var found =
              db.queryOne(
                  STEPS_OF_SQL,
                  row -> new StepsOf(row.text(0), row.integer(1), row.integer(2), 0L),
                  threadId,
                  messageSeq);
          if (found.isEmpty()) {
            return Optional.empty();
          }
          var ref = found.get();
          return Optional.of(
              new StepsOf(ref.session(), ref.firstItem(), ref.lastItem(), streamLog.position()));
        });
  }

  /**
   * Posts one Sail {@code note} authored by {@code agent} outside any turn ({@code turn} NULL),
   * returning empty when the thread no longer exists.
   */
  public Optional<ThreadStore.Message> note(String threadId, String agent, String text) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    Strings.requireNonBlank(text, "Note text");
    var bounded = MessagingLimits.truncateChars(text, MessagingLimits.AGENT_TEXT_MAX);
    return db.transaction(
        () -> {
          var thread =
              db.queryOne(
                      NOTE_THREAD_SQL,
                      row ->
                          new NoteThread(
                              row.text(0),
                              row.integer(1),
                              row.isNull(2)
                                  ? null
                                  : MessagingAccess.parseParticipants(row.text(2))),
                      threadId)
                  .orElse(null);
          if (thread == null) {
            return Optional.empty();
          }
          var nextSeq = thread.lastSeq() + 1L;
          var now = DateTimeUtils.now();
          var message =
              new ThreadStore.Message(
                  new MessageId(threadId, nextSeq),
                  Ids.newId().toString(),
                  threadId,
                  nextSeq,
                  agent,
                  now,
                  ThreadStore.MessageKind.NOTE,
                  bounded,
                  List.of(),
                  null,
                  null,
                  null,
                  null,
                  0L);
          var audience =
              StreamLog.Audience.thread(thread.channelId(), threadId, thread.restrictedTo());
          return Optional.of(MessageWrite.into(db, streamLog, audience, message));
        });
  }

  /** Every chat session id belonging to a thread, loaded once at start to filter tap events. */
  public List<String> threadSessions() {
    return db.read(
        () ->
            db.query(
                "SELECT id FROM chat_sessions WHERE thread_id IS NOT NULL ORDER BY id",
                row -> row.text(0)));
  }

  private void writeClosedMessages(
      ClosingRow open, TurnItems.Folded folded, Usage usage, Instant at) {
    var audience =
        StreamLog.Audience.thread(open.channelId(), open.threadId(), open.restrictedTo());
    var nextSeq = open.lastSeq();
    if (!Strings.isBlank(folded.text())) {
      nextSeq++;
      MessageWrite.into(
          db,
          streamLog,
          audience,
          new ThreadStore.Message(
              new MessageId(open.threadId(), nextSeq),
              Ids.newId().toString(),
              open.threadId(),
              nextSeq,
              open.agent(),
              at,
              ThreadStore.MessageKind.TEXT,
              folded.text(),
              List.of(),
              null,
              open.turn(),
              null,
              null,
              0L));
    }
    if (folded.steps() > 0L) {
      nextSeq++;
      var seconds =
          usage != null
              ? Math.max(0L, usage.durationMs() / 1_000L)
              : Math.max(0L, Duration.between(open.since(), at).toSeconds());
      MessageWrite.into(
          db,
          streamLog,
          audience,
          new ThreadStore.Message(
              new MessageId(open.threadId(), nextSeq),
              Ids.newId().toString(),
              open.threadId(),
              nextSeq,
              open.agent(),
              at,
              ThreadStore.MessageKind.STEPS,
              null,
              List.of(),
              null,
              open.turn(),
              folded.steps(),
              seconds,
              0L));
    }
    for (var noteText : folded.notes()) {
      nextSeq++;
      MessageWrite.into(
          db,
          streamLog,
          audience,
          new ThreadStore.Message(
              new MessageId(open.threadId(), nextSeq),
              Ids.newId().toString(),
              open.threadId(),
              nextSeq,
              open.agent(),
              at,
              ThreadStore.MessageKind.NOTE,
              noteText,
              List.of(),
              null,
              open.turn(),
              null,
              null,
              0L));
    }
  }

  private boolean anyMayDirect(String threadId, List<String> authors) {
    var seen = new HashSet<String>();
    for (var author : authors) {
      if (seen.add(author) && access.mayDirect(author, threadId)) {
        return true;
      }
    }
    return false;
  }

  private void announceThreadChanged(String threadId, Instant at) {
    db.queryOne(MessagingAccess.THREAD_SHARED_SQL, ThreadStore::mapThread, threadId)
        .ifPresent(
            updated -> {
              var restrictedTo =
                  updated.visibility() == ThreadStore.Visibility.RESTRICTED
                      ? updated.participants()
                      : null;
              streamLog.append(
                  StreamLog.Audience.thread(updated.channelId(), threadId, restrictedTo),
                  StreamLog.EventType.THREAD_CHANGED,
                  StreamLog.threadObject(updated, false),
                  at);
            });
  }

  /**
   * The newest of {@code newestFirst} whose text together fits {@link
   * MessagingLimits#TURN_TEXT_MAX} (always one), oldest first: when more waits than a turn is
   * handed, the oldest are left out, so the newest message, the one that asked for the turn, is
   * always in it.
   */
  private static List<RawWaiting> batchByTextLimit(List<RawWaiting> newestFirst) {
    var taken = new ArrayList<RawWaiting>(newestFirst.size());
    var chars = 0;
    for (var msg : newestFirst) {
      var len = msg.text() == null ? 0 : msg.text().length();
      if (!taken.isEmpty() && chars + len > MessagingLimits.TURN_TEXT_MAX) {
        break;
      }
      taken.add(msg);
      chars += len;
    }
    return taken.reversed();
  }
}
