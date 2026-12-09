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
 * The agent taking part in a thread and who directs it, over SQLite: putting one in, its owner
 * taking it out, and the owner's setting of who else may direct it. Every write runs in one {@code
 * BEGIN IMMEDIATE} transaction and appends one shared {@code thread.changed}.
 */
public final class ThreadAgents {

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

  static final String SET_AGENT_SQL =
      "UPDATE threads SET agent = ?1, agent_handed = ?2 WHERE id = ?3";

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
          if (!agent.equals(thread.agent())) {
            return new Positioned<>(thread, streamLog.position());
          }
          db.execute(SET_AGENT_SQL, null, 0L, threadId);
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
