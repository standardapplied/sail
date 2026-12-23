/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * A thread's messages over SQLite: a page of them as their reader sees the thread, a person's post,
 * and what Sail itself says in a thread outside any turn. Every write runs in one {@code BEGIN
 * IMMEDIATE} transaction and goes through {@link MessageWrite#into}, as an agent's turn ({@link
 * TurnStore}) and an ask ({@link AskStore}) do.
 */
public final class ThreadMessages {

  public enum MessageKind {
    TEXT("text"),
    STEPS("steps"),
    ASK("ask"),
    ANSWER("answer"),
    NOTE("note");

    private final String wire;

    MessageKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<MessageKind> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  public enum ReplyWhen {
    NOW("now"),
    AFTER_THIS_STEP("after_this_step");

    private final String wire;

    ReplyWhen(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<ReplyWhen> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  /**
   * A page of a thread's messages and how far its reader has read the thread as of the page's own
   * snapshot: the {@code lastReadSeq} the thread itself answers there, the channel's read counted
   * in.
   */
  public record MessagePage(List<Message> messages, long lastReadSeq) {
    public MessagePage {
      messages = List.copyOf(messages);
    }
  }

  public record Message(
      MessageId id,
      String clientId,
      String threadId,
      long seq,
      String authorId,
      Instant at,
      MessageKind kind,
      String text,
      List<String> mentions,
      ReplyWhen replyWhen,
      Long turn,
      Long steps,
      Long seconds,
      String detail,
      long event,
      Boolean directed,
      List<MessageRefs.Ref> refs) {

    public Message {
      mentions = mentions == null ? List.of() : List.copyOf(mentions);
      refs = refs == null ? List.of() : List.copyOf(refs);
    }

    public Message(
        MessageId id,
        String clientId,
        String threadId,
        long seq,
        String authorId,
        Instant at,
        MessageKind kind,
        String text,
        List<String> mentions,
        ReplyWhen replyWhen,
        Long turn,
        Long steps,
        Long seconds,
        String detail,
        long event,
        Boolean directed) {
      this(
          id, clientId, threadId, seq, authorId, at, kind, text, mentions, replyWhen, turn, steps,
          seconds, detail, event, directed, List.of());
    }

    public Message(
        MessageId id,
        String clientId,
        String threadId,
        long seq,
        String authorId,
        Instant at,
        MessageKind kind,
        String text,
        List<String> mentions,
        ReplyWhen replyWhen,
        Long turn,
        Long steps,
        Long seconds,
        String detail,
        long event) {
      this(
          id, clientId, threadId, seq, authorId, at, kind, text, mentions, replyWhen, turn, steps,
          seconds, detail, event, null, List.of());
    }

    /** This message as its own {@code message.added} tells it, at the stream position it took. */
    Message at(long event) {
      return new Message(
          id, clientId, threadId, seq, authorId, at, kind, text, mentions, replyWhen, turn, steps,
          seconds, detail, event, directed, refs);
    }
  }

  private record NoteThread(String channelId, long lastSeq, List<String> restrictedTo) {}

  static final String MESSAGES_FIRST_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, detail, event, directed, refs_json
      FROM messages
      WHERE thread_id = ?1
      ORDER BY seq DESC
      LIMIT ?2""";

  static final String MESSAGES_BEFORE_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, detail, event, directed, refs_json
      FROM messages
      WHERE thread_id = ?1 AND seq < ?2
      ORDER BY seq DESC
      LIMIT ?3""";

  static final String MESSAGES_AFTER_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, detail, event, directed, refs_json
      FROM messages
      WHERE thread_id = ?1 AND seq > ?2
      ORDER BY seq ASC
      LIMIT ?3""";

  static final String MESSAGES_AT_OR_BEFORE_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, detail, event, directed, refs_json
      FROM messages
      WHERE thread_id = ?1 AND seq <= ?2
      ORDER BY seq DESC
      LIMIT ?3""";

  static final String FIND_MESSAGE_BY_CLIENT_ID_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, detail, event, directed, refs_json
      FROM messages
      WHERE thread_id = ?1 AND author_id = ?2 AND client_id = ?3""";

  static final String INSERT_MESSAGE_SQL =
      """
      INSERT INTO messages
          (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event, mentions,
           turn, steps, seconds, detail, target_agents, directed, refs_json)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)""";

  private static final String NOTE_THREAD_SQL =
      """
      SELECT t.channel_id, t.last_seq,
             CASE WHEN t.visibility = 'restricted'
                  THEN COALESCE((SELECT group_concat(p.member_id)
                         FROM thread_participants p
                         WHERE p.thread_id = t.id), '') END
      FROM threads t
      WHERE t.id = ?1""";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public ThreadMessages(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
  }

  public Positioned<MessagePage> messages(
      String personId, String threadId, Long beforeSeq, Integer limit) {
    return messages(personId, threadId, beforeSeq, null, null, limit);
  }

  public Positioned<MessagePage> messages(
      String personId,
      String threadId,
      Long beforeSeq,
      Long afterSeq,
      Long aroundSeq,
      Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    var cursors =
        (beforeSeq != null ? 1 : 0) + (afterSeq != null ? 1 : 0) + (aroundSeq != null ? 1 : 0);
    if (cursors > 1) {
      throw new IllegalArgumentException(
          "Only one of before_seq, after_seq, or around_seq may be specified.");
    }
    if (beforeSeq != null) {
      MessagingLimits.requirePositiveSeq(beforeSeq, "before_seq");
    }
    if (afterSeq != null) {
      MessagingLimits.requirePositiveSeq(afterSeq, "after_seq");
    }
    if (aroundSeq != null) {
      MessagingLimits.requirePositiveSeq(aroundSeq, "around_seq");
    }
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    return db.read(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var position = streamLog.position();
          List<Message> page;
          if (beforeSeq != null) {
            page =
                db.query(
                    MESSAGES_BEFORE_PAGE_SQL,
                    ThreadMessages::mapMessage,
                    threadId,
                    beforeSeq,
                    pageLimit);
          } else if (afterSeq != null) {
            page =
                db.query(
                        MESSAGES_AFTER_PAGE_SQL,
                        ThreadMessages::mapMessage,
                        threadId,
                        afterSeq,
                        pageLimit)
                    .reversed();
          } else if (aroundSeq != null) {
            page = queryAroundInTx(threadId, aroundSeq, pageLimit);
          } else {
            page =
                db.query(MESSAGES_FIRST_PAGE_SQL, ThreadMessages::mapMessage, threadId, pageLimit);
          }
          return new Positioned<>(new MessagePage(page, thread.lastReadSeq()), position);
        });
  }

  private List<Message> queryAroundInTx(String threadId, long aroundSeq, int pageLimit) {
    var beforeWant = (pageLimit + 1) / 2;
    var afterWant = pageLimit - beforeWant;
    var before =
        db.query(
            MESSAGES_AT_OR_BEFORE_PAGE_SQL,
            ThreadMessages::mapMessage,
            threadId,
            aroundSeq,
            beforeWant);
    var after =
        afterWant > 0
            ? db.query(
                MESSAGES_AFTER_PAGE_SQL, ThreadMessages::mapMessage, threadId, aroundSeq, afterWant)
            : List.<Message>of();
    if (before.size() < beforeWant && after.size() == afterWant) {
      var expandAfter = pageLimit - before.size();
      after =
          db.query(
              MESSAGES_AFTER_PAGE_SQL,
              ThreadMessages::mapMessage,
              threadId,
              aroundSeq,
              expandAfter);
    } else if (after.size() < afterWant && before.size() == beforeWant) {
      var expandBefore = pageLimit - after.size();
      before =
          db.query(
              MESSAGES_AT_OR_BEFORE_PAGE_SQL,
              ThreadMessages::mapMessage,
              threadId,
              aroundSeq,
              expandBefore);
    }
    var combined = new ArrayList<Message>(after.size() + before.size());
    combined.addAll(after.reversed());
    combined.addAll(before);
    return combined;
  }

  public Created<Message> postMessage(
      String personId,
      String threadId,
      String clientId,
      String text,
      ReplyWhen when,
      List<String> mentions) {
    return postMessage(personId, threadId, clientId, text, when, mentions, List.of());
  }

  public Created<Message> postMessage(
      String personId,
      String threadId,
      String clientId,
      String text,
      ReplyWhen when,
      List<String> mentions,
      List<MessageRefs.Ref> refs) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClientId(clientId);
    MessagingLimits.requireText(text);
    if (when == null) {
      throw new IllegalArgumentException("Reply when is required.");
    }
    var cleanMentions = Mentions.clean(mentions);
    var cleanRefs = MessageRefs.clean(refs);
    return db.transaction(
        () -> {
          var threadAccess = access.requireThreadAccess(personId, threadId);
          var existing =
              db.queryOne(
                  FIND_MESSAGE_BY_CLIENT_ID_SQL,
                  ThreadMessages::mapMessage,
                  threadId,
                  personId,
                  clientId);
          if (existing.isPresent()) {
            var prior = existing.get();
            if (Objects.equals(prior.text(), text)
                && prior.replyWhen() == when
                && prior.mentions().equals(cleanMentions)
                && prior.refs().equals(cleanRefs)) {
              return new Created<>(prior, false, streamLog.position());
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another message.");
          }
          var mentionedAgents =
              Mentions.resolveAgents(db, personId, threadAccess.channelId(), cleanMentions);
          var hasAgentContext = !mentionedAgents.isEmpty() || !threadAccess.agents().isEmpty();
          var direct = threadAccess.direct();
          var joiningAgents = new ArrayList<String>();
          for (var mentioned : mentionedAgents) {
            if (!threadAccess.agents().contains(mentioned) && direct.wouldDirect(mentioned)) {
              joiningAgents.add(mentioned);
            }
          }
          var participating = new LinkedHashSet<String>(threadAccess.agents());
          participating.addAll(joiningAgents);
          var mentionedParticipating =
              mentionedAgents.stream().filter(participating::contains).toList();
          var directableMentioned =
              mentionedParticipating.stream().filter(direct::wouldDirect).toList();
          List<String> targetAgents;
          if (!mentionedParticipating.isEmpty()) {
            targetAgents = mentionedParticipating;
          } else if (threadAccess.agent() != null) {
            targetAgents = List.of(threadAccess.agent());
          } else {
            targetAgents = List.of();
          }
          var nextSeq = threadAccess.lastSeq() + 1;
          Boolean directed = null;
          if (hasAgentContext) {
            directed =
                !targetAgents.isEmpty()
                    && targetAgents.stream().anyMatch(agent -> direct.handsFor(agent, nextSeq));
          }
          var now = DateTimeUtils.now();
          var draft =
              new Message(
                  new MessageId(threadId, nextSeq),
                  clientId,
                  threadId,
                  nextSeq,
                  personId,
                  now,
                  MessageKind.TEXT,
                  text,
                  cleanMentions,
                  when,
                  null,
                  null,
                  null,
                  null,
                  0L,
                  directed,
                  cleanRefs);
          var audience =
              StreamLog.Audience.thread(
                  threadAccess.channelId(), threadId, threadAccess.restrictedTo());
          var message = MessageWrite.into(db, streamLog, audience, draft, targetAgents);
          MessageWrite.markReadByAuthor(db, streamLog, threadAccess.channelId(), message);
          if (!joiningAgents.isEmpty()) {
            var baseJoinedAt = now.toEpochMilli();
            for (var i = 0; i < joiningAgents.size(); i++) {
              ThreadAgents.insertAgent(
                  db, threadId, joiningAgents.get(i), nextSeq - 1L, baseJoinedAt + i);
            }
          }
          var newActive = directableMentioned.isEmpty() ? null : directableMentioned.getLast();
          var activeChanged = newActive != null && !newActive.equals(threadAccess.agent());
          var openTurn =
              joiningAgents.isEmpty()
                  && !activeChanged
                  && Boolean.TRUE.equals(directed)
                  && threadAccess.turnOpen();
          if (!joiningAgents.isEmpty() || activeChanged || openTurn) {
            if (activeChanged) {
              var newHanded =
                  joiningAgents.contains(newActive)
                      ? nextSeq - 1L
                      : ThreadAgents.handedOf(db, threadId, newActive);
              db.execute(ThreadAgents.SET_AGENT_SQL, newActive, newHanded, threadId);
            }
            var updated = access.requireThread(personId, threadId);
            ThreadQueue.announceThreadChangedWithQueue(db, streamLog, access, updated, now);
          }
          if (threadAccess.unread()) {
            MessageWrite.tellAuthorsDevicesTheyRead(access, streamLog, personId, threadId, now);
          }
          InboxItems.mentioned(db, streamLog, message, threadAccess.channelId());
          return new Created<>(message, true, streamLog.position());
        });
  }

  /**
   * Posts one Sail {@code note} authored by {@code agent} outside any turn ({@code turn} NULL),
   * returning empty when the thread no longer exists.
   */
  public Optional<Message> note(String threadId, String agent, String text) {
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
              new Message(
                  new MessageId(threadId, nextSeq),
                  Ids.newId().toString(),
                  threadId,
                  nextSeq,
                  agent,
                  now,
                  MessageKind.NOTE,
                  bounded,
                  List.of(),
                  null,
                  null,
                  null,
                  null,
                  null,
                  0L);
          var audience =
              StreamLog.Audience.thread(thread.channelId(), threadId, thread.restrictedTo());
          return Optional.of(MessageWrite.into(db, streamLog, audience, message, List.of()));
        });
  }

  static long announceFirstMessage(
      StreamLog streamLog,
      StreamLog.Audience audience,
      String threadId,
      String clientId,
      String authorId,
      Instant now,
      boolean note,
      String text,
      List<String> mentions) {
    return announceFirstMessage(
        streamLog, audience, threadId, clientId, authorId, now, note, text, mentions, List.of());
  }

  static long announceFirstMessage(
      StreamLog streamLog,
      StreamLog.Audience audience,
      String threadId,
      String clientId,
      String authorId,
      Instant now,
      boolean note,
      String text,
      List<String> mentions,
      List<MessageRefs.Ref> refs) {
    var first =
        new Message(
            new MessageId(threadId, 1L),
            clientId,
            threadId,
            1L,
            authorId,
            now,
            note ? MessageKind.NOTE : MessageKind.TEXT,
            text,
            mentions,
            null,
            null,
            null,
            null,
            null,
            0L,
            null,
            note ? List.of() : refs);
    return streamLog.appendMoving(
        audience,
        StreamLog.EventType.MESSAGE_ADDED,
        event -> MessagingObjects.messageObject(first.at(event)),
        now);
  }

  static void insertFirstMessage(
      Sqlite db,
      StreamLog streamLog,
      String channelId,
      String threadId,
      String clientId,
      String authorId,
      Instant now,
      long activity,
      boolean note,
      String text,
      List<String> mentions,
      List<String> targetAgents) {
    insertFirstMessage(
        db,
        streamLog,
        channelId,
        threadId,
        clientId,
        authorId,
        now,
        activity,
        note,
        text,
        mentions,
        targetAgents,
        List.of());
  }

  static void insertFirstMessage(
      Sqlite db,
      StreamLog streamLog,
      String channelId,
      String threadId,
      String clientId,
      String authorId,
      Instant now,
      long activity,
      boolean note,
      String text,
      List<String> mentions,
      List<String> targetAgents,
      List<MessageRefs.Ref> refs) {
    var kind = note ? MessageKind.NOTE : MessageKind.TEXT;
    db.execute(
        INSERT_MESSAGE_SQL,
        threadId,
        1L,
        authorId,
        kind.wire(),
        text,
        clientId,
        null,
        now,
        activity,
        note ? null : Mentions.encode(mentions),
        null,
        null,
        null,
        null,
        note ? null : Mentions.encode(targetAgents),
        note || targetAgents.isEmpty() ? null : 1,
        note ? null : MessageRefs.encode(refs));
    if (!note) {
      var first =
          new Message(
              new MessageId(threadId, 1L),
              clientId,
              threadId,
              1L,
              authorId,
              now,
              kind,
              text,
              mentions,
              null,
              null,
              null,
              null,
              null,
              activity,
              null,
              refs);
      InboxItems.mentioned(db, streamLog, first, channelId);
    }
  }

  /**
   * Returns {@code true} iff the human message(s) driving {@code sessionId} on {@code threadId}
   * belong strictly to {@code ownerId}. Uses {@code channel_members} (including former/deleted
   * members) so deleted non-owner authors never fall back to the owner, scopes to the exact {@code
   * thread_turns} {@code (handed_from, handed_to]} batch when present, and fails closed ({@code
   * false}) when no human prompt exists.
   */
  public boolean isTurnDrivenSolelyByOwner(String threadId, String sessionId, String ownerId) {
    if (threadId == null || threadId.isBlank() || ownerId == null || ownerId.isBlank()) {
      return false;
    }
    return db.read(
        () -> {
          var range =
              sessionId == null || sessionId.isBlank()
                  ? Optional.<long[]>empty()
                  : db.queryOne(
                      """
                      SELECT handed_from, handed_to
                      FROM thread_turns
                      WHERE thread_id = ?1 AND session = ?2
                      ORDER BY turn DESC
                      LIMIT 1""",
                      row -> new long[] {row.integer(0), row.integer(1)},
                      threadId,
                      sessionId);
          if (range.isPresent()) {
            var from = range.get()[0];
            var to = range.get()[1];
            if (to <= from) {
              return false;
            }
            var humanAuthors =
                db.query(
                    """
                    SELECT DISTINCT m.author_id
                    FROM messages m
                    JOIN threads t ON t.id = m.thread_id
                    JOIN channel_members cm
                      ON cm.channel_id = t.channel_id
                     AND cm.member_id = m.author_id
                     AND cm.kind = 'person'
                    WHERE m.thread_id = ?1
                      AND m.kind = 'text'
                      AND m.seq > ?2
                      AND m.seq <= ?3""",
                    row -> row.text(0),
                    threadId,
                    from,
                    to);
            return !humanAuthors.isEmpty() && humanAuthors.stream().allMatch(ownerId::equals);
          }
          return db.queryOne(
                  """
                  SELECT m.author_id
                  FROM messages m
                  JOIN threads t ON t.id = m.thread_id
                  JOIN channel_members cm
                    ON cm.channel_id = t.channel_id
                   AND cm.member_id = m.author_id
                   AND cm.kind = 'person'
                  WHERE m.thread_id = ?1 AND m.kind = 'text'
                  ORDER BY m.seq DESC
                  LIMIT 1""",
                  row -> row.text(0),
                  threadId)
              .map(ownerId::equals)
              .orElse(false);
        });
  }

  static Message mapMessage(Sqlite.Row row) {
    var threadId = row.text(0);
    var seq = row.integer(1);
    var replyWhenRaw = row.text(6);
    var replyWhen = replyWhenRaw == null ? null : ReplyWhen.of(replyWhenRaw).orElseThrow();
    return new Message(
        new MessageId(threadId, seq),
        row.text(5),
        threadId,
        seq,
        row.text(2),
        row.instant(7),
        MessageKind.of(row.text(3)).orElseThrow(),
        row.text(4),
        Mentions.decode(row.text(8)),
        replyWhen,
        row.isNull(9) ? null : row.integer(9),
        row.isNull(10) ? null : row.integer(10),
        row.isNull(11) ? null : row.integer(11),
        row.text(12),
        row.integer(13),
        row.isNull(14) ? null : row.integer(14) != 0,
        MessageRefs.decode(row.text(15)));
  }
}
