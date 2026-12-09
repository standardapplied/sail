/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChatStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;

/**
 * The logs of the chats a host holds, and who is told of what they log: the readers that wait for a
 * chat's next item, woken by each entry, and one {@link ChatLog.Tap}, which hears every log made
 * once it is set.
 */
final class ChatLogs {

  private final ChatStore store;
  private final ChatTiming timing;
  private final Map<String, AtomicLong> arrivals = new ConcurrentHashMap<>();
  private volatile ChatLog.Tap tap = ChatLog.Tap.NONE;

  /** The logs of the chats {@code store} holds, on {@code timing}. */
  ChatLogs(ChatStore store, ChatTiming timing) {
    this.store = Objects.requireNonNull(store, "store");
    this.timing = Objects.requireNonNull(timing, "timing");
  }

  /** Has every log made from now on tell {@code tap}. */
  void setTap(ChatLog.Tap tap) {
    this.tap = Objects.requireNonNull(tap, "tap");
  }

  /** Chat {@code session}'s log, whose entries wake its readers and are told to the tap. */
  ChatLog of(String session) {
    return new ChatLog(store, session, timing, () -> arrived(session), tap);
  }

  /**
   * The items of chat {@code session} after {@code after}: at once when there are any, else once
   * one is logged or {@link ChatTiming#poll} passes, whichever is first; at most {@link
   * ChatHost#PAGE} of them and, past the first, {@link ChatHost#PAGE_CHARS}. It says the chat ended
   * only once its process is known gone, with the last of its items.
   */
  ChatHost.Read read(String session, long after) {
    var deadline = timing.clock().get().plus(timing.poll());
    var arrived = arrivals(session);
    while (true) {
      var seen = arrived.get();
      var ended = store.find(session).map(chat -> chat.ended() && !chat.launched()).orElse(true);
      var items = store.after(session, after, ChatHost.PAGE);
      var page = ChatLog.page(items);
      var now = timing.clock().get();
      if (!page.isEmpty() || ended || !now.isBefore(deadline)) {
        return new ChatHost.Read(
            page.stream().map(ChatLog::wire).toList(),
            ended && page.size() == items.size() && items.size() < ChatHost.PAGE);
      }
      try {
        awaitArrival(arrived, seen, Duration.between(now, deadline));
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        return new ChatHost.Read(List.of(), false);
      }
    }
  }

  /**
   * Waits up to {@code within} for an entry of the chat {@code arrived} counts, unless one arrived
   * since it counted {@code seen}. The log is read outside this wait, so a write that wakes it
   * never waits on a reader.
   */
  private void awaitArrival(AtomicLong arrived, long seen, Duration within)
      throws InterruptedException {
    synchronized (arrived) {
      if (arrived.get() == seen) {
        timing.patience().await(arrived, within);
      }
    }
  }

  /** Something of chat {@code session} changed that a reader waiting on it is to see. */
  void arrived(String session) {
    var arrived = arrivals(session);
    synchronized (arrived) {
      arrived.incrementAndGet();
      arrived.notifyAll();
    }
  }

  private AtomicLong arrivals(String session) {
    return arrivals.computeIfAbsent(session, id -> new AtomicLong());
  }
}
