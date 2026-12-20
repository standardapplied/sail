/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.locks.Condition;
import java.util.concurrent.locks.ReentrantLock;

/**
 * One subscriber to {@link StreamHub}. Holds its {@link StreamReplay} up to the snapshot position
 * read at open, a bounded {@link ArrayDeque} of live {@code change} deliveries and a second
 * bounded, sheddable {@link ArrayDeque} of transient uncursored {@code words} frames guarded by the
 * same {@link ReentrantLock} and {@link Condition} and drained by the same writer after the durable
 * changes.
 */
public final class StreamConnection {

  /**
   * One SSE frame ready to write: a durable change, transient words, a control frame, or a
   * heartbeat comment.
   */
  public record Delivery(StreamLog.Event event, byte[] frame) {

    static final Delivery HEARTBEAT =
        new Delivery(null, ": keepalive\n\n".getBytes(StandardCharsets.UTF_8));

    static Delivery change(StreamLog.Event event) {
      return changeAt(event, event.seq());
    }

    static Delivery changeAt(StreamLog.Event event, long id) {
      var sse = "event: change\nid: " + id + "\ndata: " + event.payload() + "\n\n";
      return new Delivery(event, sse.getBytes(StandardCharsets.UTF_8));
    }

    boolean isCoveredBy(long replayLiveAt) {
      return event != null && event.seq() <= replayLiveAt;
    }

    Delivery withMinimumId(long minId) {
      return event != null && event.seq() < minId ? changeAt(event, minId) : this;
    }

    long maxSeq(long current) {
      return event != null ? Math.max(current, event.seq()) : current;
    }

    static Delivery words(String threadId, String agent, String turnId, long index, String text) {
      var data = new LinkedHashMap<String, Object>();
      data.put(WireSchema.FIELD, WireSchema.VERSION);
      data.put("thread_id", threadId);
      data.put("agent", agent);
      data.put("turn_id", turnId);
      data.put("index", index);
      data.put("text", text);
      return control("words", data);
    }

    static Delivery typing(String threadId, String personId, Instant expiresAt) {
      var data = new LinkedHashMap<String, Object>();
      data.put(WireSchema.FIELD, WireSchema.VERSION);
      data.put("thread_id", threadId);
      data.put("person_id", personId);
      data.put("expires_at", DateTimeUtils.format(expiresAt));
      return control("typing", data);
    }

    static Delivery hello(String serverId, String serverName, String streamId, long cursor) {
      var data = new LinkedHashMap<String, Object>();
      data.put(WireSchema.FIELD, WireSchema.VERSION);
      data.put("server_id", serverId);
      if (serverName != null) {
        data.put("server_name", serverName);
      }
      data.put("stream_id", streamId);
      data.put("cursor", cursor);
      data.put("heartbeat_seconds", MessagingLimits.STREAM_HEARTBEAT.toSeconds());
      return control("hello", data);
    }

    /** The replay ran to {@code cursor}: every change after this frame is one made after it. */
    static Delivery live(long cursor) {
      var data = new LinkedHashMap<String, Object>();
      data.put(WireSchema.FIELD, WireSchema.VERSION);
      data.put("cursor", cursor);
      return control("live", data);
    }

    static Delivery reset(long cursor) {
      var data = new LinkedHashMap<String, Object>();
      data.put(WireSchema.FIELD, WireSchema.VERSION);
      data.put("scope", "all");
      data.put("cursor", cursor);
      return control("reset", data);
    }

    private static Delivery control(String name, Map<String, Object> data) {
      var sse = "event: " + name + "\ndata: " + YamlUtil.dumpJson(data) + "\n\n";
      return new Delivery(null, sse.getBytes(StandardCharsets.UTF_8));
    }
  }

  /**
   * Maximum replay catch-up extensions allowed before a consumer that still cannot keep up with
   * live bursts during replay overflows and detaches like a slow live consumer.
   */
  static final int MAX_CATCH_UPS = 4;

  enum ReplayStep {
    ENDED,
    CATCH_UP,
    FINISHED
  }

  private record QueuedWords(String channelId, String threadId, Delivery frame) {}

  private final StreamReplay replay;
  private final String streamId;
  private final String personId;
  private final String credential;
  private final int queueMax;
  private final int wordsMax;
  private final ReentrantLock lock = new ReentrantLock();
  private final Condition available = lock.newCondition();
  private final ArrayDeque<Delivery> changes = new ArrayDeque<>();
  private final ArrayDeque<QueuedWords> words = new ArrayDeque<>();
  private boolean replayEnded;
  private boolean catchingUp;
  private int catchUps;
  private boolean heartbeatPending;
  private boolean overflowed;
  private boolean closed;
  private final Set<String> channels = new HashSet<>();
  private long liveAt;
  private boolean detached;
  private boolean released;
  private long highSeq;

  StreamConnection(
      StreamReplay replay, String personId, String credential, int queueMax, int wordsMax) {
    this.replay = Objects.requireNonNull(replay, "replay");
    this.streamId = StreamFocus.newStreamId();
    this.personId = Objects.requireNonNull(personId, "personId");
    this.credential = Objects.requireNonNull(credential, "credential");
    this.queueMax = queueMax;
    this.wordsMax = wordsMax;
    this.liveAt = replay.liveAt();
    this.highSeq = this.liveAt;
  }

  String streamId() {
    return streamId;
  }

  String personId() {
    return personId;
  }

  void purgeUnfocusedWords(Set<String> allowed) {
    lock.lock();
    try {
      words.removeIf(queued -> !allowed.contains(queued.threadId()));
    } finally {
      lock.unlock();
    }
  }

  /** The hash of the credential this stream was opened with, as its store keys it. */
  String credential() {
    return credential;
  }

  /**
   * Whether the replay has yet to end or a live delivery is queued, without blocking or touching
   * the database, so single-threaded tests can drain the connection deterministically.
   */
  public boolean pending() {
    lock.lock();
    try {
      if (overflowed || closed) {
        return false;
      }
      return !replayEnded || !changes.isEmpty() || !words.isEmpty() || heartbeatPending;
    } finally {
      lock.unlock();
    }
  }

  /**
   * Returns the next batch of deliveries to write and flush: one batch of the replay until it has
   * ended in its {@code live} or {@code reset} frame, then live deliveries queued after the opening
   * snapshot. Returns empty when the connection overflowed after going live, the hub closed, or the
   * thread was interrupted.
   */
  public Optional<List<Delivery>> next() {
    if (!replay.ended()) {
      return nextReplay();
    }
    lock.lock();
    try {
      while (!overflowed && !closed && changes.isEmpty() && words.isEmpty() && !heartbeatPending) {
        available.await();
      }
      if (overflowed || closed) {
        return Optional.empty();
      }
      var batch =
          new ArrayList<Delivery>(changes.size() + words.size() + (heartbeatPending ? 1 : 0));
      while (!changes.isEmpty()) {
        batch.add(changes.pollFirst());
      }
      while (!words.isEmpty()) {
        batch.add(words.pollFirst().frame());
      }
      if (heartbeatPending) {
        heartbeatPending = false;
        batch.add(Delivery.HEARTBEAT);
      }
      return Optional.of(List.copyOf(batch));
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return Optional.empty();
    } finally {
      lock.unlock();
    }
  }

  private Optional<List<Delivery>> nextReplay() {
    while (true) {
      List<Delivery> page;
      if (replay.atLive()) {
        page = new ArrayList<>();
      } else {
        if (isEnded()) {
          return Optional.empty();
        }
        page = replay.nextPage();
        if (!replay.atLive()) {
          return isEnded() ? Optional.empty() : Optional.of(page);
        }
      }
      switch (endReplayIfCaughtUp()) {
        case ENDED -> {
          return Optional.empty();
        }
        case FINISHED -> {
          return Optional.of(replay.finish(page));
        }
        case CATCH_UP -> {
          replay.catchUp(this::clearCatchingUp);
          if (!page.isEmpty()) {
            return isEnded() ? Optional.empty() : Optional.of(page);
          }
        }
      }
    }
  }

  ReplayStep endReplayIfCaughtUp() {
    lock.lock();
    try {
      if (overflowed || closed) {
        return ReplayStep.ENDED;
      }
      if (catchingUp) {
        return ReplayStep.CATCH_UP;
      }
      replayEnded = true;
      return ReplayStep.FINISHED;
    } finally {
      lock.unlock();
    }
  }

  private void clearCatchingUp(long caughtUpTo) {
    lock.lock();
    try {
      liveAt = caughtUpTo;
      highSeq = Math.max(highSeq, caughtUpTo);
      catchingUp = false;
    } finally {
      lock.unlock();
    }
  }

  boolean offer(Delivery delivery) {
    lock.lock();
    try {
      if (overflowed || closed) {
        return false;
      }
      if (catchingUp || delivery.isCoveredBy(liveAt)) {
        return true;
      }
      if (changes.size() >= queueMax) {
        if (!replayEnded && catchUps < MAX_CATCH_UPS) {
          catchUps++;
          catchingUp = true;
          changes.clear();
          words.clear();
          heartbeatPending = false;
          return true;
        }
        overflowed = true;
        changes.clear();
        words.clear();
        heartbeatPending = false;
        available.signalAll();
        return false;
      }
      changes.addLast(delivery.withMinimumId(highSeq));
      highSeq = delivery.maxSeq(highSeq);
      available.signalAll();
      return true;
    } finally {
      lock.unlock();
    }
  }

  void offerWords(String channelId, String threadId, Delivery frame) {
    lock.lock();
    try {
      if (overflowed || closed || catchingUp || words.size() >= wordsMax) {
        return;
      }
      words.addLast(new QueuedWords(channelId, threadId, frame));
      available.signalAll();
    } finally {
      lock.unlock();
    }
  }

  void heartbeat() {
    lock.lock();
    try {
      if (!overflowed && !closed && !catchingUp && changes.size() < queueMax) {
        heartbeatPending = true;
        available.signalAll();
      }
    } finally {
      lock.unlock();
    }
  }

  /**
   * Drops what is queued of channel {@code channelId}, which its person may no longer read, but an
   * {@code inbox.removed}: it says only that an item is gone, and the count with it, which nothing
   * after the removal says again.
   */
  void purgeChannel(String channelId) {
    lock.lock();
    try {
      changes.removeIf(
          delivery -> purged(delivery) && channelId.equals(delivery.event().channelId()));
      words.removeIf(queued -> channelId.equals(queued.channelId()));
    } finally {
      lock.unlock();
    }
  }

  /** Drops what is queued of thread {@code threadId} as {@link #purgeChannel} does a channel's. */
  void purgeThread(String threadId) {
    lock.lock();
    try {
      changes.removeIf(
          delivery -> purged(delivery) && threadId.equals(delivery.event().threadId()));
      words.removeIf(queued -> threadId.equals(queued.threadId()));
    } finally {
      lock.unlock();
    }
  }

  private static boolean purged(Delivery delivery) {
    return delivery.event().type() != StreamLog.EventType.INBOX_REMOVED;
  }

  void close() {
    lock.lock();
    try {
      closed = true;
      catchingUp = false;
      changes.clear();
      words.clear();
      heartbeatPending = false;
      available.signalAll();
    } finally {
      lock.unlock();
    }
  }

  boolean trackChannel(String channelId) {
    return !detached && channels.add(channelId);
  }

  boolean untrackChannel(String channelId) {
    return !detached && channels.remove(channelId);
  }

  Optional<List<String>> detachChannels() {
    if (detached) {
      return Optional.empty();
    }
    detached = true;
    var snapshot = List.copyOf(channels);
    channels.clear();
    return Optional.of(snapshot);
  }

  synchronized boolean markReleased() {
    if (released) {
      return false;
    }
    released = true;
    return true;
  }

  private boolean isEnded() {
    lock.lock();
    try {
      return overflowed || closed;
    } finally {
      lock.unlock();
    }
  }
}
