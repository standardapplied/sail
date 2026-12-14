/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.util.Arrays;
import java.util.Objects;
import java.util.Optional;

/**
 * The agent taking part in a thread and who directs it, over SQLite: someone who would direct it
 * putting one in, its owner taking it out, and the owner's setting of who else may direct it. Every
 * write runs in one {@code BEGIN IMMEDIATE} transaction and appends one shared {@code
 * thread.changed}.
 */
public final class ThreadAgents {

  public enum Direct {
    OWNER("owner"),
    PARTICIPANTS("participants");

    /**
     * Who directs a new thread's agent until its owner says otherwise: the owner alone, since the
     * agent works in the owner's workspace on the owner's sign-in.
     */
    public static final Direct OF_A_NEW_THREAD = OWNER;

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

  static final String SET_AGENT_SQL =
      "UPDATE threads SET agent = ?1, agent_handed = ?2 WHERE id = ?3";

  static final String INSERT_THREAD_AGENT_SQL =
      "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
          + " VALUES (?1, ?2, ?3,"
          + " MAX(?4, COALESCE((SELECT MAX(joined_at) FROM thread_agents WHERE thread_id = ?1), 0) + 1))";

  private static final String LATEST_REMAINING_AGENT_SQL =
      "SELECT agent, handed FROM thread_agents WHERE thread_id = ?1"
          + " ORDER BY joined_at DESC, agent DESC LIMIT 1";

  private static final String OPEN_TURN_AGENT_SQL =
      """
      SELECT COALESCE(u.agent, t.agent)
      FROM threads t
      LEFT JOIN thread_turns u ON u.thread_id = t.id AND u.ended_at IS NULL
      WHERE t.id = ?1 AND COALESCE(u.agent, t.agent) IS NOT NULL""";

  private record RemainingAgent(String agent, long handed) {}

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public ThreadAgents(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
  }

  public Positioned<ThreadStore.Thread> addAgent(String personId, String threadId, String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (thread.agents().contains(agent)) {
            return new Positioned<>(thread, streamLog.position());
          }
          if (!access.mayAdd(personId, threadId, agent)) {
            throw new MessagingRefusedException(
                "Only this thread's owner adds an agent to it. Ask them to, or start a thread of"
                    + " your own.");
          }
          if (!ChannelAgents.offered(db, thread.channelId()).contains(agent)) {
            throw new IllegalArgumentException(
                "Agent '" + agent + "' is not offered in this channel.");
          }
          var joinedAt = DateTimeUtils.now().toEpochMilli();
          db.execute(INSERT_THREAD_AGENT_SQL, threadId, agent, thread.last().seq(), joinedAt);
          db.execute(SET_AGENT_SQL, agent, thread.last().seq(), threadId);
          return new Positioned<>(announceThreadChanged(personId, threadId), streamLog.position());
        });
  }

  public Positioned<ThreadStore.Thread> removeAgent(
      String personId, String threadId, String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (!thread.ownerId().equals(personId)) {
            throw new MessagingRefusedException("Only the thread's owner takes its agent out.");
          }
          if (!thread.agents().contains(agent)) {
            return new Positioned<>(thread, streamLog.position());
          }
          db.execute(
              "DELETE FROM thread_agents WHERE thread_id = ?1 AND agent = ?2", threadId, agent);
          if (agent.equals(thread.agent())) {
            var remaining =
                db.queryOne(
                    LATEST_REMAINING_AGENT_SQL,
                    row -> new RemainingAgent(row.text(0), row.integer(1)),
                    threadId);
            db.execute(
                SET_AGENT_SQL,
                remaining.map(RemainingAgent::agent).orElse(null),
                remaining.map(RemainingAgent::handed).orElse(0L),
                threadId);
          }
          return new Positioned<>(announceThreadChanged(personId, threadId), streamLog.position());
        });
  }

  public Positioned<ThreadStore.Thread> setDirect(String personId, String threadId, Direct direct) {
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
          db.execute(
              "UPDATE threads SET direct = ?1, direct_since = last_seq WHERE id = ?2",
              direct.wire(),
              threadId);
          return new Positioned<>(announceThreadChanged(personId, threadId), streamLog.position());
        });
  }

  public boolean participating(String threadId, String agent) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    return db.read(
        () ->
            db.queryOne(
                    "SELECT 1 FROM thread_agents WHERE thread_id = ?1 AND agent = ?2",
                    row -> row.integer(0),
                    threadId,
                    agent)
                .isPresent());
  }

  /** Whether {@code personId} may direct specific agent {@code agent} in {@code threadId}. */
  public boolean mayDirect(String personId, String threadId, String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    return db.read(() -> access.mayAdd(personId, threadId, agent));
  }

  /**
   * The agent of {@code threadId}'s open turn, or {@code threads.agent} when no turn is open, if
   * {@code personId} may direct it; empty otherwise.
   */
  public Optional<String> directableOpenTurnAgent(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () ->
            db.queryOne(OPEN_TURN_AGENT_SQL, row -> row.text(0), threadId)
                .filter(agent -> access.mayAdd(personId, threadId, agent)));
  }

  static long handedOf(Sqlite db, String threadId, String agent) {
    return db.queryOne(
            "SELECT handed FROM thread_agents WHERE thread_id = ?1 AND agent = ?2",
            row -> row.integer(0),
            threadId,
            agent)
        .orElse(0L);
  }

  /**
   * Whether the owner of {@code threadId} still acts in it, as {@code personId} who sees the thread
   * is told when they may not direct its agent: once the owner does not, nobody directs it.
   */
  public boolean ownerActs(String personId, String threadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.read(
        () ->
            access
                .threadDirect(personId, threadId)
                .map(MessagingAccess.DirectAccess::ownerActs)
                .orElse(false));
  }

  private ThreadStore.Thread announceThreadChanged(String personId, String threadId) {
    var updated = access.requireThread(personId, threadId);
    var restrictedTo =
        updated.visibility() == ThreadStore.Visibility.RESTRICTED ? updated.participants() : null;
    streamLog.append(
        StreamLog.Audience.thread(updated.channelId(), threadId, restrictedTo),
        StreamLog.EventType.THREAD_CHANGED,
        MessagingObjects.threadObject(updated, false),
        DateTimeUtils.now());
    return updated;
  }
}
