/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.PortalDialer;
import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.function.BooleanSupplier;

/**
 * Bounded per-target HTTP/1.1 keep-alive connection pool for {@link PortalProxy} and {@link
 * PortalTcpDoor}. Only pools direct TCP sockets ({@link PortalDialer.Connection#isPoolable()})
 * after a cleanly framed HTTP/1.1 response without {@code Connection: close}.
 */
final class PortalConnectionPool implements AutoCloseable {

  static final int MAX_IDLE_PER_TARGET = 8;
  static final int MAX_TOTAL_IDLE = 128;
  static final Duration IDLE_TTL = Duration.ofSeconds(30);

  record Pooled(PortalDialer.Connection connection, boolean reused) {}

  @FunctionalInterface
  interface Attempt {
    void run(Pooled pooled) throws IOException;
  }

  private record TargetKey(String container, int port) {}

  private record IdleEntry(PortalDialer.Connection connection, Instant expiresAt) {}

  private final PortalDialer dialer;
  private final InstantSource clock;
  private final Map<TargetKey, Deque<IdleEntry>> idleByTarget = new LinkedHashMap<>();
  private int totalIdle;
  private boolean closed;

  PortalConnectionPool(PortalDialer dialer, InstantSource clock) {
    this.dialer = Objects.requireNonNull(dialer, "dialer");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Acquires a live pooled socket for {@code (container, port)} or dials a fresh connection. */
  Pooled acquire(String container, int port) throws IOException {
    var key = new TargetKey(container, port);
    var reused = pollIdle(key);
    if (reused != null) {
      return new Pooled(reused, true);
    }
    return new Pooled(dialer.dial(container, port), false);
  }

  /** Dials a guaranteed fresh connection without consulting the idle pool. */
  PortalDialer.Connection dialFresh(String container, int port) throws IOException {
    return dialer.dial(container, port);
  }

  /**
   * Executes one HTTP proxy attempt using a pooled or fresh socket, retrying once on a fresh socket
   * only when a reused socket fails with {@link IOException} before response bytes are written on a
   * safe idempotent method.
   */
  void executeWithRetry(
      String container,
      int port,
      boolean safeToRetry,
      BooleanSupplier responseStarted,
      Attempt attempt)
      throws IOException {
    var acquired = acquire(container, port);
    try {
      attempt.run(acquired);
    } catch (IOException firstFailure) {
      if (!acquired.reused() || responseStarted.getAsBoolean() || !safeToRetry) {
        throw PortalWire.rethrowOrTranslate(firstFailure);
      }
      var fresh = new Pooled(dialFresh(container, port), false);
      try {
        attempt.run(fresh);
      } catch (IOException retryFailure) {
        throw PortalWire.rethrowOrTranslate(retryFailure);
      }
    }
  }

  /** Returns a clean keep-alive connection to the idle pool, or closes it if ineligible/full. */
  void release(String container, int port, PortalDialer.Connection conn) {
    if (!conn.isPoolable()) {
      PortalProxy.closeQuietly(conn);
      return;
    }
    PortalDialer.Connection evicted = null;
    var rejectedClosed = false;
    synchronized (this) {
      if (closed) {
        rejectedClosed = true;
      } else {
        var now = clock.instant();
        var key = new TargetKey(container, port);
        var deque = idleByTarget.computeIfAbsent(key, ignored -> new ArrayDeque<>());
        if (deque.size() >= MAX_IDLE_PER_TARGET) {
          evicted = deque.pollFirst().connection();
          totalIdle--;
        } else if (totalIdle >= MAX_TOTAL_IDLE) {
          evicted = evictOldestLocked();
        }
        deque.addLast(new IdleEntry(conn, now.plus(IDLE_TTL)));
        totalIdle++;
      }
    }
    if (rejectedClosed) {
      PortalProxy.closeQuietly(conn);
    } else if (evicted != null) {
      PortalProxy.closeQuietly(evicted);
    }
  }

  /** Evicts all pooled sockets and cached dialer state for {@code containerName}. */
  void evictContainer(String containerName) {
    if (containerName == null) {
      return;
    }
    var toClose = new ArrayDeque<PortalDialer.Connection>();
    synchronized (this) {
      var iter = idleByTarget.entrySet().iterator();
      while (iter.hasNext()) {
        var entry = iter.next();
        if (containerName.equals(entry.getKey().container())) {
          var deque = entry.getValue();
          while (!deque.isEmpty()) {
            toClose.add(deque.poll().connection());
            totalIdle--;
          }
          iter.remove();
        }
      }
    }
    while (!toClose.isEmpty()) {
      PortalProxy.closeQuietly(toClose.poll());
    }
    dialer.evict(containerName);
  }

  private PortalDialer.Connection pollIdle(TargetKey key) {
    var now = clock.instant();
    var expired = new ArrayDeque<PortalDialer.Connection>();
    PortalDialer.Connection found = null;
    synchronized (this) {
      var deque = idleByTarget.get(key);
      if (deque != null) {
        while (!deque.isEmpty()) {
          var entry = deque.pollLast();
          totalIdle--;
          if (now.isBefore(entry.expiresAt()) && entry.connection().isPoolable()) {
            found = entry.connection();
            break;
          }
          expired.add(entry.connection());
        }
        if (deque.isEmpty()) {
          idleByTarget.remove(key);
        }
      }
    }
    while (!expired.isEmpty()) {
      PortalProxy.closeQuietly(expired.poll());
    }
    return found;
  }

  private PortalDialer.Connection evictOldestLocked() {
    var iter = idleByTarget.entrySet().iterator();
    var entry = iter.next();
    var deque = entry.getValue();
    var oldest = deque.pollFirst().connection();
    totalIdle--;
    if (deque.isEmpty()) {
      iter.remove();
    }
    return oldest;
  }

  @Override
  public void close() {
    var toClose = new ArrayDeque<PortalDialer.Connection>();
    synchronized (this) {
      closed = true;
      for (var deque : idleByTarget.values()) {
        while (!deque.isEmpty()) {
          toClose.add(deque.poll().connection());
        }
      }
      idleByTarget.clear();
      totalIdle = 0;
    }
    while (!toClose.isEmpty()) {
      PortalProxy.closeQuietly(toClose.poll());
    }
  }
}
