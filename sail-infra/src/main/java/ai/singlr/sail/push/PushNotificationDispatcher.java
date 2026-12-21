/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.DeviceStore;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.StreamLog;
import java.util.HashSet;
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
import java.util.function.BiPredicate;

/**
 * Asynchronous APNs push notification dispatcher subscribed to {@link StreamLog} commits via {@code
 * StreamHub.setOnAppended}. Never blocks SQLite commits: every event is offloaded onto a bounded
 * parallel virtual-thread pool ({@value #MAX_CONCURRENCY} concurrent dispatches, queue capacity
 * {@value #QUEUE_CAPACITY}), suppressed when the person is actively viewing the thread, collapsed
 * by item/session ID, withdrawn silently when resolved elsewhere, and automatically drops APNs
 * tokens reported as gone.
 */
public final class PushNotificationDispatcher implements AutoCloseable {

  /** Snapshot of one live terminal session inspected on {@code terminal.sessions.changed}. */
  public record TerminalSnapshot(
      String threadTitle,
      String sessionName,
      String sessionTitle,
      int attached,
      PtyMessage.Attention attention) {}

  /**
   * Reads live terminal sessions for a thread belonging to {@code personId}. Returns {@link
   * Optional#empty()} when the host or runner is transiently unreachable so the dispatcher skips
   * pruning and withdrawal rather than wiping dedup state on transient errors.
   */
  @FunctionalInterface
  public interface TerminalSessionReader {
    Optional<List<TerminalSnapshot>> sessionsFor(String personId, String threadId);
  }

  private static final int MAX_CONCURRENCY = 16;
  private static final int QUEUE_CAPACITY = 1024;
  private static final int MAX_TRACKED_TERMINALS = 4096;
  private static final int TERMINAL_LOCK_STRIPES = 64;

  private final DeviceStore devices;
  private final InboxStore inbox;
  private final PushSender sender;
  private final BiPredicate<String, String> isViewingThread;
  private final TerminalSessionReader terminalReader;
  private final Executor executor;
  private final AtomicLong dropped = new AtomicLong();
  private final Object[] terminalLocks = createLockStripes();
  private final Object trackedLock = new Object();
  private final Map<String, String> pushedTerminalAttention =
      new LinkedHashMap<>(64, 0.75f, false) {
        @Override
        protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
          return size() > MAX_TRACKED_TERMINALS;
        }
      };

  public PushNotificationDispatcher(
      DeviceStore devices,
      InboxStore inbox,
      PushSender sender,
      BiPredicate<String, String> isViewingThread,
      TerminalSessionReader terminalReader) {
    this(devices, inbox, sender, isViewingThread, terminalReader, null);
  }

  PushNotificationDispatcher(
      DeviceStore devices,
      InboxStore inbox,
      PushSender sender,
      BiPredicate<String, String> isViewingThread,
      TerminalSessionReader terminalReader,
      Executor executor) {
    this.devices = Objects.requireNonNull(devices, "devices");
    this.inbox = Objects.requireNonNull(inbox, "inbox");
    this.sender = Objects.requireNonNull(sender, "sender");
    this.isViewingThread = Objects.requireNonNull(isViewingThread, "isViewingThread");
    this.terminalReader = Objects.requireNonNull(terminalReader, "terminalReader");
    this.executor = executor != null ? executor : defaultExecutor(this.dropped);
  }

  /** Fast non-blocking callback hooked into {@code StreamHub.setOnAppended}. */
  public void onStreamEvent(StreamLog.Event event, StreamLog.Audience audience) {
    if (event == null || audience == null || Strings.isBlank(audience.personId())) {
      return;
    }
    var type = event.type();
    if (type != StreamLog.EventType.INBOX_ADDED
        && type != StreamLog.EventType.INBOX_CHANGED
        && type != StreamLog.EventType.INBOX_REMOVED
        && type != StreamLog.EventType.TERMINAL_SESSIONS_CHANGED) {
      return;
    }
    executor.execute(() -> handleEventSafely(event, audience.personId()));
  }

  /** Whether any person has registered a push device (gates background terminal relay polling). */
  public boolean hasRegisteredDevices() {
    try {
      return devices.hasAnyDevices();
    } catch (RuntimeException ignored) {
      return false;
    }
  }

  /** Total push dispatch events dropped due to queue saturation. */
  public long droppedCount() {
    return dropped.get();
  }

  void handleEventSafely(StreamLog.Event event, String personId) {
    try {
      var targetDevices = devices.listForPerson(personId);
      if (targetDevices.isEmpty()) {
        return;
      }
      var obj = extractObject(event.payload());
      switch (event.type()) {
        case INBOX_ADDED -> handleInboxAdded(personId, obj, targetDevices);
        case INBOX_CHANGED -> handleInboxChanged(personId, obj, targetDevices);
        case INBOX_REMOVED -> handleInboxRemoved(event, obj, targetDevices);
        case TERMINAL_SESSIONS_CHANGED ->
            handleTerminalChanged(personId, event, obj, targetDevices);
        default -> {}
      }
    } catch (RuntimeException e) {
      System.err.println("  [push] dispatch error: " + e.getMessage());
    }
  }

  private void handleInboxAdded(
      String personId, Map<String, Object> obj, List<DeviceStore.Device> targetDevices) {
    var kind = InboxItem.Kind.of(str(obj, "kind")).orElse(null);
    if (kind == null || !kind.needsYou() || !"open".equals(str(obj, "state"))) {
      return;
    }
    var threadId = str(obj, "thread_id");
    if (Strings.isBlank(threadId) || isViewingThread.test(personId, threadId)) {
      return;
    }
    deliver(targetDevices, buildInboxAlert(obj, kind, threadId));
  }

  private void handleInboxChanged(
      String personId, Map<String, Object> obj, List<DeviceStore.Device> targetDevices) {
    var id = str(obj, "id");
    var threadId = str(obj, "thread_id");
    var state = str(obj, "state");
    var kind = InboxItem.Kind.of(str(obj, "kind")).orElse(null);
    if (Strings.isBlank(id) || kind == null || !kind.needsYou()) {
      return;
    }
    if ("open".equals(state)) {
      if (Strings.isNotBlank(threadId) && !isViewingThread.test(personId, threadId)) {
        deliver(targetDevices, buildInboxAlert(obj, kind, threadId));
      }
      return;
    }
    deliver(
        targetDevices,
        PushPayloads.withdraw(
            PushPayloads.inboxCollapseId(id), threadId, id, null, longVal(obj, "inbox_needs_you")));
  }

  private void handleInboxRemoved(
      StreamLog.Event event, Map<String, Object> obj, List<DeviceStore.Device> targetDevices) {
    var id = str(obj, "id");
    if (Strings.isBlank(id)) {
      return;
    }
    deliver(
        targetDevices,
        PushPayloads.withdraw(
            PushPayloads.inboxCollapseId(id),
            event.threadId(),
            id,
            null,
            longVal(obj, "inbox_needs_you")));
  }

  private void handleTerminalChanged(
      String personId,
      StreamLog.Event event,
      Map<String, Object> obj,
      List<DeviceStore.Device> targetDevices) {
    var threadId = str(obj, "thread_id");
    if (Strings.isBlank(threadId)) {
      threadId = event.threadId();
    }
    if (Strings.isBlank(threadId)) {
      return;
    }
    var lock =
        terminalLocks[
            Math.floorMod((personId + "\0" + threadId).hashCode(), TERMINAL_LOCK_STRIPES)];
    synchronized (lock) {
      var maybeSessions = terminalReader.sessionsFor(personId, threadId);
      if (maybeSessions.isEmpty()) {
        return;
      }
      reconcileTerminalAttention(personId, threadId, maybeSessions.get(), targetDevices);
    }
  }

  private void reconcileTerminalAttention(
      String personId,
      String threadId,
      List<TerminalSnapshot> sessions,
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
      if (signature.equals(previous)) {
        continue;
      }
      if (isViewingThread.test(personId, threadId)) {
        continue;
      }
      synchronized (trackedLock) {
        pushedTerminalAttention.put(key, signature);
      }
      if (badge < 0L) {
        badge = inbox.needsYouCount(personId);
      }
      deliver(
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
        badge = inbox.needsYouCount(personId);
      }
      deliver(
          targetDevices,
          PushPayloads.withdraw(
              PushPayloads.terminalCollapseId(threadId, sessionName),
              threadId,
              null,
              sessionName,
              badge));
    }
  }

  private PushSender.Message buildInboxAlert(
      Map<String, Object> obj, InboxItem.Kind kind, String threadId) {
    return PushPayloads.inboxAlert(
        str(obj, "id"),
        kind,
        threadId,
        str(obj, "channel_id"),
        str(obj, "thread_title"),
        str(obj, "text"),
        str(obj, "message"),
        stringList(obj.get("options")),
        longVal(obj, "inbox_needs_you"));
  }

  private void deliver(List<DeviceStore.Device> targetDevices, PushSender.Message message) {
    for (var device : targetDevices) {
      if (sender.send(device, message) == PushSender.Outcome.INVALID_TOKEN) {
        devices.deleteByToken(device.token());
      }
    }
  }

  private static ExecutorService defaultExecutor(AtomicLong dropped) {
    var pool =
        new ThreadPoolExecutor(
            MAX_CONCURRENCY,
            MAX_CONCURRENCY,
            30L,
            TimeUnit.SECONDS,
            new ArrayBlockingQueue<>(QUEUE_CAPACITY),
            Thread.ofVirtual().name("sail-push-", 0).factory(),
            (runnable, exec) -> {
              var count = dropped.incrementAndGet();
              if (count == 1L || count % 50L == 0L) {
                System.err.println(
                    "  [push] dispatch queue saturated (" + count + " event(s) dropped).");
              }
            });
    pool.allowCoreThreadTimeOut(true);
    return pool;
  }

  private static Object[] createLockStripes() {
    var stripes = new Object[TERMINAL_LOCK_STRIPES];
    for (var i = 0; i < stripes.length; i++) {
      stripes[i] = new Object();
    }
    return stripes;
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> extractObject(String payload) {
    if (Strings.isBlank(payload)) {
      return Map.of();
    }
    var envelope = YamlUtil.parseMap(payload);
    return envelope.get("object") instanceof Map<?, ?> map ? (Map<String, Object>) map : Map.of();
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

  private static String str(Map<String, Object> map, String key) {
    return map.get(key) instanceof String s ? s : null;
  }

  private static long longVal(Map<String, Object> map, String key) {
    return map.get(key) instanceof Number n ? n.longValue() : 0L;
  }

  private static List<String> stringList(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return List.of();
    }
    return list.stream().filter(String.class::isInstance).map(String.class::cast).toList();
  }

  @Override
  public void close() {
    if (executor instanceof ExecutorService service) {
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
