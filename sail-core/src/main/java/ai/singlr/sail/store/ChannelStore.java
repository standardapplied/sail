/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.util.List;
import java.util.Map;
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
    AGENT("agent"),
    COMPANY_AGENT("company_agent");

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

  public enum Notifications {
    ALL("all"),
    NEEDS_YOU("needs_you"),
    NONE("none");

    private final String wire;

    Notifications(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Notifications> of(String wire) {
      for (var level : values()) {
        if (level.wire.equals(wire)) {
          return Optional.of(level);
        }
      }
      return Optional.empty();
    }
  }

  public record Person(String id, String name, String handle, String role) {
    public Person(String id, String name, String handle) {
      this(id, name, handle, "member");
    }
  }

  public record Channel(
      String id,
      String name,
      boolean agentsPaused,
      boolean unread,
      String defaultAgent,
      boolean needsYou,
      Notifications notifications,
      boolean pinned) {

    public Channel {
      notifications = notifications == null ? Notifications.ALL : notifications;
    }

    public Channel(
        String id, String name, boolean agentsPaused, boolean unread, String defaultAgent) {
      this(id, name, agentsPaused, unread, defaultAgent, false, Notifications.ALL, false);
    }
  }

  public record Member(
      String channelId,
      MemberKind kind,
      String id,
      String name,
      String handle,
      boolean left,
      String harness,
      String status,
      String pausedReason,
      int consecutiveFailures,
      String threadId,
      String nextRunAt,
      int workingThreads,
      String lastActiveAt,
      String ownerId,
      String ownerName) {}

  public record CompanyAgent(
      String id, String name, String harness, boolean asksFirst, List<String> channels) {}

  public record Me(
      Person person,
      String serverId,
      String serverName,
      String serverLogoEtag,
      boolean serverCloakDefault,
      boolean serverRlOptIn,
      long serverDailyBudgetCents,
      boolean serverAgentsPaused,
      long serverDailySpentCents,
      List<Channel> channels,
      long inboxOpen,
      long inboxNeedsYou,
      long tasksOpen,
      long running,
      long runningTurns,
      long unreadThreads) {

    public Me(
        Person person,
        String serverId,
        String serverName,
        String serverLogoEtag,
        boolean serverCloakDefault,
        boolean serverRlOptIn,
        long serverDailyBudgetCents,
        boolean serverAgentsPaused,
        long serverDailySpentCents,
        List<Channel> channels,
        long inboxOpen,
        long inboxNeedsYou,
        long tasksOpen,
        long running) {
      this(
          person,
          serverId,
          serverName,
          serverLogoEtag,
          serverCloakDefault,
          serverRlOptIn,
          serverDailyBudgetCents,
          serverAgentsPaused,
          serverDailySpentCents,
          channels,
          inboxOpen,
          inboxNeedsYou,
          tasksOpen,
          running,
          0L,
          0L);
    }

    public Me(
        Person person,
        String serverId,
        String serverName,
        String serverLogoEtag,
        List<Channel> channels,
        long inboxOpen,
        long inboxNeedsYou,
        long tasksOpen,
        long running) {
      this(
          person,
          serverId,
          serverName,
          serverLogoEtag,
          false,
          false,
          0L,
          false,
          0L,
          channels,
          inboxOpen,
          inboxNeedsYou,
          tasksOpen,
          running,
          0L,
          0L);
    }

    public Me(
        Person person,
        String serverId,
        String serverName,
        String serverLogoEtag,
        boolean serverCloakDefault,
        boolean serverRlOptIn,
        List<Channel> channels,
        long inboxOpen,
        long inboxNeedsYou,
        long tasksOpen,
        long running) {
      this(
          person,
          serverId,
          serverName,
          serverLogoEtag,
          serverCloakDefault,
          serverRlOptIn,
          0L,
          false,
          0L,
          channels,
          inboxOpen,
          inboxNeedsYou,
          tasksOpen,
          running,
          0L,
          0L);
    }
  }

  static final String ACTIVE_PERSON_SQL =
      "SELECT id, handle, display_name, role FROM fdes WHERE id = ?1 AND status = 'active'";

  static final String ME_CHANNELS_SQL = ChannelMe.ME_CHANNELS_SQL;

  static final String CHANNEL_UNREAD_SQL = "SELECT " + ChannelNeedsYou.unreadIn("?1");

  /** The channel of thread {@code ?1}, and whether it is unread for the member {@code ?2} names. */
  static final String THREADS_CHANNEL_UNREAD_SQL =
      "SELECT o.channel_id, "
          + ChannelNeedsYou.unreadIn("o.channel_id")
          + " FROM threads o WHERE o.id = ?1";

  static final String KEEP_READS_OF_RESTRICTED_SQL = ChannelMembership.KEEP_READS_OF_RESTRICTED_SQL;

  static final String LIST_MEMBERS_SQL = ChannelMembership.LIST_MEMBERS_SQL;

  static final String ACTIVE_MEMBERSHIPS_SQL = ChannelMembership.ACTIVE_MEMBERSHIPS_SQL;

  static final String ME_SUMMARY_SQL = ChannelMe.ME_SUMMARY_SQL;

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
    this.serverId = ChannelMe.serverId(db);
  }

  public Sqlite db() {
    return db;
  }

  public String serverId() {
    return serverId;
  }

  /** Optional display name of this company/box, or {@code null} until set. */
  public String serverName() {
    return ChannelMe.serverName(db);
  }

  public Positioned<Me> me(String personId) {
    return me(personId, DateTimeUtils.now().toEpochMilli());
  }

  public Positioned<Me> me(String personId, long nowEpochMillis) {
    return ChannelMe.read(db, streamLog, serverId, personId, nowEpochMillis);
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
          var normalizedDefault =
              ChannelAgents.normalizeDefaultAgent(db, personId, null, defaultAgent);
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
              return new Created<>(
                  ChannelNeedsYou.channelFor(db, existing.id(), personId),
                  false,
                  streamLog.position());
            }
            throw new MessagingConflictException(
                "Client id '" + clientId + "' was already used for another channel.");
          }
          if (db.queryOne(
                  "SELECT id FROM channels WHERE name = ?1 AND archived_at IS NULL",
                  row -> row.text(0),
                  name)
              .isPresent()) {
            throw new MessagingConflictException("Channel name '" + name + "' is already taken.");
          }
          return new Created<>(
              ChannelMembership.open(
                  db, streamLog, creator, clientId, name, normalizedDefault, DateTimeUtils.now()),
              true,
              streamLog.position());
        });
  }

  /**
   * Updates mutable channel properties ({@code default_agent}); a no-op writes nothing and emits no
   * event, while a change emits one shared {@code channel.changed} without {@code unread}.
   */
  public Positioned<Channel> updateChannel(String personId, String channelId, String defaultAgent) {
    return updateChannel(personId, channelId, null, true, defaultAgent, null);
  }

  /**
   * Updates mutable channel properties ({@code default_agent} when {@code setDefaultAgent} is true,
   * and {@code agents_paused} when non-null); a no-op writes nothing and emits no event, while a
   * change emits one shared {@code channel.changed} without personal fields.
   */
  public Positioned<Channel> updateChannel(
      String personId,
      String channelId,
      boolean setDefaultAgent,
      String defaultAgent,
      Boolean agentsPaused) {
    return updateChannel(personId, channelId, null, setDefaultAgent, defaultAgent, agentsPaused);
  }

  /**
   * Updates mutable channel properties ({@code name} when non-null, {@code default_agent} when
   * {@code setDefaultAgent} is true, and {@code agents_paused} when non-null); a no-op writes
   * nothing and emits no event, while a change emits one shared {@code channel.changed} without
   * personal fields.
   */
  public Positioned<Channel> updateChannel(
      String personId,
      String channelId,
      String name,
      boolean setDefaultAgent,
      String defaultAgent,
      Boolean agentsPaused) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    var normalizedName = name == null ? null : MessagingLimits.requireChannelName(name);
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var nextName = normalizedName != null ? normalizedName : channelAccess.channelName();
          var nextAgent =
              setDefaultAgent
                  ? ChannelAgents.normalizeDefaultAgent(db, personId, channelId, defaultAgent)
                  : channelAccess.defaultAgent();
          var nextPaused = agentsPaused != null ? agentsPaused : channelAccess.agentsPaused();
          var unchanged =
              nextName.equals(channelAccess.channelName())
                  && Objects.equals(channelAccess.defaultAgent(), nextAgent)
                  && channelAccess.agentsPaused() == nextPaused;
          if (unchanged) {
            return new Positioned<>(
                ChannelNeedsYou.channelFor(db, channelId, personId), streamLog.position());
          }
          if (!nextName.equals(channelAccess.channelName())
              && db.queryOne(
                      "SELECT id FROM channels WHERE name = ?1 AND archived_at IS NULL AND id <> ?2",
                      row -> row.text(0),
                      nextName,
                      channelId)
                  .isPresent()) {
            throw new MessagingConflictException(
                "Channel name '" + nextName + "' is already taken.");
          }
          db.execute(
              "UPDATE channels SET name = ?1, default_agent = ?2, agents_paused = ?3 WHERE id = ?4",
              nextName,
              nextAgent,
              nextPaused ? 1 : 0,
              channelId);
          var channel = ChannelNeedsYou.channelFor(db, channelId, personId);
          streamLog.append(
              StreamLog.Audience.channel(channelId),
              StreamLog.EventType.CHANNEL_CHANGED,
              MessagingObjects.sharedChannelObject(channel),
              DateTimeUtils.now());
          return new Positioned<>(channel, streamLog.position());
        });
  }

  /**
   * Updates the caller's notification preference for {@code channelId}; a no-op writes nothing and
   * emits no event, while a change emits a personal {@code channel.changed}.
   */
  public Positioned<Channel> setNotifications(
      String personId, String channelId, Notifications level) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Objects.requireNonNull(level, "level");
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          if (channelAccess.notifications() == level) {
            return new Positioned<>(
                ChannelNeedsYou.channelFor(db, channelId, personId), streamLog.position());
          }
          db.execute(
              "UPDATE channel_members SET notifications = ?3"
                  + " WHERE channel_id = ?1 AND member_id = ?2",
              channelId,
              personId,
              level.wire());
          var channel = ChannelNeedsYou.channelFor(db, channelId, personId);
          streamLog.append(
              StreamLog.Audience.person(channelId, null, personId),
              StreamLog.EventType.CHANNEL_CHANGED,
              MessagingObjects.channelObject(channel),
              DateTimeUtils.now());
          return new Positioned<>(channel, streamLog.position());
        });
  }

  /**
   * Pins or unpins {@code channelId} for the caller; a no-op writes nothing and emits no event,
   * while a change emits a personal {@code channel.changed}.
   */
  public Positioned<Channel> setPinned(String personId, String channelId, boolean pinned) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          if (channelAccess.pinned() == pinned) {
            return new Positioned<>(
                ChannelNeedsYou.channelFor(db, channelId, personId), streamLog.position());
          }
          var now = DateTimeUtils.now();
          db.execute(
              "UPDATE channel_members SET pinned = ?3, pinned_at = ?4"
                  + " WHERE channel_id = ?1 AND member_id = ?2",
              channelId,
              personId,
              pinned ? 1 : 0,
              pinned ? now : null);
          var channel = ChannelNeedsYou.channelFor(db, channelId, personId);
          streamLog.append(
              StreamLog.Audience.person(channelId, null, personId),
              StreamLog.EventType.CHANNEL_CHANGED,
              MessagingObjects.channelObject(channel),
              now);
          return new Positioned<>(channel, streamLog.position());
        });
  }

  /**
   * Archives an active channel (admin action): marks {@code archived_at}, ends active memberships
   * and routines, removes all inbox items in the channel, and emits {@code channel.removed} (and
   * {@code inbox.removed}) to every active member. Throws {@link MessagingNotFoundException} when
   * unknown or already archived.
   */
  public long archiveChannel(String personId, String channelId) {
    return ChannelMembership.archive(db, streamLog, personId, channelId);
  }

  public Positioned<List<Member>> members(String personId, String channelId) {
    return ChannelMembership.members(db, streamLog, access, personId, channelId);
  }

  public Created<Member> addMember(String personId, String channelId, String personToAddId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    MessagingLimits.requirePersonId(personToAddId, "Member id");
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var target = requireActivePerson(personToAddId, "Person to add");
          return ChannelMembership.admit(
              db,
              streamLog,
              channelId,
              channelAccess.channelName(),
              channelAccess.agentsPaused(),
              channelAccess.defaultAgent(),
              target,
              DateTimeUtils.now());
        });
  }

  /** Answers the stream position the removal left. */
  public long removeMember(String personId, String channelId, String memberToRemoveId) {
    return ChannelMembership.removeMember(
        db, streamLog, access, personId, channelId, memberToRemoveId);
  }

  /**
   * Reads everything in the channel that {@code personId} sees up to {@code upTo} (or the current
   * stream position when {@code upTo} is null), what they had seen when they read it, and nothing
   * after it. The mark only rises, so a read at or below it (or of an already-read channel) writes
   * nothing and answers the channel as it is.
   */
  public Positioned<ChannelRead> readChannel(String personId, String channelId, Long upTo) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    if (upTo != null) {
      MessagingLimits.requirePositiveSeq(upTo, "up_to");
    }
    return db.transaction(
        () -> {
          var channelAccess = access.requireChannelMember(personId, channelId);
          var position = streamLog.position();
          if (upTo != null && upTo > position) {
            throw new IllegalArgumentException(
                "up_to must be at most " + position + ", where the stream stands.");
          }
          var target = upTo != null ? upTo : position;
          var held = channelAccess.readThrough();
          var before = ChannelNeedsYou.channelFor(db, channelId, personId);
          if (target <= held || !before.unread()) {
            return new Positioned<>(new ChannelRead(before, Math.max(held, target)), position);
          }
          var beforeCounts = CountsChanged.of(db, personId);
          db.execute(UPDATE_READ_THROUGH_SQL, channelId, personId, target);
          var read = new ChannelRead(ChannelNeedsYou.channelFor(db, channelId, personId), target);
          var now = DateTimeUtils.now();
          streamLog.append(
              StreamLog.Audience.person(channelId, null, personId),
              StreamLog.EventType.CHANNEL_CHANGED,
              MessagingObjects.channelReadObject(read.channel(), read.upTo()),
              now);
          InboxItems.channelRead(db, streamLog, personId, channelId, target, now);
          if (beforeCounts != null) {
            CountsChanged.announceFlips(db, streamLog, Map.of(personId, beforeCounts), now);
          }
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
          var readPayload =
              MessagingObjects.withChannel(
                  ThreadQueue.enrichForPerson(
                      db,
                      access,
                      personId,
                      read.thread(),
                      MessagingObjects.threadObject(read.thread(), true)),
                  read.thread().channelId(),
                  read.channelUnread());
          var eventSeq =
              streamLog.append(
                  StreamLog.Audience.person(thread.channelId(), threadId, personId),
                  StreamLog.EventType.THREAD_READ,
                  readPayload,
                  now);
          db.execute(ThreadStore.ADVANCE_UNREAD_ABOVE_SQL, thread.channelId(), personId, eventSeq);
          InboxItems.read(db, streamLog, personId, threadId, seq, now);
          if (thread.parentThreadId() == null && seq == thread.last().seq()) {
            CountsChanged.announceForPerson(db, streamLog, personId, now);
          }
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
    ChannelMembership.announceLeavingEveryChannel(db, personId);
  }

  private Person requireActivePerson(String personId, String role) {
    return db.queryOne(ACTIVE_PERSON_SQL, ChannelStore::mapPerson, personId)
        .orElseThrow(() -> new IllegalArgumentException(role + " is not an active person."));
  }

  static Person mapPerson(Sqlite.Row row) {
    return new Person(row.text(0), nameOf(row.text(2), row.text(1)), row.text(1), row.text(3));
  }

  /** What a person is called: their display name, or their handle when they have none. */
  static String nameOf(String displayName, String handle) {
    return displayName != null && !displayName.isBlank() ? displayName : handle;
  }
}
