/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Thread nesting ({@code parent_thread_id}, {@code spawn_depth <= MAX_SPAWN_DEPTH}) and per-thread
 * Cloak overrides backing {@link ThreadStore}.
 */
final class ThreadHierarchy {

  private static final int CHILD_COUNTS_BATCH_SIZE = 200;

  private static final String INSERT_CHILD_THREAD_SQL =
      "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
          + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
          + " agent, direct, agent_handed, parent_thread_id, spawn_depth, cloak_override)"
          + " VALUES (?1, ?2, ?3, ?4, ?5, NULL, 0, ?6, '', ?7, ?8, ?9, ?10, ?11, 0,"
          + " ?12, ?13, NULL)";

  private static final String INSERT_PROACTIVE_THREAD_SQL =
      "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
          + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
          + " agent, direct, agent_handed, parent_thread_id, spawn_depth, cloak_override)"
          + " VALUES (?1, ?2, ?3, ?4, ?5, NULL, 0, ?6, '', ?7, ?8, ?9, ?10, ?11, 0, NULL, 0, NULL)";

  private static final String ACTIVE_ADMIN_SQL =
      "SELECT 1 FROM fdes WHERE id = ?1 AND role = 'admin' AND status = 'active'";

  private ThreadHierarchy() {}

  static ThreadStore.Thread createChild(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String channelId,
      String parentThreadId,
      String title,
      String creatorId,
      String agent,
      boolean resolveDefaultAgent) {
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requireThreadId(parentThreadId);
    var cleanTitle = MessagingLimits.requireTitle(title);
    MessagingLimits.requirePersonId(creatorId, "Creator id");
    if (agent != null && !ChannelAgents.NONE.equals(agent)) {
      MessagingLimits.requirePersonId(agent, "Agent id");
    }
    return db.transaction(
        () -> {
          var parent = access.requireThread(creatorId, parentThreadId);
          var parentAccess = access.requireChannelMember(creatorId, parent.channelId());
          var targetAccess =
              parent.channelId().equals(channelId)
                  ? parentAccess
                  : access.requireChannelMember(creatorId, channelId);
          if (parent.spawnDepth() >= ThreadStore.MAX_SPAWN_DEPTH) {
            throw new IllegalArgumentException(
                "Maximum spawn depth (" + ThreadStore.MAX_SPAWN_DEPTH + ") exceeded.");
          }
          var initialAgents =
              agent != null || resolveDefaultAgent
                  ? ChannelAgents.resolveInitialAgents(
                      db, channelId, targetAccess.defaultAgent(), List.of(), agent)
                  : List.<String>of();
          if (resolveDefaultAgent && initialAgents.isEmpty()) {
            throw new IllegalArgumentException(
                "No agent could be attached to child thread: specify --agent or set a channel"
                    + " default agent.");
          }
          var activeAgent = initialAgents.isEmpty() ? null : initialAgents.getLast();
          var nextDepth = parent.spawnDepth() + 1;
          var vis = parent.visibility();
          var participants =
              vis == ThreadStore.Visibility.RESTRICTED
                  ? restrictedParticipants(db, channelId, parent.participants(), creatorId)
                  : List.of(creatorId);
          var threadId = Ids.newId().toString();
          var now = DateTimeUtils.now();
          var draft =
              new ThreadStore.Thread(
                  threadId,
                  null,
                  channelId,
                  cleanTitle,
                  vis,
                  creatorId,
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
                  new ThreadStore.LastMessage(0L, creatorId, "", now),
                  0L,
                  0L,
                  now,
                  false,
                  parentThreadId,
                  nextDepth,
                  null);
          var audience =
              StreamLog.Audience.thread(
                  channelId,
                  threadId,
                  vis == ThreadStore.Visibility.RESTRICTED ? participants : null);
          var activity =
              streamLog.appendMoving(
                  audience,
                  StreamLog.EventType.THREAD_ADDED,
                  seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
                  now);
          db.execute(
              INSERT_CHILD_THREAD_SQL,
              threadId,
              channelId,
              cleanTitle,
              vis.wire(),
              creatorId,
              creatorId,
              now,
              activity,
              now,
              activeAgent,
              ThreadAgents.Direct.OF_A_NEW_THREAD.wire(),
              parentThreadId,
              nextDepth);
          for (var i = 0; i < initialAgents.size(); i++) {
            db.execute(
                ThreadAgents.INSERT_THREAD_AGENT_SQL,
                threadId,
                initialAgents.get(i),
                0L,
                now.toEpochMilli() + i);
          }
          for (var participant : participants) {
            db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, participant, activity);
          }
          return draft.withActivity(activity);
        });
  }

  static ThreadStore.Thread createProactiveThread(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String channelId,
      String title,
      ThreadStore.Visibility visibility,
      String agent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    var cleanTitle = MessagingLimits.requireTitle(title);
    var vis = visibility == null ? ThreadStore.Visibility.CHANNEL : visibility;
    if (agent != null && !ChannelAgents.NONE.equals(agent)) {
      MessagingLimits.requirePersonId(agent, "Agent id");
    }
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var initialAgents =
              ChannelAgents.resolveInitialAgents(
                  db, channelId, channelAccess.defaultAgent(), List.of(), agent);
          var activeAgent = initialAgents.isEmpty() ? null : initialAgents.getLast();
          var threadId = Ids.newId().toString();
          var now = DateTimeUtils.now();
          var participants = List.of(personId);
          var draft =
              new ThreadStore.Thread(
                  threadId,
                  null,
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
                  new ThreadStore.LastMessage(0L, personId, "", now),
                  0L,
                  0L,
                  now,
                  false,
                  null,
                  0,
                  null);
          var audience =
              StreamLog.Audience.thread(
                  channelId,
                  threadId,
                  vis == ThreadStore.Visibility.RESTRICTED ? participants : null);
          var activity =
              streamLog.appendMoving(
                  audience,
                  StreamLog.EventType.THREAD_ADDED,
                  seq -> MessagingObjects.threadObject(draft.withActivity(seq), false),
                  now);
          db.execute(
              INSERT_PROACTIVE_THREAD_SQL,
              threadId,
              channelId,
              cleanTitle,
              vis.wire(),
              personId,
              personId,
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
          db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, personId, activity);
          return draft.withActivity(activity);
        });
  }

  static Positioned<ThreadStore.Thread> setCloakOverride(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String threadId,
      Boolean cloakOverride) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    return db.transaction(
        () -> {
          var current = access.requireThread(personId, threadId);
          access.requireChannelMember(personId, current.channelId());
          if (!current.ownerId().equals(personId) && !isActiveAdmin(db, personId)) {
            throw new MessagingRefusedException(
                "Only the thread's owner or a company admin changes its Cloak setting.");
          }
          if (Objects.equals(current.cloakOverride(), cloakOverride)) {
            return new Positioned<>(current, streamLog.position());
          }
          db.execute(
              "UPDATE threads SET cloak_override = ?1 WHERE id = ?2",
              cloakOverride == null ? null : (cloakOverride ? 1 : 0),
              threadId);
          var updated = current.withCloakOverride(cloakOverride);
          var restrictedTo =
              updated.visibility() == ThreadStore.Visibility.RESTRICTED
                  ? updated.participants()
                  : null;
          streamLog.append(
              StreamLog.Audience.thread(updated.channelId(), threadId, restrictedTo),
              StreamLog.EventType.THREAD_CHANGED,
              MessagingObjects.threadObject(updated, false),
              DateTimeUtils.now());
          return new Positioned<>(updated, streamLog.position());
        });
  }

  static List<ThreadStore.Thread> listChildren(
      Sqlite db, MessagingAccess access, String personId, String parentThreadId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(parentThreadId);
    return db.read(
        () -> {
          var parent = access.requireThread(personId, parentThreadId);
          access.requireChannelMember(personId, parent.channelId());
          return db.query(
              MessagingAccess.THREAD_CHILDREN_SQL,
              ThreadStore::mapThread,
              parentThreadId,
              personId);
        });
  }

  static Map<String, Integer> childCounts(
      Sqlite db, String personId, Collection<String> parentIds) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (parentIds == null || parentIds.isEmpty()) {
      return Map.of();
    }
    var unique = new LinkedHashSet<String>(parentIds.size());
    for (var id : parentIds) {
      MessagingLimits.requireThreadId(id);
      unique.add(id);
    }
    var list = List.copyOf(unique);
    return db.read(
        () -> {
          var counts = new LinkedHashMap<String, Integer>();
          for (var start = 0; start < list.size(); start += CHILD_COUNTS_BATCH_SIZE) {
            var chunk = list.subList(start, Math.min(start + CHILD_COUNTS_BATCH_SIZE, list.size()));
            var sql = childCountsSql(chunk.size());
            var params = new Object[chunk.size() + 1];
            params[0] = personId;
            for (var i = 0; i < chunk.size(); i++) {
              params[i + 1] = chunk.get(i);
            }
            db.query(
                sql,
                row -> {
                  counts.put(row.text(0), (int) row.integer(1));
                  return Boolean.TRUE;
                },
                params);
          }
          return Map.copyOf(counts);
        });
  }

  static String childCountsSql(int count) {
    var placeholders = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 2);
    }
    return "SELECT t.parent_thread_id, COUNT(*)"
        + " FROM threads t"
        + " JOIN channel_members m"
        + "   ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
        + " JOIN channels c"
        + "   ON c.id = t.channel_id AND c.archived_at IS NULL"
        + " WHERE t.parent_thread_id IS NOT NULL"
        + "   AND t.parent_thread_id IN ("
        + placeholders
        + ") AND "
        + MessagingAccess.visible("?1")
        + " GROUP BY t.parent_thread_id";
  }

  private static boolean isActiveAdmin(Sqlite db, String personId) {
    return db.queryOne(ACTIVE_ADMIN_SQL, row -> row.integer(0), personId).isPresent();
  }

  /**
   * Keeps only parent participants who are active members of the target channel, always including
   * {@code creatorId}, in sorted order with no duplicates.
   */
  private static List<String> restrictedParticipants(
      Sqlite db, String channelId, List<String> parentParticipants, String creatorId) {
    var active = new LinkedHashSet<String>();
    for (var memberId : parentParticipants) {
      if (memberId.equals(creatorId)
          || db.queryOne(
                  "SELECT 1 FROM channel_members"
                      + " WHERE channel_id = ?1 AND member_id = ?2 AND left_at IS NULL",
                  row -> row.integer(0),
                  channelId,
                  memberId)
              .isPresent()) {
        active.add(memberId);
      }
    }
    active.add(creatorId);
    return active.stream().sorted().toList();
  }
}
