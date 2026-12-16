/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Computes and announces per-person {@code channel.needs_you} state and channel unread/needs-you
 * flags. A channel needs a person when any visible thread in it waits on them via an open ask (or
 * via {@code thread_tasks.needs} when no ask is open on that thread).
 */
final class ChannelNeedsYou {

  private ChannelNeedsYou() {}

  /**
   * Whether the channel {@code channel} names holds a thread the member {@code ?2} names sees and
   * has not read to its end, searched from their bound ({@code unread_above}).
   */
  static String unreadIn(String channel) {
    return """
        EXISTS (
            SELECT 1
            FROM threads t
            JOIN channel_members m ON m.channel_id = t.channel_id AND m.member_id = ?2
            WHERE t.channel_id = %s AND t.activity > m.unread_above AND
        """
            .formatted(channel)
        + MessagingAccess.unread("?2", "m.read_through")
        + ")";
  }

  /**
   * Whether channel {@code channelExpr} holds any visible thread currently waiting on the person
   * named by {@code personExpr}. Matches the app's exact {@code WorkState} precedence: an open ask
   * on a thread shadows {@code thread_tasks.needs}.
   */
  static String expr(String channelExpr, String personExpr) {
    var visible = MessagingAccess.visible(personExpr);
    return "(EXISTS (SELECT 1 FROM threads t WHERE t.channel_id = "
        + channelExpr
        + " AND t.open_ask_to = "
        + personExpr
        + " AND "
        + visible
        + ") OR EXISTS (SELECT 1 FROM thread_tasks k JOIN threads t ON t.id = k.thread_id"
        + " WHERE k.channel_id = "
        + channelExpr
        + " AND k.needs = "
        + personExpr
        + " AND t.open_ask_to IS NULL AND "
        + visible
        + "))";
  }

  static final String NEEDS_YOU_SQL =
      "SELECT " + expr("c.id", "?2") + " FROM channels c WHERE c.id = ?1 AND c.archived_at IS NULL";

  static final String CHANNEL_FOR_PERSON_SQL =
      """
      SELECT c.id, c.name, c.agents_paused, c.default_agent,
             EXISTS (
                 SELECT 1
                 FROM threads t
                 WHERE t.channel_id = m.channel_id
                   AND t.activity > m.unread_above
                   AND %s) AS unread,
             %s AS needs_you,
             m.notifications,
             m.pinned
      FROM channel_members m
      JOIN channels c ON c.id = m.channel_id
      JOIN fdes f ON f.id = m.member_id AND f.status = 'active'
      WHERE m.channel_id = ?1 AND m.member_id = ?2 AND m.left_at IS NULL AND c.archived_at IS NULL"""
          .formatted(
              MessagingAccess.unread("m.member_id", "m.read_through"),
              expr("m.channel_id", "m.member_id"));

  /** Whether {@code channelId} currently has any visible thread needing {@code personId}. */
  static boolean of(Sqlite db, String channelId, String personId) {
    return db.queryOne(NEEDS_YOU_SQL, row -> row.integer(0) != 0, channelId, personId)
        .orElse(false);
  }

  /** Reads the full personal channel view for an active member, or null if not an active member. */
  static ChannelStore.Channel channelFor(Sqlite db, String channelId, String personId) {
    return db.queryOne(
            CHANNEL_FOR_PERSON_SQL,
            row ->
                new ChannelStore.Channel(
                    row.text(0),
                    row.text(1),
                    row.integer(2) != 0,
                    row.integer(4) != 0,
                    row.text(3),
                    row.integer(5) != 0,
                    ChannelStore.Notifications.of(row.text(6))
                        .orElse(ChannelStore.Notifications.ALL),
                    row.integer(7) != 0),
            channelId,
            personId)
        .orElse(null);
  }

  /**
   * Captures current {@code channel.needs_you} state for each distinct non-null person id in {@code
   * personIds}.
   */
  static Map<String, Boolean> snapshot(Sqlite db, String channelId, Collection<String> personIds) {
    var result = new LinkedHashMap<String, Boolean>();
    for (var personId : personIds) {
      if (personId != null && !result.containsKey(personId)) {
        result.put(personId, of(db, channelId, personId));
      }
    }
    return result;
  }

  /**
   * Emits a personal {@code channel.changed} event for {@code personId} when their {@code
   * channel.needs_you} flipped from {@code was} and they are still an active member.
   */
  static void announceFlip(
      Sqlite db, StreamLog streamLog, String channelId, String personId, boolean was, Instant now) {
    var channel = channelFor(db, channelId, personId);
    if (channel != null && channel.needsYou() != was) {
      streamLog.append(
          StreamLog.Audience.person(channelId, null, personId),
          StreamLog.EventType.CHANNEL_CHANGED,
          MessagingObjects.channelObject(channel),
          now);
    }
  }

  /**
   * Emits a personal {@code channel.changed} event for every active member in {@code before} whose
   * {@code channel.needs_you} flipped compared to the snapshot captured before the mutation.
   */
  static void announceFlips(
      Sqlite db, StreamLog streamLog, String channelId, Map<String, Boolean> before, Instant now) {
    for (var entry : before.entrySet()) {
      announceFlip(db, streamLog, channelId, entry.getKey(), entry.getValue(), now);
    }
  }
}
