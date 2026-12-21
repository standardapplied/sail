/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.LongAdder;
import java.util.function.BiConsumer;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * In-memory fan-out for {@code GET /v1/stream}. Indexes open connections by channel and by person
 * so each committed event is offered only to its audience without touching the database or blocking
 * the writer, and by the credential that opened them, so a commit that removes a person or deletes
 * a credential ends their streams before anything a later commit appends is offered.
 */
public final class StreamHub implements StreamLog.Listener, AutoCloseable {

  /** Connection and per-connection buffer ceilings enforced by {@link StreamHub}. */
  public record Limits(int maxPerPerson, int maxTotal, int queueMax, int wordsMax) {

    public static final Limits DEFAULT =
        new Limits(
            MessagingLimits.STREAMS_PER_PERSON_MAX,
            MessagingLimits.STREAMS_MAX,
            MessagingLimits.STREAM_QUEUE_MAX,
            MessagingLimits.STREAM_WORDS_MAX);

    public Limits {
      if (maxPerPerson < 1 || maxTotal < 1 || queueMax < 1 || wordsMax < 1) {
        throw new IllegalArgumentException("Stream limits must be positive.");
      }
    }
  }

  /** A newly opened stream connection and the cursor it starts after. */
  public record Opened(StreamConnection connection, long cursor) {}

  private final Limits limits;
  private final ConcurrentHashMap<String, Set<StreamConnection>> byChannel =
      new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Set<StreamConnection>> byPerson =
      new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Set<StreamConnection>> byCredential =
      new ConcurrentHashMap<>();
  private final Object slotsLock = new Object();
  private final Map<String, Integer> slotsByPerson = new ConcurrentHashMap<>();
  private int totalSlots;
  private boolean closed;
  private final LongAdder offered = new LongAdder();
  private final LongAdder wordsOffered = new LongAdder();
  final ExternalTerminalRelay externalRelay = new ExternalTerminalRelay();
  private final StreamFocus focus = new StreamFocus();
  private volatile Runnable onPersonEnded = () -> {};
  private volatile BiConsumer<StreamLog.Event, StreamLog.Audience> onAppended =
      (event, audience) -> {};

  public StreamHub(Limits limits) {
    this.limits = Objects.requireNonNull(limits, "limits");
  }

  /**
   * Opens {@code personId}'s stream atomically against {@code log}'s snapshot and cursor rules.
   * {@code credential} is the hash of the credential that asked, as its store keys it.
   */
  public Opened open(
      StreamLog log, String personId, String credential, Optional<String> askedCursor) {
    return open(log, personId, credential, askedCursor, false);
  }

  public Opened open(
      StreamLog log,
      String personId,
      String credential,
      Optional<String> askedCursor,
      boolean focusedWords) {
    Objects.requireNonNull(log, "log");
    Objects.requireNonNull(credential, "credential");
    Objects.requireNonNull(askedCursor, "askedCursor");
    return log.open(
        personId,
        opening -> {
          var position = opening.position();
          var reset = false;
          var start = position;
          if (askedCursor.isPresent()) {
            var parsed = parseCursor(askedCursor.get());
            if (parsed < 0 || parsed > position || parsed < opening.floor()) {
              reset = true;
            } else {
              start = parsed;
            }
          }
          var connection =
              register(
                  new StreamConnection(
                      new StreamReplay(log, personId, start, position, reset),
                      personId,
                      credential,
                      limits.queueMax(),
                      limits.wordsMax()),
                  opening.channels(),
                  position,
                  focusedWords);
          return new Opened(connection, start);
        });
  }

  /** Updates the focused thread set for {@code streamId} if live and owned by {@code personId}. */
  boolean setFocus(String streamId, String personId, Set<String> threadIds) {
    return focus.setFocus(streamId, personId, threadIds);
  }

  /** Whether any live connection wants transient {@code words} frames for {@code threadId}. */
  boolean isWordsWanted(String threadId) {
    return focus.isWanted(threadId);
  }

  /** Whether any live connection of {@code personId} currently has {@code threadId} focused. */
  public boolean isPersonViewingThread(String personId, String threadId) {
    return focus.isPersonFocused(byPerson.get(personId), threadId);
  }

  /**
   * Configures whether background push subscribers require external {@code
   * terminal.sessions.changed} polling even when zero live SSE streams are connected.
   */
  public void setHasExternalPushSubscribers(BooleanSupplier supplier) {
    externalRelay.setExternalSubscribers(supplier);
  }

  /**
   * Registers one subscriber inside {@link StreamLog#open}'s snapshot. Refuses with {@link
   * ErrorCode#RATE_LIMITED} once the person or total ceiling is reached.
   */
  private StreamConnection register(
      StreamConnection connection, List<String> channels, long position, boolean focusedWords) {
    var personId = connection.personId();
    synchronized (slotsLock) {
      if (closed) {
        connection.close();
        connection.markReleased();
        return connection;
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
      if (totalSlots == 0) {
        externalRelay.resetIfIdle(position);
      }
      slotsByPerson.put(personId, currentPerson + 1);
      totalSlots++;
      synchronized (connection) {
        StreamFocus.addTo(byPerson, personId, connection);
        StreamFocus.addTo(byCredential, connection.credential(), connection);
        for (var channel : channels) {
          if (connection.trackChannel(channel)) {
            StreamFocus.addTo(byChannel, channel, connection);
          }
        }
        focus.register(connection, focusedWords);
      }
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
    externalRelay.recordInProcessIfActive(personIndexSize() > 0, event);
    var delivery = new StreamConnection.Delivery[1];
    if (audience.personId() != null) {
      forEachIn(
          byPerson.get(audience.personId()),
          connection -> {
            applyAccessChange(connection, event, audience);
            offerEncoded(connection, event, delivery);
          });
      onAppended.accept(event, audience);
      return;
    }
    forEachSharedTarget(audience, connection -> offerEncoded(connection, event, delivery));
    onAppended.accept(event, audience);
  }

  /**
   * Offers one transient {@code words} frame to the connections currently reading {@code audience},
   * using the same indexes as {@link #appended} and touching no database.
   */
  void words(StreamLog.Audience audience, StreamConnection.Delivery frame) {
    Objects.requireNonNull(audience, "audience");
    Objects.requireNonNull(frame, "frame");
    var channelId = audience.channelId();
    var threadId = Objects.requireNonNull(audience.threadId(), "threadId");
    forEachSharedTarget(
        audience,
        connection -> {
          if (focus.wantsWords(connection, threadId)) {
            wordsOffered.increment();
            connection.offerWords(channelId, threadId, frame);
          }
        });
  }

  /** Whether any live stream connection currently has {@code threadId} explicitly focused. */
  boolean isFocused(String threadId) {
    return focus.hasFocused(threadId);
  }

  /**
   * Offers one transient {@code typing} frame only to other people's connections currently focused
   * on {@code audience.threadId()} (K5c), using the same bounded sheddable lane as {@link #words}.
   */
  void typing(StreamLog.Audience audience, String senderPersonId, StreamConnection.Delivery frame) {
    Objects.requireNonNull(audience, "audience");
    Objects.requireNonNull(senderPersonId, "senderPersonId");
    Objects.requireNonNull(frame, "frame");
    var channelId = audience.channelId();
    var threadId = Objects.requireNonNull(audience.threadId(), "threadId");
    forEachSharedTarget(
        audience,
        connection -> {
          if (!connection.personId().equals(senderPersonId)
              && focus.isFocused(connection, threadId)) {
            wordsOffered.increment();
            connection.offerWords(channelId, threadId, frame);
          }
        });
  }

  /**
   * Registers one listener invoked after {@link #appended} offers an event to live connections.
   * Must never touch the database directly (hand work to an async executor instead).
   */
  public void setOnAppended(BiConsumer<StreamLog.Event, StreamLog.Audience> listener) {
    this.onAppended = Objects.requireNonNull(listener, "listener");
  }

  /**
   * Registers one listener invoked after {@link #personEnded} closes the person's streams. Must
   * never touch the database directly (hand work to an executor instead).
   */
  void onPersonEnded(Runnable listener) {
    this.onPersonEnded = Objects.requireNonNull(listener, "listener");
  }

  @Override
  public void personEnded(String personId) {
    end(byPerson.get(personId));
    onPersonEnded.run();
  }

  @Override
  public void credentialEnded(String credentialHash) {
    end(byCredential.get(credentialHash));
  }

  /** Asks every open connection to send one comment line without counting toward overflow. */
  public void heartbeat() {
    for (var connections : byPerson.values()) {
      for (var connection : connections) {
        connection.heartbeat();
      }
    }
  }

  /** Total durable change offers attempted across all connections since this hub was created. */
  public long offered() {
    return offered.sum();
  }

  /** Total transient words offers attempted across all connections since this hub was created. */
  public long wordsOffered() {
    return wordsOffered.sum();
  }

  /**
   * Relays {@code terminal.sessions.changed} events appended to {@code stream_events} by another
   * process (such as {@code sail-pty-host}) to live connections in this hub. Touches no database
   * when no stream connection is open.
   */
  int relayExternalTerminalSessions(StreamLog log, int limit) {
    return externalRelay.relayIfActive(personIndexSize() > 0, log, limit, this::appended);
  }

  int channelIndexSize() {
    return byChannel.size();
  }

  int personIndexSize() {
    return byPerson.size();
  }

  int credentialIndexSize() {
    return byCredential.size();
  }

  @Override
  public void close() {
    Set<StreamConnection> snapshot = ConcurrentHashMap.newKeySet();
    synchronized (slotsLock) {
      closed = true;
      for (var connections : byPerson.values()) {
        snapshot.addAll(connections);
      }
    }
    for (var connection : snapshot) {
      connection.close();
      detach(connection);
    }
  }

  /**
   * Closes {@code held} and takes them out of the indexes, so nothing appended from now on is
   * offered to them; each one's handler releases its slot as its loop ends.
   */
  private void end(Set<StreamConnection> held) {
    if (held == null) {
      return;
    }
    for (var connection : held) {
      connection.close();
      detach(connection);
    }
  }

  private void applyAccessChange(
      StreamConnection connection, StreamLog.Event event, StreamLog.Audience audience) {
    switch (event.type()) {
      case CHANNEL_ADDED -> {
        synchronized (connection) {
          if (connection.trackChannel(audience.channelId())) {
            StreamFocus.addTo(byChannel, audience.channelId(), connection);
          }
        }
      }
      case CHANNEL_REMOVED -> {
        synchronized (connection) {
          if (connection.untrackChannel(audience.channelId())) {
            StreamFocus.removeFrom(byChannel, audience.channelId(), connection);
          }
        }
        connection.purgeChannel(audience.channelId());
      }
      case THREAD_REMOVED -> connection.purgeThread(audience.threadId());
      default -> {}
    }
  }

  private void forEachSharedTarget(
      StreamLog.Audience audience, Consumer<StreamConnection> deliver) {
    if (audience.participants() != null) {
      for (var participant : audience.participants()) {
        forEachIn(byPerson.get(participant), deliver);
      }
      return;
    }
    if (audience.channelId().isEmpty()) {
      for (var connections : byPerson.values()) {
        forEachIn(connections, deliver);
      }
      return;
    }
    forEachIn(byChannel.get(audience.channelId()), deliver);
  }

  private static void forEachIn(Set<StreamConnection> targets, Consumer<StreamConnection> deliver) {
    if (targets != null) {
      for (var connection : targets) {
        deliver.accept(connection);
      }
    }
  }

  private void offerEncoded(
      StreamConnection connection, StreamLog.Event event, StreamConnection.Delivery[] encoded) {
    if (encoded[0] == null) {
      encoded[0] = StreamConnection.Delivery.change(event);
    }
    offered.increment();
    if (!connection.offer(encoded[0])) {
      detach(connection);
    }
  }

  private void detach(StreamConnection connection) {
    synchronized (connection) {
      connection
          .detachChannels()
          .ifPresent(
              channels -> {
                StreamFocus.removeFrom(byPerson, connection.personId(), connection);
                StreamFocus.removeFrom(byCredential, connection.credential(), connection);
                for (var channel : channels) {
                  StreamFocus.removeFrom(byChannel, channel, connection);
                }
                focus.detach(connection);
              });
    }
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
