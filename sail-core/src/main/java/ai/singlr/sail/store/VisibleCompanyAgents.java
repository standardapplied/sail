/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.time.Instant;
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

  /** Summary of one visible Company Agent for {@code GET /v1/company/agents}. */
  public record Detail(
      String id,
      String slug,
      String name,
      String description,
      String channelId,
      String runtimeKind,
      String harness,
      boolean enabled,
      String status,
      Instant lastRunAt) {

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("id", id);
      map.put("slug", slug);
      map.put("name", name);
      if (description != null && !description.isBlank()) {
        map.put("description", description);
      }
      map.put("channel_id", channelId);
      map.put("runtime_kind", runtimeKind);
      if (harness != null) {
        map.put("harness", harness);
      }
      map.put("enabled", enabled);
      map.put("status", status);
      if (lastRunAt != null) {
        map.put("last_run_at", DateTimeUtils.format(lastRunAt));
      }
      return map;
    }
  }

  /** Consistent read snapshot of offered harnesses and visible Company Agents. */
  public record Snapshot(List<ChannelStore.CompanyAgent> harnesses, List<Detail> companyAgents) {
    public Snapshot {
      harnesses = List.copyOf(harnesses);
      companyAgents = List.copyOf(companyAgents);
    }
  }

  static final String VISIBLE_DETAILS_SQL =
      """
      SELECT r.id, r.slug, r.name, r.description, r.channel_id, r.agent, r.runtime_kind,
             r.enabled, r.last_run_at,
             EXISTS (
                 SELECT 1 FROM routine_runs rr
                 WHERE rr.routine_id = r.id
                   AND rr.status IN ('queued', 'running', 'waiting_approval')) AS active_run
      FROM channel_members m
      JOIN channels c
        ON c.id = m.channel_id AND c.archived_at IS NULL
      JOIN routines r
        ON r.channel_id = m.channel_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY r.name ASC, r.id ASC""";

  private static final String VISIBLE_ENABLED_SQL =
      """
      SELECT r.id, r.slug, r.name, r.channel_id, r.agent, r.runtime_kind, r.enabled
      FROM channel_members m
      JOIN channels c
        ON c.id = m.channel_id AND c.archived_at IS NULL
      JOIN routines r
        ON r.channel_id = m.channel_id AND r.enabled = 1
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY r.name ASC, r.id ASC""";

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
   * Lists all Company Agents (enabled or paused) whose home channel {@code personId} is an active
   * member of, in deterministic name order using {@code idx_routines_channel} and {@code
   * idx_routine_runs_active}.
   */
  public static List<Detail> listVisibleDetails(Sqlite db, String personId) {
    return db.query(
        VISIBLE_DETAILS_SQL,
        row -> {
          var runtime = row.text(6);
          var harness = "helios".equalsIgnoreCase(runtime) ? null : row.text(5);
          var enabled = row.integer(7) != 0;
          var activeRun = row.integer(9) != 0;
          var status = !enabled ? "paused" : (activeRun ? "working" : "idle");
          var lastRunAt = row.isNull(8) ? null : row.instant(8);
          return new Detail(
              row.text(0),
              row.text(1),
              row.text(2),
              row.text(3),
              row.text(4),
              runtime,
              harness,
              enabled,
              status,
              lastRunAt);
        },
        personId);
  }

  /**
   * Enabled Company Agents visible to {@code personId}, surfaced as mentionable channel members.
   */
  static List<ChannelStore.Member> members(Sqlite db, String personId, String channelId) {
    return db.query(
        VISIBLE_ENABLED_SQL,
        row -> {
          var runtime = row.text(5);
          var harness = "helios".equalsIgnoreCase(runtime) ? null : row.text(4);
          return new ChannelStore.Member(
              channelId,
              ChannelStore.MemberKind.COMPANY_AGENT,
              row.text(0),
              row.text(2),
              row.text(1),
              false,
              harness);
        },
        personId);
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
   * Resolves {@code idOrSlug} to a canonical routine id when visible to {@code personId}, refusing
   * paused Company Agents explicitly and returning {@code null} when unknown or not visible.
   */
  static String resolveVisibleEnabled(Sqlite db, String personId, String idOrSlug) {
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
