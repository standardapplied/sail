/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;

/**
 * Agent turns in threads ({@code thread_turns}): waiting batches, atomic turn claim, chat open and
 * close hooks, and step detail lookups; what of them is left to settle is {@link UnsettledTurns}.
 * Every write runs in one {@code BEGIN IMMEDIATE} transaction (joining an enclosing one when
 * nested) and shares {@link MessageWrite#into} for message rows.
 */
public final class TurnStore {

  /**
   * A message handed to a thread's agent: one of someone who directs it, under their handle, which
   * no one else has, and their name as it is now.
   */
  public record WaitingMessage(
      long seq,
      String authorId,
      String handle,
      String authorName,
      String text,
      List<MessageRefs.Ref> refs) {
    public WaitingMessage {
      refs = refs == null ? List.of() : List.copyOf(refs);
    }

    public WaitingMessage(
        long seq, String authorId, String handle, String authorName, String text) {
      this(seq, authorId, handle, authorName, text, List.of());
    }
  }

  /**
   * A thread's messages waiting for its agent, and what a turn needs to start: {@code computer} is
   * the thread's computer ({@link ComputerStore}), null while it never had one.
   */
  public record Waiting(
      String threadId,
      String channelId,
      String ownerId,
      String agent,
      long agentHanded,
      ThreadStore.Computer computer,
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
      Instant since,
      List<WaitingMessage> handed,
      String wakeId) {

    public Claimed {
      handed = List.copyOf(handed);
    }

    public Claimed(
        String threadId,
        long turn,
        String agent,
        String session,
        long handedFrom,
        long handedTo,
        Instant since,
        List<WaitingMessage> handed) {
      this(threadId, turn, agent, session, handedFrom, handedTo, since, handed, null);
    }

    public String turnId() {
      return threadId + "." + turn;
    }

    /** Whether this turn was opened by a proactive wake rather than a human message. */
    public boolean proactive() {
      return wakeId != null;
    }
  }

  public record Open(String threadId, long turn, String agent) {

    public String turnId() {
      return threadId + "." + turn;
    }
  }

  public record Usage(Long tokensIn, Long tokensOut, Double costUsd, long durationMs) {}

  public record Closed(String threadId, long turn, boolean wroteVisible, boolean signedOut) {

    public Closed(String threadId, long turn, boolean wroteVisible) {
      this(threadId, turn, wroteVisible, false);
    }

    public Closed(String threadId, long turn) {
      this(threadId, turn, true, false);
    }
  }

  public record StepsOf(String session, long firstItem, long lastItem, long seq) {}

  private record WaitingHeader(
      String threadId,
      String channelId,
      String ownerId,
      String activeAgent,
      List<TurnRouting.AgentHanded> agents,
      ThreadStore.Computer computer) {}

  private record Unclaimed(String agent, long handedFrom, long handedTo) {}

  private record ClaimState(
      long agentHanded,
      boolean hasOpenTurn,
      long maxTurn,
      boolean conversation,
      String activeAgent,
      boolean ownerActs) {}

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
      long handedTo,
      Long firstItem,
      Instant since,
      String channelId,
      long lastSeq,
      List<String> restrictedTo,
      String ownerName,
      String ownerId,
      String billingSource,
      String wakeId,
      String sessionHarness,
      boolean autoTitle) {}

  static final String WAITING_THREAD_SQL =
      """
      SELECT t.id, t.channel_id, t.owner_id, t.agent,
             (SELECT group_concat(
                  ta.agent || ':' || ta.handed || ':' || ta.joined_at || ':'
                  || COALESCE(ta.priority_at, 0))
              FROM thread_agents ta
              WHERE ta.thread_id = t.id),
             h.project, h.workspace, h.state, h.template_version, h.since, h.shared,
             %s
      FROM threads t
      LEFT JOIN thread_computers h ON h.thread_id = t.id
      %s
      WHERE t.id = ?1
        AND EXISTS (SELECT 1 FROM thread_agents ta WHERE ta.thread_id = t.id)
        AND NOT EXISTS (
            SELECT 1 FROM thread_turns u
            WHERE u.thread_id = t.id AND u.ended_at IS NULL)"""
          .formatted(TemplateCurrent.COLUMN, TemplateCurrent.OF_A_COMPUTER);

  /**
   * The newest {@code ?4} human text messages that may be handed ({@link
   * MessagingAccess#MAY_BE_HANDED}) and prior agent text replies of thread {@code ?1} in {@code
   * (?2, ?3]}, each with its author's handle and name as the roster has them now.
   */
  static final String WAITING_MESSAGES_SQL =
      """
      SELECT m.seq, m.author_id, COALESCE(f.handle, m.author_id),
             COALESCE(NULLIF(f.display_name, ''), f.handle, m.author_id), m.text,
             m.turn, m.target_agents, m.mentions, m.at, m.refs_json
      FROM messages m
      JOIN threads t ON t.id = m.thread_id
      LEFT JOIN fdes f ON f.id = m.author_id
      WHERE m.thread_id = ?1
        AND m.seq > ?2
        AND m.seq <= ?3
        AND m.kind = 'text'
        AND (m.turn IS NOT NULL OR %s)
      ORDER BY m.seq DESC
      LIMIT ?4"""
          .formatted(MessagingAccess.MAY_BE_HANDED);

  static final String CLAIM_THREAD_SQL =
      """
      SELECT ta.handed,
             EXISTS (
                 SELECT 1 FROM thread_turns u
                 WHERE u.thread_id = t.id AND u.ended_at IS NULL),
             COALESCE(
                 (SELECT MAX(u2.turn) FROM thread_turns u2 WHERE u2.thread_id = t.id), 0),
             EXISTS (
                 SELECT 1 FROM chat_sessions s
                 WHERE s.id = ?2 AND s.thread_id = t.id
                   AND COALESCE(s.owner_agent, s.harness) = ?3
                   AND s.ended_at IS NULL),
             t.agent,
             %s
      FROM threads t
      JOIN thread_agents ta ON ta.thread_id = t.id AND ta.agent = ?3
      WHERE t.id = ?1"""
          .formatted(MessagingAccess.OWNER_ACTS);

  /** Hands the claimed turn its messages on the agent's watermark and clears run-now priority. */
  static final String CLAIM_HAND_AGENT_SQL =
      "UPDATE thread_agents SET handed = ?1, priority_at = NULL"
          + " WHERE thread_id = ?2 AND agent = ?3";

  /** Mirrors the active agent's watermark onto {@code threads.agent_handed}. */
  static final String CLAIM_HAND_SQL =
      "UPDATE threads SET agent_handed = ?1 WHERE id = ?2 AND agent = ?3";

  static final String OPENED_LOOKUP_SQL =
      """
      SELECT s.thread_id, COALESCE(s.owner_agent, s.harness), s.ended_at IS NOT NULL,
             ta.handed,
             u.turn, u.session, u.agent, u.first_item,
             COALESCE(
                 (SELECT MAX(u2.turn) FROM thread_turns u2 WHERE u2.thread_id = t.id), 0)
      FROM chat_sessions s
      LEFT JOIN threads t ON t.id = s.thread_id
      LEFT JOIN thread_turns u ON u.thread_id = t.id AND u.ended_at IS NULL
      LEFT JOIN thread_agents ta
        ON ta.thread_id = s.thread_id AND ta.agent = COALESCE(s.owner_agent, s.harness)
      WHERE s.id = ?1""";

  static final String CLOSED_LOOKUP_SQL =
      """
      SELECT u.thread_id, u.turn, u.agent, u.handed_to, u.first_item, u.since,
             t.channel_id, t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END,
             COALESCE(NULLIF(f.display_name, ''), f.handle, om.name, t.owner_id),
             t.owner_id,
             COALESCE(
                 u.billing_source,
                 CASE WHEN s.inside = 0 THEN 'api_key'
                      WHEN s.inside = 1 THEN 'subscription'
                      ELSE NULL END),
             u.wake_id,
             COALESCE(NULLIF(s.harness, ''), u.agent),
             t.auto_title != 0
      FROM thread_turns u
      JOIN threads t ON t.id = u.thread_id
      LEFT JOIN chat_sessions s ON s.id = u.session
      LEFT JOIN fdes f ON f.id = t.owner_id
      LEFT JOIN channel_members om
        ON om.channel_id = t.channel_id AND om.member_id = t.owner_id
      WHERE u.session = ?1 AND u.ended_at IS NULL""";

  static final String CLOSED_BY_TURN_SQL =
      CLOSED_LOOKUP_SQL + " AND u.thread_id = ?2 AND u.turn = ?3";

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

  private static final String INSERT_TURN_SQL =
      """
      INSERT INTO thread_turns
          (thread_id, turn, agent, session, handed_from, handed_to, first_item, last_item, since,
           wake_id, billing_source)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, NULL, ?8, ?9,
              COALESCE(?10, (SELECT CASE WHEN inside = 0 THEN 'api_key' ELSE 'subscription' END
                             FROM chat_sessions WHERE id = ?4)))""";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final ChatStore chats;
  private final AskStore asks;
  private final UnsettledTurns unsettled;

  public TurnStore(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.chats = new ChatStore(db);
    this.asks = new AskStore(db, streamLog);
    this.unsettled = new UnsettledTurns(db);
  }

  /** Storage for agent asks sharing this turn store's database and stream log. */
  public AskStore asks() {
    return asks;
  }

  /** What of this turn store's turns and thread conversations is left to settle. */
  public UnsettledTurns unsettled() {
    return unsettled;
  }

  /**
   * Reads, in one snapshot, the messages a thread's agent is handed next: present only when the
   * thread has an agent, no open turn, and an unhanded text message of someone who directs the
   * agent now ({@link MessagingAccess.DirectAccess#hands}). Nobody else's message is ever handed: a
   * reply of someone who may not direct is a comment for people, and a line in it could otherwise
   * tell the agent what to do in its owner's workspace. Of the newest {@link
   * MessagingLimits#TURN_WAITING_MAX} unhanded messages, those handed are the newest whose text
   * fits {@link MessagingLimits#TURN_TEXT_MAX} characters (always at least one), oldest first: what
   * waits beyond that is never handed. The direction is read once per distinct author.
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
                          TurnRouting.parseAgentHanded(row.text(4)),
                          ThreadStore.Computer.map(row, 5)),
                  threadId);
          if (header.isEmpty() || header.get().agents().isEmpty()) {
            return Optional.empty();
          }
          var h = header.get();
          var minHanded =
              h.agents().stream().mapToLong(TurnRouting.AgentHanded::handed).min().orElse(0L);
          var candidates = queryCandidates(db, threadId, minHanded, Long.MAX_VALUE);
          if (candidates.isEmpty()) {
            return Optional.empty();
          }
          return TurnRouting.selectWaiting(
                  db, access, threadId, h.activeAgent(), h.agents(), candidates)
              .map(
                  selected ->
                      new Waiting(
                          h.threadId(),
                          h.channelId(),
                          h.ownerId(),
                          selected.agent().agent(),
                          selected.agent().handed(),
                          h.computer(),
                          selected.messages()));
        });
  }

  /**
   * Atomically claims a turn over {@code (handedFrom, handedTo]}: succeeds only if the thread still
   * has {@code agent}, its {@code agent_handed} equals {@code handedFrom}, no turn is open, {@code
   * session} is the thread's open conversation with that agent, and at least one human text message
   * in the range is still handed to the agent now. What is said to the agent is {@link
   * Claimed#handed}, read here: a message that waited when the turn was prepared and is no longer
   * handed, its author shut out since, is left out.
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
          var state = readClaimState(threadId, session, agent);
          if (state == null
              || state.agentHanded() != handedFrom
              || state.hasOpenTurn()
              || !state.conversation()) {
            return Optional.empty();
          }
          var handed = handed(threadId, agent, state.activeAgent(), handedFrom, handedTo);
          if (handed.isEmpty()) {
            return Optional.empty();
          }
          var turn = state.maxTurn() + 1L;
          var now = DateTimeUtils.now();
          db.execute(
              INSERT_TURN_SQL,
              threadId,
              turn,
              agent,
              session,
              handedFrom,
              handedTo,
              null,
              now,
              null,
              null);
          db.execute(CLAIM_HAND_AGENT_SQL, handedTo, threadId, agent);
          db.execute(CLAIM_HAND_SQL, handedTo, threadId, agent);
          announceThreadChanged(db, streamLog, threadId, now, true);
          return Optional.of(
              new Claimed(threadId, turn, agent, session, handedFrom, handedTo, now, handed));
        });
  }

  /**
   * Atomically claims a proactive turn driven by wake {@code wakeId} without requiring any new
   * human text message ({@code handed_from = handed_to = agent_handed}) and without writing any
   * synthetic human message or {@code chat_items} row, recording optional explicit {@code
   * billingSource} ({@code "subscription"} or {@code "api_key"}). Enforces the same
   * single-open-turn-per-thread, open-session, and {@link MessagingAccess#OWNER_ACTS} invariants as
   * {@link #claim}.
   */
  public Optional<Claimed> claimProactive(
      String threadId, String agent, String session, String wakeId, String billingSource) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    Strings.requireNonBlank(session, "Session");
    Strings.requireNonBlank(wakeId, "Wake id");
    return db.transaction(
        () -> {
          var state = readClaimState(threadId, session, agent);
          if (state == null || state.hasOpenTurn() || !state.conversation() || !state.ownerActs()) {
            return Optional.empty();
          }
          var turn = state.maxTurn() + 1L;
          var handed = state.agentHanded();
          var now = DateTimeUtils.now();
          db.execute(
              INSERT_TURN_SQL,
              threadId,
              turn,
              agent,
              session,
              handed,
              handed,
              null,
              now,
              wakeId,
              billingSource);
          announceThreadChanged(db, streamLog, threadId, now, true);
          return Optional.of(
              new Claimed(threadId, turn, agent, session, handed, handed, now, List.of(), wakeId));
        });
  }

  private ClaimState readClaimState(String threadId, String session, String agent) {
    return db.queryOne(
            CLAIM_THREAD_SQL,
            row ->
                new ClaimState(
                    row.integer(0),
                    row.integer(1) != 0,
                    row.integer(2),
                    row.integer(3) != 0,
                    row.text(4),
                    row.integer(5) != 0),
            threadId,
            session,
            agent)
        .orElse(null);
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
        () -> Boolean.TRUE.equals(unclaimInTx(threadId, turn, DateTimeUtils.now())));
  }

  /** Returns {@code null} when no un-opened turn matched, else whether messages wait again. */
  private Boolean unclaimInTx(String threadId, long turn, Instant at) {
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
      return null;
    }
    var row = claimed.get();
    asks.withdrawAsksOf(threadId, turn, row.handedTo(), row.agent(), at);
    var waitAgain = false;
    if (row.handedTo() > row.handedFrom()) {
      db.execute(
          "UPDATE thread_agents SET handed = ?1"
              + " WHERE thread_id = ?2 AND agent = ?3 AND handed = ?4",
          row.handedFrom(),
          threadId,
          row.agent(),
          row.handedTo());
      waitAgain = db.changes() > 0;
      db.execute(
          "UPDATE threads SET agent_handed = ?1"
              + " WHERE id = ?2 AND agent = ?3 AND agent_handed = ?4",
          row.handedFrom(),
          threadId,
          row.agent(),
          row.handedTo());
    }
    announceThreadChanged(db, streamLog, threadId, at, true);
    return waitAgain;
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
          if (found == null || found.threadId() == null) {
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
          if (found.ended() || found.agentHanded() == null) {
            return Optional.empty();
          }
          var turn = found.maxTurn() + 1L;
          var agent = found.harness();
          var handed = found.agentHanded();
          db.execute(
              INSERT_TURN_SQL,
              found.threadId(),
              turn,
              agent,
              session,
              handed,
              handed,
              item,
              at,
              null,
              null);
          announceThreadChanged(db, streamLog, found.threadId(), at, true);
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
          var open = db.queryOne(CLOSED_LOOKUP_SQL, TurnStore::mapClosingRow, session).orElse(null);
          return open == null
              ? Optional.empty()
              : Optional.of(closeOpenInTx(open, session, item, usage, at, afterCommit));
        });
  }

  /**
   * Closes specifically open turn {@code (threadId, turn)} on {@code session}, optionally fenced by
   * {@code expectedWakeId} when non-null, returning empty if that exact turn is already closed or
   * superseded by a newer turn on the same session.
   */
  public Optional<Closed> closedTurn(
      String threadId,
      long turn,
      String expectedWakeId,
      String session,
      long item,
      Usage usage,
      Instant at) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          if (expectedWakeId != null && !matchesOpenWakeInTx(threadId, turn, expectedWakeId)) {
            return Optional.empty();
          }
          var open =
              db.queryOne(CLOSED_BY_TURN_SQL, TurnStore::mapClosingRow, session, threadId, turn)
                  .orElse(null);
          return open == null
              ? Optional.empty()
              : Optional.of(closeOpenInTx(open, session, item, usage, at, null));
        });
  }

  /**
   * Closes specifically open turn {@code (threadId, turn)} on {@code session} for an in-process
   * runtime (such as Helios) without reading or writing {@code chat_items}: when {@code replyText}
   * is non-blank or {@code steps > 0}, appends the agent's reply and step summary atomically inside
   * the same transaction as closing the turn row.
   */
  public Optional<Closed> closedDirectTurn(
      String threadId,
      long turn,
      String expectedWakeId,
      String session,
      String replyText,
      long steps,
      Usage usage,
      Instant at) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          if (expectedWakeId != null && !matchesOpenWakeInTx(threadId, turn, expectedWakeId)) {
            return Optional.empty();
          }
          var open =
              db.queryOne(CLOSED_BY_TURN_SQL, TurnStore::mapClosingRow, session, threadId, turn)
                  .orElse(null);
          if (open == null) {
            return Optional.empty();
          }
          return Optional.of(closeDirectInTx(open, replyText, Math.max(0L, steps), usage, at));
        });
  }

  /**
   * Releases an open turn in one atomic transaction: deletes it when it never opened ({@code
   * first_item IS NULL}), or abandons it when it had already opened; returns whether a turn row was
   * released.
   */
  public boolean releaseTurn(String threadId, long turn, Instant at) {
    return releaseTurn(threadId, turn, null, at);
  }

  /**
   * Releases open turn {@code (threadId, turn)} only when its {@code wake_id} matches {@code
   * expectedWakeId} (when non-null), preventing a stale worker from releasing a takeover worker's
   * turn even if an unclaimed turn number was reused.
   */
  public boolean releaseTurn(String threadId, long turn, String expectedWakeId, Instant at) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          if (expectedWakeId != null && !matchesOpenWakeInTx(threadId, turn, expectedWakeId)) {
            return false;
          }
          return unclaimInTx(threadId, turn, at) != null || abandonInTx(threadId, turn, at);
        });
  }

  private boolean matchesOpenWakeInTx(String threadId, long turn, String expectedWakeId) {
    return db.queryOne(
            "SELECT 1 FROM thread_turns"
                + " WHERE thread_id = ?1 AND turn = ?2 AND ended_at IS NULL AND wake_id = ?3",
            row -> row.integer(0),
            threadId,
            turn,
            expectedWakeId)
        .isPresent();
  }

  private static ClosingRow mapClosingRow(Sqlite.Row row) {
    return new ClosingRow(
        row.text(0),
        row.integer(1),
        row.text(2),
        row.integer(3),
        row.isNull(4) ? null : row.integer(4),
        row.instant(5),
        row.text(6),
        row.integer(7),
        row.isNull(8) ? null : MessagingAccess.parseParticipants(row.text(8)),
        row.text(9),
        row.text(10),
        row.text(11),
        row.text(12),
        row.text(13),
        row.integer(14) != 0);
  }

  private Closed closeDirectInTx(
      ClosingRow open, String replyText, long steps, Usage usage, Instant at) {
    var audience =
        StreamLog.Audience.thread(open.channelId(), open.threadId(), open.restrictedTo());
    asks.withdrawOpenInTurn(
        open.threadId(),
        open.turn(),
        open.handedTo(),
        audience,
        AskStore.withdrawnSentence(open.sessionHarness()),
        at);
    var silentCheckOnly =
        Strings.isBlank(replyText)
            && steps > 0L
            && open.wakeId() != null
            && RoutineWokeNote.isSilentOnNoopWakeInTx(db, open.wakeId());
    var effectiveSteps = silentCheckOnly ? 0L : steps;
    var wroteVisible = !Strings.isBlank(replyText) || effectiveSteps > 0L;
    var baseSeq = open.lastSeq();
    if (wroteVisible
        && RoutineWokeNote.ensureInTx(
            db, streamLog, open.threadId(), open.agent(), open.wakeId(), at)) {
      baseSeq += 1L;
    }
    TurnItems.writeClosedDirect(
        db,
        streamLog,
        audience,
        open.threadId(),
        open.turn(),
        open.agent(),
        baseSeq,
        open.since(),
        replyText,
        effectiveSteps,
        usage,
        open.billingSource(),
        at);
    var titleUpdated =
        open.autoTitle()
            && !Strings.isBlank(replyText)
            && ThreadRename.autoTitleInTx(db, open.threadId(), replyText);
    db.execute(
        "UPDATE thread_turns SET first_item = COALESCE(first_item, 0), last_item = 0,"
            + " ended_at = ?1, steps = ?2, tokens_in = ?3, tokens_out = ?4,"
            + " cost_usd = ?5, duration_ms = ?6"
            + " WHERE thread_id = ?7 AND turn = ?8 AND ended_at IS NULL",
        at,
        steps,
        usage == null ? null : usage.tokensIn(),
        usage == null ? null : usage.tokensOut(),
        usage == null ? null : usage.costUsd(),
        usage == null ? null : usage.durationMs(),
        open.threadId(),
        open.turn());
    announceThreadChanged(db, streamLog, open.threadId(), at, true);
    if (titleUpdated) {
      ThreadRename.refreshInboxForTitleInTx(db, streamLog, open.threadId(), at);
    }
    return new Closed(open.threadId(), open.turn(), wroteVisible);
  }

  private Closed closeOpenInTx(
      ClosingRow open,
      String session,
      long item,
      Usage usage,
      Instant at,
      Consumer<Closed> afterCommit) {
    var audience =
        StreamLog.Audience.thread(open.channelId(), open.threadId(), open.restrictedTo());
    asks.withdrawOpenInTurn(
        open.threadId(),
        open.turn(),
        open.handedTo(),
        audience,
        AskStore.withdrawnSentence(open.sessionHarness()),
        at);
    var from = open.firstItem() != null ? open.firstItem() : item;
    var folded =
        TurnItems.fold(
            chats.items(),
            session,
            from,
            item,
            open.sessionHarness(),
            open.ownerName(),
            open.ownerId());
    var silentCheckOnly =
        Strings.isBlank(folded.text())
            && folded.notes().isEmpty()
            && folded.steps() > 0
            && open.wakeId() != null
            && RoutineWokeNote.isSilentOnNoopWakeInTx(db, open.wakeId());
    var effectiveFolded =
        silentCheckOnly ? new TurnItems.Folded("", false, 0L, List.of(), false) : folded;
    var wroteVisible =
        !Strings.isBlank(effectiveFolded.text())
            || effectiveFolded.steps() > 0
            || !effectiveFolded.notes().isEmpty();
    var baseSeq = open.lastSeq();
    if (wroteVisible
        && RoutineWokeNote.ensureInTx(
            db, streamLog, open.threadId(), open.agent(), open.wakeId(), at)) {
      baseSeq += 1L;
    }
    TurnItems.writeClosed(
        db,
        streamLog,
        audience,
        open.threadId(),
        open.turn(),
        open.agent(),
        baseSeq,
        open.since(),
        effectiveFolded,
        usage,
        open.billingSource(),
        at);
    var titleUpdated =
        open.autoTitle()
            && !Strings.isBlank(effectiveFolded.text())
            && ThreadRename.autoTitleInTx(db, open.threadId(), effectiveFolded.text());
    if (folded.signedOut()) {
      AgentAuthStore.recordSignedOutInTx(db, streamLog, open.ownerId(), open.sessionHarness(), at);
    }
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
    announceThreadChanged(db, streamLog, open.threadId(), at, true);
    if (titleUpdated) {
      ThreadRename.refreshInboxForTitleInTx(db, streamLog, open.threadId(), at);
    }
    var result = new Closed(open.threadId(), open.turn(), wroteVisible, folded.signedOut());
    if (afterCommit != null) {
      db.afterCommit(() -> afterCommit.accept(result));
    }
    return result;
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
    db.transaction(() -> abandonInTx(threadId, turn, at));
  }

  private boolean abandonInTx(String threadId, long turn, Instant at) {
    var agent =
        db.queryOne(
                "SELECT agent FROM thread_turns"
                    + " WHERE thread_id = ?1 AND turn = ?2"
                    + " AND ended_at IS NULL AND first_item IS NOT NULL",
                row -> row.text(0),
                threadId,
                turn)
            .orElse(null);
    if (agent == null) {
      return false;
    }
    asks.withdrawOpen(threadId, turn, AskStore.withdrawnSentence(agent), at);
    db.execute(
        "UPDATE thread_turns SET ended_at = ?1, steps = 0"
            + " WHERE thread_id = ?2 AND turn = ?3"
            + " AND ended_at IS NULL AND first_item IS NOT NULL",
        at,
        threadId,
        turn);
    announceThreadChanged(db, streamLog, threadId, at, true);
    return true;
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
   * The messages of thread {@code threadId} in {@code (after, upTo]} handed to {@code agent} now,
   * oldest first, within a turn's bounds: includes directing human messages targeting {@code agent}
   * plus prior other agents' text replies for cross-agent context, returning empty when no
   * directing human message triggers {@code agent}.
   */
  private List<WaitingMessage> handed(
      String threadId, String agent, String activeAgent, long after, long upTo) {
    return TurnRouting.filterHanded(
        db,
        access,
        queryCandidates(db, threadId, after, upTo),
        threadId,
        agent,
        activeAgent,
        after);
  }

  static List<TurnRouting.Candidate> queryCandidates(
      Sqlite db, String threadId, long after, long upTo) {
    return db.query(
        WAITING_MESSAGES_SQL,
        row ->
            new TurnRouting.Candidate(
                row.integer(0),
                row.text(1),
                row.text(2),
                row.text(3),
                row.text(4),
                row.isNull(5) ? null : row.integer(5),
                Mentions.decode(row.text(6)),
                Mentions.decode(row.text(7)),
                row.instant(8),
                MessageRefs.decode(row.text(9))),
        threadId,
        after,
        upTo,
        MessagingLimits.TURN_WAITING_MAX);
  }

  /**
   * The one shared {@code thread.changed} of what an agent's work leaves on its thread: its open
   * turn and its open ask, both read with the thread as it now stands. A turn opening or closing
   * sends it, and so does an ask opening, answered or withdrawn while its turn goes on; an ask
   * withdrawn as its turn ends is told by the turn's own.
   */
  static void announceThreadChanged(Sqlite db, StreamLog streamLog, String threadId, Instant at) {
    announceThreadChanged(db, streamLog, threadId, at, false);
  }

  static void announceThreadChanged(
      Sqlite db, StreamLog streamLog, String threadId, Instant at, boolean notifyParent) {
    var access = new MessagingAccess(db);
    db.queryOne(MessagingAccess.THREAD_SHARED_SQL, ThreadStore::mapThread, threadId)
        .ifPresent(
            updated -> {
              ThreadQueue.announceThreadChangedWithQueue(db, streamLog, access, updated, at);
              if (notifyParent) {
                if (updated.parentThreadId() != null) {
                  ThreadHierarchy.announceParentForChildInTx(db, streamLog, access, updated, at);
                }
                CountsChanged.announceForTurnChange(db, streamLog, threadId, at);
              }
            });
  }
}
