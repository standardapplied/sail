/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Threads, thread participants and per-thread read marks over SQLite; a thread's messages are
 * {@link ThreadMessages} and its agent {@link ThreadAgents}. Every write runs in one {@code BEGIN
 * IMMEDIATE} transaction and appends its {@link StreamLog} rows atomically.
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
      for (var value : values()) {
        if (value.wire.equals(wire)) {
          return Optional.of(value);
        }
      }
      return Optional.empty();
    }
  }

  public record LastMessage(long seq, String authorId, String text, Instant at) {}

  /** The oldest ask of the thread's open turn that nobody has answered or withdrawn. */
  public record OpenAsk(MessageId message, String to) {}

  /**
   * The computer behind a thread ({@link ComputerStore}): workspace {@code workspace} of {@code
   * project}, its owner's, in {@code state} since {@code since}, cloned from {@code
   * templateVersion} of the channel's template (null when not known), and {@code shared} when it is
   * the owner's workspace that the thread's agent first ran in before threads had computers of
   * their own (V5, rule 9). {@code templateCurrent} is the current version of that template as the
   * box last read it ({@link TemplateCurrent}): null when none is known, and for a shared one.
   */
  public record Computer(
      String project,
      String workspace,
      ComputerStore.State state,
      String templateVersion,
      Instant since,
      boolean shared,
      String templateCurrent) {

    /** Whether the thread has this computer still: one gone is none. */
    public boolean present() {
      return state != ComputerStore.State.GONE;
    }

    /** The computer columns from {@code first} on, null for a thread that never had one. */
    static Computer map(Sqlite.Row row, int first) {
      if (row.isNull(first)) {
        return null;
      }
      return new Computer(
          row.text(first),
          row.text(first + 1),
          ComputerStore.State.of(row.text(first + 2)).orElseThrow(),
          row.text(first + 3),
          row.instant(first + 4),
          row.integer(first + 5) != 0,
          row.text(first + 6));
    }
  }

  public record Thread(
      String id,
      String clientId,
      String channelId,
      String title,
      Visibility visibility,
      String ownerId,
      List<String> participants,
      String agent,
      List<String> agents,
      ThreadAgents.Direct direct,
      long turn,
      String turnAgent,
      Instant turnSince,
      OpenAsk ask,
      Computer computer,
      Task task,
      LastMessage last,
      long lastReadSeq,
      long activity,
      Instant createdAt,
      boolean done) {

    public Thread {
      agents = agents == null ? List.of() : List.copyOf(agents);
    }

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
          agents,
          direct,
          turn,
          turnAgent,
          turnSince,
          ask,
          computer,
          task,
          last,
          lastReadSeq,
          activity,
          createdAt,
          done);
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
          agents,
          direct,
          turn,
          turnAgent,
          turnSince,
          ask,
          computer,
          task,
          last,
          updated,
          activity,
          createdAt,
          done);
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
          agents,
          direct,
          turn,
          turnAgent,
          turnSince,
          ask,
          computer,
          task,
          last,
          lastReadSeq,
          updated,
          createdAt,
          done);
    }

    Thread withTask(Task updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          title,
          visibility,
          ownerId,
          participants,
          agent,
          agents,
          direct,
          turn,
          turnAgent,
          turnSince,
          ask,
          computer,
          updated,
          last,
          lastReadSeq,
          activity,
          createdAt,
          done);
    }

    Thread withDone(boolean updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          title,
          visibility,
          ownerId,
          participants,
          agent,
          agents,
          direct,
          turn,
          turnAgent,
          turnSince,
          ask,
          computer,
          task,
          last,
          lastReadSeq,
          activity,
          createdAt,
          updated);
    }
  }

  public record ThreadPage(List<Thread> threads, Optional<String> nextToken) {}

  /**
   * An active thread paired with its channel's {@code agents_paused} flag from the same snapshot,
   * so callers like {@code GET /v1/terminals} derive {@code thread_state} without extra queries.
   */
  public record ActiveThread(Thread thread, boolean channelAgentsPaused) {}

  static final String THREADS_FIRST_PAGE_SQL =
      MessagingAccess.threadsSeen("t.channel_id = ?1", "ORDER BY t.activity DESC LIMIT ?3");

  static final String THREADS_BEFORE_PAGE_SQL =
      MessagingAccess.threadsSeen(
          "t.channel_id = ?1 AND t.activity < ?3", "ORDER BY t.activity DESC LIMIT ?4");

  static final String RUNNING_THREADS_SQL = MessagingAccess.runningSeen();

  /** Count of threads active for person {@code ?1}, matching {@link #running(String)}. */
  static final String RUNNING_COUNT_SQL =
      "SELECT COUNT(*) FROM "
          + MessagingAccess.runningActive("?1")
          + " active"
          + " CROSS JOIN threads t ON t.id = active.thread_id"
          + " JOIN channel_members m"
          + "   ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
          + " WHERE "
          + MessagingAccess.visible("?1");

  static final String UPDATE_THREAD_LAST_SQL =
      """
      UPDATE threads
      SET last_seq = ?1, last_author_id = ?2, last_text = COALESCE(?3, last_text),
          last_at = ?4, activity = ?5
      WHERE id = ?6""";

  /** A thread whose first message, {@code seq} 1, is its newest. */
  private static final String INSERT_THREAD_SQL =
      "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
          + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
          + " agent, direct, agent_handed)"
          + " VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, ?8, ?9, ?10, ?11, ?12, ?13, 0)";

  /** {@code since} is the position at which the person began to take part in the thread. */
  private static final String INSERT_PARTICIPANT_SQL =
      "INSERT INTO thread_participants (thread_id, member_id, since) VALUES (?1, ?2, ?3)";

  static final String UPSERT_THREAD_READ_SQL =
      """
      INSERT INTO thread_reads (thread_id, person_id, seq)
      VALUES (?1, ?2, ?3)
      ON CONFLICT (thread_id, person_id) DO UPDATE SET seq = excluded.seq""";

  static final String UPSERT_THREAD_DONE_SQL =
      """
      INSERT INTO thread_reads (thread_id, person_id, seq, done_at)
      VALUES (?1, ?2, 0, ?3)
      ON CONFLICT (thread_id, person_id) DO UPDATE SET done_at = excluded.done_at""";

  static final String CLEAR_THREAD_DONE_SQL =
      "UPDATE thread_reads SET done_at = NULL WHERE thread_id = ?1 AND person_id = ?2";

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
      SELECT t.id, t.title, t.visibility, first.text, first.mentions, first.target_agents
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

  /**
   * Single-thread read carrying resolved {@code people} names whenever the thread holds a task so
   * standalone board-card reads can name accountable, claimant, needs, and open ask targets.
   */
  public record ThreadDetail(Thread thread, List<TaskBoard.PersonName> people) {}

  public Positioned<Thread> thread(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () -> {
          var found = access.requireThread(personId, threadId);
          return new Positioned<>(found, streamLog.position());
        });
  }

  public Positioned<ThreadDetail> threadDetail(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () -> {
          var found = access.requireThread(personId, threadId);
          var people =
              found.task() == null
                  ? List.<TaskBoard.PersonName>of()
                  : TaskBoard.resolvePeople(db, TaskBoard.personIdsOf(found, found.task()));
          return new Positioned<>(new ThreadDetail(found, people), streamLog.position());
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

  /**
   * Running threads across all channels {@code personId} is an active member of: their own threads
   * with a starting or running computer, plus visible threads with an open agent turn, newest
   * activity first.
   */
  public Positioned<List<Thread>> running(String personId) {
    var active = runningActive(personId);
    return new Positioned<>(
        active.value().stream().map(ActiveThread::thread).toList(), active.seq());
  }

  /**
   * Same set and ordering as {@link #running(String)}, paired with each thread's channel {@code
   * agents_paused} flag fetched in the same single query.
   */
  public Positioned<List<ActiveThread>> runningActive(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = streamLog.position();
          var rows = db.query(RUNNING_THREADS_SQL, ThreadStore::mapActiveThread, null, personId);
          var sorted =
              rows.stream()
                  .sorted(
                      (left, right) -> {
                        var byActivity =
                            Long.compare(right.thread().activity(), left.thread().activity());
                        return byActivity != 0
                            ? byActivity
                            : left.thread().id().compareTo(right.thread().id());
                      })
                  .toList();
          return new Positioned<>(sorted, position);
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
    return createThread(personId, channelId, clientId, title, text, visibility, mentions, null);
  }

  public Created<Thread> createThread(
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      Visibility visibility,
      List<String> mentions,
      String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requireClientId(clientId);
    var cleanTitle = MessagingLimits.requireTitle(title);
    MessagingLimits.requireText(text);
    var vis = visibility == null ? Visibility.CHANNEL : visibility;
    var cleanMentions = Mentions.clean(mentions);
    if (agent != null && !ChannelAgents.NONE.equals(agent)) {
      MessagingLimits.requirePersonId(agent, "Agent id");
    }
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var expectedAgents =
              ChannelAgents.resolveInitialAgents(
                  db, channelId, channelAccess.defaultAgent(), cleanMentions, agent);
          var existingId =
              db.queryOne(
                  FIND_THREAD_BY_CLIENT_ID_SQL,
                  row -> {
                    var same =
                        row.text(1).equals(cleanTitle)
                            && row.text(3).equals(text)
                            && Visibility.of(row.text(2)).orElseThrow() == vis
                            && Mentions.decode(row.text(4)).equals(cleanMentions)
                            && Mentions.decode(row.text(5)).equals(expectedAgents);
                    return same ? row.text(0) : "";
                  },
                  channelId,
                  personId,
                  clientId);
          if (existingId.isPresent()) {
            var matchedId = existingId.get();
            return (!matchedId.isEmpty()
                    ? db.queryOne(
                        MessagingAccess.THREAD_DETAIL_SQL,
                        ThreadStore::mapThread,
                        matchedId,
                        personId)
                    : Optional.<Thread>empty())
                .map(seen -> new Created<>(seen, false, streamLog.position()))
                .orElseThrow(
                    () ->
                        new MessagingConflictException(
                            "Client id '" + clientId + "' was already used for another thread."));
          }
          var initialAgents = expectedAgents;
          var activeAgent = initialAgents.isEmpty() ? null : initialAgents.getLast();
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
                  activeAgent,
                  initialAgents,
                  ThreadAgents.Direct.OF_A_NEW_THREAD,
                  0L,
                  null,
                  null,
                  null,
                  null,
                  null,
                  last,
                  1L,
                  0L,
                  now,
                  false);
          var audience =
              StreamLog.Audience.thread(
                  channelId, threadId, vis == Visibility.RESTRICTED ? participants : null);
          var added =
              streamLog.appendMoving(
                  audience,
                  StreamLog.EventType.THREAD_ADDED,
                  seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
                  now);
          var activity =
              ThreadMessages.announceFirstMessage(
                  streamLog,
                  audience,
                  threadId,
                  clientId,
                  personId,
                  now,
                  false,
                  text,
                  cleanMentions);
          db.execute(
              INSERT_THREAD_SQL,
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
              activeAgent,
              ThreadAgents.Direct.OF_A_NEW_THREAD.wire());
          for (var i = 0; i < initialAgents.size(); i++) {
            db.execute(
                ThreadAgents.INSERT_THREAD_AGENT_SQL,
                threadId,
                initialAgents.get(i),
                0L,
                now.toEpochMilli() + i);
          }
          db.execute(INSERT_PARTICIPANT_SQL, threadId, personId, added);
          db.execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq) VALUES (?1, ?2, 1)",
              threadId,
              personId);
          db.execute(ADVANCE_UNREAD_ABOVE_SQL, channelId, personId, activity);
          ThreadMessages.insertFirstMessage(
              db,
              streamLog,
              channelId,
              threadId,
              clientId,
              personId,
              now,
              activity,
              false,
              text,
              cleanMentions,
              initialAgents);
          return new Created<>(draft.withActivity(activity), true, streamLog.position());
        });
  }

  /**
   * Opens, in the caller's transaction at {@code now}, a restricted thread of channel {@code
   * channelId} titled {@code title}, owned by {@code ownerId} as its only participant, whose first
   * message is Sail's {@code note}, and whose computer is {@code computer}: told to its owner alone
   * ({@code thread.added}, then {@code message.added}). The note is no one's post, so the thread is
   * unread for its owner. The caller writes the computer's row.
   */
  Thread openPrivate(
      String ownerId, String channelId, String title, String note, Computer computer, Instant now) {
    var threadId = Ids.newId().toString();
    var participants = List.of(ownerId);
    var preview = MessagingLimits.preview(note);
    var draft =
        new Thread(
            threadId,
            null,
            channelId,
            MessagingLimits.requireTitle(title),
            Visibility.RESTRICTED,
            ownerId,
            participants,
            null,
            List.of(),
            ThreadAgents.Direct.OF_A_NEW_THREAD,
            0L,
            null,
            null,
            null,
            computer,
            null,
            new LastMessage(1L, Actor.SYSTEM_HANDLE, preview, now),
            0L,
            0L,
            now,
            false);
    var audience = StreamLog.Audience.thread(channelId, threadId, participants);
    var added =
        streamLog.appendMoving(
            audience,
            StreamLog.EventType.THREAD_ADDED,
            seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
            now);
    var firstClientId = Ids.newId().toString();
    var activity =
        ThreadMessages.announceFirstMessage(
            streamLog,
            audience,
            threadId,
            firstClientId,
            Actor.SYSTEM_HANDLE,
            now,
            true,
            note,
            List.of());
    db.execute(
        INSERT_THREAD_SQL,
        threadId,
        channelId,
        draft.title(),
        Visibility.RESTRICTED.wire(),
        ownerId,
        null,
        Actor.SYSTEM_HANDLE,
        preview,
        now,
        activity,
        now,
        null,
        ThreadAgents.Direct.OF_A_NEW_THREAD.wire());
    db.execute(INSERT_PARTICIPANT_SQL, threadId, ownerId, added);
    ThreadMessages.insertFirstMessage(
        db,
        streamLog,
        channelId,
        threadId,
        firstClientId,
        Actor.SYSTEM_HANDLE,
        now,
        activity,
        true,
        note,
        List.of(),
        List.of());
    return draft.withActivity(activity);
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
                  ChannelAgents.addSorted(thread.participants(), memberToAddId));
          var now = DateTimeUtils.now();
          if (thread.visibility() == Visibility.RESTRICTED) {
            return new Positioned<>(
                addRestrictedParticipant(updated, memberToAddId, now), streamLog.position());
          }
          var since =
              streamLog.append(
                  StreamLog.Audience.thread(thread.channelId(), threadId, null),
                  StreamLog.EventType.THREAD_CHANGED,
                  MessagingObjects.threadObject(updated, false),
                  now);
          db.execute(INSERT_PARTICIPANT_SQL, threadId, memberToAddId, since);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  private Thread addRestrictedParticipant(Thread updated, String memberToAddId, Instant now) {
    var trackNeedsYou = memberToAddId.equals(effectiveNeeds(updated));
    var beforeNeedsYou =
        trackNeedsYou && access.channelNeedsYou(updated.channelId(), memberToAddId);
    var since =
        streamLog.appendMoving(
            StreamLog.Audience.thread(updated.channelId(), updated.id(), updated.participants()),
            StreamLog.EventType.THREAD_CHANGED,
            seq -> MessagingObjects.threadObject(updated.withActivity(seq), false),
            now);
    var moved = updated.withActivity(since);
    db.execute(INSERT_PARTICIPANT_SQL, updated.id(), memberToAddId, since);
    db.execute("UPDATE threads SET activity = ?1 WHERE id = ?2", since, updated.id());
    streamLog.append(
        StreamLog.Audience.person(updated.channelId(), updated.id(), memberToAddId),
        StreamLog.EventType.THREAD_ADDED,
        MessagingObjects.threadObject(forParticipant(moved, memberToAddId), true),
        now);
    if (trackNeedsYou) {
      access.announceNeedsYouFlip(
          streamLog, updated.channelId(), memberToAddId, beforeNeedsYou, now);
    }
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
          var trackNeedsYou =
              thread.visibility() == Visibility.RESTRICTED
                  && memberToRemoveId.equals(effectiveNeeds(thread));
          var beforeNeedsYou =
              trackNeedsYou && access.channelNeedsYou(thread.channelId(), memberToRemoveId);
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
              MessagingObjects.threadObject(updated, false),
              now);
          if (thread.visibility() == Visibility.RESTRICTED) {
            streamLog.append(
                StreamLog.Audience.person(thread.channelId(), threadId, memberToRemoveId),
                StreamLog.EventType.THREAD_REMOVED,
                MessagingObjects.withChannel(
                    MessagingObjects.threadObject(updated, false),
                    thread.channelId(),
                    access.channelUnread(thread.channelId(), memberToRemoveId)),
                now);
            InboxItems.lost(db, streamLog, memberToRemoveId, thread.channelId(), threadId, now);
            if (trackNeedsYou) {
              access.announceNeedsYouFlip(
                  streamLog, thread.channelId(), memberToRemoveId, beforeNeedsYou, now);
            }
          }
          return new Positioned<>(updated, streamLog.position());
        });
  }

  /**
   * Marks {@code threadId} done for {@code personId} alone (person-level done). Idempotent when
   * already done: writes nothing and emits no event. Stays done until explicitly reopened via
   * {@link #reopenThread(String, String)}.
   */
  public Positioned<Thread> doneThread(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.done()) {
            return new Positioned<>(thread, streamLog.position());
          }
          var now = DateTimeUtils.now();
          db.execute(UPSERT_THREAD_DONE_SQL, threadId, personId, now);
          var updated = thread.withDone(true);
          streamLog.append(
              StreamLog.Audience.person(thread.channelId(), threadId, personId),
              StreamLog.EventType.THREAD_CHANGED,
              MessagingObjects.threadObject(updated, true),
              now);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  /**
   * Clears person-level done on {@code threadId} for {@code personId} alone. Idempotent when not
   * done: writes nothing and emits no event.
   */
  public Positioned<Thread> reopenThread(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (!thread.done()) {
            return new Positioned<>(thread, streamLog.position());
          }
          var now = DateTimeUtils.now();
          db.execute(CLEAR_THREAD_DONE_SQL, threadId, personId);
          var updated = thread.withDone(false);
          streamLog.append(
              StreamLog.Audience.person(thread.channelId(), threadId, personId),
              StreamLog.EventType.THREAD_CHANGED,
              MessagingObjects.threadObject(updated, true),
              now);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  private static String effectiveNeeds(Thread thread) {
    if (thread.ask() != null) {
      return thread.ask().to();
    }
    return thread.task() != null ? thread.task().needs() : null;
  }

  private List<String> participantsOf(String threadId) {
    return db.query(
        "SELECT member_id FROM thread_participants WHERE thread_id = ?1 ORDER BY member_id ASC",
        row -> row.text(0),
        threadId);
  }

  private Thread forParticipant(Thread moved, String personId) {
    return db.queryOne(
            "SELECT seq, done_at IS NOT NULL FROM thread_reads"
                + " WHERE thread_id = ?1 AND person_id = ?2",
            row -> moved.withLastReadSeq(row.integer(0)).withDone(row.integer(1) != 0),
            moved.id(),
            personId)
        .orElseGet(() -> moved.withLastReadSeq(0L).withDone(false));
  }

  static ActiveThread mapActiveThread(Sqlite.Row row) {
    return new ActiveThread(mapThread(row), row.integer(39) != 0);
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
        MessagingAccess.parseAgents(row.text(37)),
        ThreadAgents.Direct.of(row.text(15)).orElseThrow(),
        row.integer(16),
        row.text(17),
        row.instant(18),
        row.isNull(19)
            ? null
            : new OpenAsk(new MessageId(row.text(0), row.integer(19)), row.text(20)),
        Computer.map(row, 21),
        Task.map(row, 28),
        new LastMessage(row.integer(6), row.text(7), row.text(8), row.instant(9)),
        row.integer(13),
        row.integer(10),
        row.instant(11),
        row.integer(38) != 0);
  }
}
