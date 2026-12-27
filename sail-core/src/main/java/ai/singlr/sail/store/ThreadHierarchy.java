/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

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
          + " agent, direct, agent_handed, parent_thread_id, spawn_depth, cloak_override,"
          + " auto_title)"
          + " VALUES (?1, ?2, ?3, ?4, ?5, NULL, 0, ?6, '', ?7, ?8, ?9, ?10, ?11, 0, NULL, 0,"
          + " NULL, ?12)";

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
                      db, creatorId, channelId, targetAccess.defaultAgent(), List.of(), agent)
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
                  null,
                  null,
                  false,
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
            ThreadAgents.insertAgent(
                db, threadId, initialAgents.get(i), 0L, now.toEpochMilli() + i);
          }
          for (var participant : participants) {
            db.execute(ThreadStore.INSERT_PARTICIPANT_SQL, threadId, participant, activity);
          }
          var created = draft.withActivity(activity);
          var emitSpawnNote = coversParentAudience(created, parent);
          var flippedParentViewers =
              emitSpawnNote
                  ? CountsChanged.readViewersOfRootThread(db, parentThreadId, "")
                  : List.<String>of();
          if (emitSpawnNote) {
            var parentRestrictedTo =
                parent.visibility() == ThreadStore.Visibility.RESTRICTED
                    ? parent.participants()
                    : null;
            var parentAudience =
                StreamLog.Audience.thread(parent.channelId(), parentThreadId, parentRestrictedTo);
            var detail = new LinkedHashMap<String, Object>();
            detail.put("reason", "subthread_spawned");
            detail.put("child_thread_id", threadId);
            detail.put("child_title", cleanTitle);
            if (activeAgent != null) {
              detail.put("child_agent", activeAgent);
            }
            var spawnNote =
                new ThreadMessages.Message(
                    new MessageId(parentThreadId, parent.last().seq() + 1L),
                    Ids.newId().toString(),
                    parentThreadId,
                    parent.last().seq() + 1L,
                    activeAgent != null ? activeAgent : creatorId,
                    now,
                    ThreadMessages.MessageKind.NOTE,
                    "Started sub-thread: " + cleanTitle,
                    List.of(),
                    null,
                    null,
                    null,
                    null,
                    YamlUtil.dumpJson(detail),
                    0L);
            MessageWrite.into(db, streamLog, parentAudience, spawnNote, List.of(), false, "");
          }
          announceParentForChildInTx(db, streamLog, access, created, now);
          if (!flippedParentViewers.isEmpty()) {
            CountsChanged.announceForPeople(db, streamLog, flippedParentViewers, now);
          }
          return created;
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
                  db, personId, channelId, channelAccess.defaultAgent(), List.of(), agent);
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
                  null,
                  null,
                  false,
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
              ThreadAgents.Direct.OF_A_NEW_THREAD.wire(),
              cleanTitle.isBlank() ? 1 : 0);
          for (var i = 0; i < initialAgents.size(); i++) {
            ThreadAgents.insertAgent(
                db, threadId, initialAgents.get(i), 0L, now.toEpochMilli() + i);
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
          ThreadQueue.announceThreadChangedWithQueue(
              db, streamLog, access, updated, DateTimeUtils.now());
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

  static Positioned<ThreadStore.ThreadPage> listChildrenPage(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String parentThreadId,
      String before,
      Integer limit) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(parentThreadId);
    var cursor = before == null ? null : PageToken.decodePosition(PageToken.Scope.CHILDREN, before);
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    return db.read(
        () -> {
          var parent = access.requireThread(personId, parentThreadId);
          access.requireChannelMember(personId, parent.channelId());
          var position = streamLog.position();
          var rows =
              cursor == null
                  ? db.query(
                      MessagingAccess.THREAD_CHILDREN_FIRST_PAGE_SQL,
                      ThreadStore::mapThread,
                      parentThreadId,
                      personId,
                      pageLimit + 1)
                  : db.query(
                      MessagingAccess.THREAD_CHILDREN_BEFORE_PAGE_SQL,
                      ThreadStore::mapThread,
                      parentThreadId,
                      personId,
                      cursor.millis(),
                      cursor.id(),
                      pageLimit + 1);
          var hasMore = rows.size() > pageLimit;
          var page = hasMore ? rows.subList(0, pageLimit) : rows;
          Optional<String> next =
              hasMore
                  ? Optional.of(
                      PageToken.encodePosition(
                          PageToken.Scope.CHILDREN,
                          new PageToken.Position(
                              0L, page.getLast().createdAt().toEpochMilli(), page.getLast().id())))
                  : Optional.empty();
          return new Positioned<>(new ThreadStore.ThreadPage(page, next), position);
        });
  }

  static Map<String, Integer> childCounts(
      Sqlite db, String personId, Collection<String> parentIds) {
    var stats = childStats(db, personId, parentIds);
    var map = new LinkedHashMap<String, Integer>(stats.size());
    stats.forEach((id, counts) -> map.put(id, counts.count()));
    return Map.copyOf(map);
  }

  static Map<String, ThreadQueue.ChildCounts> childStats(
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
          var counts = new LinkedHashMap<String, ThreadQueue.ChildCounts>();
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
                  counts.put(
                      row.text(0),
                      new ThreadQueue.ChildCounts((int) row.integer(1), (int) row.integer(2)));
                  return Boolean.TRUE;
                },
                params);
          }
          return Map.copyOf(counts);
        });
  }

  record SharedChildSummary(ThreadQueue.ChildCounts counts, boolean hasNarrowed) {
    static final SharedChildSummary EMPTY =
        new SharedChildSummary(ThreadQueue.ChildCounts.ZERO, false);
  }

  /**
   * Whether every viewer of {@code parent} is guaranteed to see {@code child} (same channel, and
   * either channel-visible or a participant superset of a restricted parent).
   */
  static boolean coversParentAudience(ThreadStore.Thread child, ThreadStore.Thread parent) {
    if (!child.channelId().equals(parent.channelId())) {
      return false;
    }
    if (child.visibility() == ThreadStore.Visibility.CHANNEL) {
      return true;
    }
    return parent.visibility() == ThreadStore.Visibility.RESTRICTED
        && child.participants().containsAll(parent.participants());
  }

  static String sharedChildCondition(
      ThreadStore.Visibility parentVisibility, int participantCount, int firstParam) {
    if (parentVisibility == ThreadStore.Visibility.RESTRICTED && participantCount > 0) {
      var placeholders = new StringBuilder();
      for (var i = 0; i < participantCount; i++) {
        if (i > 0) {
          placeholders.append(", ");
        }
        placeholders.append('?').append(firstParam + i);
      }
      return "(t.channel_id = ?2 AND (t.visibility = 'channel'"
          + " OR (SELECT COUNT(*) FROM thread_participants cp"
          + "     WHERE cp.thread_id = t.id AND cp.member_id IN ("
          + placeholders
          + ")) = "
          + participantCount
          + "))";
    }
    return "(t.channel_id = ?2 AND t.visibility = 'channel')";
  }

  static String sharedChildSummarySql(
      ThreadStore.Visibility parentVisibility, int participantCount) {
    var cond = sharedChildCondition(parentVisibility, participantCount, 3);
    return "SELECT COUNT(*),"
        + " COALESCE(SUM(CASE WHEN "
        + cond
        + " THEN 1 ELSE 0 END), 0),"
        + " COALESCE(SUM(CASE WHEN "
        + cond
        + " AND u.thread_id IS NOT NULL THEN 1 ELSE 0 END), 0)"
        + " FROM threads t"
        + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
        + " LEFT JOIN thread_turns u ON u.thread_id = t.id AND u.ended_at IS NULL"
        + " WHERE t.parent_thread_id = ?1 AND t.parent_thread_id IS NOT NULL";
  }

  static SharedChildSummary childCountsSharedSummary(Sqlite db, ThreadStore.Thread parent) {
    var participants =
        parent.visibility() == ThreadStore.Visibility.RESTRICTED
            ? parent.participants()
            : List.<String>of();
    var sql = sharedChildSummarySql(parent.visibility(), participants.size());
    var params = new Object[2 + participants.size()];
    params[0] = parent.id();
    params[1] = parent.channelId();
    for (var i = 0; i < participants.size(); i++) {
      params[2 + i] = participants.get(i);
    }
    return db.queryOne(
            sql,
            row -> {
              var total = row.integer(0);
              var shared = row.integer(1);
              var running = row.integer(2);
              return new SharedChildSummary(
                  new ThreadQueue.ChildCounts((int) shared, (int) running), total > shared);
            },
            params)
        .orElse(SharedChildSummary.EMPTY);
  }

  static List<String> narrowedChildViewers(Sqlite db, ThreadStore.Thread parent) {
    var participants =
        parent.visibility() == ThreadStore.Visibility.RESTRICTED
            ? parent.participants()
            : List.<String>of();
    var cond = sharedChildCondition(parent.visibility(), participants.size(), 4);
    var params = new Object[3 + participants.size()];
    params[0] = parent.id();
    params[1] = parent.channelId();
    params[2] = parent.visibility().wire();
    for (var i = 0; i < participants.size(); i++) {
      params[3 + i] = participants.get(i);
    }
    return db.query(
        "SELECT DISTINCT m.member_id"
            + " FROM threads t"
            + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
            + " JOIN channel_members m"
            + "   ON m.channel_id = t.channel_id AND m.left_at IS NULL"
            + " JOIN channel_members pm"
            + "   ON pm.channel_id = ?2 AND pm.member_id = m.member_id AND pm.left_at IS NULL"
            + " WHERE t.parent_thread_id = ?1 AND t.parent_thread_id IS NOT NULL"
            + "   AND NOT "
            + cond
            + "   AND "
            + MessagingAccess.visible("m.member_id")
            + "   AND (?3 = 'channel'"
            + "        OR EXISTS ("
            + "          SELECT 1 FROM thread_participants pp"
            + "          WHERE pp.thread_id = ?1 AND pp.member_id = m.member_id))"
            + " ORDER BY m.member_id ASC",
        row -> row.text(0),
        params);
  }

  static void announceParentForChildInTx(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      ThreadStore.Thread child,
      Instant now) {
    if (child.parentThreadId() == null) {
      return;
    }
    db.queryOne(MessagingAccess.THREAD_SHARED_SQL, ThreadStore::mapThread, child.parentThreadId())
        .ifPresent(
            parent -> {
              if (coversParentAudience(child, parent)) {
                ThreadQueue.announceThreadChangedWithQueue(db, streamLog, access, parent, now);
                return;
              }
              for (var viewerId : childAndParentViewers(db, child, parent)) {
                announceParentForPersonInTx(db, streamLog, access, viewerId, parent.id(), now);
              }
            });
  }

  private static List<String> childAndParentViewers(
      Sqlite db, ThreadStore.Thread child, ThreadStore.Thread parent) {
    return db.query(
        "SELECT m.member_id"
            + " FROM channel_members m"
            + " JOIN channel_members pm"
            + "   ON pm.channel_id = ?2 AND pm.member_id = m.member_id AND pm.left_at IS NULL"
            + " WHERE m.channel_id = ?1 AND m.left_at IS NULL"
            + "   AND (?3 = 'channel'"
            + "        OR EXISTS ("
            + "          SELECT 1 FROM thread_participants cp"
            + "          WHERE cp.thread_id = ?4 AND cp.member_id = m.member_id))"
            + "   AND (?5 = 'channel'"
            + "        OR EXISTS ("
            + "          SELECT 1 FROM thread_participants pp"
            + "          WHERE pp.thread_id = ?6 AND pp.member_id = m.member_id))"
            + " ORDER BY m.member_id ASC",
        row -> row.text(0),
        child.channelId(),
        parent.channelId(),
        child.visibility().wire(),
        child.id(),
        parent.visibility().wire(),
        parent.id());
  }

  static String childCountsSql(int count) {
    var placeholders = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 2);
    }
    return "SELECT t.parent_thread_id, COUNT(*), COUNT(u.thread_id)"
        + " FROM threads t"
        + " JOIN channel_members m"
        + "   ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
        + " JOIN channels c"
        + "   ON c.id = t.channel_id AND c.archived_at IS NULL"
        + " LEFT JOIN thread_turns u"
        + "   ON u.thread_id = t.id AND u.ended_at IS NULL"
        + " WHERE t.parent_thread_id IS NOT NULL"
        + "   AND t.parent_thread_id IN ("
        + placeholders
        + ") AND "
        + MessagingAccess.visible("?1")
        + " GROUP BY t.parent_thread_id";
  }

  static void announceThreadForPersonInTx(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      ThreadStore.Thread updated,
      Instant now) {
    var payload =
        ThreadQueue.enrichForPerson(
            db, access, personId, updated, MessagingObjects.threadObject(updated, true));
    streamLog.append(
        StreamLog.Audience.person(updated.channelId(), updated.id(), personId),
        StreamLog.EventType.THREAD_CHANGED,
        payload,
        now);
  }

  static void announceParentForPersonInTx(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String parentThreadId,
      Instant now) {
    db.queryOne(MessagingAccess.THREAD_DETAIL_SQL, ThreadStore::mapThread, parentThreadId, personId)
        .ifPresent(
            parent -> announceThreadForPersonInTx(db, streamLog, access, personId, parent, now));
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
