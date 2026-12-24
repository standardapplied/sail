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
import java.util.function.Function;
import java.util.function.ToLongFunction;

/**
 * Asynchronous APNs push notification dispatcher subscribed to {@link
 * ai.singlr.sail.api.StreamHub#setOnAppended}. Never blocks SQLite commits: every event is
 * offloaded onto a bounded virtual-thread worker pool, checks active-viewer suppression against
 * focused SSE streams, deduplicates terminal attention transitions via {@link TerminalPushTracker},
 * sends silent background withdrawals when items clear or computers/threads end, and removes
 * invalid tokens on APNs {@code 410} / {@code 400 BadDeviceToken}.
 */
public final class PushNotificationDispatcher implements AutoCloseable {

  /** Snapshot of one owned live terminal session used for terminal attention push dispatch. */
  public record TerminalSnapshot(
      String threadTitle,
      String sessionName,
      String sessionTitle,
      int attached,
      PtyMessage.Attention attention) {}

  /**
   * Reads live, non-sign-in terminal sessions owned by {@code personId} in {@code threadId}.
   * Returns {@code Optional.of(List.of())} when the computer is stopped/gone or has no sessions, or
   * {@link Optional#empty()} when the host or runner is transiently unreachable so the dispatcher
   * skips pruning and withdrawal rather than wiping dedup state on transient errors.
   */
  @FunctionalInterface
  public interface TerminalSessionReader {
    Optional<List<TerminalSnapshot>> sessionsFor(String personId, String threadId);
  }

  private static final int MAX_CONCURRENCY = 16;
  private static final int QUEUE_CAPACITY = 1024;

  private final DeviceStore devices;
  private final InboxStore inbox;
  private final PushSender sender;
  private final BiPredicate<String, String> isViewingThread;
  private final ToLongFunction<String> terminalAttentionCount;
  private final Function<String, Optional<String>> threadOwner;
  private final TerminalPushTracker terminalTracker;
  private final Executor executor;
  private final boolean ownsExecutor;
  private final AtomicLong dropped = new AtomicLong();

  public PushNotificationDispatcher(
      DeviceStore devices,
      InboxStore inbox,
      PushSender sender,
      BiPredicate<String, String> isViewingThread,
      TerminalSessionReader terminalReader) {
    this(
        devices,
        inbox,
        sender,
        isViewingThread,
        terminalReader,
        personId -> 0L,
        tid -> Optional.empty(),
        null);
  }

  public PushNotificationDispatcher(
      DeviceStore devices,
      InboxStore inbox,
      PushSender sender,
      BiPredicate<String, String> isViewingThread,
      TerminalSessionReader terminalReader,
      ToLongFunction<String> terminalAttentionCount,
      Function<String, Optional<String>> threadOwner) {
    this(
        devices,
        inbox,
        sender,
        isViewingThread,
        terminalReader,
        terminalAttentionCount,
        threadOwner,
        null);
  }

  PushNotificationDispatcher(
      DeviceStore devices,
      InboxStore inbox,
      PushSender sender,
      BiPredicate<String, String> isViewingThread,
      TerminalSessionReader terminalReader,
      Executor executor) {
    this(
        devices,
        inbox,
        sender,
        isViewingThread,
        terminalReader,
        personId -> 0L,
        tid -> Optional.empty(),
        executor);
  }

  PushNotificationDispatcher(
      DeviceStore devices,
      InboxStore inbox,
      PushSender sender,
      BiPredicate<String, String> isViewingThread,
      TerminalSessionReader terminalReader,
      ToLongFunction<String> terminalAttentionCount,
      Function<String, Optional<String>> threadOwner,
      Executor executor) {
    this.devices = Objects.requireNonNull(devices, "devices");
    this.inbox = Objects.requireNonNull(inbox, "inbox");
    this.sender = Objects.requireNonNull(sender, "sender");
    this.isViewingThread = Objects.requireNonNull(isViewingThread, "isViewingThread");
    this.terminalAttentionCount =
        Objects.requireNonNull(terminalAttentionCount, "terminalAttentionCount");
    this.threadOwner = Objects.requireNonNull(threadOwner, "threadOwner");
    this.terminalTracker =
        new TerminalPushTracker(isViewingThread, terminalReader, this::unifiedBadge, this::deliver);
    this.ownsExecutor = executor == null;
    this.executor = ownsExecutor ? defaultExecutor(this.dropped) : executor;
  }

  /** Fast non-blocking callback hooked into {@code StreamHub.setOnAppended}. */
  public void onStreamEvent(StreamLog.Event event, StreamLog.Audience audience) {
    if (event == null || audience == null || event.silent()) {
      return;
    }
    var type = event.type();
    if (type == StreamLog.EventType.COMPUTER_CHANGED && Strings.isNotBlank(event.threadId())) {
      executor.execute(() -> handleComputerChangedSafely(event));
      return;
    }
    if (Strings.isBlank(audience.personId())) {
      return;
    }
    if (type != StreamLog.EventType.INBOX_ADDED
        && type != StreamLog.EventType.INBOX_CHANGED
        && type != StreamLog.EventType.INBOX_REMOVED
        && type != StreamLog.EventType.TERMINAL_SESSIONS_CHANGED
        && type != StreamLog.EventType.THREAD_REMOVED
        && type != StreamLog.EventType.CHANNEL_REMOVED) {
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
        case INBOX_REMOVED -> handleInboxRemoved(personId, event, obj, targetDevices);
        case TERMINAL_SESSIONS_CHANGED -> {
          var threadId =
              Strings.isNotBlank(str(obj, "thread_id")) ? str(obj, "thread_id") : event.threadId();
          if (Strings.isNotBlank(threadId)) {
            terminalTracker.reconcileThread(personId, threadId, targetDevices);
          }
        }
        case THREAD_REMOVED -> {
          if (Strings.isNotBlank(event.threadId())) {
            terminalTracker.withdrawThread(personId, event.threadId(), targetDevices);
          }
        }
        case CHANNEL_REMOVED -> terminalTracker.reconcileTrackedForPerson(personId, targetDevices);
        default -> {}
      }
    } catch (RuntimeException e) {
      System.err.println("  [push] dispatch error: " + e.getMessage());
    }
  }

  private void handleComputerChangedSafely(StreamLog.Event event) {
    try {
      var obj = extractObject(event.payload());
      if ("running".equals(str(obj, "state"))) {
        return;
      }
      var ownerId = threadOwner.apply(event.threadId()).orElse(null);
      if (Strings.isBlank(ownerId)) {
        return;
      }
      var targetDevices = devices.listForPerson(ownerId);
      if (!targetDevices.isEmpty()) {
        terminalTracker.withdrawThread(ownerId, event.threadId(), targetDevices);
      }
    } catch (RuntimeException e) {
      System.err.println("  [push] computer-changed withdraw error: " + e.getMessage());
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
    deliver(targetDevices, buildInboxAlert(personId, obj, kind, threadId));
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
        deliver(targetDevices, buildInboxAlert(personId, obj, kind, threadId));
      }
      return;
    }
    deliver(
        targetDevices,
        PushPayloads.withdraw(
            PushPayloads.inboxCollapseId(id), threadId, id, null, unifiedBadge(personId)));
  }

  private void handleInboxRemoved(
      String personId,
      StreamLog.Event event,
      Map<String, Object> obj,
      List<DeviceStore.Device> targetDevices) {
    var id = str(obj, "id");
    if (Strings.isBlank(id)) {
      return;
    }
    deliver(
        targetDevices,
        PushPayloads.withdraw(
            PushPayloads.inboxCollapseId(id), event.threadId(), id, null, unifiedBadge(personId)));
  }

  private long unifiedBadge(String personId) {
    return Math.max(0L, inbox.needsYouCount(personId))
        + Math.max(0L, terminalAttentionCount.applyAsLong(personId));
  }

  private PushSender.Message buildInboxAlert(
      String personId, Map<String, Object> obj, InboxItem.Kind kind, String threadId) {
    return PushPayloads.inboxAlert(
        str(obj, "id"),
        kind,
        threadId,
        str(obj, "channel_id"),
        str(obj, "thread_title"),
        str(obj, "text"),
        str(obj, "message"),
        stringList(obj.get("options")),
        unifiedBadge(personId));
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

  @SuppressWarnings("unchecked")
  private static Map<String, Object> extractObject(String payload) {
    if (Strings.isBlank(payload)) {
      return Map.of();
    }
    var envelope = YamlUtil.parseMap(payload);
    return envelope.get("object") instanceof Map<?, ?> map ? (Map<String, Object>) map : Map.of();
  }

  private static String str(Map<String, Object> map, String key) {
    return map.get(key) instanceof String s ? s : null;
  }

  private static List<String> stringList(Object raw) {
    if (!(raw instanceof List<?> list)) {
      return List.of();
    }
    return list.stream().filter(String.class::isInstance).map(String.class::cast).toList();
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
