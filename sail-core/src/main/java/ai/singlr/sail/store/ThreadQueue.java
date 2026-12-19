/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Derived per-thread agent turn queue ({@code thread.queue}) and idempotent queue controls ({@code
 * :run-now} and queue removal) backed by {@code thread_agents.handed}, {@code
 * thread_agents.priority_at}, and {@code thread_queue_actions}.
 */
public final class ThreadQueue {

  private static final int BATCH_SIZE = 200;

  /** Batched visible child-thread counts (total and currently running) for a parent thread. */
  public record ChildCounts(int count, int running) {
    public static final ChildCounts ZERO = new ChildCounts(0, 0);
  }

  /** One queued agent entry exposed on {@code thread.queue} in exact next-to-run order. */
  public record Entry(
      String agent, String message, String author, String textPreview, Instant at) {}

  /** Outcome of {@link #runNow}: {@code interruptOpenTurn} tells the caller to stop the current. */
  public record RunNowResult(
      Positioned<ThreadStore.Thread> thread, boolean replayed, boolean interruptOpenTurn) {}

  private record CandidateThread(
      String threadId, String activeAgent, List<TurnRouting.AgentHanded> agents) {}

  private record ExistingAction(String action, String agent) {}

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;

  public ThreadQueue(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
  }

  /** Batched visible child-thread counts (total and currently running) for {@code parentIds}. */
  public Map<String, ChildCounts> childStats(String personId, Collection<String> parentIds) {
    return ThreadHierarchy.childStats(db, personId, parentIds);
  }

  /** Batched queue lookup for a page of threads (zero per-row queries when no agent lags). */
  public Map<String, List<Entry>> forThreads(Collection<String> threadIds) {
    return forThreads(db, access, threadIds);
  }

  /** Single-thread queue lookup for thread detail and {@code thread.changed} events. */
  public List<Entry> forThread(String threadId) {
    return forThread(db, access, threadId);
  }

  static List<Entry> forThread(Sqlite db, MessagingAccess access, String threadId) {
    return forThreads(db, access, List.of(threadId)).getOrDefault(threadId, List.of());
  }

  static Map<String, List<Entry>> forThreads(
      Sqlite db, MessagingAccess access, Collection<String> threadIds) {
    if (threadIds == null || threadIds.isEmpty()) {
      return Map.of();
    }
    var unique = new LinkedHashSet<String>(threadIds.size());
    for (var id : threadIds) {
      MessagingLimits.requireThreadId(id);
      unique.add(id);
    }
    var ids = List.copyOf(unique);
    return db.read(() -> forThreadsInTx(db, access, ids));
  }

  static Map<String, List<Entry>> forThreadsInTx(
      Sqlite db, MessagingAccess access, List<String> ids) {
    var laggingByThread = new LinkedHashMap<String, CandidateThread>();
    for (var start = 0; start < ids.size(); start += BATCH_SIZE) {
      var chunk = ids.subList(start, Math.min(start + BATCH_SIZE, ids.size()));
      var sql = laggingAgentsSql(chunk.size());
      var params = chunk.toArray(new Object[0]);
      db.query(
          sql,
          row -> {
            var threadId = row.text(0);
            var activeAgent = row.text(5);
            var agent =
                new TurnRouting.AgentHanded(
                    row.text(1), row.integer(2), row.integer(3), row.integer(4));
            var existing = laggingByThread.get(threadId);
            if (existing == null) {
              var list = new ArrayList<TurnRouting.AgentHanded>();
              list.add(agent);
              laggingByThread.put(threadId, new CandidateThread(threadId, activeAgent, list));
            } else {
              existing.agents().add(agent);
            }
            return Boolean.TRUE;
          },
          params);
    }
    if (laggingByThread.isEmpty()) {
      return Map.of();
    }
    var result = new LinkedHashMap<String, List<Entry>>();
    for (var ct : laggingByThread.values()) {
      var minHanded =
          ct.agents().stream().mapToLong(TurnRouting.AgentHanded::handed).min().orElse(0L);
      var candidates = TurnStore.queryCandidates(db, ct.threadId(), minHanded, Long.MAX_VALUE);
      if (candidates.isEmpty()) {
        continue;
      }
      var queued =
          TurnRouting.queuedAgents(
              access, ct.threadId(), ct.activeAgent(), ct.agents(), candidates);
      if (!queued.isEmpty()) {
        var entries =
            queued.stream()
                .map(
                    q ->
                        new Entry(
                            q.agent().agent(),
                            new MessageId(ct.threadId(), q.earliestMessage().seq()).format(),
                            q.earliestMessage().authorId(),
                            MessagingLimits.preview(q.earliestMessage().text()),
                            q.earliestMessage().at()))
                .toList();
        result.put(ct.threadId(), entries);
      }
    }
    return Map.copyOf(result);
  }

  /**
   * Pins {@code agent} at the front of {@code threadId}'s queue so it runs immediately once any
   * open turn stops. Idempotent per {@code (threadId, personId, clientId)}.
   */
  public RunNowResult runNow(String personId, String threadId, String agent, String clientId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    MessagingLimits.requireClientId(clientId);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var existing = findActionInTx(threadId, personId, clientId);
          if (existing != null) {
            if ("run_now".equals(existing.action()) && agent.equals(existing.agent())) {
              return new RunNowResult(new Positioned<>(thread, streamLog.position()), true, false);
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another queue action.");
          }
          if (!thread.agents().contains(agent)) {
            throw MessagingNotFoundException.threadAgent();
          }
          var direct = access.threadDirect(personId, threadId);
          if (!direct.map(d -> d.wouldDirect(agent)).orElse(false)) {
            throw new MessagingRefusedException("You cannot direct this agent in this thread.");
          }
          var queued =
              thread.turnOpen()
                  ? forThreadsInTx(db, access, List.of(threadId)).getOrDefault(threadId, List.of())
                  : List.<Entry>of();
          var isQueued = queued.stream().anyMatch(e -> agent.equals(e.agent()));
          var interruptOpen = isQueued && thread.turnOpen() && !agent.equals(thread.turnAgent());
          if (interruptOpen && !direct.map(d -> d.wouldDirect(thread.turnAgent())).orElse(false)) {
            throw new MessagingRefusedException(
                "You cannot interrupt the currently working agent in this thread.");
          }
          var now = DateTimeUtils.now();
          db.execute(
              "INSERT INTO thread_queue_actions"
                  + " (thread_id, person_id, client_id, action, agent, at)"
                  + " VALUES (?1, ?2, ?3, 'run_now', ?4, ?5)",
              threadId,
              personId,
              clientId,
              agent,
              now);
          if (!isQueued) {
            return new RunNowResult(new Positioned<>(thread, streamLog.position()), false, false);
          }
          db.execute(
              "UPDATE thread_agents"
                  + " SET priority_at = CASE WHEN agent = ?2 THEN ?3 ELSE NULL END"
                  + " WHERE thread_id = ?1",
              threadId,
              agent,
              now.toEpochMilli());
          var updated = access.requireThread(personId, threadId);
          announceThreadChangedWithQueue(db, streamLog, access, updated, now);
          return new RunNowResult(
              new Positioned<>(updated, streamLog.position()), false, interruptOpen);
        });
  }

  /**
   * Drops queued messages for {@code agent} in {@code threadId} by advancing its watermark to
   * {@code threads.last_seq} without removing {@code agent} from the thread or deleting human
   * messages. Idempotent per {@code (threadId, personId, clientId)}.
   */
  public Positioned<ThreadStore.Thread> removeQueued(
      String personId, String threadId, String agent, String clientId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePersonId(agent, "Agent id");
    MessagingLimits.requireClientId(clientId);
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          var existing = findActionInTx(threadId, personId, clientId);
          if (existing != null) {
            if ("cancel".equals(existing.action()) && agent.equals(existing.agent())) {
              return new Positioned<>(thread, streamLog.position());
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another queue action.");
          }
          if (!thread.agents().contains(agent)) {
            throw MessagingNotFoundException.threadAgent();
          }
          var direct = access.threadDirect(personId, threadId);
          if (!direct.map(d -> d.wouldDirect(agent)).orElse(false)) {
            throw new MessagingRefusedException("You cannot direct this agent in this thread.");
          }
          var now = DateTimeUtils.now();
          db.execute(
              "INSERT INTO thread_queue_actions"
                  + " (thread_id, person_id, client_id, action, agent, at)"
                  + " VALUES (?1, ?2, ?3, 'cancel', ?4, ?5)",
              threadId,
              personId,
              clientId,
              agent,
              now);
          db.execute(
              "UPDATE thread_agents"
                  + " SET handed = (SELECT last_seq FROM threads WHERE id = ?1), priority_at = NULL"
                  + " WHERE thread_id = ?1 AND agent = ?2",
              threadId,
              agent);
          db.execute(
              "UPDATE threads SET agent_handed = last_seq WHERE id = ?1 AND agent = ?2",
              threadId,
              agent);
          var updated = access.requireThread(personId, threadId);
          announceThreadChangedWithQueue(db, streamLog, access, updated, now);
          return new Positioned<>(updated, streamLog.position());
        });
  }

  static Map<String, Object> enrichShared(
      Sqlite db, MessagingAccess access, ThreadStore.Thread thread, Map<String, Object> payload) {
    if (thread.turnOpen() && !thread.agents().isEmpty()) {
      var queue =
          forThreadsInTx(db, access, List.of(thread.id())).getOrDefault(thread.id(), List.of());
      MessagingObjects.withQueue(payload, queue);
    }
    var summary = ThreadHierarchy.childCountsSharedSummary(db, thread);
    MessagingObjects.withChildCounts(payload, summary.counts());
    return payload;
  }

  static Map<String, Object> enrichForPerson(
      Sqlite db,
      MessagingAccess access,
      String personId,
      ThreadStore.Thread thread,
      Map<String, Object> payload) {
    if (thread.turnOpen() && !thread.agents().isEmpty()) {
      var queue =
          forThreadsInTx(db, access, List.of(thread.id())).getOrDefault(thread.id(), List.of());
      MessagingObjects.withQueue(payload, queue);
    }
    var counts = ThreadHierarchy.childStats(db, personId, List.of(thread.id())).get(thread.id());
    MessagingObjects.withChildCounts(payload, counts);
    return payload;
  }

  static void announceThreadChangedWithQueue(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      ThreadStore.Thread updated,
      Instant at) {
    var restrictedTo =
        updated.visibility() == ThreadStore.Visibility.RESTRICTED ? updated.participants() : null;
    var payload = MessagingObjects.threadObject(updated, false);
    if (updated.turnOpen() && !updated.agents().isEmpty()) {
      var queue =
          forThreadsInTx(db, access, List.of(updated.id())).getOrDefault(updated.id(), List.of());
      MessagingObjects.withQueue(payload, queue);
    }
    var summary = ThreadHierarchy.childCountsSharedSummary(db, updated);
    MessagingObjects.withChildCounts(payload, summary.counts());
    streamLog.append(
        StreamLog.Audience.thread(updated.channelId(), updated.id(), restrictedTo),
        StreamLog.EventType.THREAD_CHANGED,
        payload,
        at);
    if (summary.hasNarrowed()) {
      for (var viewerId : ThreadHierarchy.narrowedChildViewers(db, updated)) {
        ThreadHierarchy.announceParentForPersonInTx(
            db, streamLog, access, viewerId, updated.id(), at);
      }
    }
  }

  static String laggingAgentsSql(int count) {
    var placeholders = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 1);
    }
    return "SELECT ta.thread_id, ta.agent, ta.handed, ta.joined_at,"
        + " COALESCE(ta.priority_at, 0), t.agent"
        + " FROM thread_agents ta"
        + " JOIN threads t ON t.id = ta.thread_id"
        + " WHERE ta.thread_id IN ("
        + placeholders
        + ") AND ta.handed < t.last_seq"
        + " AND EXISTS ("
        + "   SELECT 1 FROM thread_turns u"
        + "   WHERE u.thread_id = ta.thread_id AND u.ended_at IS NULL)"
        + " AND EXISTS ("
        + "   SELECT 1 FROM messages m"
        + "   WHERE m.thread_id = ta.thread_id AND m.seq > ta.handed"
        + "     AND m.kind = 'text' AND m.turn IS NULL)"
        + " ORDER BY ta.thread_id, ta.joined_at ASC, ta.agent ASC";
  }

  private ExistingAction findActionInTx(String threadId, String personId, String clientId) {
    return db.queryOne(
            "SELECT action, agent FROM thread_queue_actions"
                + " WHERE thread_id = ?1 AND person_id = ?2 AND client_id = ?3",
            row -> new ExistingAction(row.text(0), row.text(1)),
            threadId,
            personId,
            clientId)
        .orElse(null);
  }
}
