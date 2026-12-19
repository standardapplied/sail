/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadQueue;
import ai.singlr.sail.store.ThreadStore;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;

/**
 * Simulated client device for {@link ThreadTurnsModelTest}: holds one {@link StreamConnection},
 * applies durable {@code change} events and live {@code words} frames to its local copy of visible
 * threads and messages, refreshes threads via GET on reconnect as {@code WIRE.md} specifies, and
 * compares its local copy against the store and turn tap truth.
 */
final class TurnModelDevice {

  private static final class LiveWords {
    final String turnId;
    final StringBuilder words = new StringBuilder();
    long nextIndex;

    LiveWords(String turnId, String initial, long nextIndex) {
      this.turnId = turnId;
      this.words.append(initial);
      this.nextIndex = nextIndex;
    }
  }

  private final String label;
  private final String personId;
  private final Map<String, Long> channelHydratedAt = new HashMap<>();
  private final Map<String, Long> threadHydratedAt = new HashMap<>();
  private final Map<String, Map<String, Object>> localThreads = new HashMap<>();
  private final Map<String, TreeMap<Long, Map<String, Object>>> localMessages = new HashMap<>();
  private final Map<String, LiveWords> openWords = new HashMap<>();
  private final Set<String> appliedTurnMessages = new HashSet<>();
  private StreamConnection connection;
  private long cursor;
  private boolean initialized;

  TurnModelDevice(String label, String personId) {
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

  /** Connects or reconnects with the last cursor, then reads visible threads via GET. */
  void connect(MessagingRouter.Stores stores, ThreadTurns turns) {
    if (connection != null) {
      return;
    }
    if (!initialized) {
      var me = stores.channels().me(personId);
      cursor = me.seq();
      for (var ch : me.value().channels()) {
        hydrateChannel(stores, turns, ch.id());
      }
      initialized = true;
    }
    var opened =
        stores
            .hub()
            .open(
                stores.streamLog(), personId, "cred-" + label, Optional.of(Long.toString(cursor)));
    assertEquals(cursor, opened.cursor(), label + " starts after the cursor it asked for");
    connection = opened.connection();
    drain("reconnect", stores, turns);
    for (var tid : List.copyOf(localThreads.keySet())) {
      hydrateThread(stores, turns, tid);
    }
  }

  void disconnect(StreamHub hub) {
    if (connection != null) {
      hub.unregister(connection);
      connection = null;
    }
  }

  /** Verifies that a disabled owner's open stream was ended by the hub, then clears it. */
  void expectEndedByHub(String when) {
    if (connection == null) {
      return;
    }
    assertFalse(connection.pending(), when + " " + label + ": disabled person still delivered");
    assertEquals(
        Optional.empty(),
        StreamHubTest.next(connection),
        when + " " + label + ": disabled person stream must end");
    connection = null;
  }

  void drain(String when, MessagingRouter.Stores stores, ThreadTurns turns) {
    if (connection == null) {
      return;
    }
    while (connection.pending()) {
      var batch = StreamHubTest.next(connection).orElseThrow();
      for (var delivery : batch) {
        var event = delivery.event();
        if (StreamHubTest.liveCursor(delivery).isPresent()) {
          continue;
        }
        if (event == null) {
          applyWords(when, TurnWordsTest.parseWords(delivery));
          continue;
        }
        assertTrue(
            event.seq() > cursor,
            when + " " + label + ": seq " + event.seq() + " must exceed cursor " + cursor);
        cursor = event.seq();
        applyEvent(event, stores, turns);
      }
    }
  }

  /**
   * Checks that this device holds every thread its person may see (exact match with GET thread +
   * words and GET messages) and holds nothing of any thread its person may not see.
   */
  void verifyAgainstStores(String when, MessagingRouter.Stores stores, ThreadTurns turns) {
    if (connection == null) {
      return;
    }
    var visibleIds = new HashMap<String, ThreadStore.Thread>();
    for (var ch : stores.channels().me(personId).value().channels()) {
      for (var t : stores.threads().threads(personId, ch.id(), null, 100).value().threads()) {
        visibleIds.put(t.id(), t);
      }
    }
    assertEquals(
        visibleIds.keySet(),
        localThreads.keySet(),
        when + " " + label + ": visible thread set mismatch");
    assertEquals(
        visibleIds.keySet(),
        localMessages.keySet(),
        when + " " + label + ": localMessages must hold only visible threads");
    assertTrue(
        visibleIds.keySet().containsAll(openWords.keySet()),
        when + " " + label + ": openWords must hold only visible threads");

    for (var tid : visibleIds.keySet()) {
      verifyThread(when, stores, turns, tid);
    }
  }

  private void verifyThread(
      String when, MessagingRouter.Stores stores, ThreadTurns turns, String tid) {
    var actual = stores.threads().thread(personId, tid).value();
    if (!actual.turnOpen()) {
      assertFalse(
          openWords.containsKey(tid),
          when + " " + label + ": openWords still held for thread with no open turn " + tid);
    }
    var getWire = threadWire(stores, personId, actual, turns.turnOf(actual));
    var localWire = copyWithOpenWords(tid, localThreads.get(tid), getWire);
    assertEquals(getWire, localWire, when + " " + label + " GET /v1/threads/" + tid);

    var expectedMessages = new TreeMap<Long, Map<String, Object>>();
    for (var msg : stores.messages().messages(personId, tid, null, 100).value().messages()) {
      expectedMessages.put(msg.seq(), normalize(MessagingObjects.messageObject(msg)));
    }
    assertEquals(
        expectedMessages,
        localMessages.get(tid),
        when + " " + label + " GET /v1/threads/" + tid + "/messages");
  }

  @SuppressWarnings("unchecked")
  private Map<String, Object> copyWithOpenWords(
      String tid, Map<String, Object> localThread, Map<String, Object> expectedGet) {
    var copy = new LinkedHashMap<>(localThread);
    var expectedTurn = (Map<String, Object>) expectedGet.get("turn");
    var localTurn = (Map<String, Object>) copy.get("turn");
    if (expectedTurn == null || localTurn == null) {
      return copy;
    }
    var turnCopy = new LinkedHashMap<>(localTurn);
    var live = openWords.get(tid);
    var matches = live != null && live.turnId.equals(turnCopy.get("turn_id"));
    var wordsText = matches ? live.words.toString() : "";
    if (expectedTurn.containsKey("words")) {
      turnCopy.put("words", wordsText);
      turnCopy.put("next_index", matches ? live.nextIndex : 0L);
    } else {
      assertEquals("", wordsText, label + " must hold no words before turn opened on " + tid);
    }
    copy.put("turn", turnCopy);
    return copy;
  }

  @SuppressWarnings("unchecked")
  private void applyEvent(StreamLog.Event event, MessagingRouter.Stores stores, ThreadTurns turns) {
    var envelope = YamlUtil.parseMap(event.payload());
    var obj = (Map<String, Object>) envelope.get("object");
    var chId = event.channelId();
    if (event.type() == StreamLog.EventType.CHANNEL_ADDED) {
      hydrateChannel(stores, turns, chId);
      return;
    }
    if (event.type() == StreamLog.EventType.CHANNEL_REMOVED) {
      dropChannel(chId);
      return;
    }
    if (shouldSkipEvent(event)) {
      return;
    }
    switch (event.type()) {
      case THREAD_ADDED -> applyThreadAdded(obj, stores, turns);
      case THREAD_CHANGED -> applyThreadObject(obj, false);
      case THREAD_READ -> applyThreadObject(obj, true);
      case THREAD_REMOVED -> dropThread(event.threadId());
      case MESSAGE_ADDED -> applyMessage(event, obj);
      case MESSAGE_CHANGED -> applyMessageChanged(obj);
      case MEMBER_CHANGED -> applyMemberLeft(chId, obj);
      case MEMBER_ADDED,
          CHANNEL_CHANGED,
          TASK_CHANGED,
          TASK_REMOVED,
          INBOX_ADDED,
          INBOX_CHANGED,
          INBOX_REMOVED -> {}
      case CHANNEL_ADDED, CHANNEL_REMOVED -> throw new AssertionError("unreachable");
    }
  }

  private boolean shouldSkipEvent(StreamLog.Event event) {
    var hydrated = channelHydratedAt.get(event.channelId());
    if (hydrated == null || event.seq() <= hydrated) {
      return true;
    }
    if (event.threadId() != null) {
      var threadAt = threadHydratedAt.get(event.threadId());
      return threadAt != null && event.seq() <= threadAt;
    }
    return false;
  }

  private void applyThreadAdded(
      Map<String, Object> obj, MessagingRouter.Stores stores, ThreadTurns turns) {
    var tid = obj.get("id").toString();
    if (obj.containsKey("last_read_seq")) {
      hydrateThread(stores, turns, tid);
      return;
    }
    applyThreadObject(obj, false);
    localMessages.computeIfAbsent(tid, ignored -> new TreeMap<>());
  }

  @SuppressWarnings("unchecked")
  private void applyThreadObject(Map<String, Object> obj, boolean requireReadSeq) {
    var tid = obj.get("id").toString();
    var existing = localThreads.get(tid);
    var normalized = new LinkedHashMap<>(normalize(obj));
    normalized.remove("channel");
    if (!normalized.containsKey("last_read_seq")) {
      assertFalse(requireReadSeq, "thread.read must carry last_read_seq");
      normalized.put("last_read_seq", existing == null ? 0L : existing.get("last_read_seq"));
    }
    var turn = (Map<String, Object>) normalized.get("turn");
    if (turn == null) {
      openWords.remove(tid);
    } else {
      var turnId = turn.get("turn_id").toString();
      var current = openWords.get(tid);
      if (current == null || !current.turnId.equals(turnId)) {
        openWords.put(tid, new LiveWords(turnId, "", 0L));
      }
    }
    localThreads.put(tid, normalized);
  }

  @SuppressWarnings("unchecked")
  private void applyMessage(StreamLog.Event event, Map<String, Object> obj) {
    var tid = obj.get("thread_id").toString();
    var thread = localThreads.get(tid);
    if (thread == null) {
      return;
    }
    var normalized = normalize(obj);
    var seq = ((Number) normalized.get("seq")).longValue();
    localMessages.computeIfAbsent(tid, ignored -> new TreeMap<>()).put(seq, normalized);

    var updated = new LinkedHashMap<>(thread);
    var last = new LinkedHashMap<>((Map<String, Object>) updated.get("last"));
    if (seq > ((Number) last.get("seq")).longValue()) {
      last.put("seq", seq);
      last.put("author", normalized.get("author"));
      last.put("at", normalized.get("at"));
      if (normalized.get("text") instanceof String text) {
        last.put("text", MessagingLimits.preview(text));
      }
      updated.put("last", last);
    }
    if (event.seq() > ((Number) updated.get("activity")).longValue()) {
      updated.put("activity", event.seq());
    }
    if (personId.equals(normalized.get("author"))
        && seq > ((Number) updated.get("last_read_seq")).longValue()) {
      updated.put("last_read_seq", seq);
    }
    localThreads.put(tid, updated);

    if (normalized.get("turn_id") instanceof String turnId
        && !"ask".equals(normalized.get("kind"))) {
      appliedTurnMessages.add(turnId);
      var live = openWords.get(tid);
      if (live != null && live.turnId.equals(turnId)) {
        openWords.remove(tid);
      }
    }
  }

  private void applyMessageChanged(Map<String, Object> obj) {
    var tid = obj.get("thread_id").toString();
    if (!localThreads.containsKey(tid)) {
      return;
    }
    var normalized = normalize(obj);
    var seq = ((Number) normalized.get("seq")).longValue();
    localMessages.computeIfAbsent(tid, ignored -> new TreeMap<>()).put(seq, normalized);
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

  @SuppressWarnings("unchecked")
  private void applyWords(String when, Map<String, Object> frame) {
    var tid = frame.get("thread_id").toString();
    var thread = localThreads.get(tid);
    assertTrue(thread != null, when + " " + label + ": received words for invisible thread " + tid);
    var turn = (Map<String, Object>) thread.get("turn");
    var turnId = frame.get("turn_id").toString();
    assertFalse(
        appliedTurnMessages.contains(turnId),
        when
            + " "
            + label
            + ": received words frame for turn "
            + turnId
            + " after its message.added was already applied");
    if (turn == null || !turnId.equals(turn.get("turn_id"))) {
      return;
    }
    var index = ((Number) frame.get("index")).longValue();
    var text = frame.get("text").toString();
    var live = openWords.computeIfAbsent(tid, ignored -> new LiveWords(turnId, "", 0L));
    if (index < live.nextIndex) {
      return;
    }
    var room = MessagingLimits.AGENT_TEXT_MAX - live.words.length();
    if (room > 0) {
      live.words.append(text.length() <= room ? text : MessagingLimits.truncateChars(text, room));
    }
    live.nextIndex = index + 1L;
  }

  private void hydrateChannel(MessagingRouter.Stores stores, ThreadTurns turns, String chId) {
    dropChannel(chId);
    var page = stores.threads().threads(personId, chId, null, 100);
    var minSeq = page.seq();
    for (var t : page.value().threads()) {
      minSeq = Math.min(minSeq, hydrateThread(stores, turns, t.id()));
    }
    channelHydratedAt.put(chId, minSeq);
  }

  @SuppressWarnings("unchecked")
  private long hydrateThread(MessagingRouter.Stores stores, ThreadTurns turns, String tid) {
    var positioned = stores.threads().thread(personId, tid);
    var msgPos = stores.messages().messages(personId, tid, null, 100);
    var thread = positioned.value();
    var threadQueue = new ThreadQueue(stores.db(), stores.streamLog());
    var map = MessagingObjects.threadObject(thread, true);
    MessagingObjects.withChildCounts(map, threadQueue.childStats(personId, List.of(tid)).get(tid));
    MessagingObjects.withQueue(map, threadQueue.forThread(tid));
    var base = normalize(map);
    localThreads.put(tid, base);

    var msgs = new TreeMap<Long, Map<String, Object>>();
    for (var msg : msgPos.value().messages()) {
      var normalized = normalize(MessagingObjects.messageObject(msg));
      msgs.put(msg.seq(), normalized);
      if (normalized.get("turn_id") instanceof String turnId
          && !"ask".equals(normalized.get("kind"))) {
        appliedTurnMessages.add(turnId);
      }
    }
    localMessages.put(tid, msgs);

    var turnExtra = turns.turnOf(thread);
    if (!thread.turnOpen()) {
      openWords.remove(tid);
    } else if (!turnExtra.isEmpty()) {
      var turnId = thread.id() + "." + thread.turn();
      var wordsText = turnExtra.get("words").toString();
      var nextIdx = ((Number) turnExtra.get("next_index")).longValue();
      openWords.put(tid, new LiveWords(turnId, wordsText, nextIdx));
    } else {
      openWords.put(tid, new LiveWords(thread.id() + "." + thread.turn(), "", 0L));
    }
    var seq = Math.min(positioned.seq(), msgPos.seq());
    threadHydratedAt.put(tid, seq);
    return seq;
  }

  private void dropChannel(String chId) {
    channelHydratedAt.remove(chId);
    var toDrop =
        localThreads.values().stream()
            .filter(t -> chId.equals(t.get("channel_id")))
            .map(t -> t.get("id").toString())
            .toList();
    for (var tid : toDrop) {
      dropThread(tid);
    }
  }

  private void dropThread(String tid) {
    localThreads.remove(tid);
    localMessages.remove(tid);
    openWords.remove(tid);
    threadHydratedAt.remove(tid);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> threadWire(
      MessagingRouter.Stores stores,
      String personId,
      ThreadStore.Thread thread,
      Map<String, Object> turnExtra) {
    var map = MessagingObjects.threadObject(thread, true);
    var threadQueue = new ThreadQueue(stores.db(), stores.streamLog());
    MessagingObjects.withChildCounts(
        map, threadQueue.childStats(personId, List.of(thread.id())).get(thread.id()));
    MessagingObjects.withQueue(map, threadQueue.forThread(thread.id()));
    if (!turnExtra.isEmpty() && map.get("turn") instanceof Map<?, ?> rawTurn) {
      ((Map<String, Object>) rawTurn).putAll(turnExtra);
    }
    return normalize(map);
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
      return list.stream().map(TurnModelDevice::normalizeValue).toList();
    }
    return value;
  }
}
