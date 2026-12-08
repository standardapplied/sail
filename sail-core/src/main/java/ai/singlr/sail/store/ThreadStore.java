/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.stream.Stream;

/**
 * Threads, thread participants, messages and per-thread read marks over SQLite. Every write runs in
 * one {@code BEGIN IMMEDIATE} transaction and appends its {@link StreamLog} rows atomically.
 */
public final class ThreadStore {

  public enum Visibility {
    CHANNEL("channel"),
    RESTRICTED("restricted");

    private final String wire;

    Visibility(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Visibility> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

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
      return Arrays.stream(values()).filter(k -> k.wire.equals(wire)).findFirst();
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
      return Arrays.stream(values()).filter(w -> w.wire.equals(wire)).findFirst();
    }
  }

  public record LastMessage(long seq, String authorId, String text, Instant at) {}

  public record Thread(
      String id,
      String clientId,
      String channelId,
      String title,
      Visibility visibility,
      String ownerId,
      List<String> participants,
      LastMessage last,
      long lastReadSeq,
      long activity,
      Instant createdAt) {

    Thread withParticipants(List<String> updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          title,
          visibility,
          ownerId,
          updated,
          last,
          lastReadSeq,
          activity,
          createdAt);
    }

    Thread withLastReadSeq(long updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          title,
          visibility,
          ownerId,
          participants,
          last,
          updated,
          activity,
          createdAt);
    }
  }

  public record ThreadPage(List<Thread> threads, Optional<String> nextToken) {}

  public record Message(
      MessageId id,
      String clientId,
      String threadId,
      long seq,
      String authorId,
      Instant at,
      MessageKind kind,
      String text,
      ReplyWhen replyWhen) {}

  private record ExistingThread(Thread thread, String firstText, boolean visible) {}

  private static final String THREADS_OF_CHANNEL =
      "SELECT " + MessagingAccess.THREAD_COLUMNS + " FROM threads t WHERE t.channel_id = ?1 AND ";

  static final String THREADS_FIRST_PAGE_SQL =
      THREADS_OF_CHANNEL + MessagingAccess.VISIBLE + " ORDER BY t.activity DESC LIMIT ?3";

  static final String THREADS_BEFORE_PAGE_SQL =
      THREADS_OF_CHANNEL
          + "t.activity < ?3 AND "
          + MessagingAccess.VISIBLE
          + " ORDER BY t.activity DESC LIMIT ?4";

  static final String MESSAGES_FIRST_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at
      FROM messages
      WHERE thread_id = ?1
      ORDER BY seq DESC
      LIMIT ?2""";

  static final String MESSAGES_BEFORE_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at
      FROM messages
      WHERE thread_id = ?1 AND seq < ?2
      ORDER BY seq DESC
      LIMIT ?3""";

  static final String FIND_MESSAGE_BY_CLIENT_ID_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at
      FROM messages
      WHERE thread_id = ?1 AND author_id = ?2 AND client_id = ?3""";

  static final String UPDATE_THREAD_LAST_SQL =
      """
      UPDATE threads
      SET last_seq = ?1, last_author_id = ?2, last_text = ?3, last_at = ?4, activity = ?5
      WHERE id = ?6""";

  static final String INSERT_MESSAGE_SQL =
      """
      INSERT INTO messages
          (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)""";

  /** {@code since} is the position at which the person began to take part in the thread. */
  private static final String INSERT_PARTICIPANT_SQL =
      "INSERT INTO thread_participants (thread_id, member_id, since) VALUES (?1, ?2, ?3)";

  static final String UPSERT_THREAD_READ_SQL =
      """
      INSERT INTO thread_reads (thread_id, person_id, seq)
      VALUES (?1, ?2, ?3)
      ON CONFLICT (thread_id, person_id) DO UPDATE SET seq = excluded.seq""";

  /**
   * Moves the member's mark up to just below the oldest thread they have yet to read, or to {@code
   * ?3} when they have read them all, walking the channel's threads upward from the mark and
   * stopping at the first unread: what it passes it never walks again, so the unread check of
   * {@code GET /v1/me} starts where nothing below is unread.
   */
  private static final String JUST_BELOW_THE_OLDEST_UNREAD =
      "COALESCE((SELECT t.activity - 1 FROM threads t"
          + " WHERE t.channel_id = ?1 AND t.activity > channel_members.read_through AND "
          + MessagingAccess.unread("?2")
          + " ORDER BY t.activity ASC LIMIT 1), ?3)";

  static final String ADVANCE_READ_THROUGH_SQL =
      "UPDATE channel_members SET read_through = "
          + JUST_BELOW_THE_OLDEST_UNREAD
          + ", unread_above = "
          + JUST_BELOW_THE_OLDEST_UNREAD
          + " WHERE channel_id = ?1 AND member_id = ?2";

  private static final String FIND_THREAD_BY_CLIENT_ID_SQL =
      "SELECT "
          + MessagingAccess.THREAD_COLUMNS
          + ", first.text, "
          + MessagingAccess.VISIBLE
          + " FROM threads t"
          + " JOIN messages first ON first.thread_id = t.id AND first.seq = 1"
          + " WHERE t.channel_id = ?1 AND t.owner_id = ?2 AND t.client_id = ?3";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public ThreadStore(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = new StreamLog(db);
    this.access = new MessagingAccess(db);
  }

  public Positioned<ThreadPage> threads(
      String personId, String channelId, String beforeToken, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var beforeActivity = beforeToken == null ? null : PageToken.decode(beforeToken);
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var rows =
              beforeActivity == null
                  ? db.query(
                      THREADS_FIRST_PAGE_SQL,
                      ThreadStore::mapThread,
                      channelId,
                      personId,
                      pageLimit + 1)
                  : db.query(
                      THREADS_BEFORE_PAGE_SQL,
                      ThreadStore::mapThread,
                      channelId,
                      personId,
                      beforeActivity,
                      pageLimit + 1);
          var hasMore = rows.size() > pageLimit;
          var page = hasMore ? rows.subList(0, pageLimit) : rows;
          var next =
              hasMore
                  ? Optional.of(PageToken.encode(page.getLast().activity()))
                  : Optional.<String>empty();
          return new Positioned<>(new ThreadPage(List.copyOf(page), next), position);
        });
  }

  public Created<Thread> createThread(
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      Visibility visibility) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requireClientId(clientId);
    var cleanTitle = MessagingLimits.requireTitle(title);
    MessagingLimits.requireText(text);
    var vis = visibility == null ? Visibility.CHANNEL : visibility;
    return db.transaction(
        () -> {
          access.requireChannelMember(personId, channelId);
          var existing =
              db.queryOne(
                  FIND_THREAD_BY_CLIENT_ID_SQL,
                  row -> new ExistingThread(mapThread(row), row.text(14), row.integer(15) != 0),
                  channelId,
                  personId,
                  clientId);
          if (existing.isPresent()) {
            var prior = existing.get();
            if (prior.visible()
                && prior.thread().title().equals(cleanTitle)
                && prior.firstText().equals(text)
                && prior.thread().visibility() == vis) {
              return new Created<>(prior.thread(), false);
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another thread.");
          }
          var threadId = Ids.newId().toString();
          var now = DateTimeUtils.now();
          var preview = MessagingLimits.preview(text);
          var last = new LastMessage(1L, personId, preview, now);
          var participants = List.of(personId);
          var draft =
              new Thread(
                  threadId,
                  clientId,
                  channelId,
                  cleanTitle,
                  vis,
                  personId,
                  participants,
                  last,
                  1L,
                  0L,
                  now);
          var added =
              streamLog.append(
                  channelId,
                  threadId,
                  null,
                  StreamLog.EventType.THREAD_ADDED,
                  StreamLog.threadObject(draft, false),
                  now);
          var firstMessage =
              new Message(
                  new MessageId(threadId, 1L),
                  clientId,
                  threadId,
                  1L,
                  personId,
                  now,
                  MessageKind.TEXT,
                  text,
                  null);
          var activity =
              streamLog.append(
                  channelId,
                  threadId,
                  null,
                  StreamLog.EventType.MESSAGE_ADDED,
                  StreamLog.messageObject(firstMessage),
                  now);
          db.execute(
              "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
                  + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
                  + " VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, ?8, ?9, ?10, ?11)",
              threadId,
              channelId,
              cleanTitle,
              vis.wire(),
              personId,
              clientId,
              personId,
              preview,
              now,
              activity,
              now);
          db.execute(INSERT_PARTICIPANT_SQL, threadId, personId, added);
          db.execute(
              INSERT_MESSAGE_SQL,
              threadId,
              1L,
              personId,
              MessageKind.TEXT.wire(),
              text,
              clientId,
              null,
              now,
              activity);
          db.execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq) VALUES (?1, ?2, 1)",
              threadId,
              personId);
          db.execute(ADVANCE_READ_THROUGH_SQL, channelId, personId, activity);
          return new Created<>(
              new Thread(
                  threadId,
                  clientId,
                  channelId,
                  cleanTitle,
                  vis,
                  personId,
                  participants,
                  last,
                  1L,
                  activity,
                  now),
              true);
        });
  }

  public Thread addParticipant(String personId, String threadId, String memberToAddId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(memberToAddId, "Member id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var isMember =
              db.queryOne(
                      "SELECT 1 FROM channel_members"
                          + " WHERE channel_id = ?1 AND member_id = ?2 AND left_at IS NULL",
                      row -> row.integer(0),
                      thread.channelId(),
                      memberToAddId)
                  .isPresent();
          if (!isMember) {
            throw new IllegalArgumentException(
                "Person '" + memberToAddId + "' is not a current member of the channel.");
          }
          if (thread.participants().contains(memberToAddId)) {
            return thread;
          }
          if (thread.visibility() == Visibility.RESTRICTED) {
            var lowered = thread.activity() - 1;
            db.execute(
                "UPDATE channel_members SET read_through = ?1, unread_above = ?1"
                    + " WHERE channel_id = ?2 AND member_id = ?3 AND read_through > ?1",
                lowered,
                thread.channelId(),
                memberToAddId);
          }
          var updated =
              thread.withParticipants(
                  Stream.concat(thread.participants().stream(), Stream.of(memberToAddId))
                      .sorted()
                      .toList());
          var now = DateTimeUtils.now();
          var since =
              streamLog.append(
                  thread.channelId(),
                  threadId,
                  null,
                  StreamLog.EventType.THREAD_CHANGED,
                  StreamLog.threadObject(updated, false),
                  now);
          db.execute(INSERT_PARTICIPANT_SQL, threadId, memberToAddId, since);
          if (thread.visibility() == Visibility.RESTRICTED) {
            var targetRead = lastReadSeqOf(threadId, memberToAddId);
            streamLog.append(
                thread.channelId(),
                threadId,
                memberToAddId,
                StreamLog.EventType.THREAD_ADDED,
                StreamLog.threadObject(updated.withLastReadSeq(targetRead), true),
                now);
          }
          return updated;
        });
  }

  public Thread removeParticipant(String personId, String threadId, String memberToRemoveId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(memberToRemoveId, "Member id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.ownerId().equals(memberToRemoveId)) {
            throw new MessagingConflictException("Cannot remove the owner of a thread.");
          }
          db.execute(
              "DELETE FROM thread_participants WHERE thread_id = ?1 AND member_id = ?2",
              threadId,
              memberToRemoveId);
          if (db.changes() == 0) {
            return thread;
          }
          var updated = thread.withParticipants(participantsOf(threadId));
          var now = DateTimeUtils.now();
          streamLog.append(
              thread.channelId(),
              threadId,
              null,
              StreamLog.EventType.THREAD_CHANGED,
              StreamLog.threadObject(updated, false),
              now);
          if (thread.visibility() == Visibility.RESTRICTED) {
            streamLog.append(
                thread.channelId(),
                threadId,
                memberToRemoveId,
                StreamLog.EventType.THREAD_REMOVED,
                StreamLog.threadObject(updated, false),
                now);
          }
          return updated;
        });
  }

  public Positioned<List<Message>> messages(
      String personId, String threadId, Long beforeSeq, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    if (beforeSeq != null) {
      MessagingLimits.requirePositiveSeq(beforeSeq, "before_seq");
    }
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    return db.read(
        () -> {
          access.requireThreadAccess(personId, threadId);
          var position = streamLog.position();
          var page =
              beforeSeq == null
                  ? db.query(MESSAGES_FIRST_PAGE_SQL, ThreadStore::mapMessage, threadId, pageLimit)
                  : db.query(
                      MESSAGES_BEFORE_PAGE_SQL,
                      ThreadStore::mapMessage,
                      threadId,
                      beforeSeq,
                      pageLimit);
          return new Positioned<>(page, position);
        });
  }

  public Created<Message> postMessage(
      String personId, String threadId, String clientId, String text, ReplyWhen when) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClientId(clientId);
    MessagingLimits.requireText(text);
    if (when == null) {
      throw new IllegalArgumentException("Reply when is required.");
    }
    return db.transaction(
        () -> {
          var threadAccess = access.requireThreadAccess(personId, threadId);
          var existing =
              db.queryOne(
                  FIND_MESSAGE_BY_CLIENT_ID_SQL,
                  ThreadStore::mapMessage,
                  threadId,
                  personId,
                  clientId);
          if (existing.isPresent()) {
            var prior = existing.get();
            if (Objects.equals(prior.text(), text) && prior.replyWhen() == when) {
              return new Created<>(prior, false);
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another message.");
          }
          var nextSeq = threadAccess.lastSeq() + 1;
          var now = DateTimeUtils.now();
          var preview = MessagingLimits.preview(text);
          var message =
              new Message(
                  new MessageId(threadId, nextSeq),
                  clientId,
                  threadId,
                  nextSeq,
                  personId,
                  now,
                  MessageKind.TEXT,
                  text,
                  when);
          var activity =
              streamLog.append(
                  threadAccess.channelId(),
                  threadId,
                  null,
                  StreamLog.EventType.MESSAGE_ADDED,
                  StreamLog.messageObject(message),
                  now);
          db.execute(UPDATE_THREAD_LAST_SQL, nextSeq, personId, preview, now, activity, threadId);
          db.execute(
              INSERT_MESSAGE_SQL,
              threadId,
              nextSeq,
              personId,
              MessageKind.TEXT.wire(),
              text,
              clientId,
              when.wire(),
              now,
              activity);
          db.execute(UPSERT_THREAD_READ_SQL, threadId, personId, nextSeq);
          db.execute(ADVANCE_READ_THROUGH_SQL, threadAccess.channelId(), personId, activity);
          return new Created<>(message, true);
        });
  }

  public Thread readThread(String personId, String threadId, long seq) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(seq, "seq");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (seq > thread.last().seq()) {
            throw new IllegalArgumentException(
                "Read seq must be between 1 and " + thread.last().seq() + ".");
          }
          if (seq <= thread.lastReadSeq()) {
            return thread;
          }
          db.execute(UPSERT_THREAD_READ_SQL, threadId, personId, seq);
          var updated = thread.withLastReadSeq(seq);
          var eventSeq =
              streamLog.append(
                  thread.channelId(),
                  threadId,
                  personId,
                  StreamLog.EventType.THREAD_READ,
                  StreamLog.threadObject(updated, true),
                  DateTimeUtils.now());
          db.execute(ADVANCE_READ_THROUGH_SQL, thread.channelId(), personId, eventSeq);
          return updated;
        });
  }

  private List<String> participantsOf(String threadId) {
    return db.query(
        "SELECT member_id FROM thread_participants WHERE thread_id = ?1 ORDER BY member_id ASC",
        row -> row.text(0),
        threadId);
  }

  private long lastReadSeqOf(String threadId, String personId) {
    return db.queryOne(
            "SELECT seq FROM thread_reads WHERE thread_id = ?1 AND person_id = ?2",
            row -> row.integer(0),
            threadId,
            personId)
        .orElse(0L);
  }

  static Thread mapThread(Sqlite.Row row) {
    var participants = row.text(12);
    return new Thread(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        Visibility.of(row.text(4)).orElseThrow(),
        row.text(5),
        participants == null ? List.of() : Arrays.stream(participants.split(",")).sorted().toList(),
        new LastMessage(row.integer(6), row.text(7), row.text(8), row.instant(9)),
        row.integer(13),
        row.integer(10),
        row.instant(11));
  }

  private static Message mapMessage(Sqlite.Row row) {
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
        replyWhen);
  }
}
