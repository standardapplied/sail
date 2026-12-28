/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * The single messaging visibility rule: a person accesses a channel only as an active member
 * ({@code left_at IS NULL}), and a thread only as an active member of its channel and, when
 * restricted, a participant. No admin bypass exists; every refusal answers as absent.
 */
public final class MessagingAccess {

  record ChannelAccess(
      String channelId,
      String channelName,
      long readThrough,
      String createdBy,
      String defaultAgent,
      boolean agentsPaused,
      ChannelStore.Notifications notifications,
      boolean pinned) {}

  /**
   * What a post needs of the thread it is made in. {@code unread} is whether the caller has yet to
   * read the thread to its end.
   */
  record ThreadAccess(
      String channelId,
      long lastSeq,
      List<String> restrictedTo,
      String agent,
      List<String> agents,
      boolean unread,
      DirectAccess direct,
      boolean turnOpen,
      boolean root,
      boolean autoTitle) {}

  /**
   * What deciding who directs a thread's agent needs. {@code directSince} is the thread's newest
   * message when its owner last changed who directs.
   */
  record DirectAccess(
      String agent,
      ThreadAgents.Direct direct,
      boolean callerIsOwner,
      boolean ownerActs,
      long directSince) {

    /** Whether the caller may direct the thread's agent under the one direction rule. */
    boolean mayDirect() {
      return agent != null
          && ownerActs
          && (callerIsOwner || direct.effective(agent) == ThreadAgents.Direct.PARTICIPANTS);
    }

    /**
     * Whether the caller would direct {@code offered} were it the thread's agent, which is who may
     * put it there: an agent is never armed for its owner by someone it would not listen to.
     */
    boolean wouldDirect(String offered) {
      return new DirectAccess(offered, direct, callerIsOwner, ownerActs, directSince).mayDirect();
    }

    /** Whether the caller's message {@code seq} is handed to participating agent {@code target}. */
    boolean handsFor(String target, long seq) {
      return wouldDirect(target) && (callerIsOwner || seq > directSince);
    }
  }

  /**
   * The part of {@link DirectAccess#hands} a query decides of message {@code m} of thread {@code
   * t}, so that a bound on how many messages are read counts only those that may be handed: its
   * author owns the thread, or the owner lets the others direct and it was written since. Every
   * message {@code hands} takes passes it; {@code hands} decides the rest (the agent's harness,
   * whether the owner still acts, whether the author still posts there).
   */
  static final String MAY_BE_HANDED =
      "(m.author_id = t.owner_id OR (t.direct = 'participants' AND m.seq > t.direct_since))";

  /**
   * Whether the person the SQL expression {@code person} names may see thread {@code t}: every
   * query that reads threads for a person carries this one predicate.
   */
  static String visible(String person) {
    return """
        (t.visibility = 'channel'
         OR EXISTS (
             SELECT 1
             FROM thread_participants p
             WHERE p.thread_id = t.id AND p.member_id = %s))"""
        .formatted(person);
  }

  /**
   * Whether the person {@code person} names could see thread {@code t} when the stream stood at
   * {@code seq}, and still can: a restricted thread only from the position they began to take part
   * at. A replay delivers by this, so it sends what the open stream would have sent and nothing the
   * person joined too late for, which they read with the thread instead.
   */
  static String visibleSince(String person, String seq) {
    return """
        (t.visibility = 'channel'
         OR EXISTS (
             SELECT 1
             FROM thread_participants p
             WHERE p.thread_id = t.id AND p.member_id = %s AND p.since <= %s))"""
        .formatted(person, seq);
  }

  /** The seq the person's own row holds for thread {@code t}: 0 with no row. */
  static String ownRead(String person) {
    return """
        COALESCE(
            (SELECT r.seq
             FROM thread_reads r
             WHERE r.thread_id = t.id AND r.person_id = %s), 0)"""
        .formatted(person);
  }

  /**
   * Whether thread {@code t}, active above {@code mark}, holds a message {@code person} sees and
   * has not read. The mark covers every message at or below it, but nothing of a restricted thread
   * the person began to take part in after it; a restricted thread's activity also rises when
   * someone is added to it, so its newest message is asked for its own place.
   */
  static String unread(String person, String mark) {
    return """
        t.last_seq > %1$s
        AND (t.visibility = 'channel'
             OR EXISTS (
                 SELECT 1
                 FROM thread_participants p
                 WHERE p.thread_id = t.id AND p.member_id = %2$s
                   AND (p.since > %3$s
                        OR (SELECT x.event
                            FROM messages x
                            WHERE x.thread_id = t.id AND x.seq = t.last_seq) > %3$s)))"""
        .formatted(ownRead(person), person, mark);
  }

  static final String VISIBLE = visible("?2");

  /**
   * Joins {@code a}, the oldest ask of thread {@code t}'s open turn {@code u} that is neither
   * answered nor withdrawn, to the thread it is in: a walk of that turn's own messages, from above
   * what it was handed, and none when no turn is open. An ask is withdrawn as its turn ends, so no
   * other is open.
   */
  private static final String OPEN_ASK =
      """
      LEFT JOIN messages a
        ON a.thread_id = t.id
       AND a.seq = (SELECT o.seq
                    FROM messages o
                    WHERE o.thread_id = t.id AND o.seq > u.handed_to AND o.turn = u.turn
                      AND %s
                    ORDER BY o.seq ASC
                    LIMIT 1)"""
          .formatted(AskDetail.open("o"));

  /** The columns of {@link #OPEN_ASK}'s ask: its seq, target, asking agent, and detail JSON. */
  private static final String OPEN_ASK_COLUMNS =
      "a.seq AS open_ask, json_extract(a.detail, '$.ask.to') AS open_ask_to";

  /**
   * Correlated desk-routine summary for a thread: id/slug/name plus effective {@code next_run_at}
   * (while enabled), latest run {@code (status, at)}, and quiet checks since the newest loud wake
   * via {@code idx_routines_thread}, {@code idx_routine_triggers_routine}, and {@code
   * idx_routine_runs_routine} (K3h, N3, O1).
   */
  private static final String ROUTINE_REF_SQL =
      """
      (SELECT json_object(
           'id', rt.id,
           'slug', rt.slug,
           'name', rt.name,
           'next_run_at', CASE WHEN rt.enabled != 0 THEN rt.next_run_at END,
           'trigger_next_run_at', CASE WHEN rt.enabled != 0 THEN
               (SELECT MIN(tr.next_run_at)
                FROM routine_triggers tr
                WHERE tr.routine_id = rt.id AND tr.enabled != 0
                  AND tr.kind = 'schedule' AND tr.next_run_at IS NOT NULL)
           END,
           'last_run', json(
               (SELECT json_object('status', rr.status, 'at', COALESCE(rr.ended_at, rr.started_at))
                FROM routine_runs rr
                WHERE rr.routine_id = rt.id
                ORDER BY rr.started_at DESC, rr.id DESC
                LIMIT 1)),
           'quiet_before', json(
               (SELECT CASE WHEN COUNT(*) > 0
                            THEN json_object(
                                'count', COUNT(*), 'since', MIN(COALESCE(q.ended_at, q.started_at)))
                       END
                FROM routine_runs q
                WHERE q.routine_id = rt.id
                  AND q.status IN ('noop', 'skipped_precheck')
                  AND q.started_at >= COALESCE(
                      (SELECT l.started_at
                       FROM routine_runs l
                       WHERE l.routine_id = rt.id
                         AND (l.status IN ('completed', 'failed', 'budget_exceeded')
                              OR l.woke_at IS NOT NULL)
                       ORDER BY l.started_at DESC, l.id DESC
                       LIMIT 1),
                      -1)
                  AND (q.started_at > COALESCE(
                           (SELECT l.started_at
                            FROM routine_runs l
                            WHERE l.routine_id = rt.id
                              AND (l.status IN ('completed', 'failed', 'budget_exceeded')
                                   OR l.woke_at IS NOT NULL)
                            ORDER BY l.started_at DESC, l.id DESC
                            LIMIT 1),
                           -1)
                       OR q.id > COALESCE(
                           (SELECT l.id
                            FROM routine_runs l
                            WHERE l.routine_id = rt.id
                              AND (l.status IN ('completed', 'failed', 'budget_exceeded')
                                   OR l.woke_at IS NOT NULL)
                            ORDER BY l.started_at DESC, l.id DESC
                            LIMIT 1),
                           '')))))
       FROM routines rt
       WHERE rt.thread_id = t.id
       ORDER BY rt.created_at ASC, rt.id ASC
       LIMIT 1)""";

  /**
   * The threads the person {@code ?2} names sees among those {@code where} picks, each as {@code
   * ThreadStore#mapThread} reads it. How far they have read one is the greater of their own row and
   * what their channel mark covers: the whole thread when it has not been active since, and
   * otherwise its messages up to the mark, found walking back from the newest, so past no more than
   * the unread ones. {@code tail} orders and limits them.
   */
  static String threadsSeen(String where, String tail) {
    return threadsQuery(
        """
        FROM threads t
        JOIN channel_members m
          ON m.channel_id = t.channel_id AND m.member_id = ?2 AND m.left_at IS NULL
        LEFT JOIN thread_turns u
          ON u.thread_id = t.id AND u.ended_at IS NULL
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
        where,
        tail);
  }

  /**
   * The disjoint set of thread ids active for {@code person} — either their own computer starting
   * or running, or any thread with an open agent turn (not already emitted by the first branch).
   * Drives from {@code idx_thread_computers_up} and {@code idx_thread_turns_open} with no scans or
   * temp B-trees.
   */
  static String runningActive(String person) {
    return """
        (SELECT h0.thread_id
         FROM thread_computers h0
         CROSS JOIN threads t0 ON t0.id = h0.thread_id
         WHERE h0.state IN ('starting', 'running') AND t0.owner_id = %1$s
         UNION ALL
         SELECT u0.thread_id
         FROM thread_turns u0
         CROSS JOIN threads t0 ON t0.id = u0.thread_id
         LEFT JOIN thread_computers h0 ON h0.thread_id = u0.thread_id
         WHERE u0.ended_at IS NULL AND u0.thread_id > ''
           AND (t0.owner_id <> %1$s OR h0.state IS NULL
                OR h0.state NOT IN ('starting', 'running')))"""
        .formatted(person);
  }

  /**
   * The running threads seen by {@code ?2}: caller's own starting/running computers plus visible
   * threads with an open agent turn, mapped through {@link ThreadStore#mapThread} with column 50
   * carrying {@code channels.agents_paused}.
   */
  static String runningSeen() {
    return threadsQuery(
        "FROM "
            + runningActive("?2")
            + " active"
            + """
             CROSS JOIN threads t ON t.id = active.thread_id
            JOIN channels c
              ON c.id = t.channel_id
            JOIN channel_members m
              ON m.channel_id = t.channel_id AND m.member_id = ?2 AND m.left_at IS NULL
            LEFT JOIN thread_turns u
              ON u.thread_id = t.id AND u.ended_at IS NULL
            LEFT JOIN thread_tasks k
              ON k.thread_id = t.id
            LEFT JOIN thread_computers h
              ON h.thread_id = t.id
            LEFT JOIN thread_reads r
              ON r.thread_id = t.id AND r.person_id = ?2
            """
            + TemplateCurrent.OF_A_COMPUTER,
        ", s.agents_paused",
        ", (c.agents_paused != 0 OR (SELECT agents_paused FROM catalog) != 0) AS agents_paused",
        "1 = 1",
        "");
  }

  /**
   * The tasks the person {@code ?2} names sees on a channel's board, driving from {@code
   * thread_tasks} through {@code idx_thread_tasks_board} and carrying the same columns as {@link
   * #threadsSeen} plus column 45 ({@code task_blocked_by}) and column 46 ({@code
   * task_board_order}), so {@link ThreadStore#mapThread} maps both under the one {@link #VISIBLE}
   * predicate.
   */
  static String boardSeen(String where, String tail) {
    return threadsQuery(
        """
        FROM thread_tasks k
        CROSS JOIN threads t ON t.id = k.thread_id
        JOIN channel_members m
          ON m.channel_id = t.channel_id AND m.member_id = ?2 AND m.left_at IS NULL
        LEFT JOIN thread_turns u
          ON u.thread_id = t.id AND u.ended_at IS NULL
        LEFT JOIN thread_computers h
          ON h.thread_id = t.id
        LEFT JOIN thread_reads r
          ON r.thread_id = t.id AND r.person_id = ?2
        """
            + TemplateCurrent.OF_A_COMPUTER,
        ", s.task_blocked_by, s.task_board_order",
        """
        , (SELECT group_concat(w.waits_for)
           FROM task_waits w
           JOIN thread_tasks dep ON dep.thread_id = w.waits_for
           WHERE w.thread_id = t.id AND dep.stage <> 'done') AS task_blocked_by,
          k.board_order AS task_board_order""",
        where,
        tail);
  }

  static String threadsQuery(
      String fromClause, String extraOuter, String extraInner, String where, String tail) {
    return """
        SELECT s.id, s.client_id, s.channel_id, s.title, s.visibility, s.owner_id,
               s.last_seq, s.last_author_id, s.last_text, s.last_at, s.activity, s.created_at,
               s.participants,
               MAX(s.own,
                   CASE WHEN s.activity <= s.covers THEN s.last_seq
                        WHEN s.covers = 0 OR s.own = s.last_seq THEN s.own
                        ELSE COALESCE(
                            (SELECT x.seq
                             FROM messages x
                             WHERE x.thread_id = s.id AND x.event <= s.covers
                             ORDER BY x.seq DESC
                             LIMIT 1), 0)
                   END) AS last_read_seq,
               s.agent, s.direct,
               s.open_turn, s.open_turn_agent, s.open_turn_since,
               s.open_ask, s.open_ask_to,
               s.computer_project, s.computer_workspace, s.computer_state,
               s.computer_template_version, s.computer_since, s.computer_shared,
               s.computer_template_current,
               s.task_stage, s.task_stage_at, s.task_accountable, s.task_needs, s.task_claimant,
               s.task_claimed_at, s.task_limit_cents, s.task_limit_seconds, s.task_waits_for,
               s.agents, s.done, s.parent_thread_id, s.spawn_depth, s.cloak_override,
               s.routine_ref, s.runner_ref, s.cross_channel_scope,
               s.open_turn_doing, s.open_ask_by, s.open_ask_detail, s.computer_changed_files,
               s.computer_keep_alive%s
        FROM (SELECT t.id, t.client_id, t.channel_id, t.title, t.visibility, t.owner_id,
                     t.last_seq, t.last_author_id, t.last_text, t.last_at, t.activity,
                     t.created_at,
                     (SELECT group_concat(p.member_id)
                      FROM thread_participants p
                      WHERE p.thread_id = t.id) AS participants,
                     COALESCE(r.seq, 0) AS own,
                     CASE WHEN t.visibility = 'channel' THEN m.read_through
                          ELSE COALESCE(
                              (SELECT CASE WHEN m.read_through >= p.since
                                           THEN m.read_through ELSE 0 END
                               FROM thread_participants p
                               WHERE p.thread_id = t.id AND p.member_id = ?2), 0)
                     END AS covers,
                     t.agent, t.direct,
                     u.turn AS open_turn, u.agent AS open_turn_agent, u.since AS open_turn_since,
                     %s,
                     h.project AS computer_project, h.workspace AS computer_workspace,
                     h.state AS computer_state, h.template_version AS computer_template_version,
                     h.since AS computer_since, h.shared AS computer_shared,
                     %s AS computer_template_current,
                     k.stage AS task_stage, k.stage_at AS task_stage_at,
                     k.accountable AS task_accountable,
                     k.needs AS task_needs, k.claimant AS task_claimant,
                     k.claimed_at AS task_claimed_at, k.limit_cents AS task_limit_cents,
                     k.limit_seconds AS task_limit_seconds,
                     (SELECT group_concat(w.waits_for)
                      FROM task_waits w
                      WHERE w.thread_id = t.id) AS task_waits_for,
                     (SELECT group_concat(ta.agent || ':' || ta.joined_at)
                      FROM thread_agents ta
                      WHERE ta.thread_id = t.id) AS agents,
                     (r.done_at IS NOT NULL) AS done,
                     t.parent_thread_id, t.spawn_depth, t.cloak_override,
                     %s AS routine_ref,
                     %s AS runner_ref, t.cross_channel_scope,
                     u.doing AS open_turn_doing, a.author_id AS open_ask_by,
                     a.detail AS open_ask_detail, h.changed_files AS computer_changed_files,
                     h.keep_alive AS computer_keep_alive%s
              %s
              %s
              WHERE %s AND %s
              %s) s"""
        .formatted(
            extraOuter,
            OPEN_ASK_COLUMNS,
            TemplateCurrent.COLUMN,
            ROUTINE_REF_SQL,
            TemplateCurrent.RUNNER_REF_SQL,
            extraInner,
            fromClause,
            OPEN_ASK,
            where,
            VISIBLE,
            tail);
  }

  /**
   * Writes the person {@code ?2} names a row of their own for each thread {@code where} picks that
   * they have read further than their row says: what a mark covered, kept when the mark will no
   * longer cover it.
   */
  static String keepReads(String where) {
    return "INSERT INTO thread_reads (thread_id, person_id, seq)"
        + " SELECT id, ?2, last_read_seq FROM ("
        + threadsSeen(where, "")
        + ") WHERE last_read_seq > 0"
        + " ON CONFLICT (thread_id, person_id) DO UPDATE SET seq = excluded.seq"
        + " WHERE excluded.seq > thread_reads.seq";
  }

  private static final String MEMBER_OF_THREADS_CHANNEL =
      """
      FROM threads t
      JOIN channel_members m
        ON m.channel_id = t.channel_id AND m.member_id = ?2 AND m.left_at IS NULL
      WHERE t.id = ?1 AND
      """
          + VISIBLE;

  static final String CHANNEL_ACCESS_SQL =
      """
      SELECT c.id, c.name, m.read_through, c.created_by, c.default_agent, c.agents_paused,
             m.notifications, m.pinned
      FROM channel_members m
      JOIN channels c ON c.id = m.channel_id
      WHERE m.channel_id = ?1 AND m.member_id = ?2 AND m.left_at IS NULL AND c.archived_at IS NULL""";

  /**
   * Whom a restricted thread {@code t} is told to, NULL for one its whole channel sees. A
   * restricted thread nobody takes part in any more answers the empty text, never NULL: its events
   * reach nobody, not the channel.
   */
  static final String RESTRICTED_PARTICIPANTS_SQL =
      "CASE WHEN t.visibility = 'restricted'"
          + " THEN COALESCE((SELECT group_concat(p.member_id)"
          + " FROM thread_participants p WHERE p.thread_id = t.id), '') END";

  static final String THREAD_AUDIENCE_SQL =
      "SELECT t.channel_id, t.visibility, "
          + RESTRICTED_PARTICIPANTS_SQL
          + " FROM threads t WHERE t.id = ?1";

  /**
   * Whether the person the SQL expression {@code person} names still acts in thread {@code t}:
   * active on the roster, a member of its channel who has not left, and still seeing the thread (a
   * person who left the channel and came back is no participant of a restricted thread).
   */
  static String acts(String person) {
    return "EXISTS (SELECT 1 FROM channel_members om"
        + " JOIN fdes f ON f.id = om.member_id"
        + " WHERE om.channel_id = t.channel_id AND om.member_id = "
        + person
        + " AND om.left_at IS NULL AND f.status = 'active' AND "
        + visible(person)
        + ")";
  }

  /** Whether the owner of thread {@code t} still acts in it ({@link #acts}). */
  static final String OWNER_ACTS = acts("t.owner_id");

  static final String THREAD_ACCESS_SQL =
      "SELECT t.channel_id, t.last_seq, "
          + RESTRICTED_PARTICIPANTS_SQL
          + ", t.agent, (SELECT group_concat(ta.agent || ':' || ta.joined_at)"
          + " FROM thread_agents ta WHERE ta.thread_id = t.id)"
          + ", (t.activity > m.read_through AND "
          + unread("?2", "m.read_through")
          + "), t.direct, t.owner_id = ?2, "
          + OWNER_ACTS
          + ", t.direct_since"
          + ", EXISTS (SELECT 1 FROM thread_turns u WHERE u.thread_id = t.id AND u.ended_at IS NULL)"
          + ", t.parent_thread_id IS NULL, t.auto_title != 0 "
          + MEMBER_OF_THREADS_CHANNEL;

  /**
   * What deciding who directs thread {@code ?1}'s agent needs, for the person {@code ?2} names when
   * they may post in it: the agent, the setting, whether they own the thread, whether its owner
   * still acts in it ({@link #OWNER_ACTS}), and the thread's newest message when the setting last
   * changed.
   */
  static final String THREAD_DIRECT_SQL =
      "SELECT t.agent, t.direct, t.owner_id = ?2, "
          + OWNER_ACTS
          + ", t.direct_since "
          + MEMBER_OF_THREADS_CHANNEL;

  /**
   * Thread {@code ?1} as a shared stream event reads it, with no person caller and {@code
   * last_read_seq} zeroed (omitted on shared events); carries the same columns as {@link
   * #threadsSeen} so {@link ThreadStore#mapThread} maps both.
   */
  static final String THREAD_SHARED_SQL =
      """
      SELECT t.id, t.client_id, t.channel_id, t.title, t.visibility, t.owner_id,
             t.last_seq, t.last_author_id, t.last_text, t.last_at, t.activity, t.created_at,
             (SELECT group_concat(p.member_id)
              FROM thread_participants p
              WHERE p.thread_id = t.id) AS participants,
             0 AS last_read_seq,
             t.agent, t.direct,
             u.turn, u.agent, u.since,
             %s,
             h.project, h.workspace, h.state, h.template_version, h.since, h.shared,
             %s,
             k.stage, k.stage_at, k.accountable, k.needs, k.claimant, k.claimed_at,
             k.limit_cents, k.limit_seconds,
             (SELECT group_concat(w.waits_for)
              FROM task_waits w
              WHERE w.thread_id = t.id),
             (SELECT group_concat(ta.agent || ':' || ta.joined_at)
              FROM thread_agents ta
              WHERE ta.thread_id = t.id),
             0 AS done,
             t.parent_thread_id, t.spawn_depth, t.cloak_override,
             %s,
             %s,
             t.cross_channel_scope,
             u.doing, a.author_id, a.detail, h.changed_files, h.keep_alive
      FROM threads t
      LEFT JOIN thread_turns u
        ON u.thread_id = t.id AND u.ended_at IS NULL
      LEFT JOIN thread_tasks k
        ON k.thread_id = t.id
      LEFT JOIN thread_computers h
        ON h.thread_id = t.id
      %s
      %s
      WHERE t.id = ?1"""
          .formatted(
              OPEN_ASK_COLUMNS,
              TemplateCurrent.COLUMN,
              ROUTINE_REF_SQL,
              TemplateCurrent.RUNNER_REF_SQL,
              TemplateCurrent.OF_A_COMPUTER,
              OPEN_ASK);

  /** Direct child threads of {@code ?1} visible to {@code ?2}, ordered deterministically. */
  static final String THREAD_CHILDREN_SQL =
      threadsSeen(
          "t.parent_thread_id = ?1 AND t.parent_thread_id IS NOT NULL",
          "ORDER BY t.created_at DESC, t.id DESC");

  /**
   * First page of direct child threads of {@code ?1} visible to {@code ?2}, limited to {@code ?3}.
   */
  static final String THREAD_CHILDREN_FIRST_PAGE_SQL =
      threadsSeen(
          "t.parent_thread_id = ?1 AND t.parent_thread_id IS NOT NULL",
          "ORDER BY t.created_at DESC, t.id DESC LIMIT ?3");

  /**
   * Next page of direct child threads of {@code ?1} visible to {@code ?2} strictly before {@code
   * (?3, ?4)}, limited to {@code ?5}.
   */
  static final String THREAD_CHILDREN_BEFORE_PAGE_SQL =
      threadsSeen(
          "t.parent_thread_id = ?1 AND t.parent_thread_id IS NOT NULL"
              + " AND (t.created_at, t.id) < (?3, ?4)",
          "ORDER BY t.created_at DESC, t.id DESC LIMIT ?5");

  static final String THREAD_DETAIL_SQL = threadsSeen("t.id = ?1", "");

  private final Sqlite db;

  public MessagingAccess(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  ChannelAccess requireChannelMember(String personId, String channelId) {
    requireInScope();
    return db.queryOne(
            CHANNEL_ACCESS_SQL,
            row ->
                new ChannelAccess(
                    row.text(0),
                    row.text(1),
                    row.integer(2),
                    row.text(3),
                    row.text(4),
                    row.integer(5) != 0,
                    ChannelStore.Notifications.of(row.text(6)).orElseThrow(),
                    row.integer(7) != 0),
            channelId,
            personId)
        .orElseThrow(MessagingNotFoundException::channel);
  }

  /** Verifies that {@code personId} is an active member of {@code channelId} in scope. */
  public void checkChannelMember(String personId, String channelId) {
    requireChannelMember(personId, channelId);
  }

  Sqlite db() {
    return db;
  }

  ThreadAccess requireThreadAccess(String personId, String threadId) {
    requireInScope();
    return db.queryOne(
            THREAD_ACCESS_SQL,
            row -> {
              var agent = row.text(3);
              var direct =
                  new DirectAccess(
                      agent,
                      ThreadAgents.Direct.of(row.text(6)).orElseThrow(),
                      row.integer(7) != 0,
                      row.integer(8) != 0,
                      row.integer(9));
              return new ThreadAccess(
                  row.text(0),
                  row.integer(1),
                  parseRestrictedTo(row.text(2)),
                  agent,
                  parseAgents(row.text(4)),
                  row.integer(5) != 0,
                  direct,
                  row.integer(10) != 0,
                  row.integer(11) != 0,
                  row.integer(12) != 0);
            },
            threadId,
            personId)
        .orElseThrow(MessagingNotFoundException::thread);
  }

  Optional<DirectAccess> threadDirect(String personId, String threadId) {
    requireInScope();
    return db.queryOne(
        THREAD_DIRECT_SQL,
        row ->
            new DirectAccess(
                row.text(0),
                ThreadAgents.Direct.of(row.text(1)).orElseThrow(),
                row.integer(2) != 0,
                row.integer(3) != 0,
                row.integer(4)),
        threadId,
        personId);
  }

  /** Whether {@code personId} may put {@code agent} in thread {@code threadId}, or direct it. */
  boolean mayAdd(String personId, String threadId, String agent) {
    return threadDirect(personId, threadId).map(direct -> direct.wouldDirect(agent)).orElse(false);
  }

  static List<String> parseParticipants(String raw) {
    return raw == null || raw.isEmpty()
        ? List.of()
        : Arrays.stream(raw.split(",")).sorted().toList();
  }

  /**
   * Parses {@code group_concat(agent || ':' || joined_at)} from {@code thread_agents} into harness
   * names ordered by {@code joined_at ASC, agent ASC}.
   */
  static List<String> parseAgents(String raw) {
    if (raw == null || raw.isEmpty()) {
      return List.of();
    }
    record Entry(String agent, long joinedAt) {}
    return Arrays.stream(raw.split(","))
        .map(
            pair -> {
              var sep = pair.lastIndexOf(':');
              return new Entry(pair.substring(0, sep), Long.parseLong(pair.substring(sep + 1)));
            })
        .sorted(Comparator.comparingLong(Entry::joinedAt).thenComparing(Entry::agent))
        .map(Entry::agent)
        .toList();
  }

  private static List<String> parseRestrictedTo(String raw) {
    return raw == null ? null : parseParticipants(raw);
  }

  /**
   * Whether {@code channelId} holds a thread {@code personId} sees and has not read to its end, as
   * {@code GET /v1/me} answers it, searched from the member's bound ({@code unread_above}).
   */
  boolean channelUnread(String channelId, String personId) {
    requireInScope();
    return db.queryOne(ChannelStore.CHANNEL_UNREAD_SQL, row -> row.integer(0), channelId, personId)
            .orElse(0L)
        != 0;
  }

  boolean channelNeedsYou(String channelId, String personId) {
    requireInScope();
    return ChannelNeedsYou.of(db, channelId, personId);
  }

  void announceNeedsYouFlip(
      StreamLog streamLog, String channelId, String personId, boolean was, Instant now) {
    requireInScope();
    ChannelNeedsYou.announceFlip(db, streamLog, channelId, personId, was, now);
  }

  ThreadStore.Thread requireThread(String personId, String threadId) {
    requireInScope();
    return db.queryOne(THREAD_DETAIL_SQL, ThreadStore::mapThread, threadId, personId)
        .orElseThrow(MessagingNotFoundException::thread);
  }

  private void requireInScope() {
    if (!db.inScope()) {
      throw new IllegalStateException(
          "Messaging access must be checked inside the read snapshot or write transaction it"
              + " guards.");
    }
  }
}
