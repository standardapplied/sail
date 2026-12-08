/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import java.nio.charset.StandardCharsets;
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
 * One subscriber to {@link StreamHub}. Holds the catch-up cursor up to the snapshot position read
 * at open, a bounded {@link ArrayDeque} of live {@code change} deliveries and a second bounded,
 * sheddable {@link ArrayDeque} of transient uncursored {@code words} frames guarded by the same
 * {@link ReentrantLock} and {@link Condition} and drained by the same writer after the durable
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
      var sse = "event: change\nid: " + event.seq() + "\ndata: " + event.payload() + "\n\n";
      return new Delivery(event, sse.getBytes(StandardCharsets.UTF_8));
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

    static Delivery hello(String serverId, long cursor, long liveAt) {
      var data = new LinkedHashMap<String, Object>();
      data.put(WireSchema.FIELD, WireSchema.VERSION);
      data.put("server_id", serverId);
      data.put("cursor", cursor);
      data.put("live_at", liveAt);
      data.put("heartbeat_seconds", MessagingLimits.STREAM_HEARTBEAT.toSeconds());
      return control("hello", data);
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

  private record QueuedWords(String channelId, String threadId, Delivery frame) {}

  private final StreamLog log;
  private final String personId;
  private final String credential;
  private final long startCursor;
  private final long liveAfter;
  private final int queueMax;
  private final int wordsMax;
  private long catchUpCursor;
  private final ReentrantLock lock = new ReentrantLock();
  private final Condition available = lock.newCondition();
  private final ArrayDeque<Delivery> changes = new ArrayDeque<>();
  private final ArrayDeque<QueuedWords> words = new ArrayDeque<>();
  private boolean heartbeatPending;
  private boolean overflowed;
  private boolean closed;
  private final Set<String> channels = new HashSet<>();
  private boolean detached;
  private boolean released;

  StreamConnection(
      StreamLog log,
      String personId,
      String credential,
      long startCursor,
      long liveAfter,
      int queueMax,
      int wordsMax) {
    this.log = Objects.requireNonNull(log, "log");
    this.personId = Objects.requireNonNull(personId, "personId");
    this.credential = Objects.requireNonNull(credential, "credential");
    this.startCursor = startCursor;
    this.catchUpCursor = startCursor;
    this.liveAfter = liveAfter;
    this.queueMax = queueMax;
    this.wordsMax = wordsMax;
  }

  String personId() {
    return personId;
  }

  /** The hash of the credential this stream was opened with, as its store keys it. */
  String credential() {
    return credential;
  }

  /**
   * Whether replay still has pages to read or a live delivery is queued, without blocking or
   * touching the database, so single-threaded tests can drain the connection deterministically.
   */
  public boolean pending() {
    lock.lock();
    try {
      if (overflowed || closed) {
        return false;
      }
      return catchUpCursor < liveAfter
          || !changes.isEmpty()
          || !words.isEmpty()
          || heartbeatPending;
    } finally {
      lock.unlock();
    }
  }

  /**
   * Returns the next batch of deliveries to write and flush: at most one catch-up page of up to
   * {@link MessagingLimits#STREAM_PAGE} seqs (possibly empty so the caller can recheck between
   * pages, or a {@code reset} frame after the last page when a trim passed the start cursor), then
   * live deliveries queued after the opening snapshot. Returns empty when the connection
   * overflowed, the hub closed, or the thread was interrupted.
   */
  public Optional<List<Delivery>> next() {
    if (isEnded()) {
      return Optional.empty();
    }
    if (catchUpCursor < liveAfter) {
      return Optional.of(readReplayPage());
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

  boolean offer(Delivery delivery) {
    lock.lock();
    try {
      if (overflowed || closed) {
        return false;
      }
      if (changes.size() >= queueMax) {
        overflowed = true;
        changes.clear();
        words.clear();
        heartbeatPending = false;
        available.signalAll();
        return false;
      }
      changes.addLast(delivery);
      available.signalAll();
      return true;
    } finally {
      lock.unlock();
    }
  }

  void offerWords(String channelId, String threadId, Delivery frame) {
    lock.lock();
    try {
      if (overflowed || closed || words.size() >= wordsMax) {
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
      if (!overflowed && !closed && changes.size() < queueMax) {
        heartbeatPending = true;
        available.signalAll();
      }
    } finally {
      lock.unlock();
    }
  }

  void purgeChannel(String channelId) {
    lock.lock();
    try {
      changes.removeIf(delivery -> channelId.equals(delivery.event().channelId()));
      words.removeIf(queued -> channelId.equals(queued.channelId()));
    } finally {
      lock.unlock();
    }
  }

  void purgeThread(String threadId) {
    lock.lock();
    try {
      changes.removeIf(delivery -> threadId.equals(delivery.event().threadId()));
      words.removeIf(queued -> threadId.equals(queued.threadId()));
    } finally {
      lock.unlock();
    }
  }

  void close() {
    lock.lock();
    try {
      closed = true;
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

  /**
   * One page of the replay. The cursor was at or above the floor when the stream opened, but a trim
   * may run between two pages and take rows this replay had yet to read: after the last page the
   * floor is asked once more, and a replay it passed ends in a {@code reset}, so the client reads
   * afresh instead of going on without rows it was never sent.
   */
  private List<Delivery> readReplayPage() {
    var pageEnd = Math.min(liveAfter, catchUpCursor + MessagingLimits.STREAM_PAGE);
    var rows = log.page(personId, catchUpCursor, pageEnd);
    catchUpCursor = pageEnd;
    if (pageEnd == liveAfter && log.floor() > startCursor) {
      return List.of(Delivery.reset(liveAfter));
    }
    return rows.stream().map(Delivery::change).toList();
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
