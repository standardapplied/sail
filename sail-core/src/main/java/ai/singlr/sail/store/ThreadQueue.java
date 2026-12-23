/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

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
      String threadId,
      String activeAgent,
      ThreadAgents.Direct direct,
      String ownerId,
      boolean ownerActs,
      long directSince,
      List<TurnRouting.AgentHanded> agents) {

    long minHanded() {
      var min = Long.MAX_VALUE;
      for (var agent : agents) {
        if (agent.handed() < min) {
          min = agent.handed();
        }
      }
      return min == Long.MAX_VALUE ? 0L : min;
    }
  }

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

  /**
   * Batched lookup of the newest visible artifact display name ({@code filename} or {@code title})
   * per child thread for {@code personId} via {@code idx_artifacts_thread} (N5), chunked at {@value
   * #BATCH_SIZE}. Never exposes another person's {@code person}-scoped artifact or an unauthorized
   * {@code channel}-scoped artifact.
   */
  public Map<String, String> latestArtifacts(String personId, Collection<String> threadIds) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (threadIds == null || threadIds.isEmpty()) {
      return Map.of();
    }
    var unique = new LinkedHashSet<String>(threadIds.size());
    for (var id : threadIds) {
      MessagingLimits.requireThreadId(id);
      unique.add(id);
    }
    var ids = List.copyOf(unique);
    return db.read(
        () -> {
          var result = new LinkedHashMap<String, String>();
          for (var start = 0; start < ids.size(); start += BATCH_SIZE) {
            var chunk = ids.subList(start, Math.min(start + BATCH_SIZE, ids.size()));
            var values = new StringBuilder();
            var params = new Object[chunk.size() + 1];
            params[0] = personId;
            for (var i = 0; i < chunk.size(); i++) {
              if (i > 0) {
                values.append(", ");
              }
              values.append("(?").append(i + 2).append(')');
              params[i + 1] = chunk.get(i);
            }
            var sql =
                "WITH targets(thread_id) AS (VALUES "
                    + values
                    + ") SELECT t.thread_id,"
                    + " (SELECT COALESCE(NULLIF(a.filename, ''), a.title)"
                    + "  FROM artifacts a"
                    + "  WHERE a.thread_id = t.thread_id"
                    + "    AND (a.scope = 'thread'"
                    + "         OR (a.scope = 'person' AND a.owner_id = ?1)"
                    + "         OR (a.scope = 'channel' AND EXISTS ("
                    + "             SELECT 1 FROM channel_members cm"
                    + "             WHERE cm.channel_id = a.channel_id AND cm.member_id = ?1"
                    + "               AND cm.left_at IS NULL))"
                    + "         OR a.scope = 'company')"
                    + "  ORDER BY a.updated_at DESC, a.id DESC"
                    + "  LIMIT 1)"
                    + " FROM targets t";
            db.query(
                sql,
                row -> {
                  var name = row.text(1);
                  if (name != null && !name.isBlank()) {
                    result.put(row.text(0), name);
                  }
                  return Boolean.TRUE;
                },
                params);
          }
          return Map.copyOf(result);
        });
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
            var agent =
                new TurnRouting.AgentHanded(
                    row.text(1), row.integer(2), row.integer(3), row.integer(4));
            var existing = laggingByThread.get(threadId);
            if (existing == null) {
              var list = new ArrayList<TurnRouting.AgentHanded>();
              list.add(agent);
              laggingByThread.put(
                  threadId,
                  new CandidateThread(
                      threadId,
                      row.text(5),
                      ThreadAgents.Direct.of(row.text(6)).orElseThrow(),
                      row.text(7),
                      row.integer(8) != 0,
                      row.integer(9),
                      list));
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
    var activeIds =
        laggingByThread.values().stream()
            .filter(CandidateThread::ownerActs)
            .map(CandidateThread::threadId)
            .toList();
    if (activeIds.isEmpty()) {
      return Map.of();
    }
    var candidatesByThread = new LinkedHashMap<String, List<TurnRouting.Candidate>>();
    var windowCountByThread = new HashMap<String, Integer>();
    for (var start = 0; start < activeIds.size(); start += BATCH_SIZE) {
      var chunk = activeIds.subList(start, Math.min(start + BATCH_SIZE, activeIds.size()));
      var sql = queuedCandidatesSql(chunk.size());
      var params = new Object[chunk.size() * 2];
      for (var i = 0; i < chunk.size(); i++) {
        var id = chunk.get(i);
        params[i * 2] = id;
        params[i * 2 + 1] = laggingByThread.get(id).minHanded();
      }
      db.query(
          sql,
          row -> {
            var threadId = row.text(0);
            var seen = windowCountByThread.getOrDefault(threadId, 0);
            if (seen >= MessagingLimits.TURN_WAITING_MAX) {
              return Boolean.TRUE;
            }
            windowCountByThread.put(threadId, seen + 1);
            if (row.integer(6) == 0) {
              return Boolean.TRUE;
            }
            var list = candidatesByThread.computeIfAbsent(threadId, ignored -> new ArrayList<>());
            var authorId = row.text(2);
            list.add(
                new TurnRouting.Candidate(
                    row.integer(1),
                    authorId,
                    authorId,
                    authorId,
                    row.text(3),
                    null,
                    Mentions.decode(row.text(4)),
                    List.of(),
                    row.instant(5)));
            return Boolean.TRUE;
          },
          params);
    }
    var result = new LinkedHashMap<String, List<Entry>>();
    for (var entry : candidatesByThread.entrySet()) {
      var ct = laggingByThread.get(entry.getKey());
      var candidates = entry.getValue();
      if (ct == null || candidates.isEmpty()) {
        continue;
      }
      var byAuthor = new HashMap<String, Optional<MessagingAccess.DirectAccess>>();
      for (var msg : candidates) {
        byAuthor.computeIfAbsent(
            msg.authorId(),
            authorId ->
                Optional.of(
                    new MessagingAccess.DirectAccess(
                        ct.activeAgent(),
                        ct.direct(),
                        ct.ownerId().equals(authorId),
                        ct.ownerActs(),
                        ct.directSince())));
      }
      var queued =
          TurnRouting.queuedAgents(
              byAuthor, ct.threadId(), ct.activeAgent(), ct.agents(), candidates);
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
    var placeholders = placeholders(count);
    return "SELECT ta.thread_id, ta.agent, ta.handed, ta.joined_at,"
        + " COALESCE(ta.priority_at, 0), t.agent, t.direct, t.owner_id, "
        + MessagingAccess.OWNER_ACTS
        + ", t.direct_since"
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

  static String queuedCandidatesSql(int count) {
    var values = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        values.append(", ");
      }
      var p1 = i * 2 + 1;
      var p2 = p1 + 1;
      values.append("(?").append(p1).append(", ?").append(p2).append(')');
    }
    return "WITH targets(thread_id, min_handed) AS (VALUES "
        + values
        + ") SELECT m.thread_id, m.seq, m.author_id, m.text, m.target_agents, m.at,"
        + " CASE WHEN m.turn IS NULL"
        + "           AND cm.member_id IS NOT NULL"
        + "           AND "
        + MessagingAccess.MAY_BE_HANDED
        + "           AND "
        + MessagingAccess.visible("m.author_id")
        + "      THEN 1 ELSE 0 END AS directable"
        + " FROM targets tg"
        + " JOIN threads t ON t.id = tg.thread_id"
        + " JOIN messages m ON m.thread_id = tg.thread_id AND m.seq > tg.min_handed"
        + " LEFT JOIN channel_members cm"
        + "   ON cm.channel_id = t.channel_id AND cm.member_id = m.author_id AND cm.left_at IS NULL"
        + " WHERE m.kind = 'text'"
        + "   AND (m.turn IS NOT NULL OR "
        + MessagingAccess.MAY_BE_HANDED
        + ")"
        + " ORDER BY m.thread_id ASC, m.seq DESC";
  }

  private static String placeholders(int count) {
    var sb = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        sb.append(", ");
      }
      sb.append('?').append(i + 1);
    }
    return sb.toString();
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
