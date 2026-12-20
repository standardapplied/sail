/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.List;
import java.util.Optional;

/**
 * Visibility-checked lookup of Company Agents ({@code routines}) for thread membership, {@code
 * @mentions}, and channel member listings (K4e).
 */
final class VisibleCompanyAgents {

  record Info(
      String id,
      String slug,
      String name,
      String channelId,
      String agent,
      String runtimeKind,
      boolean enabled) {}

  private static final String VISIBLE_ENABLED_SQL =
      """
      SELECT r.id, r.slug, r.name, r.channel_id, r.agent, r.runtime_kind, r.enabled
      FROM routines r
      JOIN channel_members m
        ON m.channel_id = r.channel_id AND m.member_id = ?1 AND m.left_at IS NULL
      JOIN channels c
        ON c.id = r.channel_id AND c.archived_at IS NULL
      WHERE r.enabled = 1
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
