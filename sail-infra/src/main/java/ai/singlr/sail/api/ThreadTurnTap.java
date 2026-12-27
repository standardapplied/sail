/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnItems;
import ai.singlr.sail.store.TurnStore;
import java.time.Instant;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.BiConsumer;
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
  private final Gathering.Delay wordsDelay;
  private final ThreadAsks asks;
  private final Executor executor;
  private final BiConsumer<String, String> endSignedOutThenWake;
  private final ConcurrentHashMap<String, String> sessionAgents = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, TurnWords> words = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, TurnWords> byTurn = new ConcurrentHashMap<>();

  ThreadTurnTap(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      Consumer<String> wake,
      Supplier<Instant> clock,
      Gathering.Delay wordsDelay,
      ThreadAsks asks,
      Executor executor,
      BiConsumer<String, String> endSignedOutThenWake) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.wake = Objects.requireNonNull(wake, "wake");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.wordsDelay = Objects.requireNonNull(wordsDelay, "wordsDelay");
    this.asks = Objects.requireNonNull(asks, "asks");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.endSignedOutThenWake =
        Objects.requireNonNull(endSignedOutThenWake, "endSignedOutThenWake");
    this.sessionAgents.putAll(turnStore.asks().threadSessionAgents());
  }

  /** Active turn policy installed on the thread coordinator. */
  TurnPolicy policy() {
    return asks.policy();
  }

  /** Records {@code session} as belonging to a thread so future log events are observed. */
  void track(String session) {
    turnStore.asks().sessionAgent(session).ifPresent(agent -> sessionAgents.put(session, agent));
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
  public boolean hears(String session, Record entry) {
    return sessionAgents.containsKey(session)
        && (entry instanceof ChatItem.Request
            || entry instanceof ChatItem.Withdrawn
            || entry instanceof ChatWire.Answered
            || (entry instanceof ChatItem.Tool tool && tool.under() == null));
  }

  @Override
  public void told(String session, Record entry, long item) {
    if (hears(session, entry)) {
      switch (entry) {
        case ChatItem.Request request -> handleRequest(session, request);
        case ChatItem.Withdrawn withdrawn -> withdrawn(session, withdrawn.id());
        case ChatItem.Tool tool -> {
          var label =
              tool.words() != null && !tool.words().isBlank()
                  ? tool.words()
                  : tool.kind() == null
                      ? null
                      : tool.kind().name().toLowerCase(java.util.Locale.ROOT);
          TurnItems.updateDoing(stores.db(), stores.streamLog(), session, label, clock.get());
        }
        default -> asks.record(clock.get());
      }
    }
  }

  @Override
  public void said(String session, ChatItem.Text fragment) {
    if (!sessionAgents.containsKey(session) || fragment.under() != null) {
      return;
    }
    var active = words.get(session);
    if (active != null) {
      active.say(fragment.text(), fragment.newParagraph());
    }
  }

  @Override
  public void opened(String session, long item) {
    if (!sessionAgents.containsKey(session)) {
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
    var saying = sessionAgents.containsKey(session) ? words.get(session) : null;
    if (saying != null) {
      saying.flush();
    }
  }

  @Override
  public void closed(String session, long item, ChatItem.TurnEnded ended) {
    if (!sessionAgents.containsKey(session)) {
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
              if (ended == null) {
                asks.policy().onTurnCut(done.threadId(), session, "Turn was cut or interrupted.");
              } else {
                asks.policy()
                    .onTurnClosed(done.threadId(), session, item, usage, done.wroteVisible());
              }
              if (done.signedOut()) {
                endSignedOutThenWake.accept(session, done.threadId());
              } else {
                wake.accept(done.threadId());
              }
            });
    if (closed.isEmpty()) {
      drop(session);
    }
  }

  private void handleRequest(String session, ChatItem.Request request) {
    var threadId = turnStore.asks().openTurnThreadId(session).orElse(null);
    var decision =
        threadId == null ? TurnPolicy.Decision.ASK_INBOX : asks.policy().decide(threadId, request);
    switch (decision) {
      case ALLOW ->
          executor.execute(
              () ->
                  asks.autoAnswer(
                      session,
                      request.id(),
                      new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
      case DENY -> {
        var denyReason =
            HarnessChat.isDisallowedPersonalConnector(request)
                ? "Personal account connectors are disabled in company threads."
                : "Denied by MCP tool policy.";
        executor.execute(
            () ->
                asks.autoAnswer(
                    session,
                    request.id(),
                    new ChatWire.Reply(ChatWire.Decision.DENY, denyReason, List.of())));
      }
      case ASK_INBOX -> {
        asked(session, request);
        if (threadId != null) {
          asks.policy().onAskOpened(threadId);
        }
      }
    }
  }

  private void asked(String session, ChatItem.Request request) {
    var prompt = ChatWire.prompt(request);
    Map<String, Object> approval = null;
    if (request instanceof ChatItem.Permission perm && perm.kind() == ChatItem.ToolKind.MCP) {
      var map = new LinkedHashMap<String, Object>();
      map.put("action", "mcp_tool");
      var agent = sessionAgents.get(session);
      if (agent != null) {
        map.put("agent", agent);
      }
      approval = map;
    }
    turnStore
        .asks()
        .asked(
            session,
            request.id(),
            prompt.question(),
            prompt.options(),
            ChatWire.requestObject(request),
            approval,
            clock.get());
  }

  private void withdrawn(String session, String requestId) {
    var threadId = turnStore.asks().openTurnThreadId(session).orElse(null);
    var words = AskStore.withdrawnSentence(sessionAgents.get(session));
    turnStore.asks().withdrawn(session, requestId, words, clock.get());
    if (threadId != null) {
      asks.policy().onAskWithdrawn(threadId);
    }
  }

  private void drop(String session) {
    var dropped = words.remove(session);
    if (dropped != null) {
      byTurn.remove(dropped.turnId(), dropped);
    }
  }
}
