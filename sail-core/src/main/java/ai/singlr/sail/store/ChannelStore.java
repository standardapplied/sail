/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Function;
import java.util.function.Supplier;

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
      for (var kind : values()) {
        if (kind.wire.equals(wire)) {
          return Optional.of(kind);
        }
      }
      return Optional.empty();
    }
  }

  public record Person(String id, String name, String handle) {}

  public record Channel(
      String id, String name, boolean agentsPaused, boolean unread, String defaultAgent) {}

  public record Member(
      String channelId, MemberKind kind, String id, String name, String handle, boolean left) {}

  public record CompanyAgent(
      String id, String name, String harness, boolean asksFirst, List<String> channels) {}

  public record Me(
      Person person,
      String serverId,
      String serverName,
      String serverLogoEtag,
      List<Channel> channels,
      long inboxOpen,
      long tasksOpen,
      long running) {}

  private record MeSummary(
      String serverName, String serverLogoEtag, long inboxOpen, long tasksOpen, long running) {}

  private record ExistingMember(
      MemberKind kind, String name, String handle, long readThrough, boolean left) {}

  static final String ACTIVE_PERSON_SQL =
      "SELECT id, handle, display_name FROM fdes WHERE id = ?1 AND status = 'active'";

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
             c.agents_paused
      FROM channel_members m
      JOIN channels c ON c.id = m.channel_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY c.name""";

  static final String CHANNEL_UNREAD_SQL = "SELECT " + unreadIn("?1");

  /** The channel of thread {@code ?1}, and whether it is unread for the member {@code ?2} names. */
  static final String THREADS_CHANNEL_UNREAD_SQL =
      "SELECT o.channel_id, " + unreadIn("o.channel_id") + " FROM threads o WHERE o.id = ?1";

  /**
   * Whether the channel {@code channel} names holds a thread the member {@code ?2} names sees and
   * has not read to its end, searched from their bound ({@code unread_above}).
   */
  private static String unreadIn(String channel) {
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
   * Writes down how far the member {@code ?2} names has read each restricted thread of the channel
   * they take part in, before their participations end: what their mark covered of those threads it
   * covered through their {@code since}, which goes with the participation.
   */
  static final String KEEP_READS_OF_RESTRICTED_SQL =
      MessagingAccess.keepReads(
          "t.channel_id = ?1 AND t.visibility = 'restricted' AND t.id IN"
              + " (SELECT thread_id FROM thread_participants WHERE member_id = ?2)");

  /** A person still on the roster is named as it names them now; one removed, as it last did. */
  static final String LIST_MEMBERS_SQL =
      """
      SELECT m.channel_id, m.kind, m.member_id,
             COALESCE(NULLIF(f.display_name, ''), f.handle, m.name), m.left_at, f.handle
      FROM channel_members m
      LEFT JOIN fdes f ON f.id = m.member_id
      WHERE m.channel_id = ?1
      ORDER BY m.member_id ASC""";

  /** The active memberships of the person {@code ?1}, each named as the roster names them now. */
  static final String ACTIVE_MEMBERSHIPS_SQL =
      """
      SELECT m.channel_id, m.kind, COALESCE(NULLIF(f.display_name, ''), f.handle), f.handle
      FROM channel_members m
      JOIN fdes f ON f.id = m.member_id
      WHERE m.member_id = ?1 AND m.left_at IS NULL
      ORDER BY m.channel_id ASC""";

  /**
   * Single-statement scalar summary for {@link #me(String)}: server name plus open/running counts.
   */
  static final String ME_SUMMARY_SQL =
      "SELECT (SELECT name FROM catalog),"
          + " (SELECT logo_etag FROM catalog),"
          + " ("
          + InboxItems.OPEN_COUNT_SQL
          + "),"
          + " ("
          + TaskBoard.OPEN_COUNT_SQL
          + "),"
          + " ("
          + ThreadStore.RUNNING_COUNT_SQL
          + ")";

  /**
   * Raises the member's mark to {@code ?3}, and their search bound with it: the unread check takes
   * every channel-visible thread above the bound as active since the mark, so the bound is never
   * below it.
   */
  static final String UPDATE_READ_THROUGH_SQL =
      "UPDATE channel_members SET read_through = ?3, unread_above = MAX(unread_above, ?3)"
          + " WHERE channel_id = ?1 AND member_id = ?2";

  /**
   * A thread as the person who read it is answered it, and whether their channel still holds
   * something they have not read, both as they are once the read is stored.
   */
  public record ThreadRead(ThreadStore.Thread thread, boolean channelUnread) {}

  /**
   * A channel as the person who read it is answered it and their other devices are told: {@code
   * upTo} is the stream position their mark stands at, everything in the channel they see up to it
   * read, and the channel's {@code unread} is whether something later is not.
   */
  public record ChannelRead(Channel channel, long upTo) {}

  /**
   * What a command answered, with its caller's own flag of the channel it was made in as the flag
   * is once the command is done.
   */
  public record Flagged<T>(T answer, String channelId, boolean unread) {}

  private final Sqlite db;
  private final StreamLog streamLog;
  private final MessagingAccess access;
  private final String serverId;

  public ChannelStore(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.access = new MessagingAccess(db);
    this.serverId = new DatabaseCatalog(db).id();
  }

  public String serverId() {
    return serverId;
  }

  /** Optional display name of this company/box, or {@code null} until set. */
  public String serverName() {
    return new DatabaseCatalog(db).name().orElse(null);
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
                  row ->
                      new Channel(
                          row.text(0),
                          row.text(1),
                          row.integer(4) != 0,
                          row.integer(2) != 0,
                          row.text(3)),
                  personId);
          var summary =
              db.queryOne(
                      ME_SUMMARY_SQL,
                      row ->
                          new MeSummary(
                              Strings.isBlank(row.text(0)) ? null : row.text(0),
                              Strings.isBlank(row.text(1)) ? null : row.text(1),
                              row.integer(2),
                              row.integer(3),
                              row.integer(4)),
                      personId)
                  .orElseThrow();
          return new Positioned<>(
              new Me(
                  person,
                  serverId,
                  summary.serverName(),
                  summary.serverLogoEtag(),
                  channels,
                  summary.inboxOpen(),
                  summary.tasksOpen(),
                  summary.running()),
              position);
        });
  }

  public Created<Channel> createChannel(String personId, String clientId, String name) {
    return createChannel(personId, clientId, name, null);
  }

  public Created<Channel> createChannel(
      String personId, String clientId, String name, String defaultAgent) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireClientId(clientId);
    MessagingLimits.requireChannelName(name);
    return db.transaction(
        () -> {
          var creator = requireActivePerson(personId, "Caller");
          var normalizedDefault = ChannelAgents.normalizeDefaultAgent(db, null, defaultAgent);
          var byClient =
              db.queryOne(
                  "SELECT id, name, default_agent FROM channels"
                      + " WHERE created_by = ?1 AND client_id = ?2",
                  row -> new Channel(row.text(0), row.text(1), false, false, row.text(2)),
                  personId,
                  clientId);
          if (byClient.isPresent()) {
            var existing = byClient.get();
            if (existing.name().equals(name)
                && Objects.equals(existing.defaultAgent(), normalizedDefault)) {
              access.requireChannelMember(personId, existing.id());
              var unread = access.channelUnread(existing.id(), personId);
              return new Created<>(
                  new Channel(existing.id(), name, false, unread, existing.defaultAgent()),
                  false,
                  streamLog.position());
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another channel.");
          }
          if (db.queryOne("SELECT id FROM channels WHERE name = ?1", row -> row.text(0), name)
              .isPresent()) {
            throw new MessagingConflictException("Channel name '" + name + "' is already taken.");
          }
          return new Created<>(
              open(creator, clientId, name, normalizedDefault, DateTimeUtils.now()),
              true,
              streamLog.position());
        });
  }

  /**
   * Updates mutable channel properties ({@code default_agent}); a no-op writes nothing and emits no
   * event, while a change emits one shared {@code channel.changed} without {@code unread}.
   */
  public Positioned<Channel> updateChannel(String personId, String channelId, String defaultAgent) {
    return updateChannel(personId, channelId, true, defaultAgent, null);
  }

  /**
   * Updates mutable channel properties ({@code default_agent} when {@code setDefaultAgent} is true,
   * and {@code agents_paused} when non-null); a no-op writes nothing and emits no event, while a
   * change emits one shared {@code channel.changed} without {@code unread}.
   */
  public Positioned<Channel> updateChannel(
      String personId,
      String channelId,
      boolean setDefaultAgent,
      String defaultAgent,
      Boolean agentsPaused) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var nextAgent =
              setDefaultAgent
                  ? ChannelAgents.normalizeDefaultAgent(db, channelId, defaultAgent)
                  : channelAccess.defaultAgent();
          var nextPaused = agentsPaused != null ? agentsPaused : channelAccess.agentsPaused();
          var unread = access.channelUnread(channelId, personId);
          if (Objects.equals(channelAccess.defaultAgent(), nextAgent)
              && channelAccess.agentsPaused() == nextPaused) {
            return new Positioned<>(
                new Channel(channelId, channelAccess.channelName(), nextPaused, unread, nextAgent),
                streamLog.position());
          }
          db.execute(
              "UPDATE channels SET default_agent = ?1, agents_paused = ?2 WHERE id = ?3",
              nextAgent,
              nextPaused ? 1 : 0,
              channelId);
          var updated =
              new Channel(channelId, channelAccess.channelName(), nextPaused, unread, nextAgent);
          streamLog.append(
              StreamLog.Audience.channel(channelId),
              StreamLog.EventType.CHANNEL_CHANGED,
              MessagingObjects.sharedChannelObject(updated),
              DateTimeUtils.now());
          return new Positioned<>(updated, streamLog.position());
        });
  }

  /**
   * Makes channel {@code name}, {@code creator}'s at {@code now}, in the caller's transaction: told
   * to its creator alone ({@code channel.added}), who joins it with what it holds read.
   */
  Channel open(Person creator, String clientId, String name, String defaultAgent, Instant now) {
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
    var channel = new Channel(channelId, name, false, false, defaultAgent);
    var created =
        streamLog.append(
            StreamLog.Audience.person(channelId, null, creator.id()),
            StreamLog.EventType.CHANNEL_ADDED,
            MessagingObjects.channelObject(channel),
            now);
    join(channelId, creator.id(), creator.name(), now, created);
    return channel;
  }

  public Positioned<List<Member>> members(String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.read(
        () -> {
          access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          var people =
              db.query(
                  LIST_MEMBERS_SQL,
                  row ->
                      new Member(
                          row.text(0),
                          MemberKind.of(row.text(1)).orElseThrow(),
                          row.text(2),
                          row.text(3),
                          row.text(5),
                          !row.isNull(4)),
                  channelId);
          return new Positioned<>(ChannelAgents.members(db, channelId, people), position);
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
          return admit(
              channelId,
              channelAccess.channelName(),
              channelAccess.defaultAgent(),
              target,
              DateTimeUtils.now());
        });
  }

  /**
   * Makes active person {@code target} a member of channel {@code channelId}, named {@code
   * channelName}, at {@code now}, in the caller's transaction, with what it holds read: told to
   * them ({@code channel.added}) and to the channel ({@code member.added}, or {@code
   * member.changed} for one who left and comes back). One who is a member already is answered as
   * they are, nothing written; a full channel is refused.
   */
  Created<Member> admit(
      String channelId, String channelName, String defaultAgent, Person target, Instant now) {
    var existing = memberRow(channelId, target.id());
    if (existing.isPresent() && !existing.get().left()) {
      return new Created<>(
          new Member(
              channelId, existing.get().kind(), target.id(), target.name(), target.handle(), false),
          false,
          streamLog.position());
    }
    MessagingLimits.requireMemberCapacity(activeMembers(channelId));
    var member =
        new Member(
            channelId, MemberKind.PERSON, target.id(), target.name(), target.handle(), false);
    streamLog.append(
        StreamLog.Audience.person(channelId, null, target.id()),
        StreamLog.EventType.CHANNEL_ADDED,
        MessagingObjects.channelObject(
            new Channel(channelId, channelName, false, false, defaultAgent)),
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
              + " SET left_at = NULL, name = ?3, read_through = ?4, unread_above = ?4"
              + " WHERE channel_id = ?1 AND member_id = ?2",
          channelId,
          target.id(),
          target.name(),
          joined);
    } else {
      join(channelId, target.id(), target.name(), now, joined);
    }
    return new Created<>(member, true, streamLog.position());
  }

  /** Answers the stream position the removal left. */
  public long removeMember(String personId, String channelId, String memberToRemoveId) {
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
          var existing = memberRow(channelId, memberToRemoveId);
          if (existing.isEmpty() || existing.get().left()) {
            return streamLog.position();
          }
          if (activeMembers(channelId) <= 1) {
            throw new MessagingConflictException(
                "Cannot remove the last remaining member of a channel.");
          }
          var now = DateTimeUtils.now();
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
              new Member(
                  channelId,
                  existing.get().kind(),
                  memberToRemoveId,
                  existing.get().name(),
                  existing.get().handle(),
                  true);
          streamLog.append(
              StreamLog.Audience.person(channelId, null, memberToRemoveId),
              StreamLog.EventType.CHANNEL_REMOVED,
              MessagingObjects.channelObject(
                  new Channel(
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
          InboxItems.lost(db, streamLog, memberToRemoveId, channelId, null, now);
          return streamLog.position();
        });
  }

  /**
   * Reads everything in the channel that {@code personId} sees up to the stream position {@code
   * upTo}, what they had seen when they read it, and nothing after it: a read sent late, or after
   * one that named a later position, reads no more than they saw. The mark only rises, so a read at
   * or below it writes nothing and answers the channel as it is; so does a read of a channel that
   * holds nothing unread, where every message told by {@code upTo} is read already.
   */
  public Positioned<ChannelRead> readChannel(String personId, String channelId, long upTo) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requirePositiveSeq(upTo, "up_to");
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          if (upTo > position) {
            throw new IllegalArgumentException(
                "up_to must be at most " + position + ", where the stream stands.");
          }
          var held = channelAccess.readThrough();
          var unread = access.channelUnread(channelId, personId);
          if (upTo <= held || !unread) {
            return new Positioned<>(
                new ChannelRead(
                    new Channel(
                        channelId,
                        channelAccess.channelName(),
                        channelAccess.agentsPaused(),
                        unread,
                        channelAccess.defaultAgent()),
                    Math.max(held, upTo)),
                position);
          }
          db.execute(UPDATE_READ_THROUGH_SQL, channelId, personId, upTo);
          var read =
              new ChannelRead(
                  new Channel(
                      channelId,
                      channelAccess.channelName(),
                      channelAccess.agentsPaused(),
                      access.channelUnread(channelId, personId),
                      channelAccess.defaultAgent()),
                  upTo);
          var now = DateTimeUtils.now();
          streamLog.append(
              StreamLog.Audience.person(channelId, null, personId),
              StreamLog.EventType.CHANNEL_CHANGED,
              MessagingObjects.channelReadObject(read.channel(), read.upTo()),
              now);
          InboxItems.channelRead(db, streamLog, personId, channelId, upTo, now);
          return new Positioned<>(read, streamLog.position());
        });
  }

  /**
   * Runs {@code command}, a post by {@code personId} in the thread {@code threadOf} names of its
   * answer, and reads in the same transaction, after it, whether that thread's channel is still
   * unread for them: a post reads its thread for its author, which may have been the channel's last
   * unread one.
   */
  public <T> Flagged<T> flagged(
      String personId, Supplier<T> command, Function<T, String> threadOf) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.transaction(
        () -> {
          var answer = command.get();
          return db.queryOne(
                  THREADS_CHANNEL_UNREAD_SQL,
                  row -> new Flagged<>(answer, row.text(0), row.integer(1) != 0),
                  threadOf.apply(answer),
                  personId)
              .orElseThrow();
        });
  }

  public Positioned<ThreadRead> readThread(String personId, String threadId, long seq) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(seq, "seq");
    return db.transaction(
        () -> {
          var thread = access.requireThread(personId, threadId);
          if (seq > thread.last().seq()) {
            throw new IllegalArgumentException(
                "Read seq must be between 1 and " + thread.last().seq() + ".");
          }
          if (seq <= thread.lastReadSeq()) {
            return new Positioned<>(
                new ThreadRead(thread, access.channelUnread(thread.channelId(), personId)),
                streamLog.position());
          }
          db.execute(ThreadStore.UPSERT_THREAD_READ_SQL, threadId, personId, seq);
          var read =
              new ThreadRead(
                  thread.withLastReadSeq(seq), access.channelUnread(thread.channelId(), personId));
          var now = DateTimeUtils.now();
          var eventSeq =
              streamLog.append(
                  StreamLog.Audience.person(thread.channelId(), threadId, personId),
                  StreamLog.EventType.THREAD_READ,
                  MessagingObjects.threadReadObject(read),
                  now);
          db.execute(ThreadStore.ADVANCE_UNREAD_ABOVE_SQL, thread.channelId(), personId, eventSeq);
          InboxItems.read(db, streamLog, personId, threadId, seq, now);
          return new Positioned<>(read, streamLog.position());
        });
  }

  /**
   * Lists every agent harness offered across the active channels {@code personId} is an active
   * member of, ordered by harness id, with the stream position at the read snapshot.
   */
  public Positioned<List<CompanyAgent>> companyAgents(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = streamLog.position();
          return new Positioned<>(
              ChannelAgents.offeredAcrossVisibleChannels(db, personId), position);
        });
  }

  /**
   * Appends, in the transaction that is about to delete {@code personId} from the roster, a {@code
   * member.changed} saying they left for each channel they are an active member of: the delete's
   * trigger ({@code fdes_left_channels}) marks those rows and can write no event. One read and one
   * append a channel, whatever the channels hold.
   */
  static void announceLeavingEveryChannel(Sqlite db, String personId) {
    var log = new StreamLog(db, db.streamListener());
    var now = DateTimeUtils.now();
    db.query(
            ACTIVE_MEMBERSHIPS_SQL,
            row ->
                new Member(
                    row.text(0),
                    MemberKind.of(row.text(1)).orElseThrow(),
                    personId,
                    row.text(2),
                    row.text(3),
                    true),
            personId)
        .forEach(
            member ->
                log.append(
                    StreamLog.Audience.channel(member.channelId()),
                    StreamLog.EventType.MEMBER_CHANGED,
                    MessagingObjects.memberObject(member),
                    now));
  }

  private Optional<ExistingMember> memberRow(String channelId, String memberId) {
    return db.queryOne(
        "SELECT m.kind, m.name, f.handle, m.read_through, m.left_at FROM channel_members m"
            + " LEFT JOIN fdes f ON f.id = m.member_id"
            + " WHERE m.channel_id = ?1 AND m.member_id = ?2",
        row ->
            new ExistingMember(
                MemberKind.of(row.text(0)).orElseThrow(),
                row.text(1),
                row.text(2),
                row.integer(3),
                !row.isNull(4)),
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
   * Makes {@code personId} a member whose mark is {@code mark}, the position at which they joined:
   * what the channel already holds is read for them.
   */
  private void join(String channelId, String personId, String name, Instant now, long mark) {
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, joined_at, read_through, unread_above)"
            + " VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6)",
        channelId,
        personId,
        MemberKind.PERSON.wire(),
        name,
        now,
        mark);
  }

  private Person requireActivePerson(String personId, String role) {
    return db.queryOne(ACTIVE_PERSON_SQL, ChannelStore::mapPerson, personId)
        .orElseThrow(() -> new IllegalArgumentException(role + " is not an active person."));
  }

  static Person mapPerson(Sqlite.Row row) {
    return new Person(row.text(0), nameOf(row.text(2), row.text(1)), row.text(1));
  }

  /** What a person is called: their display name, or their handle when they have none. */
  static String nameOf(String displayName, String handle) {
    return Strings.isNotBlank(displayName) ? displayName : handle;
  }
}
