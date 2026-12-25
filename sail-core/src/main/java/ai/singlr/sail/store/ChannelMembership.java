/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import java.time.Instant;
import java.util.List;
import java.util.Optional;

/**
 * Channel membership lifecycle: listing members, admitting people, removing or leaving channels,
 * announcing roster departures, and archiving channels.
 */
final class ChannelMembership {

  private record ArchivedRow(
      String id, String name, String defaultAgent, boolean agentsPaused, boolean archived) {}

  static final String KEEP_READS_OF_RESTRICTED_SQL =
      MessagingAccess.keepReads(
          "t.channel_id = ?1 AND t.visibility = 'restricted' AND t.id IN"
              + " (SELECT thread_id FROM thread_participants WHERE member_id = ?2)");

  static final String LIST_MEMBERS_SQL =
      """
      SELECT m.channel_id, m.kind, m.member_id,
             COALESCE(NULLIF(f.display_name, ''), f.handle, m.name), m.left_at, f.handle,
             f.last_active_at
      FROM channel_members m
      LEFT JOIN fdes f ON f.id = m.member_id
      WHERE m.channel_id = ?1
      ORDER BY m.member_id ASC""";

  static final String ACTIVE_MEMBERSHIPS_SQL =
      """
      SELECT m.channel_id, m.kind, COALESCE(NULLIF(f.display_name, ''), f.handle), f.handle
      FROM channel_members m
      JOIN fdes f ON f.id = m.member_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY m.channel_id ASC""";

  private ChannelMembership() {}

  static Positioned<List<ChannelStore.Member>> members(
      Sqlite db, StreamLog streamLog, MessagingAccess access, String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var people =
              db.query(
                  LIST_MEMBERS_SQL,
                  row -> {
                    var left = !row.isNull(4);
                    var lastActiveAt =
                        left || row.isNull(6) ? null : DateTimeUtils.format(row.instant(6));
                    return new ChannelStore.Member(
                        row.text(0),
                        ChannelStore.MemberKind.of(row.text(1)).orElseThrow(),
                        row.text(2),
                        row.text(3),
                        row.text(5),
                        left,
                        null,
                        null,
                        null,
                        0,
                        null,
                        null,
                        0,
                        lastActiveAt,
                        null,
                        null);
                  },
                  channelId);
          return new Positioned<>(ChannelAgents.members(db, personId, channelId, people), position);
        });
  }

  static ChannelStore.Member basicMember(
      String channelId,
      ChannelStore.MemberKind kind,
      String id,
      String name,
      String handle,
      boolean left,
      String harness) {
    return new ChannelStore.Member(
        channelId, kind, id, name, handle, left, harness, null, null, 0, null, null, 0, null, null,
        null);
  }

  static Created<ChannelStore.Member> admit(
      Sqlite db,
      StreamLog streamLog,
      String channelId,
      String channelName,
      boolean agentsPaused,
      String defaultAgent,
      ChannelStore.Person target,
      Instant now) {
    var existing = memberRow(db, channelId, target.id());
    if (existing.isPresent() && !existing.get().left()) {
      return new Created<>(
          basicMember(
              channelId,
              existing.get().kind(),
              target.id(),
              target.name(),
              target.handle(),
              false,
              null),
          false,
          streamLog.position());
    }
    MessagingLimits.requireMemberCapacity(activeMembers(db, channelId));
    var member =
        basicMember(
            channelId,
            ChannelStore.MemberKind.PERSON,
            target.id(),
            target.name(),
            target.handle(),
            false,
            null);
    var needsYou = ChannelNeedsYou.of(db, channelId, target.id());
    var beforeCounts = CountsChanged.snapshot(db, List.of(target.id()));
    streamLog.append(
        StreamLog.Audience.person(channelId, null, target.id()),
        StreamLog.EventType.CHANNEL_ADDED,
        MessagingObjects.channelObject(
            new ChannelStore.Channel(
                channelId,
                channelName,
                agentsPaused,
                false,
                defaultAgent,
                needsYou,
                ChannelStore.Notifications.ALL,
                false)),
        now);
    var joined =
        streamLog.append(
            StreamLog.Audience.channel(channelId),
            existing.isPresent()
                ? StreamLog.EventType.MEMBER_CHANGED
                : StreamLog.EventType.MEMBER_ADDED,
            MessagingObjects.memberObject(member),
            now);
    if (existing.isPresent()) {
      db.execute(
          "UPDATE channel_members"
              + " SET left_at = NULL, name = ?3, read_through = ?4, unread_above = ?4,"
              + "     notifications = 'all', pinned = 0, pinned_at = NULL"
              + " WHERE channel_id = ?1 AND member_id = ?2",
          channelId,
          target.id(),
          target.name(),
          joined);
      announceOpenTurnQueuesInChannel(db, streamLog, channelId, now);
    } else {
      join(db, channelId, target.id(), target.name(), now, joined);
    }
    CountsChanged.announceFlips(db, streamLog, beforeCounts, now);
    return new Created<>(member, true, streamLog.position());
  }

  static long removeMember(
      Sqlite db,
      StreamLog streamLog,
      MessagingAccess access,
      String personId,
      String channelId,
      String memberToRemoveId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requirePersonId(memberToRemoveId, "Member id");
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          if (!memberToRemoveId.equals(personId) && !personId.equals(channelAccess.createdBy())) {
            throw new MessagingRefusedException(
                "Only the channel's creator removes someone else: a member removes themself.");
          }
          var existing = memberRow(db, channelId, memberToRemoveId);
          if (existing.isEmpty() || existing.get().left()) {
            return streamLog.position();
          }
          if (activeMembers(db, channelId) <= 1) {
            throw new MessagingConflictException(
                "Cannot remove the last remaining member of a channel.");
          }
          var now = DateTimeUtils.now();
          var beforeCounts = CountsChanged.snapshot(db, List.of(memberToRemoveId));
          db.execute(KEEP_READS_OF_RESTRICTED_SQL, channelId, memberToRemoveId);
          db.execute(
              "UPDATE channel_members SET left_at = ?3 WHERE channel_id = ?1 AND member_id = ?2",
              channelId,
              memberToRemoveId,
              now);
          db.execute(
              "DELETE FROM thread_participants WHERE member_id = ?1 AND EXISTS ("
                  + "SELECT 1 FROM threads t"
                  + " WHERE t.id = thread_participants.thread_id AND t.channel_id = ?2)",
              memberToRemoveId,
              channelId);
          var leftMember =
              basicMember(
                  channelId,
                  existing.get().kind(),
                  memberToRemoveId,
                  existing.get().name(),
                  existing.get().handle(),
                  true,
                  null);
          streamLog.append(
              StreamLog.Audience.person(channelId, null, memberToRemoveId),
              StreamLog.EventType.CHANNEL_REMOVED,
              MessagingObjects.channelObject(
                  new ChannelStore.Channel(
                      channelId,
                      channelAccess.channelName(),
                      false,
                      false,
                      channelAccess.defaultAgent())),
              now);
          streamLog.append(
              StreamLog.Audience.channel(channelId),
              StreamLog.EventType.MEMBER_CHANGED,
              MessagingObjects.memberObject(leftMember),
              now);
          announceOpenTurnQueuesInChannel(db, streamLog, channelId, now);
          InboxItems.lost(db, streamLog, memberToRemoveId, channelId, null, now);
          CountsChanged.announceFlips(db, streamLog, beforeCounts, now);
          return streamLog.position();
        });
  }

  static final String OPEN_TURN_QUEUES_IN_CHANNEL_SQL =
      "SELECT u.thread_id"
          + " FROM thread_turns u"
          + " JOIN threads t ON t.id = u.thread_id"
          + " WHERE u.ended_at IS NULL AND u.thread_id > '' AND t.channel_id = ?1"
          + "   AND EXISTS ("
          + "     SELECT 1 FROM thread_agents ta"
          + "     WHERE ta.thread_id = u.thread_id AND ta.handed < t.last_seq)";

  private static void announceOpenTurnQueuesInChannel(
      Sqlite db, StreamLog streamLog, String channelId, Instant now) {
    var affected = db.query(OPEN_TURN_QUEUES_IN_CHANNEL_SQL, row -> row.text(0), channelId);
    for (var tid : affected) {
      TurnStore.announceThreadChanged(db, streamLog, tid, now, false);
    }
  }

  static long archive(Sqlite db, StreamLog streamLog, String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.transaction(
        () -> {
          var found =
              db.queryOne(
                      "SELECT id, name, default_agent, agents_paused, archived_at FROM channels"
                          + " WHERE id = ?1",
                      row ->
                          new ArchivedRow(
                              row.text(0),
                              row.text(1),
                              row.text(2),
                              row.integer(3) != 0,
                              !row.isNull(4)),
                      channelId)
                  .filter(row -> !row.archived())
                  .orElseThrow(MessagingNotFoundException::channel);
          var activeMembers =
              db.query(
                  "SELECT member_id FROM channel_members"
                      + " WHERE channel_id = ?1 AND left_at IS NULL ORDER BY member_id ASC",
                  row -> row.text(0),
                  channelId);
          var now = DateTimeUtils.now();
          var beforeCounts = CountsChanged.snapshot(db, activeMembers);
          db.execute("UPDATE channels SET archived_at = ?2 WHERE id = ?1", channelId, now);
          db.execute(
              "UPDATE channel_members SET left_at = ?2 WHERE channel_id = ?1 AND left_at IS NULL",
              channelId,
              now);
          db.execute(
              "DELETE FROM thread_participants WHERE thread_id IN"
                  + " (SELECT id FROM threads WHERE channel_id = ?1)",
              channelId);
          db.execute(
              "UPDATE routines SET enabled = 0, next_run_at = NULL, paused_at = ?2, paused_by = ?3"
                  + " WHERE channel_id = ?1 AND enabled = 1",
              channelId,
              now,
              personId);
          var removedChannel =
              MessagingObjects.channelObject(
                  new ChannelStore.Channel(
                      found.id(), found.name(), found.agentsPaused(), false, found.defaultAgent()));
          for (var memberId : activeMembers) {
            streamLog.append(
                StreamLog.Audience.person(channelId, null, memberId),
                StreamLog.EventType.CHANNEL_REMOVED,
                removedChannel,
                now);
          }
          InboxItems.lostChannel(db, streamLog, channelId, now);
          CountsChanged.announceFlips(db, streamLog, beforeCounts, now);
          return streamLog.position();
        });
  }

  static void announceLeavingEveryChannel(Sqlite db, String personId) {
    var log = new StreamLog(db, db.streamListener());
    var now = DateTimeUtils.now();
    db.query(
            ACTIVE_MEMBERSHIPS_SQL,
            row ->
                basicMember(
                    row.text(0),
                    ChannelStore.MemberKind.of(row.text(1)).orElseThrow(),
                    personId,
                    row.text(2),
                    row.text(3),
                    true,
                    null),
            personId)
        .forEach(
            member ->
                log.append(
                    StreamLog.Audience.channel(member.channelId()),
                    StreamLog.EventType.MEMBER_CHANGED,
                    MessagingObjects.memberObject(member),
                    now));
  }

  static ChannelStore.Channel open(
      Sqlite db,
      StreamLog streamLog,
      ChannelStore.Person creator,
      String clientId,
      String name,
      String defaultAgent,
      Instant now) {
    var channelId = Ids.newId().toString();
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at, default_agent)"
            + " VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        channelId,
        name,
        creator.id(),
        clientId,
        now,
        defaultAgent);
    var channel = new ChannelStore.Channel(channelId, name, false, false, defaultAgent);
    var created =
        streamLog.append(
            StreamLog.Audience.person(channelId, null, creator.id()),
            StreamLog.EventType.CHANNEL_ADDED,
            MessagingObjects.channelObject(channel),
            now);
    join(db, channelId, creator.id(), creator.name(), now, created);
    return channel;
  }

  private static void join(
      Sqlite db, String channelId, String personId, String name, Instant now, long mark) {
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, joined_at, read_through, unread_above)"
            + " VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6)",
        channelId,
        personId,
        ChannelStore.MemberKind.PERSON.wire(),
        name,
        now,
        mark);
  }

  private static Optional<ChannelStore.Member> memberRow(
      Sqlite db, String channelId, String memberId) {
    return db.queryOne(
        "SELECT m.kind, m.name, f.handle, m.left_at FROM channel_members m"
            + " LEFT JOIN fdes f ON f.id = m.member_id"
            + " WHERE m.channel_id = ?1 AND m.member_id = ?2",
        row ->
            basicMember(
                channelId,
                ChannelStore.MemberKind.of(row.text(0)).orElseThrow(),
                memberId,
                row.text(1),
                row.text(2),
                !row.isNull(3),
                null),
        channelId,
        memberId);
  }

  private static long activeMembers(Sqlite db, String channelId) {
    return db.queryOne(
            "SELECT COUNT(*) FROM channel_members WHERE channel_id = ?1 AND left_at IS NULL",
            row -> row.integer(0),
            channelId)
        .orElseThrow();
  }
}
