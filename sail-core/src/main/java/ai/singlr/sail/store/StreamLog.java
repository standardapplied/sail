/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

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
import java.util.function.LongSupplier;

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
    MESSAGE_CHANGED("message.changed"),
    TASK_CHANGED("task.changed"),
    TASK_REMOVED("task.removed"),
    COMPUTER_CHANGED("computer.changed"),
    ENVIRONMENT_CHANGED("environment.changed"),
    INBOX_ADDED("inbox.added"),
    INBOX_CHANGED("inbox.changed"),
    INBOX_REMOVED("inbox.removed"),
    RUNNER_CHANGED("runner.changed"),
    RUNNER_REMOVED("runner.removed"),
    SERVER_CHANGED("server.changed"),
    TERMINAL_SESSIONS_CHANGED("terminal.sessions.changed"),
    AGENT_AUTH_CHANGED("agent_auth.changed"),
    COUNTS_CHANGED("counts.changed"),
    BADGE_CHANGED("badge.changed"),
    PERSON_CHANGED("person.changed"),
    FOUNDATIONS_CHANGED("foundations.changed"),
    ARTIFACT_PUBLISHED("artifact.published"),
    ARTIFACT_DELETED("artifact.deleted"),
    WIDGET_STATE_CHANGED("widget.state.changed"),
    CHECKPOINTS_CHANGED("checkpoints.changed"),
    KNOWLEDGE_CHANGED("knowledge.changed");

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
      Instant at,
      boolean silent) {

    public Event(
        long seq,
        String channelId,
        String threadId,
        String personId,
        EventType type,
        String payload,
        Instant at) {
      this(seq, channelId, threadId, personId, type, payload, at, false);
    }
  }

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

    /** Every authenticated user in the company (channel-less shared audience). */
    public static Audience company() {
      return new Audience("", null, null, null);
    }

    /** Strictly one person's devices alone, outside any channel (never visible to admins). */
    public static Audience personOnly(String personId) {
      return new Audience("", null, Objects.requireNonNull(personId, "personId"), null);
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
        AND ((e.person_id = ?3 AND e.type IN ('%s', '%s', '%s'))
             OR (e.channel_id = ''
                 AND (e.person_id IS NULL OR e.person_id = ?3)
                 AND EXISTS (SELECT 1 FROM fdes f WHERE f.id = ?3 AND f.status = 'active'))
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
              EventType.INBOX_REMOVED.wire(),
              MessagingAccess.visibleSince("?3", "e.seq"));

  /**
   * Deletes a prefix of the log and never a row above one it keeps: the floor is the lowest seq
   * held less one, so a hole above it would be rows a cursor is never told it missed. A row stamped
   * later than one after it (the clock stepped back) goes with the older rows above it.
   */
  static final String EXTERNAL_TERMINAL_SESSIONS_SQL =
      """
      SELECT seq, channel_id, thread_id, person_id, type, payload, at
      FROM stream_events
      WHERE seq > ?1 AND channel_id = '' AND person_id IS NOT NULL AND type IN (?2, ?3)
      ORDER BY seq ASC
      LIMIT ?4""";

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
    return position(db);
  }

  /** Reads {@link #position()} directly from {@code db} inside the caller's transaction or read. */
  public static long position(Sqlite db) {
    return Objects.requireNonNull(db, "db")
        .queryOne(POSITION_SQL, row -> row.integer(0))
        .orElse(0L);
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
   * Verifies {@code personId} currently reads {@code threadId} and, when {@code tell} is non-null,
   * delivers the thread's live audience before releasing the database read lock (K5c typing).
   */
  public void whoReadsAsMember(String personId, String threadId, Consumer<Audience> tell) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireThreadId(threadId);
    db.read(
        () -> {
          var threadAccess = new MessagingAccess(db).requireThreadAccess(personId, threadId);
          if (tell != null) {
            tell.accept(
                Audience.thread(threadAccess.channelId(), threadId, threadAccess.restrictedTo()));
          }
          return null;
        });
  }

  /**
   * Reads the events in {@code (after, upTo]} visible to {@code personId} as the membership and
   * thread-participation rows stand now, a restricted thread's only from the position the person
   * began to take part at ({@link MessagingAccess#visibleSince}). Three of a person's own events
   * reach them whatever they see now, since each says only that something is gone: {@code
   * channel.removed}, {@code thread.removed} and {@code inbox.removed}. The span is bounded by
   * {@link MessagingLimits#STREAM_PAGE} so one call examines at most that many rows of the log.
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
   * Reads up to {@code limit} {@code terminal.sessions.changed} events committed past {@code
   * publishedSeq} (e.g., by the out-of-process terminal host) under the SQLite connection lock,
   * delivers each to {@code deliver}, and returns the new high-water seq. Running inside {@link
   * Sqlite#read} serializes against in-process commits so in-process events already published via
   * {@link Listener} are never delivered twice.
   */
  public long relayExternalTerminalSessions(
      LongSupplier publishedSeq, int limit, Consumer<Event> deliver) {
    Objects.requireNonNull(publishedSeq, "publishedSeq");
    Objects.requireNonNull(deliver, "deliver");
    return db.read(
        () -> {
          var after = publishedSeq.getAsLong();
          var current = position();
          if (current <= after) {
            return after;
          }
          var events =
              db.query(
                  EXTERNAL_TERMINAL_SESSIONS_SQL,
                  StreamLog::mapEvent,
                  after,
                  EventType.TERMINAL_SESSIONS_CHANGED.wire(),
                  EventType.AGENT_AUTH_CHANGED.wire(),
                  limit);
          for (var event : events) {
            deliver.accept(event);
          }
          return events.isEmpty()
              ? current
              : events.size() < limit
                  ? Math.max(current, events.getLast().seq())
                  : events.getLast().seq();
        });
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
   * Appends a {@code foundations.changed} event inside the caller's write transaction using {@code
   * db}'s registered stream listener.
   */
  public static void foundationChanged(
      Sqlite db, Audience audience, String kind, String id, Instant at) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(kind, "kind");
    Objects.requireNonNull(id, "id");
    var object = new LinkedHashMap<String, Object>();
    object.put("kind", kind);
    object.put("id", id);
    new StreamLog(db, db.streamListener())
        .append(audience, EventType.FOUNDATIONS_CHANGED, object, at);
  }

  /**
   * Appends a personal {@code badge.changed} event carrying the server-owned unified app-icon count
   * ({@code badge_count = inbox_needs_you + terminals_attention}) for {@code personId}.
   */
  public long appendBadgeChanged(
      String personId, long badgeCount, long inboxNeedsYou, long terminalsAttention, Instant at) {
    MessagingLimits.requirePersonId(personId, "Person id");
    var body = new LinkedHashMap<String, Object>();
    body.put("badge_count", Math.max(0L, badgeCount));
    body.put("inbox_needs_you", Math.max(0L, inboxNeedsYou));
    body.put("terminals_attention", Math.max(0L, terminalsAttention));
    return db.transaction(
        () -> append(Audience.personOnly(personId), EventType.BADGE_CHANGED, body, at));
  }

  /**
   * Tells {@code db}'s listener, once the transaction the caller is in commits, that {@code
   * personId} left the roster or was disabled, and drops any registered push devices for that
   * person inside the same transaction.
   */
  static void personEnded(Sqlite db, String personId) {
    db.execute("DELETE FROM person_devices WHERE person_id = ?", personId);
    db.afterCommit(() -> db.streamListener().personEnded(personId));
  }

  /**
   * Runs {@code delete}, a {@code DELETE} from a table of credentials keyed by {@code token_hash},
   * drops any {@code person_devices} bound to those ended credentials inside the same transaction,
   * and tells {@code db}'s listener of each one it deleted as its transaction commits, the caller's
   * or one of its own: the listener hears it under the connection's lock, before any later commit
   * is published. Returns how many it deleted.
   */
  static int credentialsEnded(Sqlite db, String delete, Object... params) {
    return db.transaction(
        () -> {
          var hashes = db.query(delete + " RETURNING token_hash", row -> row.text(0), params);
          for (var hash : hashes) {
            db.execute("DELETE FROM person_devices WHERE credential_hash = ?", hash);
            db.afterCommit(() -> db.streamListener().credentialEnded(hash));
          }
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
    return append(audience, type, object, at, false);
  }

  long append(
      Audience audience, EventType type, Map<String, Object> object, Instant at, boolean silent) {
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
            seq,
            audience.channelId(),
            audience.threadId(),
            audience.personId(),
            type,
            payload,
            at,
            silent);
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
}
