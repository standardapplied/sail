/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.LongAdder;

/**
 * In-memory fan-out for {@code GET /v1/stream}. Indexes open connections by channel and by person
 * so each committed event is offered only to its audience without touching the database or blocking
 * the writer.
 */
public final class StreamHub implements StreamLog.Listener, AutoCloseable {

  /** Connection and per-connection buffer ceilings enforced by {@link StreamHub}. */
  public record Limits(int maxPerPerson, int maxTotal, int queueMax) {

    public static final Limits DEFAULT =
        new Limits(
            MessagingLimits.STREAMS_PER_PERSON_MAX,
            MessagingLimits.STREAMS_MAX,
            MessagingLimits.STREAM_QUEUE_MAX);

    public Limits {
      if (maxPerPerson < 1 || maxTotal < 1 || queueMax < 1) {
        throw new IllegalArgumentException("Stream limits must be positive.");
      }
    }
  }

  /** A newly opened stream connection together with the cursor and reset decision from its open. */
  public record Opened(StreamConnection connection, long cursor, boolean reset, long position) {}

  private final Limits limits;
  private final ConcurrentHashMap<String, Set<StreamConnection>> byChannel =
      new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Set<StreamConnection>> byPerson =
      new ConcurrentHashMap<>();
  private final Object slotsLock = new Object();
  private final Map<String, Integer> slotsByPerson = new HashMap<>();
  private int totalSlots;
  private boolean closed;
  private final LongAdder offered = new LongAdder();

  public StreamHub(Limits limits) {
    this.limits = Objects.requireNonNull(limits, "limits");
  }

  /** Opens {@code personId}'s stream atomically against {@code log}'s snapshot and cursor rules. */
  public Opened open(StreamLog log, String personId, Optional<String> askedCursor) {
    Objects.requireNonNull(log, "log");
    Objects.requireNonNull(askedCursor, "askedCursor");
    return log.open(
        personId,
        opening -> {
          var reset = false;
          var start = opening.position();
          if (askedCursor.isPresent()) {
            var parsed = parseCursor(askedCursor.get());
            if (parsed < 0 || parsed > opening.position() || parsed < opening.floor()) {
              reset = true;
            } else {
              start = parsed;
            }
          }
          var connection = register(log, personId, opening, start);
          return new Opened(connection, start, reset, opening.position());
        });
  }

  /**
   * Registers one subscriber inside {@link StreamLog#open}'s snapshot. Refuses with {@link
   * ErrorCode#RATE_LIMITED} once the person or total ceiling is reached.
   */
  public StreamConnection register(
      StreamLog log, String personId, StreamLog.Opening opening, long startCursor) {
    Objects.requireNonNull(log, "log");
    Objects.requireNonNull(personId, "personId");
    Objects.requireNonNull(opening, "opening");
    synchronized (slotsLock) {
      if (closed) {
        var ended =
            new StreamConnection(log, personId, startCursor, opening.position(), limits.queueMax());
        ended.close();
        ended.markReleased();
        return ended;
      }
      var currentPerson = slotsByPerson.getOrDefault(personId, 0);
      if (currentPerson >= limits.maxPerPerson()) {
        throw new ApiException(
            ErrorCode.RATE_LIMITED,
            "Too many open streams for this person (limit " + limits.maxPerPerson() + ").",
            "Close an existing stream before opening another.");
      }
      if (totalSlots >= limits.maxTotal()) {
        throw new ApiException(
            ErrorCode.RATE_LIMITED,
            "Too many open streams on this server (limit " + limits.maxTotal() + ").",
            "Retry once another stream closes.");
      }
      slotsByPerson.put(personId, currentPerson + 1);
      totalSlots++;
      var connection =
          new StreamConnection(log, personId, startCursor, opening.position(), limits.queueMax());
      attach(connection, opening.channels());
      return connection;
    }
  }

  /**
   * Closes {@code connection}, removes it from the fan-out indexes and releases its slot count.
   * Called from the stream handler's {@code finally} block once the stream loop exits.
   */
  public void unregister(StreamConnection connection) {
    Objects.requireNonNull(connection, "connection");
    connection.close();
    detach(connection);
    if (!connection.markReleased()) {
      return;
    }
    synchronized (slotsLock) {
      totalSlots--;
      var person = connection.personId();
      var remaining = slotsByPerson.get(person) - 1;
      if (remaining == 0) {
        slotsByPerson.remove(person);
      } else {
        slotsByPerson.put(person, remaining);
      }
    }
  }

  @Override
  public void appended(StreamLog.Event event, StreamLog.Audience audience) {
    if (audience.personId() != null) {
      var targets = byPerson.get(audience.personId());
      if (targets == null) {
        return;
      }
      StreamConnection.Delivery delivery = null;
      for (var connection : targets) {
        applyAccessChange(connection, event, audience);
        delivery = offerEncoded(connection, event, delivery);
      }
      return;
    }
    if (audience.participants() != null) {
      StreamConnection.Delivery delivery = null;
      for (var participant : audience.participants()) {
        delivery = offerAll(byPerson.get(participant), event, delivery);
      }
      return;
    }
    offerAll(byChannel.get(audience.channelId()), event, null);
  }

  /** Asks every open connection to send one comment line without counting toward overflow. */
  public void heartbeat() {
    for (var connections : byPerson.values()) {
      for (var connection : connections) {
        connection.heartbeat();
      }
    }
  }

  /** Total event offers attempted across all connections since this hub was created. */
  public long offered() {
    return offered.sum();
  }

  int channelIndexSize() {
    return byChannel.size();
  }

  int personIndexSize() {
    return byPerson.size();
  }

  @Override
  public void close() {
    List<StreamConnection> snapshot;
    synchronized (slotsLock) {
      closed = true;
      snapshot = new ArrayList<>();
      for (var connections : byPerson.values()) {
        snapshot.addAll(connections);
      }
    }
    for (var connection : snapshot) {
      connection.close();
      detach(connection);
    }
  }

  private void applyAccessChange(
      StreamConnection connection, StreamLog.Event event, StreamLog.Audience audience) {
    switch (event.type()) {
      case CHANNEL_ADDED -> addChannel(connection, audience.channelId());
      case CHANNEL_REMOVED -> {
        removeChannel(connection, audience.channelId());
        connection.purgeChannel(audience.channelId());
      }
      case THREAD_REMOVED -> connection.purgeThread(audience.threadId());
      default -> {}
    }
  }

  private StreamConnection.Delivery offerAll(
      Set<StreamConnection> targets, StreamLog.Event event, StreamConnection.Delivery delivery) {
    if (targets == null) {
      return delivery;
    }
    var encoded = delivery;
    for (var connection : targets) {
      encoded = offerEncoded(connection, event, encoded);
    }
    return encoded;
  }

  private StreamConnection.Delivery offerEncoded(
      StreamConnection connection, StreamLog.Event event, StreamConnection.Delivery delivery) {
    var encoded = delivery == null ? StreamConnection.Delivery.change(event) : delivery;
    offer(connection, encoded);
    return encoded;
  }

  private void offer(StreamConnection connection, StreamConnection.Delivery delivery) {
    offered.increment();
    if (!connection.offer(delivery)) {
      detach(connection);
    }
  }

  private void attach(StreamConnection connection, List<String> channels) {
    synchronized (connection) {
      addTo(byPerson, connection.personId(), connection);
      for (var channel : channels) {
        if (connection.trackChannel(channel)) {
          addTo(byChannel, channel, connection);
        }
      }
    }
  }

  private void addChannel(StreamConnection connection, String channelId) {
    synchronized (connection) {
      if (connection.trackChannel(channelId)) {
        addTo(byChannel, channelId, connection);
      }
    }
  }

  private void removeChannel(StreamConnection connection, String channelId) {
    synchronized (connection) {
      if (connection.untrackChannel(channelId)) {
        removeFrom(byChannel, channelId, connection);
      }
    }
  }

  private void detach(StreamConnection connection) {
    synchronized (connection) {
      connection
          .detachChannels()
          .ifPresent(
              channels -> {
                removeFrom(byPerson, connection.personId(), connection);
                for (var channel : channels) {
                  removeFrom(byChannel, channel, connection);
                }
              });
    }
  }

  private static void addTo(
      ConcurrentHashMap<String, Set<StreamConnection>> index,
      String key,
      StreamConnection connection) {
    index.compute(
        key,
        (ignored, set) -> {
          var target = set == null ? ConcurrentHashMap.<StreamConnection>newKeySet() : set;
          target.add(connection);
          return target;
        });
  }

  private static void removeFrom(
      ConcurrentHashMap<String, Set<StreamConnection>> index,
      String key,
      StreamConnection connection) {
    index.computeIfPresent(
        key,
        (ignored, set) -> {
          set.remove(connection);
          return set.isEmpty() ? null : set;
        });
  }

  /** Plain non-negative decimal long, or {@code -1} when malformed. */
  static long parseCursor(String raw) {
    if (raw == null || raw.isEmpty()) {
      return -1L;
    }
    for (var i = 0; i < raw.length(); i++) {
      var ch = raw.charAt(i);
      if (ch < '0' || ch > '9') {
        return -1L;
      }
    }
    try {
      return Long.parseLong(raw);
    } catch (NumberFormatException overflow) {
      return -1L;
    }
  }
}
