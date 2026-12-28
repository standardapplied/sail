/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Visibility-checked lookup of Company Agents ({@code routines}) for thread membership, {@code
 * @mentions}, channel member listings (K4e), and company agent directory views (R3).
 */
public final class VisibleCompanyAgents {

  /** Visibility-checked Company Agent metadata. */
  public record Info(
      String id,
      String slug,
      String name,
      String channelId,
      String agent,
      String runtimeKind,
      boolean enabled) {}

  /** Active run metadata surfaced on a working Company Agent (S1). */
  public record ActiveRunDetail(
      String threadId, String threadTitle, String doing, Instant startedAt) {

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("thread_id", threadId);
      map.put("thread_title", threadTitle);
      if (doing != null && !doing.isBlank()) {
        map.put("doing", doing);
      }
      map.put("started_at", DateTimeUtils.format(startedAt));
      return map;
    }
  }

  /** Summary of one visible Company Agent for {@code GET /v1/company/agents}. */
  public record Detail(
      String id,
      String slug,
      String name,
      String description,
      String channelId,
      String channelName,
      String ownerId,
      String ownerName,
      String runtimeKind,
      String harness,
      boolean enabled,
      String status,
      Instant lastRunAt,
      String threadId,
      Instant nextRunAt,
      String pausedReason,
      int consecutiveFailures,
      Instant pausedAt,
      String pausedBy,
      ActiveRunDetail run) {

    public Detail(
        String id,
        String slug,
        String name,
        String description,
        String channelId,
        String ownerId,
        String ownerName,
        String runtimeKind,
        String harness,
        boolean enabled,
        String status,
        Instant lastRunAt,
        String threadId,
        Instant nextRunAt,
        String pausedReason,
        int consecutiveFailures,
        Instant pausedAt,
        String pausedBy,
        ActiveRunDetail run) {
      this(
          id,
          slug,
          name,
          description,
          channelId,
          null,
          ownerId,
          ownerName,
          runtimeKind,
          harness,
          enabled,
          status,
          lastRunAt,
          threadId,
          nextRunAt,
          pausedReason,
          consecutiveFailures,
          pausedAt,
          pausedBy,
          run);
    }

    public Detail withRun(ActiveRunDetail activeRun) {
      return new Detail(
          id,
          slug,
          name,
          description,
          channelId,
          channelName,
          ownerId,
          ownerName,
          runtimeKind,
          harness,
          enabled,
          status,
          lastRunAt,
          threadId,
          nextRunAt,
          pausedReason,
          consecutiveFailures,
          pausedAt,
          pausedBy,
          activeRun);
    }

    public Map<String, Object> toWire() {
      return toWire(null, null, null);
    }

    public Map<String, Object> toWire(AgentAuthStore.Status callerAuth, String needsSignInBy) {
      return toWire(callerAuth, null, needsSignInBy);
    }

    public Map<String, Object> toWire(
        AgentAuthStore.Status callerAuth, AgentAuthStore.Status ownerAuth, String needsSignInBy) {
      var map = new LinkedHashMap<String, Object>();
      map.put("id", id);
      map.put("slug", slug);
      map.put("name", name);
      if (description != null && !description.isBlank()) {
        map.put("description", description);
      }
      map.put("channel_id", channelId);
      if (channelName != null && !channelName.isBlank()) {
        map.put("channel_name", channelName);
      }
      map.put("runtime_kind", runtimeKind);
      if (harness != null) {
        map.put("harness", harness);
        putHarnessAuth(map, callerAuth, needsSignInBy, ownerName);
        if (ownerAuth != null
            && Boolean.TRUE.equals(ownerAuth.signedIn())
            && ownerAuth.authSource() != null) {
          map.put("owner_auth_source", ownerAuth.authSource().wire());
        }
      }
      map.put("enabled", enabled);
      map.put("status", status);
      if (lastRunAt != null) {
        map.put("last_run_at", DateTimeUtils.format(lastRunAt));
      }
      if (threadId != null && !threadId.isBlank()) {
        map.put("thread_id", threadId);
      }
      if (enabled && nextRunAt != null) {
        map.put("next_run_at", DateTimeUtils.format(nextRunAt));
      }
      if ("working".equals(status) && run != null && run.threadId() != null) {
        map.put("run", run.toWire());
      }
      if (pausedReason != null && !pausedReason.isBlank()) {
        map.put("paused_reason", pausedReason);
      }
      if (!enabled && pausedAt != null) {
        map.put("paused_at", DateTimeUtils.format(pausedAt));
      }
      if (!enabled && pausedBy != null && !pausedBy.isBlank()) {
        map.put("paused_by", pausedBy);
      }
      if (consecutiveFailures > 0) {
        map.put("consecutive_failures", consecutiveFailures);
      }
      return map;
    }

    /** Attaches P4/S8 caller sign-in and owner {@code needs_sign_in_by} fields to a wire map. */
    public static void putHarnessAuth(
        Map<String, Object> map, AgentAuthStore.Status callerAuth, String needsSignInBy) {
      putHarnessAuth(map, callerAuth, needsSignInBy, null);
    }

    /**
     * Attaches P4/S8 caller sign-in, {@code needs_sign_in_by}, and {@code needs_sign_in_by_name}.
     */
    public static void putHarnessAuth(
        Map<String, Object> map,
        AgentAuthStore.Status callerAuth,
        String needsSignInBy,
        String needsSignInByName) {
      if (callerAuth != null && callerAuth.signedIn() != null) {
        map.put("signed_in", callerAuth.signedIn());
        if (callerAuth.authSource() != null) {
          map.put("auth_source", callerAuth.authSource().wire());
        }
      }
      if (needsSignInBy != null && !needsSignInBy.isBlank()) {
        map.put("needs_sign_in_by", needsSignInBy);
        if (needsSignInByName != null && !needsSignInByName.isBlank()) {
          map.put("needs_sign_in_by_name", needsSignInByName);
        }
      }
    }
  }

  /** Consistent read snapshot of offered harnesses and visible Company Agents. */
  public record Snapshot(List<ChannelStore.CompanyAgent> harnesses, List<Detail> companyAgents) {
    public Snapshot {
      harnesses = List.copyOf(harnesses);
      companyAgents = List.copyOf(companyAgents);
    }
  }

  private static final String DETAIL_SELECT_COLS =
      """
      SELECT r.id, r.slug, r.name, r.description, r.channel_id, r.agent, r.runtime_kind,
             r.enabled, r.last_run_at,
             EXISTS (
                 SELECT 1 FROM routine_runs rr
                 WHERE rr.routine_id = r.id
                   AND rr.status IN ('queued', 'running', 'waiting_approval')) AS active_run,
             r.thread_id,
             CASE WHEN r.enabled != 0 THEN r.next_run_at END AS next_run_at,
             CASE WHEN r.enabled != 0 THEN
                 (SELECT MIN(tr.next_run_at)
                  FROM routine_triggers tr
                  WHERE tr.routine_id = r.id AND tr.enabled != 0
                    AND tr.kind = 'schedule' AND tr.next_run_at IS NOT NULL)
             END AS trigger_next_run_at,
             r.paused_reason,
             r.consecutive_failures,
             r.owner_id,
             COALESCE(NULLIF(TRIM(owner_f.display_name), ''), owner_f.handle) AS owner_name,
             r.paused_at,
             r.paused_by,
             c.name
      FROM channel_members m
      JOIN channels c
        ON c.id = m.channel_id AND c.archived_at IS NULL
      JOIN routines r
        ON r.channel_id = m.channel_id
      LEFT JOIN fdes owner_f
        ON owner_f.id = r.owner_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL""";

  static final String VISIBLE_DETAILS_SQL = DETAIL_SELECT_COLS + " ORDER BY r.name ASC, r.id ASC";

  private static final String FIND_VISIBLE_DETAIL_SQL =
      DETAIL_SELECT_COLS
          + " AND (r.id = ?2 OR r.slug = ?2) ORDER BY (r.id = ?2) DESC, r.id ASC"
          + " LIMIT 1";

  private static final String ACTIVE_RUNS_BATCH_PREFIX =
      """
      SELECT rr.routine_id, rr.thread_id, t.title,
             (SELECT u.doing FROM thread_turns u
              WHERE u.thread_id = rr.thread_id AND u.ended_at IS NULL
              ORDER BY u.turn DESC LIMIT 1) AS doing,
             rr.started_at
      FROM routine_runs rr
      JOIN threads t ON t.id = rr.thread_id
      JOIN channels tc ON tc.id = t.channel_id AND tc.archived_at IS NULL
      JOIN channel_members tm
        ON tm.channel_id = t.channel_id AND tm.member_id = ?1 AND tm.left_at IS NULL
      WHERE rr.status IN ('queued', 'running', 'waiting_approval')
        AND rr.thread_id IS NOT NULL
        AND\s"""
          + MessagingAccess.visible("?1")
          + " AND rr.routine_id IN (";

  static final String OPEN_TURNS_IN_CHANNEL_SQL =
      """
      SELECT u.agent, rt.id
      FROM thread_turns u
      JOIN threads t ON t.id = u.thread_id
      LEFT JOIN routines rt ON rt.thread_id = t.id
      WHERE u.ended_at IS NULL AND u.thread_id > ''
        AND t.channel_id = ?1
        AND (t.visibility = 'channel'
             OR EXISTS (
                 SELECT 1 FROM thread_participants p
                 WHERE p.thread_id = t.id AND p.member_id = ?2))""";

  private static final String FIND_VISIBLE_SQL =
      """
      SELECT r.id, r.slug, r.name, r.channel_id, r.agent, r.runtime_kind, r.enabled
      FROM routines r
      JOIN channel_members m
        ON m.channel_id = r.channel_id AND m.member_id = ?1 AND m.left_at IS NULL
      JOIN channels c
        ON c.id = r.channel_id AND c.archived_at IS NULL
      WHERE r.id = ?2 OR r.slug = ?2
      ORDER BY (r.id = ?2) DESC, r.id ASC
      LIMIT 1""";

  private VisibleCompanyAgents() {}

  /**
   * Lists both offered harnesses and visible Company Agents in one consistent SQLite read snapshot
   * for {@code GET /v1/company/agents}.
   */
  public static Positioned<Snapshot> snapshot(Sqlite db, StreamLog streamLog, String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = streamLog.position();
          var harnesses = ChannelAgents.offeredAcrossVisibleChannels(db, personId);
          var routines = listVisibleDetails(db, personId);
          return new Positioned<>(new Snapshot(harnesses, routines), position);
        });
  }

  /**
   * Reads one visible Company Agent (by routine id or slug) in a consistent SQLite read snapshot
   * for {@code GET /v1/company/agents/{id}} (S7).
   */
  public static Positioned<Optional<Detail>> findVisibleDetail(
      Sqlite db, StreamLog streamLog, String personId, String idOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = streamLog.position();
          var found =
              db.queryOne(
                  FIND_VISIBLE_DETAIL_SQL, VisibleCompanyAgents::mapDetailRow, personId, idOrSlug);
          return new Positioned<>(
              found.map(d -> attachActiveRuns(db, personId, List.of(d)).getFirst()), position);
        });
  }

  /**
   * Lists all Company Agents (enabled or paused) whose home channel {@code personId} is an active
   * member of, in deterministic name order using {@code idx_routines_channel} and {@code
   * idx_routine_runs_active}.
   */
  public static List<Detail> listVisibleDetails(Sqlite db, String personId) {
    return listVisibleDetails(db, personId, true);
  }

  private static List<Detail> listVisibleDetails(
      Sqlite db, String personId, boolean includeActiveRuns) {
    var rows = db.query(VISIBLE_DETAILS_SQL, VisibleCompanyAgents::mapDetailRow, personId);
    return includeActiveRuns ? attachActiveRuns(db, personId, rows) : rows;
  }

  private static List<Detail> attachActiveRuns(Sqlite db, String personId, List<Detail> rows) {
    var workingIds =
        rows.stream().filter(d -> "working".equals(d.status())).map(Detail::id).toList();
    if (workingIds.isEmpty()) {
      return rows;
    }
    var runsByRoutine = new HashMap<String, ActiveRunDetail>();
    var placeholders = new StringBuilder();
    var params = new Object[workingIds.size() + 1];
    params[0] = personId;
    for (var i = 0; i < workingIds.size(); i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 2);
      params[i + 1] = workingIds.get(i);
    }
    var sql = ACTIVE_RUNS_BATCH_PREFIX + placeholders + ") ORDER BY rr.started_at DESC, rr.id DESC";
    db.query(
            sql,
            row ->
                Map.entry(
                    row.text(0),
                    new ActiveRunDetail(row.text(1), row.text(2), row.text(3), row.instant(4))),
            params)
        .forEach(entry -> runsByRoutine.putIfAbsent(entry.getKey(), entry.getValue()));
    if (runsByRoutine.isEmpty()) {
      return rows;
    }
    return rows.stream()
        .map(d -> runsByRoutine.containsKey(d.id()) ? d.withRun(runsByRoutine.get(d.id())) : d)
        .toList();
  }

  private static Detail mapDetailRow(Sqlite.Row row) {
    var runtime = row.text(6);
    var harness = "helios".equalsIgnoreCase(runtime) ? null : row.text(5);
    var enabled = row.integer(7) != 0;
    var activeRun = row.integer(9) != 0;
    var status = !enabled ? "paused" : (activeRun ? "working" : "idle");
    var nextRunAt =
        earliest(row.isNull(11) ? null : row.instant(11), row.isNull(12) ? null : row.instant(12));
    return new Detail(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(19),
        row.text(15),
        row.text(16),
        runtime,
        harness,
        enabled,
        status,
        row.isNull(8) ? null : row.instant(8),
        row.text(10),
        enabled ? nextRunAt : null,
        row.text(13),
        Math.max(0, (int) row.integer(14)),
        enabled || row.isNull(17) ? null : row.instant(17),
        enabled ? null : row.text(18),
        null);
  }

  /** Counts open turns per harness and desk routine visible to {@code personId} in a channel. */
  static Map<String, Integer> openTurnsByAgent(Sqlite db, String channelId, String personId) {
    var counts = new HashMap<String, Integer>();
    db.query(
            OPEN_TURNS_IN_CHANNEL_SQL,
            row -> new String[] {row.text(0), row.text(1)},
            channelId,
            personId)
        .forEach(
            pair -> {
              if (pair[0] != null) {
                counts.merge(pair[0], 1, Integer::sum);
              }
              if (pair[1] != null && !pair[1].equals(pair[0])) {
                counts.merge(pair[1], 1, Integer::sum);
              }
            });
    return counts;
  }

  /**
   * Enabled and paused Company Agents visible to {@code personId}, surfaced as channel members
   * carrying status, pause details, desk {@code thread_id}, effective {@code next_run_at}, and open
   * working thread counts in {@code channelId} (K4e, O2–O4).
   */
  static List<ChannelStore.Member> members(
      Sqlite db, String personId, String channelId, Map<String, Integer> workingThreads) {
    return listVisibleDetails(db, personId, false).stream()
        .map(
            detail ->
                new ChannelStore.Member(
                    channelId,
                    ChannelStore.MemberKind.COMPANY_AGENT,
                    detail.id(),
                    detail.name(),
                    detail.slug(),
                    false,
                    detail.harness(),
                    detail.status(),
                    detail.pausedReason(),
                    detail.consecutiveFailures(),
                    detail.threadId(),
                    detail.nextRunAt() == null ? null : DateTimeUtils.format(detail.nextRunAt()),
                    workingThreads.getOrDefault(detail.id(), 0),
                    null,
                    detail.ownerId(),
                    detail.ownerName()))
        .toList();
  }

  private static Instant earliest(Instant first, Instant second) {
    if (first == null) {
      return second;
    }
    if (second == null) {
      return first;
    }
    return first.isBefore(second) ? first : second;
  }

  /** Finds a routine by id or slug inside a read snapshot if visible to {@code personId}. */
  public static Optional<Info> findVisibleRead(Sqlite db, String personId, String idOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(() -> findVisible(db, personId, idOrSlug));
  }

  /** Finds a routine by id or slug if {@code personId} is an active member of its channel. */
  static Optional<Info> findVisible(Sqlite db, String personId, String idOrSlug) {
    return db.queryOne(FIND_VISIBLE_SQL, VisibleCompanyAgents::mapInfo, personId, idOrSlug);
  }

  /**
   * Resolves {@code idOrSlug} to a canonical routine id when visible and enabled for {@code
   * personId}, returning {@code null} when unknown, not visible, or paused (used for channel
   * defaults where a paused Company Agent creates an agentless thread, P2).
   */
  static String resolveEnabledId(Sqlite db, String personId, String idOrSlug) {
    if (personId == null) {
      return null;
    }
    return findVisible(db, personId, idOrSlug).filter(Info::enabled).map(Info::id).orElse(null);
  }

  /**
   * Resolves {@code idOrSlug} to a canonical routine id when visible to {@code personId}, refusing
   * paused Company Agents explicitly and returning {@code null} when unknown or not visible.
   */
  static String resolveVisibleEnabled(Sqlite db, String personId, String idOrSlug) {
    if (personId == null) {
      return null;
    }
    var found = findVisible(db, personId, idOrSlug).orElse(null);
    if (found == null) {
      return null;
    }
    if (!found.enabled()) {
      throw new IllegalArgumentException("Company agent '" + found.name() + "' is paused.");
    }
    return found.id();
  }

  private static Info mapInfo(Sqlite.Row row) {
    return new Info(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.integer(6) != 0);
  }
}
