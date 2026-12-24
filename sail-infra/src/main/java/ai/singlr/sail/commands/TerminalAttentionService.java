/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.store.StreamLog;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.Executor;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Supplier;

/**
 * Coordinates live personal {@code badge.changed} stream notifications (M4) over {@link
 * TerminalAttentionCounter} and {@link MessagingRouter.Stores#inbox()}. Runs unconditionally — even
 * when APNs is disabled — so Mac Dock and connected iPhone app icons receive the exact same
 * server-owned {@code badge_count = inbox_needs_you + terminals_attention}.
 */
final class TerminalAttentionService implements AutoCloseable {

  /** Snapshot of the server-owned badge numbers emitted on {@code badge.changed}. */
  record BadgeCounts(long inboxNeedsYou, long terminalsAttention) {
    long total() {
      return inboxNeedsYou + terminalsAttention;
    }
  }

  private static final int MAX_CONCURRENCY = 8;
  private static final int QUEUE_CAPACITY = 1024;
  private static final int MAX_TRACKED_PEOPLE = 4096;
  private static final int PERSON_LOCK_STRIPES = 64;

  private final MessagingRouter.Stores messaging;
  private final TerminalAttentionCounter counter;
  private final Executor executor;
  private final boolean ownsExecutor;
  private final AtomicLong dropped = new AtomicLong();
  private final Object[] personLocks = createLockStripes();
  private final Object stateLock = new Object();
  private final Map<String, BadgeCounts> lastEmitted = cappedMap();
  private final Map<String, Long> lastKnownTerminals = cappedMap();

  TerminalAttentionService(
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      Path ptySocketPath) {
    this(messaging, new TerminalAttentionCounter(messaging, remoteTerminal, ptySocketPath), null);
  }

  TerminalAttentionService(
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      Supplier<Optional<List<PtyMessage.SessionInfo>>> localSessions,
      Executor executor) {
    this(
        messaging,
        new TerminalAttentionCounter(messaging, remoteTerminal, localSessions),
        executor);
  }

  private TerminalAttentionService(
      MessagingRouter.Stores messaging, TerminalAttentionCounter counter, Executor executor) {
    this.messaging = Objects.requireNonNull(messaging, "messaging");
    this.counter = Objects.requireNonNull(counter, "counter");
    this.ownsExecutor = executor == null;
    this.executor = ownsExecutor ? defaultExecutor(this.dropped) : executor;
  }

  /**
   * Returns the person's unattached attending terminal count for {@code GET /v1/me} and APNs {@code
   * aps.badge}. When a local host or remote runner fails transiently, falls back to the last known
   * complete count (if higher) so transient blips never falsely drop the badge to zero.
   */
  long countUnattachedAttention(String personId) {
    var result = counter.countUnattachedAttention(personId);
    synchronized (stateLock) {
      if (result.complete()) {
        lastKnownTerminals.put(personId, result.count());
        return result.count();
      }
      return Math.max(result.count(), lastKnownTerminals.getOrDefault(personId, 0L));
    }
  }

  /** Fast non-blocking callback hooked into {@code StreamHub.setOnAppended}. */
  void onStreamEvent(StreamLog.Event event, StreamLog.Audience audience) {
    if (event == null || audience == null || event.silent()) {
      return;
    }
    var type = event.type();
    if (type == StreamLog.EventType.INBOX_ADDED
        || type == StreamLog.EventType.INBOX_CHANGED
        || type == StreamLog.EventType.INBOX_REMOVED
        || type == StreamLog.EventType.TERMINAL_SESSIONS_CHANGED
        || type == StreamLog.EventType.CHANNEL_ADDED
        || type == StreamLog.EventType.CHANNEL_REMOVED
        || type == StreamLog.EventType.THREAD_REMOVED) {
      if (Strings.isNotBlank(audience.personId())) {
        var personId = audience.personId();
        executor.execute(() -> reconcileSafely(personId));
      }
      return;
    }
    if (type == StreamLog.EventType.COMPUTER_CHANGED && Strings.isNotBlank(event.threadId())) {
      var threadId = event.threadId();
      executor.execute(
          () -> messaging.runners().threadOwner(threadId).ifPresent(this::reconcileSafely));
    }
  }

  void reconcileSafely(String personId) {
    var lock = personLocks[Math.floorMod(personId.hashCode(), PERSON_LOCK_STRIPES)];
    synchronized (lock) {
      try {
        var inboxNeedsYou = Math.max(0L, messaging.inbox().needsYouCount(personId));
        var result = counter.countUnattachedAttention(personId);
        long terminalsAttention;
        BadgeCounts previous;
        synchronized (stateLock) {
          previous = lastEmitted.get(personId);
          if (result.complete()) {
            terminalsAttention = Math.max(0L, result.count());
            lastKnownTerminals.put(personId, terminalsAttention);
          } else {
            terminalsAttention =
                Math.max(
                    Math.max(0L, result.count()), lastKnownTerminals.getOrDefault(personId, 0L));
            if (previous != null && previous.inboxNeedsYou() == inboxNeedsYou) {
              // Transient host or runner failure with unchanged inbox count: do not emit a
              // falsely lowered terminal count or overwrite lastKnownTerminals.
              return;
            }
          }
        }
        var next = new BadgeCounts(inboxNeedsYou, terminalsAttention);
        if (next.equals(previous)) {
          return;
        }
        messaging
            .streamLog()
            .appendBadgeChanged(
                personId,
                next.total(),
                next.inboxNeedsYou(),
                next.terminalsAttention(),
                messaging.clock().instant());
        synchronized (stateLock) {
          lastEmitted.put(personId, next);
        }
      } catch (RuntimeException e) {
        System.err.println(
            "  [badge] failed to reconcile badge count for " + personId + ": " + e.getMessage());
      }
    }
  }

  private static <V> Map<String, V> cappedMap() {
    return new LinkedHashMap<>(64, 0.75f, true) {
      @Override
      protected boolean removeEldestEntry(Map.Entry<String, V> eldest) {
        return size() > MAX_TRACKED_PEOPLE;
      }
    };
  }

  private static ExecutorService defaultExecutor(AtomicLong dropped) {
    var pool =
        new ThreadPoolExecutor(
            MAX_CONCURRENCY,
            MAX_CONCURRENCY,
            30L,
            TimeUnit.SECONDS,
            new ArrayBlockingQueue<>(QUEUE_CAPACITY),
            Thread.ofVirtual().name("sail-badge-", 0).factory(),
            (runnable, exec) -> {
              var count = dropped.incrementAndGet();
              if (count == 1L || count % 50L == 0L) {
                System.err.println(
                    "  [badge] reconcile queue saturated (" + count + " event(s) dropped).");
              }
            });
    pool.allowCoreThreadTimeOut(true);
    return pool;
  }

  private static Object[] createLockStripes() {
    var stripes = new Object[PERSON_LOCK_STRIPES];
    for (var i = 0; i < stripes.length; i++) {
      stripes[i] = new Object();
    }
    return stripes;
  }

  @Override
  public void close() {
    if (ownsExecutor && executor instanceof ExecutorService service) {
      service.shutdown();
      try {
        if (!service.awaitTermination(2L, TimeUnit.SECONDS)) {
          service.shutdownNow();
        }
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        service.shutdownNow();
      }
    }
  }
}
