/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harnesses;
import java.time.Instant;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Storage and stream log writes for agent asks in threads ({@code ask} and {@code answer} messages,
 * {@code message.changed} updates on answer or withdrawal). Range reads over a turn's asks bound
 * the primary-key walk strictly above {@code thread_turns.handed_to}, so history before the turn is
 * never scanned.
 */
public final class AskStore {

  /** One ask message as read for the answer route, with its turn's chat session and owner name. */
  public record Ask(
      MessageId id,
      String threadId,
      long seq,
      String session,
      String requestId,
      String to,
      String ownerName,
      boolean answered,
      String withdrawn) {}

  private record OpenTurn(
      String threadId,
      long turn,
      String agent,
      long handedTo,
      String ownerId,
      String channelId,
      long lastSeq,
      List<String> restrictedTo,
      String openAskTo,
      String taskNeeds,
      String wakeId) {}

  private record TurnScope(long handedTo, String channelId, List<String> restrictedTo) {}

  private record AskRow(String detail, String session, String ownerName) {}

  private record AskMessageRow(
      ThreadMessages.Message message, String ownerName, String openAskTo, String taskNeeds) {}

  private record ThreadAskNeeds(String openAskTo, String taskNeeds) {}

  static final String OPEN_TURN_BY_SESSION_SQL =
      """
      SELECT u.thread_id, u.turn, u.agent, u.handed_to, t.owner_id, t.channel_id, t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END,
             t.open_ask_to,
             (SELECT k.needs FROM thread_tasks k WHERE k.thread_id = t.id),
             u.wake_id
      FROM thread_turns u
      JOIN threads t ON t.id = u.thread_id
      WHERE u.session = ?1 AND u.ended_at IS NULL""";

  static final String FIND_OPEN_ASK_BY_REQUEST_SQL =
      """
      SELECT m.thread_id, m.seq, m.author_id, m.kind, m.text, m.client_id, m.reply_when, m.at,
             m.mentions, m.turn, m.steps, m.seconds, m.detail, m.event, m.directed, m.refs_json
      FROM messages m
      WHERE m.thread_id = ?1
        AND m.seq > ?2
        AND m.turn = ?3
        AND json_extract(m.detail, '$.ask.request_id') = ?4
        AND %s
      ORDER BY m.seq ASC"""
          .formatted(AskDetail.open("m"));

  static final String OPEN_ASKS_OF_TURN_SQL =
      """
      SELECT m.thread_id, m.seq, m.author_id, m.kind, m.text, m.client_id, m.reply_when, m.at,
             m.mentions, m.turn, m.steps, m.seconds, m.detail, m.event, m.directed, m.refs_json
      FROM messages m
      WHERE m.thread_id = ?1
        AND m.seq > ?2
        AND m.turn = ?3
        AND %s
      ORDER BY m.seq ASC"""
          .formatted(AskDetail.open("m"));

  static final String TURN_SCOPE_SQL =
      """
      SELECT u.handed_to, t.channel_id,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END
      FROM thread_turns u
      JOIN threads t ON t.id = u.thread_id
      WHERE u.thread_id = ?1 AND u.turn = ?2""";

  static final String ASK_LOOKUP_SQL =
      """
      SELECT m.detail, u.session,
             COALESCE(NULLIF(f.display_name, ''), f.handle, om.name, t.owner_id)
      FROM messages m
      JOIN threads t ON t.id = m.thread_id
      LEFT JOIN thread_turns u ON u.thread_id = m.thread_id AND u.turn = m.turn
      LEFT JOIN fdes f ON f.id = t.owner_id
      LEFT JOIN channel_members om
        ON om.channel_id = t.channel_id AND om.member_id = t.owner_id
      WHERE m.thread_id = ?1 AND m.seq = ?2 AND m.kind = 'ask'""";

  static final String ASK_FOR_ANSWER_SQL =
      """
      SELECT m.thread_id, m.seq, m.author_id, m.kind, m.text, m.client_id, m.reply_when,
             m.at, m.mentions, m.turn, m.steps, m.seconds, m.detail, m.event, m.directed,
             m.refs_json,
             COALESCE(NULLIF(f.display_name, ''), f.handle, om.name, t.owner_id),
             t.open_ask_to,
             (SELECT k.needs FROM thread_tasks k WHERE k.thread_id = t.id)
      FROM messages m
      JOIN threads t ON t.id = m.thread_id
      LEFT JOIN fdes f ON f.id = t.owner_id
      LEFT JOIN channel_members om
        ON om.channel_id = t.channel_id AND om.member_id = t.owner_id
      WHERE m.thread_id = ?1 AND m.seq = ?2 AND m.kind = 'ask'""";

  private static final String OPEN_ASK_TO_SQL =
      """
      SELECT json_extract(o.detail, '$.ask.to')
      FROM messages o
      LEFT JOIN thread_turns u
        ON u.thread_id = o.thread_id AND u.turn = o.turn AND u.ended_at IS NULL
      WHERE o.thread_id = ?1
        AND %s
        AND ((u.turn IS NOT NULL AND o.seq > u.handed_to)
             OR json_extract(o.detail, '$.ask.request_id') LIKE 'approval-%%'
             OR json_extract(o.detail, '$.ask.request_id') LIKE 'ask-%%')
      ORDER BY o.seq ASC
      LIMIT 1"""
          .formatted(AskDetail.open("o"));

  private static final String UPDATE_OPEN_ASK_TO_SQL =
      "UPDATE threads SET open_ask_to = ?1 WHERE id = ?2";

  private static final String THREAD_ASK_NEEDS_SQL =
      "SELECT t.open_ask_to, k.needs FROM threads t"
          + " LEFT JOIN thread_tasks k ON k.thread_id = t.id WHERE t.id = ?1";

  private static final String NOTE_SCOPE_SQL =
      """
      SELECT t.channel_id,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END
      FROM threads t
      WHERE t.id = ?1""";

  static final String UPDATE_DETAIL_SQL =
      "UPDATE messages SET detail = ?1 WHERE thread_id = ?2 AND seq = ?3";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public AskStore(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
  }

  /**
   * The exact sentence carried in {@code ask.withdrawn} and in the 409 refusal after withdrawal.
   */
  public static String withdrawnSentence(String agent) {
    return Harnesses.displayName(agent) + " no longer waits for this answer.";
  }

  /** Every thread chat session mapped to its logical agent id, loaded once at tap start. */
  public Map<String, String> threadSessionAgents() {
    return db.read(
        () -> {
          var map = new LinkedHashMap<String, String>();
          for (var entry :
              db.query(
                  "SELECT id, COALESCE(owner_agent, harness) FROM chat_sessions"
                      + " WHERE thread_id IS NOT NULL ORDER BY id",
                  row -> Map.entry(row.text(0), row.text(1)))) {
            map.put(entry.getKey(), entry.getValue());
          }
          return Map.copyOf(map);
        });
  }

  /** Logical agent id of chat session {@code session}, or empty when the session does not exist. */
  public Optional<String> sessionAgent(String session) {
    Objects.requireNonNull(session, "session");
    return db.read(
        () ->
            db.queryOne(
                "SELECT COALESCE(owner_agent, harness) FROM chat_sessions WHERE id = ?1",
                row -> row.text(0),
                session));
  }

  /** Thread id of {@code session}'s open turn, or empty when no turn is open for it. */
  public Optional<String> openTurnThreadId(String session) {
    Objects.requireNonNull(session, "session");
    return db.read(
        () ->
            db.queryOne(
                "SELECT thread_id FROM thread_turns WHERE session = ?1 AND ended_at IS NULL",
                row -> row.text(0),
                session));
  }

  /**
   * Records one {@code ask} message for {@code session}'s open turn through {@link
   * MessageWrite#into}, then the thread's {@code thread.changed} with its open ask; writes nothing
   * and returns empty when {@code session} has no open turn.
   */
  public Optional<ThreadMessages.Message> asked(
      String session,
      String requestId,
      String question,
      List<String> options,
      Map<String, Object> requestFields,
      Instant at) {
    return asked(session, requestId, question, options, requestFields, null, at);
  }

  /**
   * Records one {@code ask} message for {@code session}'s open turn with optional structured {@code
   * approval} payload (K3a) mirrored onto {@code ask.approval} and {@code inbox_items.detail}.
   */
  public Optional<ThreadMessages.Message> asked(
      String session,
      String requestId,
      String question,
      List<String> options,
      Map<String, Object> requestFields,
      Map<String, Object> approval,
      Instant at) {
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(requestId, "requestId");
    Objects.requireNonNull(question, "question");
    Objects.requireNonNull(options, "options");
    Objects.requireNonNull(requestFields, "requestFields");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          var open = findOpenTurn(session);
          if (open == null) {
            return Optional.empty();
          }
          var audience =
              StreamLog.Audience.thread(open.channelId(), open.threadId(), open.restrictedTo());
          var beforeNeedsYou =
              open.openAskTo() == null
                  ? ChannelNeedsYou.snapshot(
                      db, open.channelId(), Arrays.asList(open.ownerId(), open.taskNeeds()))
                  : Map.<String, Boolean>of();
          withdrawAsked(open, requestId, audience, at);
          var flippedViewers = CountsChanged.readViewersOfRootThread(db, open.threadId(), "");
          var wokeWritten =
              RoutineWokeNote.ensureInTx(
                  db, streamLog, open.threadId(), open.agent(), open.wakeId(), at);
          var nextSeq = open.lastSeq() + (wokeWritten ? 2L : 1L);
          var detail =
              AskDetail.askJson(
                  open.ownerId(), requestId, question, options, requestFields, approval);
          var message =
              new ThreadMessages.Message(
                  new MessageId(open.threadId(), nextSeq),
                  Ids.newId().toString(),
                  open.threadId(),
                  nextSeq,
                  open.agent(),
                  at,
                  ThreadMessages.MessageKind.ASK,
                  null,
                  List.of(),
                  null,
                  open.turn(),
                  null,
                  null,
                  detail,
                  0L);
          var written = MessageWrite.into(db, streamLog, audience, message, List.of(), false, "");
          if (open.openAskTo() == null) {
            db.execute(UPDATE_OPEN_ASK_TO_SQL, open.ownerId(), open.threadId());
          }
          TurnStore.announceThreadChanged(db, streamLog, open.threadId(), at);
          InboxItems.asked(
              db,
              streamLog,
              written,
              open.channelId(),
              open.ownerId(),
              question,
              options,
              ApprovalDetail.approvalInboxDetailJson(approval));
          if (!beforeNeedsYou.isEmpty()) {
            ChannelNeedsYou.announceFlips(db, streamLog, open.channelId(), beforeNeedsYou, at);
          }
          if (!flippedViewers.isEmpty()) {
            CountsChanged.announceForPeople(db, streamLog, flippedViewers, at);
          }
          return Optional.of(written);
        });
  }

  /**
   * Withdraws every open ask of {@code session}'s open turn that the harness asked as {@code
   * requestId}, one shared {@code message.changed} each and then, when there was one, the thread's
   * {@code thread.changed}; returns how many. A harness may ask again under an id it still has
   * open: the chat then holds only the later request, so every ask of that id goes together.
   */
  public int withdrawn(String session, String requestId, String words, Instant at) {
    Objects.requireNonNull(session, "session");
    Objects.requireNonNull(requestId, "requestId");
    Strings.requireNonBlank(words, "Withdrawn words");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          var open = findOpenTurn(session);
          if (open == null) {
            return 0;
          }
          var audience =
              StreamLog.Audience.thread(open.channelId(), open.threadId(), open.restrictedTo());
          var asked =
              db.query(
                  FIND_OPEN_ASK_BY_REQUEST_SQL,
                  ThreadMessages::mapMessage,
                  open.threadId(),
                  open.handedTo(),
                  open.turn(),
                  requestId);
          var beforeNeedsYou =
              !asked.isEmpty() && open.openAskTo() != null
                  ? ChannelNeedsYou.snapshot(
                      db, open.channelId(), Arrays.asList(open.openAskTo(), open.taskNeeds()))
                  : Map.<String, Boolean>of();
          asked.forEach(ask -> withdrawOne(ask, audience, words, at));
          if (!asked.isEmpty()) {
            syncOpenAskTo(open.threadId(), open.openAskTo());
            TurnStore.announceThreadChanged(db, streamLog, open.threadId(), at);
            if (!beforeNeedsYou.isEmpty()) {
              ChannelNeedsYou.announceFlips(db, streamLog, open.channelId(), beforeNeedsYou, at);
            }
          }
          return asked.size();
        });
  }

  /**
   * An ask the harness asks again under an id it still has open is no longer the one its answer
   * would reach: the chat holds the later request alone, so the earlier ask is withdrawn before the
   * new one is written, and an answer to it can never allow another call.
   */
  private void withdrawAsked(
      OpenTurn open, String requestId, StreamLog.Audience audience, Instant at) {
    db.query(
            FIND_OPEN_ASK_BY_REQUEST_SQL,
            ThreadMessages::mapMessage,
            open.threadId(),
            open.handedTo(),
            open.turn(),
            requestId)
        .forEach(ask -> withdrawOne(ask, audience, withdrawnSentence(open.agent()), at));
  }

  /**
   * Withdraws every open ask of {@code (threadId, turn)}, appending one shared {@code
   * message.changed} each; the turn's end that asks it tells the thread. Returns how many asks were
   * withdrawn.
   */
  public int withdrawOpen(String threadId, long turn, String words, Instant at) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    Strings.requireNonBlank(words, "Withdrawn words");
    Objects.requireNonNull(at, "at");
    return db.transaction(
        () -> {
          var scope =
              db.queryOne(
                      TURN_SCOPE_SQL,
                      row ->
                          new TurnScope(
                              row.integer(0),
                              row.text(1),
                              row.isNull(2)
                                  ? null
                                  : MessagingAccess.parseParticipants(row.text(2))),
                      threadId,
                      turn)
                  .orElse(null);
          if (scope == null) {
            return 0;
          }
          var audience =
              StreamLog.Audience.thread(scope.channelId(), threadId, scope.restrictedTo());
          return withdrawOpenInTurn(threadId, turn, scope.handedTo(), audience, words, at);
        });
  }

  /**
   * Withdraws the asks of a turn that is being undone ({@code TurnStore.unclaim}): its row is gone
   * by now, so the thread is read for whom to tell.
   */
  int withdrawAsksOf(String threadId, long turn, long handedTo, String agent, Instant at) {
    return db.queryOne(
            NOTE_SCOPE_SQL,
            row ->
                StreamLog.Audience.thread(
                    row.text(0),
                    threadId,
                    row.isNull(1) ? null : MessagingAccess.parseParticipants(row.text(1))),
            threadId)
        .map(
            audience ->
                withdrawOpenInTurn(
                    threadId, turn, handedTo, audience, withdrawnSentence(agent), at))
        .orElse(0);
  }

  /** Request-id prefix for durable company-action approval asks that outlive a suspended turn. */
  public static final String COMPANY_APPROVAL_PREFIX = "approval-";

  /** Request-id prefix for durable company-action human question asks that outlive a turn. */
  public static final String COMPANY_ASK_PREFIX = "ask-";

  /** Returns whether {@code requestId} belongs to a durable company-action ask or approval. */
  public static boolean isCompanyAsk(String requestId) {
    return requestId != null
        && (requestId.startsWith(COMPANY_APPROVAL_PREFIX)
            || requestId.startsWith(COMPANY_ASK_PREFIX));
  }

  /**
   * Extracts the embedded canonical single-use approval key from a company approval {@code
   * requestId} of the form {@code approval-<approvalKey>@<uuid>}, or {@code null} otherwise.
   */
  public static String approvalKeyOf(String requestId) {
    if (requestId == null || !requestId.startsWith(COMPANY_APPROVAL_PREFIX)) {
      return null;
    }
    var sep = requestId.indexOf('@', COMPANY_APPROVAL_PREFIX.length());
    if (sep <= COMPANY_APPROVAL_PREFIX.length()) {
      return null;
    }
    return requestId.substring(COMPANY_APPROVAL_PREFIX.length(), sep);
  }

  int withdrawOpenInTurn(
      String threadId,
      long turn,
      long handedTo,
      StreamLog.Audience audience,
      String words,
      Instant at) {
    var openAsks =
        db.query(OPEN_ASKS_OF_TURN_SQL, ThreadMessages::mapMessage, threadId, handedTo, turn);
    var toWithdraw =
        openAsks.stream()
            .filter(ask -> !isCompanyAsk(AskDetail.parseAsk(ask.detail()).requestId()))
            .toList();
    if (toWithdraw.isEmpty()) {
      return 0;
    }
    var state =
        db.queryOne(THREAD_ASK_NEEDS_SQL, r -> new ThreadAskNeeds(r.text(0), r.text(1)), threadId)
            .orElse(new ThreadAskNeeds(null, null));
    var beforeNeedsYou =
        state.openAskTo() != null
            ? ChannelNeedsYou.snapshot(
                db, audience.channelId(), Arrays.asList(state.openAskTo(), state.taskNeeds()))
            : Map.<String, Boolean>of();
    for (var ask : toWithdraw) {
      withdrawOne(ask, audience, words, at);
    }
    if (toWithdraw.size() == openAsks.size()) {
      db.execute(UPDATE_OPEN_ASK_TO_SQL, null, threadId);
    } else {
      syncOpenAskTo(threadId, state.openAskTo());
    }
    if (!beforeNeedsYou.isEmpty()) {
      ChannelNeedsYou.announceFlips(db, streamLog, audience.channelId(), beforeNeedsYou, at);
    }
    return toWithdraw.size();
  }

  /**
   * Reads the ask at {@code (threadId, seq)} as {@code personId} may see it in one read snapshot.
   * Throws {@link MessagingNotFoundException} when the thread is invisible or the message is absent
   * or not an {@code ask}.
   */
  public Ask ask(String personId, String threadId, long seq) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(seq, "Message seq");
    return db.read(
        () -> {
          access.requireThreadAccess(personId, threadId);
          var row =
              db.queryOne(
                      ASK_LOOKUP_SQL,
                      r -> new AskRow(r.text(0), r.text(1), r.text(2)),
                      threadId,
                      seq)
                  .orElseThrow(MessagingNotFoundException::ask);
          var parsed = AskDetail.parseAsk(row.detail());
          return new Ask(
              new MessageId(threadId, seq),
              threadId,
              seq,
              row.session(),
              parsed.requestId(),
              parsed.to(),
              row.ownerName(),
              parsed.answered(),
              parsed.withdrawn());
        });
  }

  /**
   * Checks whether {@code personId} already used {@code clientId} in {@code threadId}: returns the
   * prior {@code answer} message with {@code created = false} and current {@code Seq} when the
   * target ask and reply match, throws {@link MessagingConflictException} when used for another
   * message or body, and returns empty when {@code clientId} has not been used.
   */
  public Optional<Created<ThreadMessages.Message>> priorAnswer(
      String personId, String threadId, long askSeq, String clientId, ChatWire.Reply reply) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(askSeq, "Ask seq");
    MessagingLimits.requireClientId(clientId);
    Objects.requireNonNull(reply, "reply");
    var expectedDetail = AskDetail.answerJson(new MessageId(threadId, askSeq), reply);
    return db.read(() -> checkExistingClientId(personId, threadId, clientId, expectedDetail));
  }

  /**
   * Records {@code personId}'s answer to the ask at {@code (threadId, askSeq)} in one write
   * transaction: writes the {@code answer} message through {@link MessageWrite#into}, advances the
   * person's read state via {@link MessageWrite#markReadByAuthor}, sets {@code detail.ask.answered}
   * on the ask and appends one shared {@code message.changed} after the {@code message.added}, then
   * the thread's {@code thread.changed}.
   */
  public Created<ThreadMessages.Message> answered(
      String personId,
      String threadId,
      long askSeq,
      String clientId,
      ChatWire.Reply reply,
      Instant at) {
    return answered(personId, threadId, askSeq, clientId, reply, at, null);
  }

  /**
   * Records {@code personId}'s answer to {@code (threadId, askSeq)} and, when newly created, runs
   * optional {@code onCreatedInTx} atomically inside the same SQLite write transaction.
   */
  public Created<ThreadMessages.Message> answered(
      String personId,
      String threadId,
      long askSeq,
      String clientId,
      ChatWire.Reply reply,
      Instant at,
      Runnable onCreatedInTx) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(askSeq, "Ask seq");
    MessagingLimits.requireClientId(clientId);
    Objects.requireNonNull(reply, "reply");
    Objects.requireNonNull(at, "at");
    var askId = new MessageId(threadId, askSeq);
    var answerDetail = AskDetail.answerJson(askId, reply);
    return db.transaction(
        () -> {
          var threadAccess = access.requireThreadAccess(personId, threadId);
          var existing = checkExistingClientId(personId, threadId, clientId, answerDetail);
          if (existing.isPresent()) {
            return existing.get();
          }
          var row =
              db.queryOne(
                      ASK_FOR_ANSWER_SQL,
                      r ->
                          new AskMessageRow(
                              ThreadMessages.mapMessage(r), r.text(16), r.text(17), r.text(18)),
                      threadId,
                      askSeq)
                  .orElseThrow(MessagingNotFoundException::ask);
          var parsed = AskDetail.parseAsk(row.message().detail());
          if (!personId.equals(parsed.to())) {
            throw new MessagingRefusedException("Only " + row.ownerName() + " answers this.");
          }
          if (parsed.answered()) {
            throw new MessagingConflictException(row.ownerName() + " answered this already.");
          }
          if (parsed.withdrawn() != null) {
            throw new MessagingConflictException(parsed.withdrawn());
          }
          var nextSeq = threadAccess.lastSeq() + 1L;
          var answerId = new MessageId(threadId, nextSeq);
          var answerMessage =
              new ThreadMessages.Message(
                  answerId,
                  clientId,
                  threadId,
                  nextSeq,
                  personId,
                  at,
                  ThreadMessages.MessageKind.ANSWER,
                  null,
                  List.of(),
                  null,
                  null,
                  null,
                  null,
                  answerDetail,
                  0L);
          var audience =
              StreamLog.Audience.thread(
                  threadAccess.channelId(), threadId, threadAccess.restrictedTo());
          var beforeNeedsYou =
              row.openAskTo() != null
                  ? ChannelNeedsYou.snapshot(
                      db, threadAccess.channelId(), Arrays.asList(row.openAskTo(), row.taskNeeds()))
                  : Map.<String, Boolean>of();
          var flippedViewers = CountsChanged.readViewersOfRootThread(db, threadId, personId);
          var written =
              MessageWrite.into(db, streamLog, audience, answerMessage, List.of(), false, personId);
          MessageWrite.markReadByAuthor(db, streamLog, threadAccess.channelId(), written);
          var updatedDetail =
              AskDetail.withAnswered(row.message().detail(), personId, reply, answerId);
          db.execute(UPDATE_DETAIL_SQL, updatedDetail, threadId, askSeq);
          syncOpenAskTo(threadId, row.openAskTo());
          var updatedAsk = AskDetail.withDetail(row.message(), updatedDetail);
          streamLog.append(
              audience,
              StreamLog.EventType.MESSAGE_CHANGED,
              MessagingObjects.messageObject(updatedAsk),
              at);
          TurnStore.announceThreadChanged(db, streamLog, threadId, at);
          if (threadAccess.unread()) {
            MessageWrite.tellAuthorsDevicesTheyRead(access, streamLog, personId, threadId, at);
          }
          InboxItems.askClosed(db, streamLog, personId, threadId, askSeq, at);
          if (!beforeNeedsYou.isEmpty()) {
            ChannelNeedsYou.announceFlips(
                db, streamLog, threadAccess.channelId(), beforeNeedsYou, at);
          }
          if (threadAccess.root() && threadAccess.unread()) {
            CountsChanged.announceForPerson(db, streamLog, personId, at);
          }
          if (!flippedViewers.isEmpty()) {
            CountsChanged.announceForPeople(db, streamLog, flippedViewers, at);
          }
          if (onCreatedInTx != null) {
            onCreatedInTx.run();
          }
          return new Created<>(written, true, streamLog.position());
        });
  }

  private Optional<Created<ThreadMessages.Message>> checkExistingClientId(
      String personId, String threadId, String clientId, String expectedDetail) {
    var existing =
        db.queryOne(
            ThreadMessages.FIND_MESSAGE_BY_CLIENT_ID_SQL,
            ThreadMessages::mapMessage,
            threadId,
            personId,
            clientId);
    if (existing.isEmpty()) {
      return Optional.empty();
    }
    var prior = existing.get();
    if (prior.kind() == ThreadMessages.MessageKind.ANSWER
        && Objects.equals(prior.detail(), expectedDetail)) {
      return Optional.of(new Created<>(prior, false, streamLog.position()));
    }
    throw new MessagingConflictException(
        "Client id '" + clientId + "' was already used for another message.");
  }

  private void syncOpenAskTo(String threadId, String previous) {
    var next = db.queryOne(OPEN_ASK_TO_SQL, r -> r.text(0), threadId).orElse(null);
    if (!Objects.equals(previous, next)) {
      db.execute(UPDATE_OPEN_ASK_TO_SQL, next, threadId);
    }
  }

  private OpenTurn findOpenTurn(String session) {
    return db.queryOne(
            OPEN_TURN_BY_SESSION_SQL,
            row ->
                new OpenTurn(
                    row.text(0),
                    row.integer(1),
                    row.text(2),
                    row.integer(3),
                    row.text(4),
                    row.text(5),
                    row.integer(6),
                    row.isNull(7) ? null : MessagingAccess.parseParticipants(row.text(7)),
                    row.text(8),
                    row.text(9),
                    row.text(10)),
            session)
        .orElse(null);
  }

  private ThreadMessages.Message withdrawOne(
      ThreadMessages.Message ask, StreamLog.Audience audience, String words, Instant at) {
    var updatedDetail = AskDetail.withWithdrawn(ask.detail(), words);
    db.execute(UPDATE_DETAIL_SQL, updatedDetail, ask.threadId(), ask.seq());
    var updated = AskDetail.withDetail(ask, updatedDetail);
    streamLog.append(
        audience, StreamLog.EventType.MESSAGE_CHANGED, MessagingObjects.messageObject(updated), at);
    InboxItems.askClosed(
        db, streamLog, AskDetail.parseAsk(ask.detail()).to(), ask.threadId(), ask.seq(), at);
    return updated;
  }
}
