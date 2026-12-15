/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskBoard;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.TreeMap;

/**
 * Simulated client device for {@link TaskBoardModelTest}: builds its view of a channel's board
 * strictly from {@link StreamConnection} events (after initial channel hydration) and verifies
 * exact equality with a fresh paginated {@link TaskStore#board} read.
 */
final class TaskBoardDevice {

  private static final List<String> BOARD_STAGES =
      List.of(
          Task.Stage.READY.wire(),
          Task.Stage.IN_PROGRESS.wire(),
          Task.Stage.IN_REVIEW.wire(),
          Task.Stage.DONE.wire());

  private final String label;
  private final String personId;
  private final TreeMap<String, Long> channelHydratedAt = new TreeMap<>();
  private final TreeMap<String, Map<String, Object>> localThreads =
      new TreeMap<>(Comparator.reverseOrder());
  private final TreeMap<String, Map<String, Object>> localTasks =
      new TreeMap<>(Comparator.reverseOrder());
  private StreamConnection connection;
  private long cursor;
  private boolean initialized;

  TaskBoardDevice(String label, String personId) {
    this.label = label;
    this.personId = personId;
  }

  String label() {
    return label;
  }

  String personId() {
    return personId;
  }

  boolean connected() {
    return connection != null;
  }

  void connect(MessagingRouter.Stores stores) {
    if (connection != null) {
      return;
    }
    if (!initialized) {
      var me = stores.channels().me(personId);
      cursor = me.seq();
      for (var ch : me.value().channels()) {
        hydrateChannel(stores, ch.id());
      }
      initialized = true;
    }
    var opened =
        stores
            .hub()
            .open(
                stores.streamLog(), personId, "cred-" + label, Optional.of(Long.toString(cursor)));
    assertEquals(cursor, opened.cursor(), label + " starts after its cursor");
    connection = opened.connection();
  }

  void disconnect(StreamHub hub) {
    if (connection != null) {
      hub.unregister(connection);
      connection = null;
    }
  }

  void drain(String when, MessagingRouter.Stores stores, TaskBoardOracle oracle) {
    if (connection == null) {
      return;
    }
    while (connection.pending()) {
      var batch = StreamHubTest.next(connection).orElseThrow();
      for (var delivery : batch) {
        if (StreamHubTest.liveCursor(delivery).isPresent()) {
          continue;
        }
        var event = delivery.event();
        if (event == null) {
          continue;
        }
        assertTrue(
            event.seq() > cursor,
            when + " " + label + ": seq " + event.seq() + " must exceed cursor " + cursor);
        checkVisibility(when, event, oracle);
        cursor = event.seq();
        apply(event, stores);
      }
    }
  }

  void verifyBoard(String when, MessagingRouter.Stores stores, String channelId) {
    if (connection == null) {
      return;
    }
    var inChannel =
        stores.channels().me(personId).value().channels().stream()
            .anyMatch(c -> c.id().equals(channelId));
    if (!inChannel) {
      assertEquals(List.of(), boardThreadIds(channelId), when + " " + label + " left channel");
      return;
    }
    var fresh = allBoardCards(stores, channelId);
    var freshIds = fresh.stream().map(c -> c.thread().id()).toList();
    var localIds = boardThreadIds(channelId);
    assertEquals(freshIds, localIds, when + " " + label + " board thread ids");
    for (var card : fresh) {
      var tid = card.thread().id();
      var expectedTask = normalize(MessagingObjects.taskObject(card.thread().task()));
      assertEquals(expectedTask, localTasks.get(tid), when + " " + label + " task of " + tid);
      assertEquals(
          card.blockedBy(), derivedBlockedBy(tid), when + " " + label + " blocked_by of " + tid);
      var expectedThread = normalize(MessagingObjects.threadObject(card.thread(), false));
      for (var key : List.of("title", "participants", "last", "activity")) {
        assertEquals(
            expectedThread.get(key),
            localThreads.get(tid).get(key),
            when + " " + label + " " + key + " of " + tid);
      }
    }
  }

  private void checkVisibility(String when, StreamLog.Event event, TaskBoardOracle oracle) {
    if (event.type() == StreamLog.EventType.CHANNEL_REMOVED
        || event.type() == StreamLog.EventType.THREAD_REMOVED
        || event.type() == StreamLog.EventType.INBOX_REMOVED) {
      assertEquals(personId, event.personId(), when + " " + label + ": removal must be targeted");
      return;
    }
    if (event.threadId() != null) {
      assertTrue(
          oracle.sees(personId, event.threadId()),
          when
              + " "
              + label
              + ": received "
              + event.type().wire()
              + " for invisible thread "
              + event.threadId());
    }
  }

  @SuppressWarnings("unchecked")
  private void apply(StreamLog.Event event, MessagingRouter.Stores stores) {
    var envelope = YamlUtil.parseMap(event.payload());
    var obj = (Map<String, Object>) envelope.get("object");
    var chId = event.channelId();
    if (event.type() == StreamLog.EventType.CHANNEL_ADDED) {
      hydrateChannel(stores, chId);
      return;
    }
    if (event.type() == StreamLog.EventType.CHANNEL_REMOVED) {
      dropChannel(chId);
      return;
    }
    var hydrated = channelHydratedAt.get(chId);
    if (hydrated == null || event.seq() <= hydrated) {
      return;
    }
    switch (event.type()) {
      case THREAD_ADDED, THREAD_CHANGED, THREAD_READ -> applyThread(obj);
      case THREAD_REMOVED -> {
        localThreads.remove(event.threadId());
        localTasks.remove(event.threadId());
      }
      case TASK_CHANGED -> applyTask(event.threadId(), obj);
      case TASK_REMOVED -> removeTask(event.threadId());
      case MESSAGE_ADDED -> applyMessage(event, obj);
      case MEMBER_CHANGED -> applyMemberLeft(chId, obj);
      case MEMBER_ADDED,
          CHANNEL_CHANGED,
          MESSAGE_CHANGED,
          INBOX_ADDED,
          INBOX_CHANGED,
          INBOX_REMOVED -> {}
      case CHANNEL_ADDED, CHANNEL_REMOVED -> throw new AssertionError("unreachable");
    }
  }

  @SuppressWarnings("unchecked")
  private void applyThread(Map<String, Object> obj) {
    var tid = obj.get("id").toString();
    var normalized = new LinkedHashMap<>(normalize(obj));
    localThreads.put(tid, normalized);
    var task = (Map<String, Object>) normalized.get("task");
    if (task != null) {
      localTasks.put(tid, task);
    } else {
      localTasks.remove(tid);
    }
  }

  private void applyTask(String tid, Map<String, Object> obj) {
    var normalized = new LinkedHashMap<>(normalize(obj));
    normalized.remove("people");
    localTasks.put(tid, normalized);
    var thread = localThreads.get(tid);
    if (thread != null) {
      var updated = new LinkedHashMap<>(thread);
      updated.put("task", normalized);
      localThreads.put(tid, updated);
    }
  }

  private void removeTask(String tid) {
    localTasks.remove(tid);
    var thread = localThreads.get(tid);
    if (thread != null) {
      var updated = new LinkedHashMap<>(thread);
      updated.remove("task");
      localThreads.put(tid, updated);
    }
  }

  @SuppressWarnings("unchecked")
  private void applyMessage(StreamLog.Event event, Map<String, Object> obj) {
    var tid = obj.get("thread_id").toString();
    var thread = localThreads.get(tid);
    if (thread == null) {
      return;
    }
    var updated = new LinkedHashMap<>(thread);
    var last = new LinkedHashMap<>((Map<String, Object>) updated.get("last"));
    var seq = ((Number) obj.get("seq")).longValue();
    if (seq > ((Number) last.get("seq")).longValue()) {
      last.put("seq", seq);
      last.put("author", obj.get("author"));
      last.put("at", obj.get("at"));
      if (obj.get("text") instanceof String text) {
        last.put("text", MessagingLimits.preview(text));
      }
      updated.put("last", last);
    }
    if (event.seq() > ((Number) updated.get("activity")).longValue()) {
      updated.put("activity", event.seq());
    }
    localThreads.put(tid, updated);
  }

  @SuppressWarnings("unchecked")
  private void applyMemberLeft(String chId, Map<String, Object> obj) {
    if (!Boolean.TRUE.equals(obj.get("left"))) {
      return;
    }
    var memberId = obj.get("id").toString();
    for (var entry : localThreads.entrySet()) {
      var thread = entry.getValue();
      if (!chId.equals(thread.get("channel_id"))) {
        continue;
      }
      var participants = (List<String>) thread.get("participants");
      if (participants.contains(memberId)) {
        var copy = new LinkedHashMap<>(thread);
        copy.put("participants", participants.stream().filter(p -> !p.equals(memberId)).toList());
        entry.setValue(copy);
      }
    }
  }

  private void hydrateChannel(MessagingRouter.Stores stores, String chId) {
    dropChannel(chId);
    String token = null;
    var minSeq = Long.MAX_VALUE;
    while (true) {
      var page = stores.threads().threads(personId, chId, token, 50);
      minSeq = Math.min(minSeq, page.seq());
      for (var t : page.value().threads()) {
        var wire = normalize(MessagingObjects.threadObject(t, true));
        localThreads.put(t.id(), wire);
        if (t.task() != null) {
          localTasks.put(t.id(), normalize(MessagingObjects.taskObject(t.task())));
        }
      }
      if (page.value().nextToken().isEmpty()) {
        break;
      }
      token = page.value().nextToken().get();
    }
    channelHydratedAt.put(chId, minSeq);
  }

  private void dropChannel(String chId) {
    channelHydratedAt.remove(chId);
    var toDrop =
        localThreads.values().stream()
            .filter(t -> chId.equals(t.get("channel_id")))
            .map(t -> t.get("id").toString())
            .toList();
    for (var tid : toDrop) {
      localThreads.remove(tid);
      localTasks.remove(tid);
    }
  }

  /**
   * The board as a client orders it from the fields it holds: every task of the channel but those
   * dropped, by stage (ready, in progress, in review, done), then {@code stage_at} newest first,
   * then thread id, greater first.
   */
  private List<String> boardThreadIds(String channelId) {
    var ids = new ArrayList<String>();
    for (var entry : localTasks.entrySet()) {
      var thread = localThreads.get(entry.getKey());
      if (thread != null
          && channelId.equals(thread.get("channel_id"))
          && !Task.Stage.DROPPED.wire().equals(entry.getValue().get("stage"))) {
        ids.add(entry.getKey());
      }
    }
    ids.sort(
        Comparator.comparing((String id) -> BOARD_STAGES.indexOf(localTasks.get(id).get("stage")))
            .thenComparing(
                id -> Instant.parse((String) localTasks.get(id).get("stage_at")),
                Comparator.reverseOrder())
            .thenComparing(Comparator.reverseOrder()));
    return ids;
  }

  @SuppressWarnings("unchecked")
  private List<String> derivedBlockedBy(String tid) {
    var task = localTasks.get(tid);
    var waits = (List<String>) task.get("waits_for");
    var blocked = new ArrayList<String>();
    for (var depId : waits) {
      var dep = localTasks.get(depId);
      if (dep == null || !Task.Stage.DONE.wire().equals(dep.get("stage"))) {
        blocked.add(depId);
      }
    }
    blocked.sort(Comparator.naturalOrder());
    return blocked;
  }

  private List<TaskBoard.Card> allBoardCards(MessagingRouter.Stores stores, String channelId) {
    var cards = new ArrayList<TaskBoard.Card>();
    String token = null;
    while (true) {
      var page = stores.board().page(personId, channelId, token, 2);
      cards.addAll(page.value().cards());
      if (page.value().nextToken().isEmpty()) {
        return cards;
      }
      token = page.value().nextToken().get();
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> normalize(Map<String, Object> map) {
    return (Map<String, Object>) normalizeValue(map);
  }

  @SuppressWarnings("unchecked")
  private static Object normalizeValue(Object value) {
    if (value instanceof Integer n) {
      return n.longValue();
    }
    if (value instanceof Map<?, ?> map) {
      var copy = new LinkedHashMap<String, Object>();
      ((Map<String, Object>) map).forEach((k, v) -> copy.put(k, normalizeValue(v)));
      return copy;
    }
    if (value instanceof List<?> list) {
      return list.stream().map(TaskBoardDevice::normalizeValue).toList();
    }
    return value;
  }
}
