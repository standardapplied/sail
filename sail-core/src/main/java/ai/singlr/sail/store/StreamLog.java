/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Append-only durable stream log ({@code stream_events}). Every messaging write appends its
 * whole-object change event inside the same write transaction, and reads report the current stream
 * position from {@code sqlite_sequence} so log trimming never resets the cursor to zero.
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
    MESSAGE_ADDED("message.added");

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

  static final String POSITION_SQL = "SELECT seq FROM sqlite_sequence WHERE name = 'stream_events'";

  static final String INSERT_SQL =
      """
      INSERT INTO stream_events (channel_id, thread_id, person_id, type, payload, at)
      VALUES (?, ?, ?, ?, ?, ?)
      RETURNING seq""";

  private final Sqlite db;

  public StreamLog(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /**
   * The highest {@code stream_events.seq} ever allocated, read from {@code sqlite_sequence} so
   * pruning old rows never moves the cursor backwards; {@code 0} before the first event.
   */
  public long position() {
    return db.queryOne(POSITION_SQL, row -> row.integer(0)).orElse(0L);
  }

  long append(
      String channelId,
      String threadId,
      String personId,
      EventType type,
      Map<String, Object> object,
      Instant at) {
    var envelope = new LinkedHashMap<String, Object>();
    envelope.put("type", type.wire());
    envelope.put("channel_id", channelId);
    if (threadId != null) {
      envelope.put("thread_id", threadId);
    }
    envelope.put("object", object);
    var payload = YamlUtil.dumpJson(envelope);
    return db.queryOne(
            INSERT_SQL,
            row -> row.integer(0),
            channelId,
            threadId,
            personId,
            type.wire(),
            payload,
            at)
        .orElseThrow();
  }

  public static Map<String, Object> channelObject(ChannelStore.Channel channel) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", channel.id());
    map.put("name", channel.name());
    map.put("agents_paused", channel.agentsPaused());
    map.put("unread", channel.unread());
    return map;
  }

  public static Map<String, Object> memberObject(ChannelStore.Member member) {
    var map = new LinkedHashMap<String, Object>();
    map.put("channel_id", member.channelId());
    map.put("kind", member.kind().wire());
    map.put("id", member.id());
    map.put("name", member.name());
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
    var last = new LinkedHashMap<String, Object>();
    last.put("seq", thread.last().seq());
    last.put("author", thread.last().authorId());
    last.put("text", thread.last().text());
    last.put("at", DateTimeUtils.format(thread.last().at()));
    map.put("last", last);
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
    map.put("kind", message.kind().wire());
    if (message.text() != null) {
      map.put("text", message.text());
    }
    return map;
  }
}
