/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.LongAdder;

/**
 * Asynchronous subscriber bridging committed {@link StreamLog} events ({@code thread.added} and
 * {@code task.changed}) to matching {@link RoutineTriggerStore} event triggers.
 *
 * <p>Never touches SQLite inside {@link #onStreamEvent} (which runs under {@code Sqlite}'s commit
 * lock). Enforces strict anti-loop guards (never firing on the routine's own thread or its direct
 * children) and strict thread-visibility authorization (never triggering on a restricted thread the
 * routine's owner cannot see).
 */
public final class EventTriggerDispatcher implements AutoCloseable {

  private static final int QUEUE_CAPACITY = 1024;

  private final RoutineTriggerStore triggers;
  private final ThreadStore threads;
  private final RoutineRunner runner;
  private final InstantSource clock;
  private final ExecutorService executor;
  private final LongAdder dropped = new LongAdder();
  private volatile boolean closed;

  public EventTriggerDispatcher(
      RoutineTriggerStore triggers,
      ThreadStore threads,
      RoutineRunner runner,
      InstantSource clock) {
    this.triggers = Objects.requireNonNull(triggers, "triggers");
    this.threads = Objects.requireNonNull(threads, "threads");
    this.runner = Objects.requireNonNull(runner, "runner");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.executor =
        new ThreadPoolExecutor(
            1,
            1,
            0L,
            TimeUnit.MILLISECONDS,
            new ArrayBlockingQueue<>(QUEUE_CAPACITY),
            Thread.ofVirtual().name("sail-event-trigger-", 0).factory(),
            new ThreadPoolExecutor.AbortPolicy());
  }

  /** Non-blocking {@code StreamHub.onAppended} hook: filters fast and offloads off commit lock. */
  public void onStreamEvent(StreamLog.Event event, StreamLog.Audience audience) {
    if (closed || event == null || audience == null) {
      return;
    }
    var type = event.type();
    if (type != StreamLog.EventType.THREAD_ADDED && type != StreamLog.EventType.TASK_CHANGED) {
      return;
    }
    try {
      executor.execute(() -> processSafe(event, audience));
    } catch (RejectedExecutionException full) {
      dropped.increment();
    }
  }

  /** Synchronously evaluates one committed event (exposed for deterministic tests). */
  public int processEvent(StreamLog.Event event, StreamLog.Audience audience) {
    Objects.requireNonNull(event, "event");
    Objects.requireNonNull(audience, "audience");
    var type = event.type();
    if (type != StreamLog.EventType.THREAD_ADDED && type != StreamLog.EventType.TASK_CHANGED) {
      return 0;
    }
    var envelope = parseMap(event.payload());
    var objectMap = unwrapObject(envelope);
    var channelId =
        firstNonBlank(
            audience.channelId(),
            stringOf(envelope.get("channel_id")),
            stringOf(objectMap.get("channel_id")));
    var threadId =
        firstNonBlank(
            audience.threadId(),
            stringOf(envelope.get("thread_id")),
            stringOf(objectMap.get("thread_id")),
            stringOf(objectMap.get("id")));
    if (channelId == null || threadId == null) {
      return 0;
    }
    var parentThreadId =
        firstNonBlank(
            stringOf(objectMap.get("parent_thread_id")),
            stringOf(envelope.get("parent_thread_id")));
    var stage = extractStage(objectMap, envelope);
    var matched = triggers.matchingEventTriggers(type.wire(), channelId);
    if (matched.isEmpty()) {
      return 0;
    }
    var dispatched = 0;
    for (var entry : matched) {
      var trigger = entry.trigger();
      var routine = entry.routine();
      var visibleThread = visibleThreadForOwner(routine.ownerId(), threadId);
      if (visibleThread == null) {
        continue;
      }
      if (isSelfOrDescendantThread(
          routine.id(), routine.threadId(), visibleThread, parentThreadId)) {
        continue;
      }
      if (trigger.eventStage() != null && !trigger.eventStage().equalsIgnoreCase(stage)) {
        continue;
      }
      var claimed =
          triggers.claimEventTrigger(trigger.id(), "event:" + type.wire(), clock.instant());
      if (claimed.isEmpty()) {
        continue;
      }
      var summary = buildSummaryPayload(type.wire(), channelId, threadId, stage);
      if (runner.executeTrigger(claimed.get(), summary, threadId) != null) {
        dispatched++;
      }
    }
    return dispatched;
  }

  /** Total events dropped due to full queue or shutdown. */
  public long dropped() {
    return dropped.sum();
  }

  @Override
  public void close() {
    closed = true;
    executor.shutdownNow();
    try {
      executor.awaitTermination(2, TimeUnit.SECONDS);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }

  private void processSafe(StreamLog.Event event, StreamLog.Audience audience) {
    try {
      processEvent(event, audience);
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
  }

  private ThreadStore.Thread visibleThreadForOwner(String ownerId, String threadId) {
    if (Strings.isBlank(ownerId)) {
      return null;
    }
    try {
      return threads.thread(ownerId, threadId).value();
    } catch (MessagingNotFoundException | MessagingRefusedException hidden) {
      return null;
    }
  }

  private boolean isSelfOrDescendantThread(
      String routineId,
      String routineThreadId,
      ThreadStore.Thread eventThread,
      String payloadParentId) {
    var candidates = new ArrayList<String>(4);
    candidates.add(eventThread.id());
    if (!Strings.isBlank(payloadParentId)) {
      candidates.add(payloadParentId);
    }
    var parentId = eventThread.parentThreadId();
    if (!Strings.isBlank(parentId)) {
      candidates.add(parentId);
      var grandparent =
          threads.findShared(parentId).map(ThreadStore.Thread::parentThreadId).orElse(null);
      if (!Strings.isBlank(grandparent)) {
        candidates.add(grandparent);
      }
    }
    if (!Strings.isBlank(routineThreadId) && candidates.contains(routineThreadId)) {
      return true;
    }
    return triggers.belongsToRoutineThread(routineId, candidates);
  }

  private static String buildSummaryPayload(
      String eventType, String channelId, String threadId, String stage) {
    var map = new LinkedHashMap<String, Object>();
    map.put("event", eventType);
    map.put("channel_id", channelId);
    map.put("thread_id", threadId);
    if (stage != null) {
      map.put("stage", stage);
    }
    return YamlUtil.dumpJson(map);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> unwrapObject(Map<String, Object> envelope) {
    if (envelope.get("object") instanceof Map<?, ?> obj) {
      return (Map<String, Object>) obj;
    }
    return Map.of();
  }

  @SuppressWarnings("unchecked")
  private static String extractStage(Map<String, Object> objectMap, Map<String, Object> envelope) {
    var direct = firstNonBlank(stringOf(objectMap.get("stage")), stringOf(envelope.get("stage")));
    if (direct != null) {
      return direct;
    }
    if (objectMap.get("task") instanceof Map<?, ?> taskMap) {
      var fromObjTask = stringOf(((Map<String, Object>) taskMap).get("stage"));
      if (fromObjTask != null) {
        return fromObjTask;
      }
    }
    if (envelope.get("task") instanceof Map<?, ?> taskMap) {
      return stringOf(((Map<String, Object>) taskMap).get("stage"));
    }
    return null;
  }

  private static Map<String, Object> parseMap(String json) {
    if (Strings.isBlank(json)) {
      return Map.of();
    }
    try {
      var parsed = YamlUtil.parseMap(json);
      return parsed == null ? Map.of() : parsed;
    } catch (RuntimeException invalid) {
      return Map.of();
    }
  }

  private static String stringOf(Object raw) {
    return raw instanceof String s && !Strings.isBlank(s) ? s.trim() : null;
  }

  private static String firstNonBlank(String... values) {
    for (var value : values) {
      if (!Strings.isBlank(value)) {
        return value.trim();
      }
    }
    return null;
  }
}
