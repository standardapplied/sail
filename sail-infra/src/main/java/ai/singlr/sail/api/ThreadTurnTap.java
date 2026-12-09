/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Instant;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * {@link ChatLog.Tap} bridging thread conversations into {@link TurnStore} and live {@link
 * TurnWords} frames. Tracks the set of chat session ids that belong to threads so per-person chats
 * return immediately without touching the database, and never takes a {@link ThreadTurns} lock or
 * calls back into {@link ChatHost}.
 */
final class ThreadTurnTap implements ChatLog.Tap {

  private final MessagingRouter.Stores stores;
  private final TurnStore turnStore;
  private final Consumer<String> wake;
  private final Supplier<Instant> clock;
  private final RoomWakeReactor.Delay wordsDelay;
  private final Set<String> sessions = ConcurrentHashMap.newKeySet();
  private final ConcurrentHashMap<String, TurnWords> words = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, TurnWords> byTurn = new ConcurrentHashMap<>();

  ThreadTurnTap(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      Consumer<String> wake,
      Supplier<Instant> clock,
      RoomWakeReactor.Delay wordsDelay) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.wake = Objects.requireNonNull(wake, "wake");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.wordsDelay = Objects.requireNonNull(wordsDelay, "wordsDelay");
    this.sessions.addAll(turnStore.threadSessions());
  }

  /** Records {@code session} as belonging to a thread so future log events are observed. */
  void track(String session) {
    sessions.add(session);
  }

  /** Drops any live words tracker held for {@code turnId} (used when abandoning an orphan). */
  void dropTurn(String turnId) {
    var removed = byTurn.remove(turnId);
    if (removed != null) {
      words.values().removeIf(held -> held == removed);
    }
  }

  /** Live words and next index for {@code thread}'s open turn, when this server holds them. */
  Map<String, Object> turnOf(ThreadStore.Thread thread) {
    if (!thread.turnOpen()) {
      return Map.of();
    }
    var held = byTurn.get(thread.id() + "." + thread.turn());
    if (held == null) {
      return Map.of();
    }
    var soFar = held.soFar();
    var extra = new LinkedHashMap<String, Object>();
    extra.put("words", soFar.words());
    extra.put("next_index", soFar.nextIndex());
    return Collections.unmodifiableMap(extra);
  }

  @Override
  public void said(String session, ChatItem.Text fragment) {
    if (!sessions.contains(session) || fragment.under() != null) {
      return;
    }
    var active = words.get(session);
    if (active != null) {
      active.say(fragment.text(), fragment.newParagraph());
    }
  }

  @Override
  public void opened(String session, long item) {
    if (!sessions.contains(session)) {
      return;
    }
    turnStore
        .opened(session, item, clock.get())
        .ifPresent(
            open -> {
              var active =
                  words.computeIfAbsent(
                      session,
                      ignored ->
                          new TurnWords(
                              stores.streamLog(),
                              stores.hub(),
                              clock,
                              wordsDelay,
                              open.threadId(),
                              open.agent(),
                              open.turnId()));
              byTurn.put(active.turnId(), active);
            });
  }

  @Override
  public void ending(String session) {
    var saying = sessions.contains(session) ? words.get(session) : null;
    if (saying != null) {
      saying.flush();
    }
  }

  @Override
  public void closed(String session, long item, ChatItem.TurnEnded ended) {
    if (!sessions.contains(session)) {
      return;
    }
    var usage =
        ended == null
            ? null
            : new TurnStore.Usage(
                ended.tokensIn(), ended.tokensOut(), ended.costUsd(), ended.durationMs());
    var closed =
        turnStore.closed(
            session,
            item,
            usage,
            clock.get(),
            done -> {
              drop(session);
              wake.accept(done.threadId());
            });
    if (closed.isEmpty()) {
      drop(session);
    }
  }

  private void drop(String session) {
    var dropped = words.remove(session);
    if (dropped != null) {
      byTurn.remove(dropped.turnId(), dropped);
    }
  }
}
