/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.DeviceStore;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.BiConsumer;
import java.util.function.BiPredicate;
import java.util.function.ToLongFunction;

/**
 * Tracks pushed {@code terminal_attention} alerts per {@code (personId, threadId, sessionName)} so
 * repeated events with unchanged attention are deduplicated, active viewers suppress alerts without
 * emitting spurious withdrawals, and cleared/attached/stopped/removed terminals emit silent
 * withdrawals carrying the unified server {@code badge_count}.
 */
final class TerminalPushTracker {

  private static final int MAX_TRACKED_TERMINALS = 4096;
  private static final int TERMINAL_LOCK_STRIPES = 64;

  private final BiPredicate<String, String> isViewingThread;
  private final PushNotificationDispatcher.TerminalSessionReader terminalReader;
  private final ToLongFunction<String> unifiedBadge;
  private final BiConsumer<List<DeviceStore.Device>, PushSender.Message> deliver;
  private final Object[] terminalLocks = createLockStripes();
  private final Object trackedLock = new Object();
  private final Map<String, String> pushedTerminalAttention =
      new LinkedHashMap<>(64, 0.75f, true) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
          return size() > MAX_TRACKED_TERMINALS;
        }
      };

  TerminalPushTracker(
      BiPredicate<String, String> isViewingThread,
      PushNotificationDispatcher.TerminalSessionReader terminalReader,
      ToLongFunction<String> unifiedBadge,
      BiConsumer<List<DeviceStore.Device>, PushSender.Message> deliver) {
    this.isViewingThread = Objects.requireNonNull(isViewingThread, "isViewingThread");
    this.terminalReader = Objects.requireNonNull(terminalReader, "terminalReader");
    this.unifiedBadge = Objects.requireNonNull(unifiedBadge, "unifiedBadge");
    this.deliver = Objects.requireNonNull(deliver, "deliver");
  }

  void reconcileThread(String personId, String threadId, List<DeviceStore.Device> targetDevices) {
    var lock = lockFor(personId, threadId);
    synchronized (lock) {
      var maybeSessions = terminalReader.sessionsFor(personId, threadId);
      if (maybeSessions.isEmpty()) {
        return;
      }
      reconcileSnapshots(personId, threadId, maybeSessions.get(), targetDevices);
    }
  }

  void withdrawThread(String personId, String threadId, List<DeviceStore.Device> targetDevices) {
    var lock = lockFor(personId, threadId);
    synchronized (lock) {
      reconcileSnapshots(personId, threadId, List.of(), targetDevices);
    }
  }

  void reconcileTrackedForPerson(String personId, List<DeviceStore.Device> targetDevices) {
    var personPrefix = personId + "\0";
    List<String> trackedThreads;
    synchronized (trackedLock) {
      trackedThreads =
          pushedTerminalAttention.keySet().stream()
              .filter(k -> k.startsWith(personPrefix))
              .map(
                  k -> {
                    var rest = k.substring(personPrefix.length());
                    var sep = rest.indexOf('\0');
                    return sep > 0 ? rest.substring(0, sep) : "";
                  })
              .filter(Strings::isNotBlank)
              .distinct()
              .toList();
    }
    for (var threadId : trackedThreads) {
      reconcileThread(personId, threadId, targetDevices);
    }
  }

  private void reconcileSnapshots(
      String personId,
      String threadId,
      List<PushNotificationDispatcher.TerminalSnapshot> sessions,
      List<DeviceStore.Device> targetDevices) {
    var prefix = personId + "\0" + threadId + "\0";
    var liveAttending = new HashSet<String>();
    var badge = -1L;

    for (var s : sessions) {
      if (s.attention() == null || Strings.isBlank(s.attention().kind()) || s.attached() > 0) {
        continue;
      }
      var key = prefix + s.sessionName();
      liveAttending.add(key);
      var signature = attentionSignature(s.attention());
      String previous;
      synchronized (trackedLock) {
        previous = pushedTerminalAttention.get(key);
      }
      if (signature.equals(previous) || isViewingThread.test(personId, threadId)) {
        continue;
      }
      synchronized (trackedLock) {
        pushedTerminalAttention.put(key, signature);
      }
      if (badge < 0L) {
        badge = unifiedBadge.applyAsLong(personId);
      }
      deliver.accept(
          targetDevices,
          PushPayloads.terminalAttention(
              threadId, s.threadTitle(), s.sessionName(), s.sessionTitle(), s.attention(), badge));
    }

    List<String> cleared;
    synchronized (trackedLock) {
      cleared =
          pushedTerminalAttention.keySet().stream()
              .filter(k -> k.startsWith(prefix) && !liveAttending.contains(k))
              .toList();
      for (var key : cleared) {
        pushedTerminalAttention.remove(key);
      }
    }
    for (var key : cleared) {
      var sessionName = key.substring(prefix.length());
      if (badge < 0L) {
        badge = unifiedBadge.applyAsLong(personId);
      }
      deliver.accept(
          targetDevices,
          PushPayloads.withdraw(
              PushPayloads.terminalCollapseId(threadId, sessionName),
              threadId,
              null,
              sessionName,
              badge));
    }
  }

  private Object lockFor(String personId, String threadId) {
    return terminalLocks[
        Math.floorMod((personId + "\0" + threadId).hashCode(), TERMINAL_LOCK_STRIPES)];
  }

  private static String attentionSignature(PtyMessage.Attention attention) {
    return attention.kind()
        + "|"
        + Objects.toString(attention.why(), "")
        + "|"
        + Objects.toString(attention.title(), "")
        + "|"
        + Objects.toString(attention.body(), "")
        + "|"
        + attention.atMillis();
  }

  private static Object[] createLockStripes() {
    var stripes = new Object[TERMINAL_LOCK_STRIPES];
    for (var i = 0; i < stripes.length; i++) {
      stripes[i] = new Object();
    }
    return stripes;
  }
}
