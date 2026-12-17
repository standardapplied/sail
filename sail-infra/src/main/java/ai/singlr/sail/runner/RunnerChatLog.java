/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.ChatWire;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Bounded per-session in-memory chat item log and client-id index used by {@link
 * RunnerChatSession}. Callers synchronize externally.
 */
final class RunnerChatLog {

  static final int MAX_LOG_ITEMS = 10_000;
  static final int MAX_CLIENT_IDS = 10_000;

  record Appended(long seq, Map<String, Object> event) {}

  private record LoggedItem(long seq, Map<String, Object> wire) {}

  private final String sessionId;
  private final String threadId;
  private final Deque<LoggedItem> items = new ArrayDeque<>();
  private final Set<String> clientIds = new LinkedHashSet<>();
  private long nextSeq;

  RunnerChatLog(String sessionId, String threadId) {
    this.sessionId = sessionId;
    this.threadId = threadId;
  }

  void recordClientId(String clientId) {
    if (clientId == null) {
      return;
    }
    if (clientIds.size() >= MAX_CLIENT_IDS && !clientIds.contains(clientId)) {
      var oldest = clientIds.iterator();
      if (oldest.hasNext()) {
        oldest.next();
        oldest.remove();
      }
    }
    clientIds.add(clientId);
  }

  boolean wasSent(String clientId) {
    return clientIds.contains(clientId);
  }

  @SuppressWarnings("unchecked")
  Appended append(Record entry) {
    var seq = ++nextSeq;
    var wireMap = new LinkedHashMap<String, Object>();
    wireMap.put("seq", seq);
    wireMap.put(ChatWire.TYPE, ChatWire.kind((Class<? extends Record>) entry.getClass()));
    wireMap.putAll(ChatWire.fields(entry));
    var immutable = Map.copyOf(wireMap);
    while (items.size() >= MAX_LOG_ITEMS) {
      items.pollFirst();
    }
    items.addLast(new LoggedItem(seq, immutable));

    var event = new LinkedHashMap<String, Object>();
    event.put("session", sessionId);
    if (threadId != null) {
      event.put("thread_id", threadId);
    }
    event.put("seq", seq);
    event.put("item", immutable);
    return new Appended(seq, Map.copyOf(event));
  }

  Map<String, Object> read(long from, long to, long after, int limit) {
    if (after >= to) {
      return Map.of("items", List.of());
    }
    var minSeq = Math.max(from, after + 1L);
    var page = new ArrayList<Map<String, Object>>();
    Long next = null;
    for (var item : items) {
      if (item.seq() < minSeq || item.seq() > to) {
        continue;
      }
      if (page.size() < limit) {
        page.add(item.wire());
      } else {
        next = page.getLast().get("seq") instanceof Number n ? n.longValue() : null;
        break;
      }
    }
    var result = new LinkedHashMap<String, Object>();
    result.put("items", page);
    if (next != null) {
      result.put("next", next);
    }
    return result;
  }
}
