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
 *
 * <p>Read state is four stored things, each meaning one thing:
 *
 * <ul>
 *   <li>{@code channel_members.read_through}: a position. Every message at or below it, in a thread
 *       of the channel the member sees, is read. Only joining the channel and reading the channel
 *       set it, to the position then.
 *   <li>{@code thread_participants.since}: the position at which a person began to take part in a
 *       thread. Of a restricted thread, {@code read_through} covers nothing while it is below
 *       {@code since}: what a person was added to after their mark is theirs to read.
 *   <li>A {@code thread_reads} row: the person has read that thread up to its {@code seq}. Reading
 *       the thread and posting in it write it; so does the end of a restricted participation, for
 *       what the mark covered through its {@code since}. It only rises and is never deleted.
 *   <li>{@code channel_members.unread_above}: a bound for searching, never a statement about what
 *       is read. No thread the member sees with {@code activity} at or below it is unread, so the
 *       unread check starts above it. It moves up when the member reads or posts.
 * </ul>
 *
 * <p>A person's {@code last_read_seq} of a thread is the greater of their row and what {@code
 * read_through} covers of it. Three things are always true, and {@code ReadStateModelTest} holds
 * the stores to them against a model of one bit a person and a message:
 *
 * <ol>
 *   <li>{@code last_read_seq} never decreases.
 *   <li>It never exceeds what the person read, posted, or had covered by reading the channel or by
 *       joining it: no message is read that none of those reached.
 *   <li>A channel's {@code unread} is true exactly when a thread the person sees in it has {@code
 *       last_seq} greater than their {@code last_read_seq}.
 * </ol>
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
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  public enum Direct {
    OWNER("owner"),
    PARTICIPANTS("participants");

    private final String wire;

    Direct(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Direct> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }

    /**
     * Who may direct {@code agent} in effect: always the owner alone for a harness that never asks
     * a person before it acts, independent of who else is in the channel.
     */
    public Direct effective(String agent) {
      return ChannelAgents.ownerDirectsAlone(agent) ? OWNER : this;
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

  public record LastMessage(long seq, String authorId, String text, Instant at) {}

  public record Thread(
      String id,
      String clientId,
      String channelId,
      String title,
      Visibility visibility,
      String ownerId,
      List<String> participants,
      String agent,
      Direct direct,
      long turn,
      String turnAgent,
      Instant turnSince,
      LastMessage last,
      long lastReadSeq,
      long activity,
      Instant createdAt) {

    /** Whether the thread's agent has a turn open: {@code turn} is then its number, else 0. */
    public boolean turnOpen() {
      return turn > 0L;
    }

    Thread withParticipants(List<String> updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          title,
          visibility,
          ownerId,
          updated,
          agent,
          direct,
          turn,
          turnAgent,
          turnSince,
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
          agent,
          direct,
          turn,
          turnAgent,
          turnSince,
          last,
          updated,
          activity,
          createdAt);
    }

    Thread withActivity(long updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          title,
          visibility,
          ownerId,
          participants,
          agent,
          direct,
          turn,
          turnAgent,
          turnSince,
          last,
          lastReadSeq,
          updated,
          createdAt);
    }
  }

  public record ThreadPage(List<Thread> threads, Optional<String> nextToken) {}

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
      long event) {

    public Message {
      mentions = mentions == null ? List.of() : List.copyOf(mentions);
    }

    /** This message as its own {@code message.added} tells it, at the stream position it took. */
    Message at(long event) {
      return new Message(
          id, clientId, threadId, seq, authorId, at, kind, text, mentions, replyWhen, turn, steps,
          seconds, event);
    }
  }

  private record ExistingThread(
      String id,
      String title,
      Visibility visibility,
      String firstText,
      List<String> firstMentions) {}

  static final String THREADS_FIRST_PAGE_SQL =
      MessagingAccess.threadsSeen("t.channel_id = ?1", "ORDER BY t.activity DESC LIMIT ?3");

  static final String THREADS_BEFORE_PAGE_SQL =
      MessagingAccess.threadsSeen(
          "t.channel_id = ?1 AND t.activity < ?3", "ORDER BY t.activity DESC LIMIT ?4");

  static final String MESSAGES_FIRST_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, event
      FROM messages
      WHERE thread_id = ?1
      ORDER BY seq DESC
      LIMIT ?2""";

  static final String MESSAGES_BEFORE_PAGE_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, event
      FROM messages
      WHERE thread_id = ?1 AND seq < ?2
      ORDER BY seq DESC
      LIMIT ?3""";

  static final String FIND_MESSAGE_BY_CLIENT_ID_SQL =
      """
      SELECT thread_id, seq, author_id, kind, text, client_id, reply_when, at, mentions,
             turn, steps, seconds, event
      FROM messages
      WHERE thread_id = ?1 AND author_id = ?2 AND client_id = ?3""";

  static final String UPDATE_THREAD_LAST_SQL =
      """
      UPDATE threads
      SET last_seq = ?1, last_author_id = ?2, last_text = COALESCE(?3, last_text),
          last_at = ?4, activity = ?5
      WHERE id = ?6""";

  private static final String SET_AGENT_SQL =
      "UPDATE threads SET agent = ?1, agent_handed = ?2 WHERE id = ?3";

  static final String INSERT_MESSAGE_SQL =
      """
      INSERT INTO messages
          (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event, mentions,
           turn, steps, seconds)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)""";

  /** {@code since} is the position at which the person began to take part in the thread. */
  private static final String INSERT_PARTICIPANT_SQL =
      "INSERT INTO thread_participants (thread_id, member_id, since) VALUES (?1, ?2, ?3)";

  static final String UPSERT_THREAD_READ_SQL =
      """
      INSERT INTO thread_reads (thread_id, person_id, seq)
      VALUES (?1, ?2, ?3)
      ON CONFLICT (thread_id, person_id) DO UPDATE SET seq = excluded.seq""";

  /**
   * Moves the member's search bound up to just below the oldest thread they have yet to read, or to
   * {@code ?3} when they have read them all, walking the channel's threads upward from the bound
   * and stopping at the first unread: what it passes it never walks again, so the unread check of
   * {@code GET /v1/me} starts where nothing below is unread. It never touches what is read: that is
   * {@code read_through} and the person's own rows.
   */
  static final String ADVANCE_UNREAD_ABOVE_SQL =
      "UPDATE channel_members SET unread_above = COALESCE((SELECT t.activity - 1 FROM threads t"
          + " WHERE t.channel_id = ?1 AND t.activity > channel_members.unread_above AND "
          + MessagingAccess.unread("?2", "channel_members.read_through")
          + " ORDER BY t.activity ASC LIMIT 1), ?3) WHERE channel_id = ?1 AND member_id = ?2";

  private static final String KEEP_READ_OF_RESTRICTED_SQL =
      MessagingAccess.keepReads("t.id = ?1 AND t.visibility = 'restricted'");

  private static final String FIND_THREAD_BY_CLIENT_ID_SQL =
      """
      SELECT t.id, t.title, t.visibility, first.text, first.mentions
      FROM threads t
      JOIN messages first ON first.thread_id = t.id AND first.seq = 1
      WHERE t.channel_id = ?1 AND t.owner_id = ?2 AND t.client_id = ?3""";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public ThreadStore(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
  }

  public Positioned<Thread> thread(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () -> {
          var found = access.requireThread(personId, threadId);
          return new Positioned<>(found, streamLog.position());
        });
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
      Visibility visibility,
      List<String> mentions) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requireClientId(clientId);
    var cleanTitle = MessagingLimits.requireTitle(title);
    MessagingLimits.requireText(text);
    var vis = visibility == null ? Visibility.CHANNEL : visibility;
    var cleanMentions = Mentions.clean(mentions);
    return db.transaction(
        () -> {
          access.requireChannelMember(personId, channelId);
          var existing =
              db.queryOne(
                  FIND_THREAD_BY_CLIENT_ID_SQL,
                  row ->
                      new ExistingThread(
                          row.text(0),
                          row.text(1),
                          Visibility.of(row.text(2)).orElseThrow(),
                          row.text(3),
                          Mentions.decode(row.text(4))),
                  channelId,
                  personId,
                  clientId);
          if (existing.isPresent()) {
            var prior = existing.get();
            var same =
                prior.title().equals(cleanTitle)
                    && prior.firstText().equals(text)
                    && prior.visibility() == vis
                    && prior.firstMentions().equals(cleanMentions);
            return (same
                    ? db.queryOne(
                        MessagingAccess.THREAD_DETAIL_SQL,
                        ThreadStore::mapThread,
                        prior.id(),
                        personId)
                    : Optional.<Thread>empty())
                .map(seen -> new Created<>(seen, false, streamLog.position()))
                .orElseThrow(
                    () ->
                        new MessagingConflictException(
                            "Client id '" + clientId + "' was already used for another thread."));
          }
          var agent = Mentions.resolveAgent(db, channelId, cleanMentions);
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
                  agent,
                  Direct.PARTICIPANTS,
                  0L,
                  null,
                  null,
                  last,
                  1L,
                  0L,
                  now);
          var audience =
              StreamLog.Audience.thread(
                  channelId, threadId, vis == Visibility.RESTRICTED ? participants : null);
          var added =
              streamLog.appendMoving(
                  audience,
                  StreamLog.EventType.THREAD_ADDED,
                  seq -> StreamLog.threadObject(draft.withActivity(seq), false),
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
                  cleanMentions,
                  null,
                  null,
                  null,
                  null,
                  0L);
          var activity =
              streamLog.appendMoving(
                  audience,
                  StreamLog.EventType.MESSAGE_ADDED,
                  event -> StreamLog.messageObject(firstMessage.at(event)),
                  now);
          db.execute(
              "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
                  + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
                  + " agent, direct, agent_handed)"
                  + " VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, ?8, ?9, ?10, ?11, ?12, ?13, 0)",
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
              now,
              agent,
              Direct.PARTICIPANTS.wire());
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
              activity,
              Mentions.encode(cleanMentions),
              null,
              null,
              null);
          db.execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq) VALUES (?1, ?2, 1)",
              threadId,
              personId);
          db.execute(ADVANCE_UNREAD_ABOVE_SQL, channelId, personId, activity);
          return new Created<>(draft.withActivity(activity), true, streamLog.position());
        });
  }

  public Positioned<Thread> addParticipant(String personId, String threadId, String memberToAddId) {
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
            return new Positioned<>(thread, streamLog.position());
          }
          var updated =
              thread.withParticipants(
                  Stream.concat(thread.participants().stream(), Stream.of(memberToAddId))
                      .sorted()
                      .toList());
          var now = DateTimeUtils.now();
          if (thread.visibility() == Visibility.RESTRICTED) {
            return new Positioned<>(
                addRestrictedParticipant(updated, memberToAddId, now), streamLog.position());
          }
          var since =
              streamLog.append(
                  StreamLog.Audience.thread(thread.channelId(), threadId, null),
                  StreamLog.EventType.THREAD_CHANGED,
                  StreamLog.threadObject(updated, false),
                  now);
          db.execute(INSERT_PARTICIPANT_SQL, threadId, memberToAddId, since);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  private Thread addRestrictedParticipant(Thread updated, String memberToAddId, Instant now) {
    var since =
        streamLog.appendMoving(
            StreamLog.Audience.thread(updated.channelId(), updated.id(), updated.participants()),
            StreamLog.EventType.THREAD_CHANGED,
            seq -> StreamLog.threadObject(updated.withActivity(seq), false),
            now);
    var moved = updated.withActivity(since);
    db.execute(INSERT_PARTICIPANT_SQL, updated.id(), memberToAddId, since);
    db.execute("UPDATE threads SET activity = ?1 WHERE id = ?2", since, updated.id());
    var targetRead = lastReadSeqOf(updated.id(), memberToAddId);
    streamLog.append(
        StreamLog.Audience.person(updated.channelId(), updated.id(), memberToAddId),
        StreamLog.EventType.THREAD_ADDED,
        StreamLog.threadObject(moved.withLastReadSeq(targetRead), true),
        now);
    return moved;
  }

  public Positioned<Thread> removeParticipant(
      String personId, String threadId, String memberToRemoveId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(memberToRemoveId, "Member id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.ownerId().equals(memberToRemoveId)) {
            throw new MessagingConflictException("Cannot remove the owner of a thread.");
          }
          db.execute(KEEP_READ_OF_RESTRICTED_SQL, threadId, memberToRemoveId);
          db.execute(
              "DELETE FROM thread_participants WHERE thread_id = ?1 AND member_id = ?2",
              threadId,
              memberToRemoveId);
          if (db.changes() == 0) {
            return new Positioned<>(thread, streamLog.position());
          }
          var updated = thread.withParticipants(participantsOf(threadId));
          var now = DateTimeUtils.now();
          var restrictedTo =
              thread.visibility() == Visibility.RESTRICTED ? updated.participants() : null;
          streamLog.append(
              StreamLog.Audience.thread(thread.channelId(), threadId, restrictedTo),
              StreamLog.EventType.THREAD_CHANGED,
              StreamLog.threadObject(updated, false),
              now);
          if (thread.visibility() == Visibility.RESTRICTED) {
            streamLog.append(
                StreamLog.Audience.person(thread.channelId(), threadId, memberToRemoveId),
                StreamLog.EventType.THREAD_REMOVED,
                StreamLog.withChannel(
                    StreamLog.threadObject(updated, false),
                    thread.channelId(),
                    access.channelUnread(thread.channelId(), memberToRemoveId)),
                now);
          }
          return new Positioned<>(updated, streamLog.position());
        });
  }

  public Positioned<MessagePage> messages(
      String personId, String threadId, Long beforeSeq, Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    if (beforeSeq != null) {
      MessagingLimits.requirePositiveSeq(beforeSeq, "before_seq");
    }
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    return db.read(
        () -> {
          var thread = access.requireThread(personId, threadId);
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
          return new Positioned<>(new MessagePage(page, thread.lastReadSeq()), position);
        });
  }

  public Positioned<Thread> addAgent(String personId, String threadId, String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (agent.equals(thread.agent())) {
            return new Positioned<>(thread, streamLog.position());
          }
          if (!ChannelAgents.offered(db, thread.channelId()).contains(agent)) {
            throw new IllegalArgumentException(
                "Agent '" + agent + "' is not offered in this channel.");
          }
          if (thread.agent() != null) {
            throw ChannelAgents.alreadyHas(thread.agent());
          }
          db.execute(SET_AGENT_SQL, agent, thread.last().seq(), threadId);
          return new Positioned<>(announceThreadChanged(personId, threadId), streamLog.position());
        });
  }

  public Positioned<Thread> removeAgent(String personId, String threadId, String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (!thread.ownerId().equals(personId)) {
            throw new MessagingRefusedException("Only the thread's owner takes its agent out.");
          }
          if (!agent.equals(thread.agent())) {
            return new Positioned<>(thread, streamLog.position());
          }
          db.execute(SET_AGENT_SQL, null, 0L, threadId);
          return new Positioned<>(announceThreadChanged(personId, threadId), streamLog.position());
        });
  }

  public Positioned<Thread> setDirect(String personId, String threadId, Direct direct) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    if (direct == null) {
      throw new IllegalArgumentException("Direct setting is required.");
    }
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (!thread.ownerId().equals(personId)) {
            throw new MessagingRefusedException(
                "Only the thread's owner says who directs its agent.");
          }
          if (thread.direct() == direct) {
            return new Positioned<>(thread, streamLog.position());
          }
          db.execute("UPDATE threads SET direct = ?1 WHERE id = ?2", direct.wire(), threadId);
          return new Positioned<>(announceThreadChanged(personId, threadId), streamLog.position());
        });
  }

  /**
   * Whether {@code personId} may direct the agent taking part in {@code threadId}. The agent runs
   * on the thread owner's sign-in, so once the owner leaves the channel or is no longer active on
   * the roster nobody directs it.
   */
  public boolean mayDirect(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.read(() -> access.mayDirect(personId, threadId));
  }

  public Created<Message> postMessage(
      String personId,
      String threadId,
      String clientId,
      String text,
      ReplyWhen when,
      List<String> mentions) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requireClientId(clientId);
    MessagingLimits.requireText(text);
    if (when == null) {
      throw new IllegalArgumentException("Reply when is required.");
    }
    var cleanMentions = Mentions.clean(mentions);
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
            if (Objects.equals(prior.text(), text)
                && prior.replyWhen() == when
                && prior.mentions().equals(cleanMentions)) {
              return new Created<>(prior, false, streamLog.position());
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another message.");
          }
          var mentionedAgent = Mentions.resolveAgent(db, threadAccess.channelId(), cleanMentions);
          if (mentionedAgent != null
              && threadAccess.agent() != null
              && !threadAccess.agent().equals(mentionedAgent)) {
            throw ChannelAgents.alreadyHas(threadAccess.agent());
          }
          var joining = mentionedAgent != null && threadAccess.agent() == null;
          var nextSeq = threadAccess.lastSeq() + 1;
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
                  0L);
          var audience =
              StreamLog.Audience.thread(
                  threadAccess.channelId(), threadId, threadAccess.restrictedTo());
          var message = MessageWrite.into(db, streamLog, audience, draft);
          var activity = message.event();
          db.execute(UPSERT_THREAD_READ_SQL, threadId, personId, nextSeq);
          db.execute(ADVANCE_UNREAD_ABOVE_SQL, threadAccess.channelId(), personId, activity);
          if (joining) {
            db.execute(SET_AGENT_SQL, mentionedAgent, nextSeq - 1L, threadId);
            var updated = access.requireThread(personId, threadId);
            streamLog.append(
                audience,
                StreamLog.EventType.THREAD_CHANGED,
                StreamLog.threadObject(updated, false),
                now);
          }
          if (threadAccess.unread()) {
            tellAuthorsDevicesTheyRead(personId, threadId, now);
          }
          return new Created<>(message, true, streamLog.position());
        });
  }

  /**
   * A post reads its thread for its author. When that read more than the post itself, their other
   * devices are told as a read of the thread tells them, with what their channel is now; when they
   * had read to the end, the shared {@code message.added} they wrote says all there is.
   */
  private void tellAuthorsDevicesTheyRead(String personId, String threadId, Instant now) {
    var read = access.requireThread(personId, threadId);
    streamLog.append(
        StreamLog.Audience.person(read.channelId(), threadId, personId),
        StreamLog.EventType.THREAD_READ,
        StreamLog.withChannel(
            StreamLog.threadObject(read, true),
            read.channelId(),
            access.channelUnread(read.channelId(), personId)),
        now);
  }

  private Thread announceThreadChanged(String personId, String threadId) {
    var updated = access.requireThread(personId, threadId);
    var restrictedTo =
        updated.visibility() == Visibility.RESTRICTED ? updated.participants() : null;
    streamLog.append(
        StreamLog.Audience.thread(updated.channelId(), threadId, restrictedTo),
        StreamLog.EventType.THREAD_CHANGED,
        StreamLog.threadObject(updated, false),
        DateTimeUtils.now());
    return updated;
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
    return new Thread(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        Visibility.of(row.text(4)).orElseThrow(),
        row.text(5),
        MessagingAccess.parseParticipants(row.text(12)),
        row.text(14),
        Direct.of(row.text(15)).orElseThrow(),
        row.integer(16),
        row.text(17),
        row.instant(18),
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
        Mentions.decode(row.text(8)),
        replyWhen,
        row.isNull(9) ? null : row.integer(9),
        row.isNull(10) ? null : row.integer(10),
        row.isNull(11) ? null : row.integer(11),
        row.integer(12));
  }
}
