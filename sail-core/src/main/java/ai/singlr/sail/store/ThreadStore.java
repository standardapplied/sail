/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.util.Collection;
import java.util.List;
import java.util.Map;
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
  /** Hard invariant: nested child threads cannot exceed depth 2 (root=0, child=1, grandchild=2). */
  public static final int MAX_SPAWN_DEPTH = 2;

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
  public record OpenAsk(MessageId message, String to, String by, String summary) {}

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
      String templateCurrent,
      String runnerId,
      String runnerName,
      String runnerKind,
      int changedFiles,
      boolean keepAlive) {

    /** Whether the thread has this computer still: one gone is none. */
    public boolean present() {
      return state != ComputerStore.State.GONE;
    }

    /** Returns a copy carrying {@code count} changed files since the last checkpoint (N5). */
    public Computer withChangedFiles(int count) {
      return new Computer(
          project,
          workspace,
          state,
          templateVersion,
          since,
          shared,
          templateCurrent,
          runnerId,
          runnerName,
          runnerKind,
          count < 0 ? 0 : count,
          keepAlive);
    }

    /** Returns a copy carrying {@code keep} for long-lived workspace retention. */
    public Computer withKeepAlive(boolean keep) {
      return keep == keepAlive
          ? this
          : new Computer(
              project,
              workspace,
              state,
              templateVersion,
              since,
              shared,
              templateCurrent,
              runnerId,
              runnerName,
              runnerKind,
              changedFiles,
              keep);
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
          row.text(first + 6),
          null,
          null,
          null,
          0,
          false);
    }
  }

  /** The routine whose pinned desk thread this is (K3h, N3, O1), null on ordinary threads. */
  public record RoutineRef(
      String id,
      String slug,
      String name,
      String lastRunStatus,
      Instant lastRunAt,
      Instant nextRunAt,
      int quietBeforeCount,
      Instant quietBeforeSince) {}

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
      boolean done,
      String parentThreadId,
      int spawnDepth,
      Boolean cloakOverride,
      RoutineRef routine,
      boolean crossChannelScope,
      String turnDoing) {

    public Thread {
      agents = agents == null ? List.of() : List.copyOf(agents);
    }

    /** Whether the thread's agent has a turn open: {@code turn} is then its number, else 0. */
    public boolean turnOpen() {
      return turn > 0L;
    }

    /**
     * Whether this thread satisfies the Private Confinement Invariant: {@code restricted}
     * visibility, sole participant equal to its owner, and {@code owner}-only direction.
     */
    public boolean isPrivateOwnerOnly() {
      return visibility == Visibility.RESTRICTED
          && participants.size() == 1
          && participants.contains(ownerId)
          && direct == ThreadAgents.Direct.OWNER;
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
          done,
          parentThreadId,
          spawnDepth,
          cloakOverride,
          routine,
          crossChannelScope,
          turnDoing);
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
          done,
          parentThreadId,
          spawnDepth,
          cloakOverride,
          routine,
          crossChannelScope,
          turnDoing);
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
          done,
          parentThreadId,
          spawnDepth,
          cloakOverride,
          routine,
          crossChannelScope,
          turnDoing);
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
          done,
          parentThreadId,
          spawnDepth,
          cloakOverride,
          routine,
          crossChannelScope,
          turnDoing);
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
          updated,
          parentThreadId,
          spawnDepth,
          cloakOverride,
          routine,
          crossChannelScope,
          turnDoing);
    }

    Thread withTitle(String updated) {
      return new Thread(
          id,
          clientId,
          channelId,
          updated,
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
          done,
          parentThreadId,
          spawnDepth,
          cloakOverride,
          routine,
          crossChannelScope,
          turnDoing);
    }

    Thread withCloakOverride(Boolean updated) {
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
          done,
          parentThreadId,
          spawnDepth,
          updated,
          routine,
          crossChannelScope,
          turnDoing);
    }
  }

  public record ThreadPage(List<Thread> threads, Optional<String> nextToken) {}

  /**
   * An active thread paired with its channel's {@code agents_paused} flag from the same snapshot,
   * so callers like {@code GET /v1/terminals} derive {@code thread_state} without extra queries.
   */
  public record ActiveThread(Thread thread, boolean channelAgentsPaused) {}

  static final String THREADS_FIRST_PAGE_SQL =
      MessagingAccess.threadsSeen(
          "t.channel_id = ?1 AND t.parent_thread_id IS NULL", "ORDER BY t.activity DESC LIMIT ?3");

  static final String THREADS_BEFORE_PAGE_SQL =
      MessagingAccess.threadsSeen(
          "t.channel_id = ?1 AND t.parent_thread_id IS NULL AND t.activity < ?3",
          "ORDER BY t.activity DESC LIMIT ?4");

  static final String RUNNING_THREADS_SQL = MessagingAccess.runningSeen();

  static final String RUNNING_TURNS_THREADS_SQL =
      MessagingAccess.threadsQuery(
          """
          FROM thread_turns u
          CROSS JOIN threads t ON t.id = u.thread_id
          JOIN channels c
            ON c.id = t.channel_id AND c.archived_at IS NULL
          JOIN channel_members m
            ON m.channel_id = t.channel_id AND m.member_id = ?2 AND m.left_at IS NULL
          LEFT JOIN thread_tasks k
            ON k.thread_id = t.id
          LEFT JOIN thread_computers h
            ON h.thread_id = t.id
          LEFT JOIN thread_reads r
            ON r.thread_id = t.id AND r.person_id = ?2
          """
              + TemplateCurrent.OF_A_COMPUTER,
          "",
          "",
          "u.ended_at IS NULL AND u.thread_id > ''",
          "");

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

  /**
   * Count of visible threads with an open agent turn for person {@code ?1}, matching {@code GET
   * /v1/running?filter=turns} (Q2).
   */
  static final String RUNNING_TURNS_COUNT_SQL =
      "SELECT COUNT(*) FROM thread_turns u"
          + " CROSS JOIN threads t ON t.id = u.thread_id"
          + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
          + " JOIN channel_members m"
          + "   ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
          + " WHERE u.ended_at IS NULL AND u.thread_id > '' AND "
          + MessagingAccess.visible("?1");

  static final String UPDATE_THREAD_LAST_SQL =
      """
      UPDATE threads
      SET last_seq = ?1, last_author_id = ?2, last_text = COALESCE(?3, last_text),
          last_at = ?4, activity = ?5
      WHERE id = ?6""";

  /** {@code since} is the position at which the person began to take part in the thread. */
  static final String INSERT_PARTICIPANT_SQL =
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

  final Sqlite db;
  final StreamLog streamLog;
  final MessagingAccess access;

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

  /** Host-internal lookup of one thread's shared state without viewer-specific access checks. */
  public Optional<Thread> findShared(String threadId) {
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () -> db.queryOne(MessagingAccess.THREAD_SHARED_SQL, ThreadStore::mapThread, threadId));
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

  /**
   * Visible threads across all non-archived channels with an open agent turn ({@code GET
   * /v1/running?filter=turns}, Q2/Q4), ordered by {@code (turn.since DESC, id DESC)} so new
   * messages cannot reorder working threads across page boundaries.
   */
  public Positioned<List<Thread>> runningTurns(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = streamLog.position();
          var rows = db.query(RUNNING_TURNS_THREADS_SQL, ThreadStore::mapThread, null, personId);
          var sorted =
              rows.stream()
                  .sorted(
                      (left, right) -> {
                        var leftSince =
                            left.turnSince() == null ? 0L : left.turnSince().toEpochMilli();
                        var rightSince =
                            right.turnSince() == null ? 0L : right.turnSince().toEpochMilli();
                        var bySince = Long.compare(rightSince, leftSince);
                        return bySince != 0 ? bySince : right.id().compareTo(left.id());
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
    return createThread(
        personId, channelId, clientId, title, text, visibility, mentions, agent, false);
  }

  public Created<Thread> createThread(
      String personId,
      String channelId,
      String clientId,
      String title,
      String text,
      Visibility visibility,
      List<String> mentions,
      String agent,
      boolean crossChannelScope) {
    return ThreadCreation.createThread(
        db,
        streamLog,
        access,
        personId,
        channelId,
        clientId,
        title,
        text,
        visibility,
        mentions,
        agent,
        crossChannelScope);
  }

  public Positioned<Thread> addParticipant(String personId, String threadId, String memberToAddId) {
    return ThreadParticipants.addParticipant(
        db, streamLog, access, personId, threadId, memberToAddId);
  }

  public Positioned<Thread> removeParticipant(
      String personId, String threadId, String memberToRemoveId) {
    return ThreadParticipants.removeParticipant(
        db, streamLog, access, personId, threadId, memberToRemoveId);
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
          ThreadHierarchy.announceThreadForPersonInTx(
              db, streamLog, access, personId, updated, now);
          if (thread.parentThreadId() != null) {
            ThreadHierarchy.announceParentForPersonInTx(
                db, streamLog, access, personId, thread.parentThreadId(), now);
          }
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
          ThreadHierarchy.announceThreadForPersonInTx(
              db, streamLog, access, personId, updated, now);
          if (thread.parentThreadId() != null) {
            ThreadHierarchy.announceParentForPersonInTx(
                db, streamLog, access, personId, thread.parentThreadId(), now);
          }
          return new Positioned<>(updated, streamLog.position());
        });
  }

  /**
   * Resolves the effective Cloak privacy setting for a thread: an explicit per-thread override
   * wins, otherwise the company-wide default applies.
   */
  public static boolean effectiveCloak(boolean companyCloakDefault, Boolean threadCloakOverride) {
    return threadCloakOverride != null ? threadCloakOverride : companyCloakDefault;
  }

  /**
   * Resolves effective Cloak status with fail-safe precedence: explicit thread override wins over
   * routine {@code cloak_mode} ({@code "on"} / {@code "off"} / {@code "inherit"}), which falls back
   * to company default.
   */
  public static boolean effectiveCloak(
      boolean companyCloakDefault, String routineCloakMode, Boolean threadCloakOverride) {
    if (threadCloakOverride != null) {
      return threadCloakOverride;
    }
    if ("on".equalsIgnoreCase(routineCloakMode)) {
      return true;
    }
    if ("off".equalsIgnoreCase(routineCloakMode)) {
      return false;
    }
    return companyCloakDefault;
  }

  /**
   * Creates a proactive root thread (with {@code last_seq = 0}, {@code agent_handed = 0}, and no
   * synthetic human chat message) and attaches {@code agent} when offered in {@code channelId}.
   */
  public Thread createProactiveThread(
      String personId, String channelId, String title, Visibility visibility, String agent) {
    return ThreadHierarchy.createProactiveThread(
        db, streamLog, access, personId, channelId, title, visibility, agent);
  }

  /**
   * Creates a child thread nested under {@code parentThreadId} inside one write transaction,
   * enforcing caller visibility of the parent, active membership in the target channel, and {@code
   * spawn_depth = parent.spawnDepth() + 1 <= MAX_SPAWN_DEPTH}.
   */
  public Thread createChild(
      String channelId, String parentThreadId, String title, String creatorId) {
    return ThreadHierarchy.createChild(
        db, streamLog, access, channelId, parentThreadId, title, creatorId, null, false);
  }

  /**
   * Creates a child thread nested under {@code parentThreadId} and atomically resolves and attaches
   * {@code agent} (or the target channel's default agent when {@code agent} is null) inside the
   * same write transaction so an invalid or unoffered agent never leaves an orphan child thread.
   */
  public Thread createChildWithAgent(
      String channelId, String parentThreadId, String title, String creatorId, String agent) {
    return ThreadHierarchy.createChild(
        db, streamLog, access, channelId, parentThreadId, title, creatorId, agent, true);
  }

  /**
   * Sets or clears ({@code null} to inherit company default) the per-thread Cloak override for
   * {@code personId} (must be the thread's owner or an active company admin with visibility of the
   * thread). Emits a shared {@code thread.changed} event only when the stored override changes.
   */
  public Positioned<Thread> setCloakOverride(
      String personId, String threadId, Boolean cloakOverride) {
    return ThreadHierarchy.setCloakOverride(
        db, streamLog, access, personId, threadId, cloakOverride);
  }

  /**
   * Direct child threads of {@code parentThreadId} visible to {@code personId}, ordered by {@code
   * created_at DESC, id DESC}.
   */
  public List<Thread> listChildren(String personId, String parentThreadId) {
    return ThreadHierarchy.listChildren(db, access, personId, parentThreadId);
  }

  /** Paged direct child threads of {@code parentThreadId} visible to {@code personId}. */
  public Positioned<ThreadPage> childrenPage(
      String personId, String parentThreadId, String before, Integer limit) {
    return ThreadHierarchy.listChildrenPage(
        db, streamLog, access, personId, parentThreadId, before, limit);
  }

  /**
   * Batched visible child-thread counts for {@code parentIds} using {@code idx_threads_parent}
   * without N+1 round-trips; parents with zero visible children are absent from the returned map.
   */
  public Map<String, Integer> childCounts(String personId, Collection<String> parentIds) {
    return ThreadHierarchy.childCounts(db, personId, parentIds);
  }

  static ActiveThread mapActiveThread(Sqlite.Row row) {
    return new ActiveThread(mapThread(row), row.integer(50) != 0);
  }

  static Thread mapThread(Sqlite.Row row) {
    return RoutineDeskThread.mapThread(row);
  }
}
