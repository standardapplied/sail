/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Indexed queries for active root threads in a channel ({@code GET
 * /v1/channels/{c}/threads?filter=active}, K5d) and cursor-paged running threads ({@code GET
 * /v1/running?before=&limit=}, K5f). Every SQL query runs without full table scans or temporary
 * B-tree sorts.
 */
public final class ActiveChannelThreads {

  private static final int HYDRATE_BATCH_SIZE = 200;

  /**
   * Caller's own present sandbox entry for {@code GET /v1/terminals}: the active thread plus the
   * owner-private failure reason (non-null only when {@code computer.state == FAILED}).
   */
  public record TerminalThread(ThreadStore.ActiveThread active, String computerReason) {}

  /**
   * Caller's own threads with a present (starting, running, stopped, or failed) sandbox — excluding
   * done/dropped non-kept stopped sandboxes (AS3) — paired with each channel's {@code
   * agents_paused} flag in column 50 and {@code h.reason} in column 51. Drives from {@code
   * idx_thread_computers_present}.
   */
  static final String TERMINAL_THREADS_SQL =
      MessagingAccess.threadsQuery(
          """
          FROM (SELECT h0.thread_id
                FROM thread_computers h0
                CROSS JOIN threads t0 ON t0.id = h0.thread_id
                WHERE h0.state IN ('starting', 'running', 'stopped', 'failed')
                  AND t0.owner_id = ?2) owned
          CROSS JOIN threads t ON t.id = owned.thread_id
          JOIN channels c
            ON c.id = t.channel_id AND c.archived_at IS NULL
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
          ", s.agents_paused, s.computer_reason",
          ", (c.agents_paused != 0 OR (SELECT agents_paused FROM catalog) != 0) AS agents_paused,"
              + " h.reason AS computer_reason",
          "NOT (h.state IN ('stopped', 'failed') AND h.keep_alive = 0"
              + " AND (COALESCE(k.stage, '') IN ('done', 'dropped') OR r.done_at IS NOT NULL))",
          "");

  /**
   * Caller's own threads across active channels holding a present sandbox ({@code starting}, {@code
   * running}, {@code stopped}, or {@code failed}, excluding done non-kept stopped sandboxes),
   * paired with each thread's channel {@code agents_paused} flag and owner-private failure reason.
   */
  public static Positioned<List<TerminalThread>> terminalSandboxes(
      ThreadStore threads, String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return threads.db.read(
        () -> {
          var position = threads.streamLog.position();
          var rows =
              threads.db.query(
                  TERMINAL_THREADS_SQL,
                  row -> new TerminalThread(ThreadStore.mapActiveThread(row), row.text(51)),
                  null,
                  personId);
          return new Positioned<>(List.copyOf(rows), position);
        });
  }

  /** Cap on server-computed cross-channel {@code unread_threads} counts (X1). */
  static final int UNREAD_THREADS_COUNT_CAP = 1_000;

  /**
   * Count of unread root threads across active non-archived channels for person {@code ?1},
   * matching {@code GET /v1/threads?filter=unread} and capped at {@link #UNREAD_THREADS_COUNT_CAP}.
   */
  static final String UNREAD_THREADS_COUNT_SQL =
      "SELECT COUNT(*) FROM ("
          + "SELECT 1"
          + " FROM channel_members m"
          + " JOIN channels c ON c.id = m.channel_id AND c.archived_at IS NULL"
          + " JOIN threads t ON t.channel_id = m.channel_id AND t.activity > m.unread_above"
          + " WHERE m.member_id = ?1 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.unread("?1", "m.read_through")
          + " LIMIT "
          + UNREAD_THREADS_COUNT_CAP
          + ") unread_threads";

  static final String UNREAD_FIRST_SQL =
      "SELECT t.id"
          + " FROM channel_members m"
          + " JOIN threads t ON t.channel_id = m.channel_id AND t.activity > m.unread_above"
          + " WHERE m.channel_id = ?1 AND m.member_id = ?2 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.unread("?2", "m.read_through")
          + " ORDER BY t.activity DESC LIMIT ?3";

  static final String UNREAD_BEFORE_SQL =
      "SELECT t.id"
          + " FROM channel_members m"
          + " JOIN threads t ON t.channel_id = m.channel_id"
          + "   AND t.activity > m.unread_above AND t.activity < ?3"
          + " WHERE m.channel_id = ?1 AND m.member_id = ?2 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.unread("?2", "m.read_through")
          + " ORDER BY t.activity DESC LIMIT ?4";

  static final String OPEN_ASK_SQL =
      "SELECT t.id"
          + " FROM threads t"
          + " WHERE t.channel_id = ?1 AND t.open_ask_to = ?2"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.visible("?2");

  static final String TASK_NEEDS_SQL =
      "SELECT k.thread_id"
          + " FROM thread_tasks k"
          + " JOIN threads t ON t.id = k.thread_id"
          + " WHERE k.channel_id = ?1 AND k.needs = ?2"
          + "   AND t.parent_thread_id IS NULL AND t.open_ask_to IS NULL AND "
          + MessagingAccess.visible("?2");

  static final String OPEN_TURN_SQL =
      "SELECT u.thread_id"
          + " FROM thread_turns u"
          + " JOIN threads t ON t.id = u.thread_id"
          + " WHERE u.ended_at IS NULL AND u.thread_id > ''"
          + "   AND t.channel_id = ?1 AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.visible("?2");

  static final String ALL_UNREAD_FIRST_SQL =
      "SELECT t.id, t.activity"
          + " FROM channel_members m"
          + " JOIN channels c ON c.id = m.channel_id AND c.archived_at IS NULL"
          + " JOIN threads t ON t.channel_id = m.channel_id AND t.activity > m.unread_above"
          + " WHERE m.member_id = ?1 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.unread("?1", "m.read_through");

  static final String ALL_UNREAD_BEFORE_SQL =
      "SELECT t.id, t.activity"
          + " FROM channel_members m"
          + " JOIN channels c ON c.id = m.channel_id AND c.archived_at IS NULL"
          + " JOIN threads t ON t.channel_id = m.channel_id"
          + "   AND t.activity > m.unread_above AND t.activity <= ?2"
          + " WHERE m.member_id = ?1 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL"
          + "   AND (t.activity < ?2 OR t.id < ?3) AND "
          + MessagingAccess.unread("?1", "m.read_through");

  static final String ALL_OPEN_ASK_SQL =
      "SELECT t.id, t.activity"
          + " FROM channel_members m"
          + " JOIN channels c ON c.id = m.channel_id AND c.archived_at IS NULL"
          + " JOIN threads t ON t.channel_id = m.channel_id AND t.open_ask_to = m.member_id"
          + " WHERE m.member_id = ?1 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.visible("?1");

  static final String ALL_TASK_NEEDS_SQL =
      "SELECT k.thread_id, t.activity"
          + " FROM channel_members m"
          + " JOIN channels c ON c.id = m.channel_id AND c.archived_at IS NULL"
          + " JOIN thread_tasks k ON k.channel_id = m.channel_id AND k.needs = m.member_id"
          + " JOIN threads t ON t.id = k.thread_id"
          + " WHERE m.member_id = ?1 AND m.left_at IS NULL"
          + "   AND t.parent_thread_id IS NULL AND t.open_ask_to IS NULL AND "
          + MessagingAccess.visible("?1");

  static final String ALL_OPEN_TURN_SQL =
      "SELECT u.thread_id, t.activity"
          + " FROM thread_turns u"
          + " CROSS JOIN threads t ON t.id = u.thread_id"
          + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
          + " JOIN channel_members m"
          + "   ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
          + " WHERE u.ended_at IS NULL AND u.thread_id > ''"
          + "   AND t.parent_thread_id IS NULL AND "
          + MessagingAccess.visible("?1");

  private ActiveChannelThreads() {}

  /**
   * Lists visible active root threads in {@code channelId} for {@code personId} (unread, open ask
   * for caller, task needing caller, or open agent turn), newest {@code activity} first, paged via
   * {@link PageToken#encode(long)} (K5d).
   */
  public static Positioned<ThreadStore.ThreadPage> activeThreads(
      Sqlite db,
      StreamLog streamLog,
      String personId,
      String channelId,
      String beforeToken,
      Integer limit) {
    return filteredThreads(
        db, streamLog, personId, channelId, beforeToken, limit, true, true, true);
  }

  /**
   * Lists visible root threads in {@code channelId} for {@code personId} matching any combination
   * of unread, needs-you (open ask or task needing caller), and working (open agent turn), newest
   * {@code activity} first, paged via {@link PageToken#encode(long)} (K5d, N4).
   */
  public static Positioned<ThreadStore.ThreadPage> filteredThreads(
      Sqlite db,
      StreamLog streamLog,
      String personId,
      String channelId,
      String beforeToken,
      Integer limit,
      boolean includeUnread,
      boolean includeNeedsYou,
      boolean includeWorking) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var beforeActivity = beforeToken == null ? null : PageToken.decode(beforeToken);
    return db.read(
        () -> {
          new MessagingAccess(db).requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var ids = new LinkedHashSet<String>();
          if (includeUnread) {
            ids.addAll(
                beforeActivity == null
                    ? db.query(
                        UNREAD_FIRST_SQL, row -> row.text(0), channelId, personId, pageLimit + 1)
                    : db.query(
                        UNREAD_BEFORE_SQL,
                        row -> row.text(0),
                        channelId,
                        personId,
                        beforeActivity,
                        pageLimit + 1));
          }
          if (includeNeedsYou) {
            ids.addAll(db.query(OPEN_ASK_SQL, row -> row.text(0), channelId, personId));
            ids.addAll(db.query(TASK_NEEDS_SQL, row -> row.text(0), channelId, personId));
          }
          if (includeWorking) {
            ids.addAll(db.query(OPEN_TURN_SQL, row -> row.text(0), channelId, personId));
          }
          if (ids.isEmpty()) {
            return new Positioned<>(
                new ThreadStore.ThreadPage(List.of(), Optional.empty()), position);
          }
          var hydrated = hydrate(db, personId, List.copyOf(ids));
          var filtered =
              hydrated.stream()
                  .filter(t -> beforeActivity == null || t.activity() < beforeActivity)
                  .sorted(Comparator.comparingLong(ThreadStore.Thread::activity).reversed())
                  .toList();
          var hasMore = filtered.size() > pageLimit;
          var page = hasMore ? filtered.subList(0, pageLimit) : filtered;
          var next =
              hasMore
                  ? Optional.of(PageToken.encode(page.getLast().activity()))
                  : Optional.<String>empty();
          return new Positioned<>(new ThreadStore.ThreadPage(List.copyOf(page), next), position);
        });
  }

  /**
   * Lists cursor-paged running threads for {@code personId} ({@code GET
   * /v1/running?before=&limit=}, K5f), preserving {@link ThreadStore#running(String)}'s {@code
   * (activity DESC, id ASC)} ordering.
   */
  public static Positioned<ThreadStore.ThreadPage> runningPage(
      ThreadStore threads, String personId, String beforeToken, Integer limit) {
    Objects.requireNonNull(threads, "threads");
    MessagingLimits.requirePersonId(personId, "Person id");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var cursor =
        beforeToken == null ? null : PageToken.decodePosition(PageToken.Scope.RUNNING, beforeToken);
    var active = threads.runningActive(personId);
    var rows =
        active.value().stream()
            .map(ThreadStore.ActiveThread::thread)
            .filter(
                t ->
                    cursor == null
                        || t.activity() < cursor.millis()
                        || (t.activity() == cursor.millis() && t.id().compareTo(cursor.id()) > 0))
            .toList();
    var hasMore = rows.size() > pageLimit;
    var page = hasMore ? rows.subList(0, pageLimit) : rows;
    var next =
        hasMore
            ? Optional.of(
                PageToken.encodePosition(
                    PageToken.Scope.RUNNING,
                    new PageToken.Position(0L, page.getLast().activity(), page.getLast().id())))
            : Optional.<String>empty();
    return new Positioned<>(new ThreadStore.ThreadPage(List.copyOf(page), next), active.seq());
  }

  /**
   * Lists cross-channel active or unread root threads for {@code personId} ({@code GET
   * /v1/threads?filter=active|unread&before=&limit=}, Q1), ordered by {@code (activity DESC, id
   * DESC)} and paged via {@link PageToken.Scope#THREADS}.
   */
  public static Positioned<ThreadStore.ThreadPage> allThreads(
      Sqlite db,
      StreamLog streamLog,
      String personId,
      boolean includeNeedsYouAndWorking,
      String beforeToken,
      Integer limit) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    MessagingLimits.requirePersonId(personId, "Person id");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var cursor =
        beforeToken == null ? null : PageToken.decodePosition(PageToken.Scope.THREADS, beforeToken);
    return db.read(
        () -> {
          var position = streamLog.position();
          var candidates = new LinkedHashMap<String, Long>();
          collectActivity(
              candidates,
              cursor == null
                  ? db.query(ALL_UNREAD_FIRST_SQL, ActiveChannelThreads::mapIdActivity, personId)
                  : db.query(
                      ALL_UNREAD_BEFORE_SQL,
                      ActiveChannelThreads::mapIdActivity,
                      personId,
                      cursor.millis(),
                      cursor.id()));
          if (includeNeedsYouAndWorking) {
            collectActivity(
                candidates,
                db.query(ALL_OPEN_ASK_SQL, ActiveChannelThreads::mapIdActivity, personId));
            collectActivity(
                candidates,
                db.query(ALL_TASK_NEEDS_SQL, ActiveChannelThreads::mapIdActivity, personId));
            collectActivity(
                candidates,
                db.query(ALL_OPEN_TURN_SQL, ActiveChannelThreads::mapIdActivity, personId));
          }
          if (candidates.isEmpty()) {
            return new Positioned<>(
                new ThreadStore.ThreadPage(List.of(), Optional.empty()), position);
          }
          var rankedIds =
              candidates.entrySet().stream()
                  .filter(
                      e ->
                          cursor == null
                              || e.getValue() < cursor.millis()
                              || (e.getValue() == cursor.millis()
                                  && e.getKey().compareTo(cursor.id()) < 0))
                  .sorted(
                      Map.Entry.<String, Long>comparingByValue(Comparator.reverseOrder())
                          .thenComparing(Map.Entry.comparingByKey(Comparator.reverseOrder())))
                  .limit((long) pageLimit + 1)
                  .map(Map.Entry::getKey)
                  .toList();
          if (rankedIds.isEmpty()) {
            return new Positioned<>(
                new ThreadStore.ThreadPage(List.of(), Optional.empty()), position);
          }
          var hasMore = rankedIds.size() > pageLimit;
          var pageIds = hasMore ? rankedIds.subList(0, pageLimit) : rankedIds;
          var page =
              hydrate(db, personId, pageIds).stream()
                  .sorted(
                      Comparator.comparingLong(ThreadStore.Thread::activity)
                          .reversed()
                          .thenComparing(ThreadStore.Thread::id, Comparator.reverseOrder()))
                  .toList();
          var next =
              hasMore
                  ? Optional.of(
                      PageToken.encodePosition(
                          PageToken.Scope.THREADS,
                          new PageToken.Position(
                              0L, page.getLast().activity(), page.getLast().id())))
                  : Optional.<String>empty();
          return new Positioned<>(new ThreadStore.ThreadPage(List.copyOf(page), next), position);
        });
  }

  private static Map.Entry<String, Long> mapIdActivity(Sqlite.Row row) {
    return Map.entry(row.text(0), row.integer(1));
  }

  private static void collectActivity(
      Map<String, Long> target, List<Map.Entry<String, Long>> rows) {
    for (var entry : rows) {
      target.putIfAbsent(entry.getKey(), entry.getValue());
    }
  }

  /**
   * Lists cursor-paged threads with an open agent turn ({@code GET /v1/running?filter=turns},
   * Q2/Q4), ordered by {@code (turn.since DESC, id DESC)} so messages never reorder working threads
   * across pages.
   */
  public static Positioned<ThreadStore.ThreadPage> runningTurnsPage(
      ThreadStore threads, String personId, String beforeToken, Integer limit) {
    Objects.requireNonNull(threads, "threads");
    MessagingLimits.requirePersonId(personId, "Person id");
    var pageLimit = MessagingLimits.requirePageLimit(limit);
    var cursor =
        beforeToken == null
            ? null
            : PageToken.decodePosition(PageToken.Scope.RUNNING_TURNS, beforeToken);
    var active = threads.runningTurns(personId);
    var rows =
        active.value().stream()
            .filter(
                t -> {
                  if (cursor == null) {
                    return true;
                  }
                  var since = t.turnSince() == null ? 0L : t.turnSince().toEpochMilli();
                  return since < cursor.millis()
                      || (since == cursor.millis() && t.id().compareTo(cursor.id()) < 0);
                })
            .toList();
    var hasMore = rows.size() > pageLimit;
    var page = hasMore ? rows.subList(0, pageLimit) : rows;
    var next =
        hasMore
            ? Optional.of(
                PageToken.encodePosition(
                    PageToken.Scope.RUNNING_TURNS,
                    new PageToken.Position(
                        0L,
                        page.getLast().turnSince() == null
                            ? 0L
                            : page.getLast().turnSince().toEpochMilli(),
                        page.getLast().id())))
            : Optional.<String>empty();
    return new Positioned<>(new ThreadStore.ThreadPage(List.copyOf(page), next), active.seq());
  }

  static String hydrateSql(int count) {
    var placeholders = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 3);
    }
    return MessagingAccess.threadsSeen("t.id IN (" + placeholders + ")", "");
  }

  private static List<ThreadStore.Thread> hydrate(
      Sqlite db, String personId, List<String> threadIds) {
    var result = new ArrayList<ThreadStore.Thread>(threadIds.size());
    for (var start = 0; start < threadIds.size(); start += HYDRATE_BATCH_SIZE) {
      var chunk = threadIds.subList(start, Math.min(start + HYDRATE_BATCH_SIZE, threadIds.size()));
      var params = new Object[chunk.size() + 2];
      params[0] = null;
      params[1] = personId;
      for (var i = 0; i < chunk.size(); i++) {
        params[i + 2] = chunk.get(i);
      }
      result.addAll(db.query(hydrateSql(chunk.size()), ThreadStore::mapThread, params));
    }
    return result;
  }
}
