/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;

/** Builds the caller's {@code /v1/me} snapshot and reads server identity from {@code catalog}. */
final class ChannelMe {

  static final String ME_CHANNELS_SQL =
      """
      SELECT c.id, c.name,
             EXISTS (
                 SELECT 1
                 FROM threads t
                 WHERE t.channel_id = m.channel_id AND t.activity > m.unread_above AND
      """
          + MessagingAccess.unread("m.member_id", "m.read_through")
          + """
             ) AS unread,
             c.default_agent,
             c.agents_paused,
      """
          + ChannelNeedsYou.expr("m.channel_id", "m.member_id")
          + """
              AS needs_you,
             m.notifications,
             m.pinned
      FROM channel_members m
      JOIN channels c ON c.id = m.channel_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL AND c.archived_at IS NULL
      ORDER BY m.pinned DESC, c.name ASC""";

  static final String ME_SUMMARY_SQL =
      "SELECT (SELECT name FROM catalog),"
          + " (SELECT logo_etag FROM catalog),"
          + " (SELECT cloak_default FROM catalog),"
          + " (SELECT rl_opt_in FROM catalog),"
          + " (SELECT daily_budget_cents FROM catalog),"
          + " (SELECT agents_paused FROM catalog),"
          + " (SELECT COALESCE(SUM(cost_cents), 0) FROM routine_runs"
          + " WHERE started_at >= ?2 AND (billing_source IS NULL OR billing_source != 'subscription')),"
          + " ("
          + InboxItems.OPEN_COUNT_SQL
          + "),"
          + " ("
          + InboxItems.NEEDS_YOU_COUNT_SQL
          + "),"
          + " ("
          + TaskBoard.OPEN_COUNT_SQL
          + "),"
          + " ("
          + ThreadStore.RUNNING_COUNT_SQL
          + "),"
          + " ("
          + ThreadStore.RUNNING_TURNS_COUNT_SQL
          + "),"
          + " ("
          + ActiveChannelThreads.UNREAD_THREADS_COUNT_SQL
          + ")";

  private ChannelMe() {}

  static String serverId(Sqlite db) {
    return new DatabaseCatalog(db).id();
  }

  static String serverName(Sqlite db) {
    return new DatabaseCatalog(db).name().orElse(null);
  }

  static Positioned<ChannelStore.Me> read(
      Sqlite db, StreamLog streamLog, String serverId, String personId, long nowEpochMillis) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var dayStart = DailySpend.utcDayStart(Instant.ofEpochMilli(nowEpochMillis));
    return db.read(
        () -> {
          var position = streamLog.position();
          var person =
              db.queryOne(ChannelStore.ACTIVE_PERSON_SQL, ChannelStore::mapPerson, personId)
                  .orElseThrow(MessagingNotFoundException::person);
          var channels =
              db.query(
                  ME_CHANNELS_SQL,
                  row ->
                      new ChannelStore.Channel(
                          row.text(0),
                          row.text(1),
                          row.integer(4) != 0,
                          row.integer(2) != 0,
                          row.text(3),
                          row.integer(5) != 0,
                          ChannelStore.Notifications.of(row.text(6)).orElseThrow(),
                          row.integer(7) != 0),
                  personId);
          var me =
              db.queryOne(
                      ME_SUMMARY_SQL,
                      row -> {
                        var name = row.text(0);
                        var etag = row.text(1);
                        return new ChannelStore.Me(
                            person,
                            serverId,
                            name == null || name.isBlank() ? null : name,
                            etag == null || etag.isBlank() ? null : etag,
                            row.integer(2) != 0,
                            row.integer(3) != 0,
                            row.integer(4),
                            row.integer(5) != 0,
                            row.integer(6),
                            channels,
                            row.integer(7),
                            row.integer(8),
                            row.integer(9),
                            row.integer(10),
                            row.integer(11),
                            row.integer(12));
                      },
                      personId,
                      dayStart)
                  .orElseThrow();
          return new Positioned<>(me, position);
        });
  }
}
