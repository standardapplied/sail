/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Channels, channel membership, the caller's {@code /me} snapshot and channel-wide read marks over
 * SQLite. Every write records its {@link StreamLog} event in the same transaction.
 */
public final class ChannelStore {

  public enum MemberKind {
    PERSON("person"),
    AGENT("agent");

    private final String wire;

    MemberKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<MemberKind> of(String wire) {
      return Arrays.stream(values()).filter(kind -> kind.wire.equals(wire)).findFirst();
    }
  }

  public record Person(String id, String name) {}

  public record Channel(String id, String name, boolean agentsPaused, boolean unread) {}

  public record Member(String channelId, MemberKind kind, String id, String name, boolean left) {}

  public record Me(Person person, String serverId, List<Channel> channels, int inboxOpen) {}

  private record ExistingMember(MemberKind kind, String name, long readThrough, boolean left) {}

  static final String ACTIVE_PERSON_SQL =
      "SELECT id, handle, display_name FROM fdes WHERE id = ?1 AND status = 'active'";

  private static final String UNREAD_ABOVE =
      "EXISTS (SELECT 1 FROM threads t WHERE t.channel_id = ?1 AND t.activity > ?3 AND "
          + MessagingAccess.unread("?2")
          + ")";

  static final String ME_CHANNELS_SQL =
      """
      SELECT c.id, c.name,
             EXISTS (
                 SELECT 1
                 FROM threads t
                 WHERE t.channel_id = m.channel_id AND t.activity > m.read_through AND
      """
          + MessagingAccess.unread("m.member_id")
          + """
             ) AS unread
      FROM channel_members m
      JOIN channels c ON c.id = m.channel_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY c.name""";

  static final String CHANNEL_UNREAD_SQL = "SELECT " + UNREAD_ABOVE;

  /** A person still on the roster is named as it names them now; one removed, as it last did. */
  static final String LIST_MEMBERS_SQL =
      """
      SELECT m.channel_id, m.kind, m.member_id,
             COALESCE(NULLIF(f.display_name, ''), f.handle, m.name), m.left_at
      FROM channel_members m
      LEFT JOIN fdes f ON f.id = m.member_id
      WHERE m.channel_id = ?1
      ORDER BY m.member_id ASC""";

  static final String MARK_CHANNEL_READ_SQL =
      "INSERT INTO thread_reads (thread_id, person_id, seq)"
          + " SELECT t.id, ?2, t.last_seq FROM threads t"
          + " WHERE t.channel_id = ?1 AND t.activity > ?3 AND "
          + MessagingAccess.unread("?2")
          + " ON CONFLICT (thread_id, person_id) DO UPDATE SET seq = excluded.seq";

  static final String UPDATE_READ_THROUGH_SQL =
      "UPDATE channel_members SET read_through = ?3, unread_above = ?3"
          + " WHERE channel_id = ?1 AND member_id = ?2";

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final String serverId;

  public ChannelStore(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = new StreamLog(db);
    this.access = new MessagingAccess(db);
    this.serverId = new DatabaseCatalog(db).id();
  }

  public Positioned<Me> me(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = streamLog.position();
          var person =
              db.queryOne(ACTIVE_PERSON_SQL, ChannelStore::mapPerson, personId)
                  .orElseThrow(MessagingNotFoundException::person);
          var channels =
              db.query(
                  ME_CHANNELS_SQL,
                  row -> new Channel(row.text(0), row.text(1), false, row.integer(2) != 0),
                  personId);
          return new Positioned<>(new Me(person, serverId, channels, 0), position);
        });
  }

  public Created<Channel> createChannel(String personId, String clientId, String name) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireClientId(clientId);
    MessagingLimits.requireChannelName(name);
    return db.transaction(
        () -> {
          var creator = requireActivePerson(personId, "Caller");
          var byClient =
              db.queryOne(
                  "SELECT id, name FROM channels WHERE created_by = ?1 AND client_id = ?2",
                  row -> new Channel(row.text(0), row.text(1), false, false),
                  personId,
                  clientId);
          if (byClient.isPresent()) {
            var existing = byClient.get();
            if (existing.name().equals(name)) {
              var member = access.requireChannelMember(personId, existing.id());
              var unread = isChannelUnread(existing.id(), member.readThrough(), personId);
              return new Created<>(new Channel(existing.id(), name, false, unread), false);
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another channel.");
          }
          if (db.queryOne("SELECT id FROM channels WHERE name = ?1", row -> row.text(0), name)
              .isPresent()) {
            throw new MessagingConflictException("Channel name '" + name + "' is already taken.");
          }
          var channelId = Ids.newId().toString();
          var now = DateTimeUtils.now();
          db.execute(
              "INSERT INTO channels (id, name, created_by, client_id, created_at)"
                  + " VALUES (?1, ?2, ?3, ?4, ?5)",
              channelId,
              name,
              personId,
              clientId,
              now);
          var channel = new Channel(channelId, name, false, false);
          streamLog.append(
              channelId,
              null,
              personId,
              StreamLog.EventType.CHANNEL_ADDED,
              StreamLog.channelObject(channel),
              now);
          join(channelId, personId, creator.name(), now);
          return new Created<>(channel, true);
        });
  }

  public Positioned<List<Member>> members(String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var list =
              db.query(
                  LIST_MEMBERS_SQL,
                  row ->
                      new Member(
                          row.text(0),
                          MemberKind.of(row.text(1)).orElseThrow(),
                          row.text(2),
                          row.text(3),
                          !row.isNull(4)),
                  channelId);
          return new Positioned<>(list, position);
        });
  }

  public Created<Member> addMember(String personId, String channelId, String personToAddId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requirePersonId(personToAddId, "Member id");
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var target = requireActivePerson(personToAddId, "Person to add");
          var existing = memberRow(channelId, personToAddId);
          if (existing.isPresent() && !existing.get().left()) {
            var current = existing.get();
            return new Created<>(
                new Member(channelId, current.kind(), personToAddId, target.name(), false), false);
          }
          MessagingLimits.requireMemberCapacity(activeMembers(channelId));
          var now = DateTimeUtils.now();
          var member =
              new Member(channelId, MemberKind.PERSON, personToAddId, target.name(), false);
          if (existing.isPresent()) {
            db.execute(
                "UPDATE channel_members SET left_at = NULL, name = ?3"
                    + " WHERE channel_id = ?1 AND member_id = ?2",
                channelId,
                personToAddId,
                target.name());
          } else {
            join(channelId, personToAddId, target.name(), now);
          }
          streamLog.append(
              channelId,
              null,
              null,
              existing.isPresent()
                  ? StreamLog.EventType.MEMBER_CHANGED
                  : StreamLog.EventType.MEMBER_ADDED,
              StreamLog.memberObject(member),
              now);
          var readThrough = existing.map(ExistingMember::readThrough).orElse(0L);
          streamLog.append(
              channelId,
              null,
              personToAddId,
              StreamLog.EventType.CHANNEL_ADDED,
              StreamLog.channelObject(
                  new Channel(
                      channelId,
                      channelAccess.channelName(),
                      false,
                      isChannelUnread(channelId, readThrough, personToAddId))),
              now);
          return new Created<>(member, true);
        });
  }

  public void removeMember(String personId, String channelId, String memberToRemoveId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requirePersonId(memberToRemoveId, "Member id");
    db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var existing = memberRow(channelId, memberToRemoveId);
          if (existing.isEmpty() || existing.get().left()) {
            return;
          }
          if (activeMembers(channelId) <= 1) {
            throw new MessagingConflictException(
                "Cannot remove the last remaining member of a channel.");
          }
          var now = DateTimeUtils.now();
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
              new Member(
                  channelId, existing.get().kind(), memberToRemoveId, existing.get().name(), true);
          streamLog.append(
              channelId,
              null,
              null,
              StreamLog.EventType.MEMBER_CHANGED,
              StreamLog.memberObject(leftMember),
              now);
          streamLog.append(
              channelId,
              null,
              memberToRemoveId,
              StreamLog.EventType.CHANNEL_REMOVED,
              StreamLog.channelObject(
                  new Channel(channelId, channelAccess.channelName(), false, false)),
              now);
        });
  }

  public Channel readChannel(String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          db.execute(MARK_CHANNEL_READ_SQL, channelId, personId, channelAccess.readThrough());
          var channel = new Channel(channelId, channelAccess.channelName(), false, false);
          if (db.changes() == 0) {
            return channel;
          }
          var eventSeq =
              streamLog.append(
                  channelId,
                  null,
                  personId,
                  StreamLog.EventType.CHANNEL_CHANGED,
                  StreamLog.channelObject(channel),
                  DateTimeUtils.now());
          db.execute(UPDATE_READ_THROUGH_SQL, channelId, personId, eventSeq);
          return channel;
        });
  }

  private Optional<ExistingMember> memberRow(String channelId, String memberId) {
    return db.queryOne(
        "SELECT kind, name, read_through, left_at FROM channel_members"
            + " WHERE channel_id = ?1 AND member_id = ?2",
        row ->
            new ExistingMember(
                MemberKind.of(row.text(0)).orElseThrow(),
                row.text(1),
                row.integer(2),
                !row.isNull(3)),
        channelId,
        memberId);
  }

  private long activeMembers(String channelId) {
    return db.queryOne(
            "SELECT COUNT(*) FROM channel_members WHERE channel_id = ?1 AND left_at IS NULL",
            row -> row.integer(0),
            channelId)
        .orElseThrow();
  }

  /**
   * Makes {@code personId} a member who has read nothing: what the channel already holds is unread
   * for them, as the contract counts it, until they read it.
   */
  private void join(String channelId, String personId, String name, Instant now) {
    db.execute(
        "INSERT INTO channel_members (channel_id, member_id, kind, name, joined_at)"
            + " VALUES (?1, ?2, ?3, ?4, ?5)",
        channelId,
        personId,
        MemberKind.PERSON.wire(),
        name,
        now);
  }

  private Person requireActivePerson(String personId, String role) {
    return db.queryOne(ACTIVE_PERSON_SQL, ChannelStore::mapPerson, personId)
        .orElseThrow(() -> new IllegalArgumentException(role + " is not an active person."));
  }

  private boolean isChannelUnread(String channelId, long readThrough, String personId) {
    return db.queryOne(CHANNEL_UNREAD_SQL, row -> row.integer(0), channelId, personId, readThrough)
            .orElse(0L)
        != 0;
  }

  private static Person mapPerson(Sqlite.Row row) {
    var displayName = row.text(2);
    var name = Strings.isNotBlank(displayName) ? displayName : row.text(1);
    return new Person(row.text(0), name);
  }
}
