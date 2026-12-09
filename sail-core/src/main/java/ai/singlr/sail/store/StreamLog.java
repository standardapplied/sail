/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.LongFunction;

/**
 * Append-only durable stream log ({@code stream_events}). Every messaging write appends its
 * whole-object change event inside the same write transaction and publishes it through {@link
 * Listener} only after the transaction commits. Reads report the current stream position from
 * {@code sqlite_sequence} so log trimming never resets the cursor to zero.
 */
public final class StreamLog {

  public enum EventType {
    CHANNEL_ADDED("channel.added"),
    CHANNEL_CHANGED("channel.changed"),
    CHANNEL_REMOVED("channel.removed"),
    MEMBER_ADDED("member.added"),
    MEMBER_CHANGED("member.changed"),
    THREAD_ADDED("thread.added"),
    THREAD_CHANGED("thread.changed"),
    THREAD_REMOVED("thread.removed"),
    THREAD_READ("thread.read"),
    MESSAGE_ADDED("message.added"),
    MESSAGE_CHANGED("message.changed");

    private final String wire;

    EventType(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<EventType> of(String wire) {
      return Arrays.stream(values()).filter(type -> type.wire.equals(wire)).findFirst();
    }
  }

  public record Event(
      long seq,
      String channelId,
      String threadId,
      String personId,
      EventType type,
      String payload,
      Instant at) {}

  /**
   * Whom an appended event is for: every active member of {@code channelId} ({@link #channel}), a
   * thread's channel members or exact restricted participants ({@link #thread}), or one person's
   * devices alone ({@link #person}).
   */
  public record Audience(
      String channelId, String threadId, String personId, List<String> participants) {

    public Audience {
      Objects.requireNonNull(channelId, "channelId");
      if (participants != null) {
        participants = List.copyOf(participants);
      }
    }

    public static Audience channel(String channelId) {
      return new Audience(channelId, null, null, null);
    }

    public static Audience thread(String channelId, String threadId, List<String> restrictedTo) {
      return new Audience(
          channelId, Objects.requireNonNull(threadId, "threadId"), null, restrictedTo);
    }

    public static Audience person(String channelId, String threadId, String personId) {
      return new Audience(channelId, threadId, Objects.requireNonNull(personId, "personId"), null);
    }
  }

  /**
   * Notified in commit order once a write transaction commits: of each event it appended to {@code
   * stream_events}, of each person it removed from the roster or disabled, and of each credential
   * it deleted. Runs inside {@link Sqlite}'s connection lock, so nothing a later commit appends is
   * heard before it returns, and must never touch the database.
   */
  @FunctionalInterface
  public interface Listener {

    Listener NONE = (event, audience) -> {};

    void appended(Event event, Audience audience);

    /** {@code personId} may no longer act: every stream they hold ends. */
    default void personEnded(String personId) {}

    /** The credential whose hash is {@code credentialHash} is gone: the streams it opened end. */
    default void credentialEnded(String credentialHash) {}
  }

  /**
   * Snapshot read atomically by {@link #open}: the newest allocated {@code position}, the highest
   * seq the log no longer holds ({@code floor}), and the channel ids the person is currently an
   * active member of.
   */
  public record Opening(long position, long floor, List<String> channels) {

    public Opening {
      channels = List.copyOf(channels);
    }
  }

  static final String POSITION_SQL = "SELECT seq FROM sqlite_sequence WHERE name = 'stream_events'";

  static final String FLOOR_SQL =
      "SELECT COALESCE((SELECT MIN(seq) FROM stream_events) - 1, (" + POSITION_SQL + "), 0)";

  static final String ACTIVE_CHANNELS_SQL =
      """
      SELECT channel_id
      FROM channel_members
      WHERE member_id = ?1 AND left_at IS NULL
      ORDER BY channel_id ASC""";

  static final String INSERT_SQL =
      """
      INSERT INTO stream_events (channel_id, thread_id, person_id, type, payload, at)
      VALUES (?, ?, ?, ?, ?, ?)
      RETURNING seq""";

  static final String PAGE_SQL =
      """
      SELECT e.seq, e.channel_id, e.thread_id, e.person_id, e.type, e.payload, e.at
      FROM stream_events e
      WHERE e.seq > ?1 AND e.seq <= ?2
        AND (e.person_id IS NULL OR e.person_id = ?3)
        AND ((e.person_id = ?3 AND e.type IN ('%s', '%s'))
             OR (EXISTS (
                     SELECT 1
                     FROM channel_members m
                     WHERE m.channel_id = e.channel_id
                       AND m.member_id = ?3
                       AND m.left_at IS NULL)
                 AND (e.thread_id IS NULL
                      OR EXISTS (
                          SELECT 1
                          FROM threads t
                          WHERE t.id = e.thread_id AND %s))))
      ORDER BY e.seq ASC"""
          .formatted(
              EventType.CHANNEL_REMOVED.wire(),
              EventType.THREAD_REMOVED.wire(),
              MessagingAccess.visibleSince("?3", "e.seq"));

  /**
   * Deletes a prefix of the log and never a row above one it keeps: the floor is the lowest seq
   * held less one, so a hole above it would be rows a cursor is never told it missed. A row stamped
   * later than one after it (the clock stepped back) goes with the older rows above it.
   */
  static final String TRIM_SQL =
      "DELETE FROM stream_events WHERE seq <= COALESCE((SELECT MAX(seq) FROM ("
          + "SELECT seq, at FROM stream_events ORDER BY seq ASC LIMIT "
          + MessagingLimits.STREAM_TRIM_BATCH
          + ") WHERE at < ?1), 0)";

  private final Sqlite db;
  private final Listener listener;

  public StreamLog(Sqlite db, Listener listener) {
    this.db = Objects.requireNonNull(db, "db");
    this.listener = Objects.requireNonNull(listener, "listener");
  }

  /**
   * The highest {@code stream_events.seq} ever allocated, read from {@code sqlite_sequence} so
   * pruning old rows never moves the cursor backwards; {@code 0} before the first event.
   */
  public long position() {
    return db.queryOne(POSITION_SQL, row -> row.integer(0)).orElse(0L);
  }

  /**
   * The highest seq the log no longer holds: the lowest it holds less one, and the position when it
   * holds none. A cursor below it has missed rows.
   */
  public long floor() {
    return db.queryOne(FLOOR_SQL, row -> row.integer(0)).orElseThrow();
  }

  /**
   * Reads {@link Opening} in one snapshot and invokes {@code register} before releasing the
   * connection lock, so no commit or publication can fall between reading {@code position} and
   * registering the subscriber.
   */
  public <T> T open(String personId, Function<Opening, T> register) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(register, "register");
    return db.read(
        () -> {
          var position = position();
          var floor = floor();
          var channels = db.query(ACTIVE_CHANNELS_SQL, row -> row.text(0), personId);
          return register.apply(new Opening(position, floor, channels));
        });
  }

  /**
   * Reads who currently reads {@code threadId} in one snapshot and invokes {@code tell} before
   * releasing the connection lock, so no commit that changes membership or participation can fall
   * between the read and the hub offer (the same lock discipline as {@link #open}). Does nothing
   * when the thread does not exist.
   */
  public void whoReads(String threadId, Consumer<Audience> tell) {
    MessagingLimits.requireThreadId(threadId);
    Objects.requireNonNull(tell, "tell");
    db.read(
        () -> {
          db.queryOne(
                  MessagingAccess.THREAD_AUDIENCE_SQL,
                  row -> {
                    var channelId = row.text(0);
                    var restricted = ThreadStore.Visibility.RESTRICTED.wire().equals(row.text(1));
                    var participants =
                        restricted ? MessagingAccess.parseParticipants(row.text(2)) : null;
                    return Audience.thread(channelId, threadId, participants);
                  },
                  threadId)
              .ifPresent(tell);
          return null;
        });
  }

  /**
   * Reads the events in {@code (after, upTo]} visible to {@code personId} as the membership and
   * thread-participation rows stand now, a restricted thread's only from the position the person
   * began to take part at ({@link MessagingAccess#visibleSince}). The span is bounded by {@link
   * MessagingLimits#STREAM_PAGE} so one call examines at most that many rows of the log.
   */
  public List<Event> page(String personId, long after, long upTo) {
    MessagingLimits.requirePersonId(personId, "Person id");
    if (after < 0) {
      throw new IllegalArgumentException("after must be at least 0.");
    }
    if (upTo < after) {
      throw new IllegalArgumentException("upTo must be at least after.");
    }
    if (upTo - after > MessagingLimits.STREAM_PAGE) {
      throw new IllegalArgumentException(
          "Stream page span must not exceed " + MessagingLimits.STREAM_PAGE + ".");
    }
    if (after == upTo) {
      return List.of();
    }
    return db.query(PAGE_SQL, StreamLog::mapEvent, after, upTo, personId);
  }

  /**
   * Deletes up to {@link MessagingLimits#STREAM_TRIM_BATCH} of the oldest rows whose timestamp is
   * earlier than {@code olderThan}. {@link #position()} does not move.
   */
  public int trim(Instant olderThan) {
    Objects.requireNonNull(olderThan, "olderThan");
    return db.transaction(
        () -> {
          db.execute(TRIM_SQL, olderThan);
          return db.changes();
        });
  }

  /**
   * Tells {@code db}'s listener, once the transaction the caller is in commits, that {@code
   * personId} left the roster or was disabled.
   */
  static void personEnded(Sqlite db, String personId) {
    db.afterCommit(() -> db.streamListener().personEnded(personId));
  }

  /**
   * Runs {@code delete}, a {@code DELETE} from a table of credentials keyed by {@code token_hash},
   * and tells {@code db}'s listener of each one it deleted as its transaction commits, the caller's
   * or one of its own: the listener hears it under the connection's lock, before any later commit
   * is published. Returns how many it deleted.
   */
  static int credentialsEnded(Sqlite db, String delete, Object... params) {
    return db.transaction(
        () -> {
          var hashes = db.query(delete + " RETURNING token_hash", row -> row.text(0), params);
          hashes.forEach(hash -> db.afterCommit(() -> db.streamListener().credentialEnded(hash)));
          return hashes.size();
        });
  }

  /**
   * Appends an event that itself moves its thread and therefore carries its own position as the
   * thread's {@code activity}. Inside the caller's write transaction, {@link #position()} plus one
   * is the {@code AUTOINCREMENT} position the insert allocates.
   */
  long appendMoving(
      Audience audience, EventType type, LongFunction<Map<String, Object>> objectAt, Instant at) {
    Objects.requireNonNull(objectAt, "objectAt");
    var next = position() + 1L;
    var seq = append(audience, type, objectAt.apply(next), at);
    if (seq != next) {
      throw new IllegalStateException(
          "The stream's next position was " + seq + ", not " + next + ".");
    }
    return seq;
  }

  long append(Audience audience, EventType type, Map<String, Object> object, Instant at) {
    Objects.requireNonNull(audience, "audience");
    Objects.requireNonNull(type, "type");
    Objects.requireNonNull(object, "object");
    Objects.requireNonNull(at, "at");
    if (audience.personId() == null
        && (object.containsKey("last_read_seq") || object.containsKey("unread"))) {
      throw new IllegalArgumentException(
          "Shared stream event must not carry per-person read state.");
    }
    var envelope = new LinkedHashMap<String, Object>();
    envelope.put(WireSchema.FIELD, WireSchema.VERSION);
    envelope.put("type", type.wire());
    envelope.put("channel_id", audience.channelId());
    if (audience.threadId() != null) {
      envelope.put("thread_id", audience.threadId());
    }
    envelope.put("object", object);
    var payload = YamlUtil.dumpJson(envelope);
    var seq =
        db.queryOne(
                INSERT_SQL,
                row -> row.integer(0),
                audience.channelId(),
                audience.threadId(),
                audience.personId(),
                type.wire(),
                payload,
                at)
            .orElseThrow();
    var event =
        new Event(
            seq, audience.channelId(), audience.threadId(), audience.personId(), type, payload, at);
    db.afterCommit(() -> listener.appended(event, audience));
    return seq;
  }

  private static Event mapEvent(Sqlite.Row row) {
    return new Event(
        row.integer(0),
        row.text(1),
        row.text(2),
        row.text(3),
        EventType.of(row.text(4)).orElseThrow(),
        row.text(5),
        row.instant(6));
  }

  public static Map<String, Object> channelObject(ChannelStore.Channel channel) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", channel.id());
    map.put("name", channel.name());
    map.put("agents_paused", channel.agentsPaused());
    map.put("unread", channel.unread());
    return map;
  }

  /**
   * What the person who read a channel is told, in the answer and in their {@code channel.changed}:
   * {@code channel} with {@code read_up_to}, the position everything they see in it is read up to.
   */
  public static Map<String, Object> channelReadObject(ChannelStore.Channel channel, long upTo) {
    var map = channelObject(channel);
    map.put("read_up_to", upTo);
    return map;
  }

  public static Map<String, Object> memberObject(ChannelStore.Member member) {
    var map = new LinkedHashMap<String, Object>();
    map.put("channel_id", member.channelId());
    map.put("kind", member.kind().wire());
    map.put("id", member.id());
    map.put("name", member.name());
    if (member.kind() == ChannelStore.MemberKind.AGENT) {
      map.put("harness", member.id());
    }
    map.put("left", member.left());
    return map;
  }

  public static Map<String, Object> threadObject(
      ThreadStore.Thread thread, boolean includeLastReadSeq) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", thread.id());
    if (thread.clientId() != null) {
      map.put("client_id", thread.clientId());
    }
    map.put("channel_id", thread.channelId());
    map.put("title", thread.title());
    map.put("visibility", thread.visibility().wire());
    map.put("owner", thread.ownerId());
    map.put("participants", thread.participants());
    if (thread.agent() != null) {
      var agent = new LinkedHashMap<String, Object>();
      agent.put("id", thread.agent());
      agent.put("for_person", thread.ownerId());
      agent.put("direct", thread.direct().wire());
      agent.put("direct_effective", thread.direct().effective(thread.agent()).wire());
      map.put("agent", agent);
    }
    if (thread.turnOpen()) {
      var turn = new LinkedHashMap<String, Object>();
      turn.put("turn_id", thread.id() + "." + thread.turn());
      turn.put("agent", thread.turnAgent());
      turn.put("since", DateTimeUtils.format(thread.turnSince()));
      map.put("turn", turn);
    }
    var last = new LinkedHashMap<String, Object>();
    last.put("seq", thread.last().seq());
    last.put("author", thread.last().authorId());
    last.put("text", thread.last().text());
    last.put("at", DateTimeUtils.format(thread.last().at()));
    map.put("last", last);
    map.put("activity", thread.activity());
    if (includeLastReadSeq) {
      map.put("last_read_seq", thread.lastReadSeq());
    }
    var computer = new LinkedHashMap<String, Object>();
    computer.put("kind", "none");
    computer.put("state", "none");
    map.put("computer", computer);
    map.put("created_at", DateTimeUtils.format(thread.createdAt()));
    return map;
  }

  /** What the person who read a thread is told, in the answer and in their {@code thread.read}. */
  public static Map<String, Object> threadReadObject(ChannelStore.ThreadRead read) {
    return withChannel(
        threadObject(read.thread(), true), read.thread().channelId(), read.channelUnread());
  }

  /**
   * {@code object}, a thread or a message, with {@code channel: {id, unread}}: whether the channel
   * of the one person it is told to still holds something they have not read, which they cannot
   * work out from the threads they hold.
   */
  public static Map<String, Object> withChannel(
      Map<String, Object> object, String channelId, boolean unread) {
    var channel = new LinkedHashMap<String, Object>();
    channel.put("id", channelId);
    channel.put("unread", unread);
    object.put("channel", channel);
    return object;
  }

  public static Map<String, Object> messageObject(ThreadStore.Message message) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", message.id().format());
    if (message.clientId() != null) {
      map.put("client_id", message.clientId());
    }
    map.put("thread_id", message.threadId());
    map.put("seq", message.seq());
    map.put("author", message.authorId());
    map.put("at", DateTimeUtils.format(message.at()));
    map.put("event", message.event());
    map.put("kind", message.kind().wire());
    if (message.turn() != null) {
      map.put("turn_id", message.threadId() + "." + message.turn());
    }
    if (message.kind() != ThreadStore.MessageKind.STEPS && message.text() != null) {
      map.put("text", message.text());
    }
    if (message.kind() == ThreadStore.MessageKind.STEPS) {
      var steps = new LinkedHashMap<String, Object>();
      steps.put("count", message.steps());
      steps.put("seconds", message.seconds());
      map.put("steps", steps);
    }
    if (message.detail() != null) {
      map.putAll(YamlUtil.parseJsonLine(message.detail(), MessagingLimits.DETAIL_MAX));
    }
    if (!message.mentions().isEmpty()) {
      map.put("mentions", message.mentions());
    }
    return map;
  }
}
