/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.MessagingLimits;
import java.security.SecureRandom;
import java.util.HexFormat;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Tracks stream IDs and per-stream focused-thread sets for {@link StreamHub} so transient {@code
 * words} frames (and future typing events) only fan out to connections viewing a thread, skipping
 * database audience lookups entirely when no connection wants words for that thread.
 */
final class StreamFocus {

  private static final Set<String> FOCUS_FIELDS = Set.of("thread_ids");
  private static final SecureRandom RANDOM = new SecureRandom();
  private static final HexFormat HEX = HexFormat.of();

  static String newStreamId() {
    var bytes = new byte[16];
    RANDOM.nextBytes(bytes);
    return "str_" + HEX.formatHex(bytes);
  }

  private final ConcurrentHashMap<String, StreamConnection> byStreamId = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<StreamConnection, Set<String>> focusByConnection =
      new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Set<StreamConnection>> focusedByThread =
      new ConcurrentHashMap<>();
  private final AtomicInteger unfocusedCount = new AtomicInteger();

  synchronized void register(StreamConnection connection, boolean focusedWords) {
    byStreamId.put(connection.streamId(), connection);
    if (focusedWords) {
      focusByConnection.put(connection, Set.of());
    } else {
      unfocusedCount.incrementAndGet();
    }
  }

  synchronized void detach(StreamConnection connection) {
    byStreamId.remove(connection.streamId(), connection);
    var focus = focusByConnection.remove(connection);
    if (focus == null) {
      unfocusedCount.decrementAndGet();
    } else {
      for (var threadId : focus) {
        removeFrom(focusedByThread, threadId, connection);
      }
    }
  }

  synchronized boolean setFocus(String streamId, String personId, Set<String> threadIds) {
    var connection = byStreamId.get(streamId);
    if (connection == null || !connection.personId().equals(personId)) {
      return false;
    }
    var next = Set.copyOf(threadIds);
    for (var threadId : next) {
      addTo(focusedByThread, threadId, connection);
    }
    var previous = focusByConnection.put(connection, next);
    connection.purgeUnfocusedWords(next);
    if (previous == null) {
      unfocusedCount.decrementAndGet();
    } else {
      for (var oldId : previous) {
        if (!next.contains(oldId)) {
          removeFrom(focusedByThread, oldId, connection);
        }
      }
    }
    return true;
  }

  boolean wantsWords(StreamConnection connection, String threadId) {
    var current = focusByConnection.get(connection);
    return current == null || current.contains(threadId);
  }

  boolean isFocused(StreamConnection connection, String threadId) {
    var current = focusByConnection.get(connection);
    return current != null && current.contains(threadId);
  }

  boolean isPersonFocused(Set<StreamConnection> connections, String threadId) {
    if (connections == null) {
      return false;
    }
    for (var connection : connections) {
      if (isFocused(connection, threadId)) {
        return true;
      }
    }
    return false;
  }

  boolean isWanted(String threadId) {
    return unfocusedCount.get() > 0 || focusedByThread.containsKey(threadId);
  }

  boolean hasFocused(String threadId) {
    return focusedByThread.containsKey(threadId);
  }

  static boolean parseFocusedWords(Map<String, String> query) {
    MessagingRequest.rejectUnknownQuery(query, Set.of("after", "words"));
    var words = query.get("words");
    if (words == null || "all".equals(words)) {
      return false;
    }
    if ("focused".equals(words)) {
      return true;
    }
    throw new IllegalArgumentException("words must be \"all\" or \"focused\".");
  }

  static Set<String> parseFocusBody(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, FOCUS_FIELDS);
    if (!body.containsKey("thread_ids") || !(body.get("thread_ids") instanceof List<?> rawList)) {
      throw new IllegalArgumentException("thread_ids must be an array of thread ids.");
    }
    if (rawList.size() > MessagingLimits.STREAM_FOCUS_MAX) {
      throw new IllegalArgumentException(
          "At most " + MessagingLimits.STREAM_FOCUS_MAX + " threads may be focused at once.");
    }
    var ids = new LinkedHashSet<String>(rawList.size());
    for (var entry : rawList) {
      if (!(entry instanceof String text)) {
        throw new IllegalArgumentException("Each thread_ids entry must be a string.");
      }
      ids.add(MessagingLimits.requireThreadId(text));
    }
    return Set.copyOf(ids);
  }

  static void addTo(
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

  static void removeFrom(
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
}
