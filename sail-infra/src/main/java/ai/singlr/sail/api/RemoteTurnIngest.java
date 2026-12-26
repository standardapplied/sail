/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerRpc;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.RunnerStore;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BiConsumer;

/**
 * Ingests {@code turn.event} messages streamed from connected remote runners into the control
 * plane's {@link ChatLogs} and {@link ChatLog.Tap} pipeline (driving live {@link TurnWords}, {@link
 * ai.singlr.sail.store.AskStore} approvals, {@link ai.singlr.sail.store.TurnStore} settling, and
 * {@link ai.singlr.sail.store.AgentAuthStore} sign-out tracking).
 *
 * <p>Strictly enforces runner-to-thread ownership: an event from {@code runnerId} is accepted only
 * when {@code runnerId} currently owns the chat's thread in {@link RunnerStore}. Deduplicates
 * replayed items by per-session remote sequence number and reconciles missed items on reconnect via
 * {@code turn.items}.
 */
final class RemoteTurnIngest {

  private static final Duration RECONCILE_TIMEOUT = Duration.ofSeconds(10);

  private final ChatStore chatStore;
  private final ChatLogs chatLogs;
  private final RunnerStore runners;
  private final RunnerRegistry registry;
  private final BiConsumer<String, String> onTurnFinished;
  private final ConcurrentHashMap<String, ChatLog> logsBySession = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Long> lastRemoteSeq = new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, Object> sessionLocks = new ConcurrentHashMap<>();
  private final java.util.Set<String> activeReconciles = ConcurrentHashMap.newKeySet();

  RemoteTurnIngest(
      ChatStore chatStore,
      ChatLogs chatLogs,
      RunnerStore runners,
      RunnerRegistry registry,
      BiConsumer<String, String> onTurnFinished) {
    this.chatStore = Objects.requireNonNull(chatStore, "chatStore");
    this.chatLogs = Objects.requireNonNull(chatLogs, "chatLogs");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.registry = Objects.requireNonNull(registry, "registry");
    this.onTurnFinished = onTurnFinished == null ? (runnerId, threadId) -> {} : onTurnFinished;
  }

  /** Accepts one inbound {@code turn.event} frame from {@code runnerId}. */
  @SuppressWarnings("unchecked")
  void onTurnEvent(String runnerId, Map<String, Object> payload) {
    if (runnerId == null || payload == null) {
      return;
    }
    var session = payload.get("session") instanceof String s && !s.isBlank() ? s : null;
    if (session == null) {
      return;
    }
    var remoteSeq = payload.get("seq") instanceof Number n ? n.longValue() : 0L;
    var item = payload.get("item") instanceof Map<?, ?> map ? (Map<String, Object>) map : null;
    if (item == null) {
      return;
    }
    ingestItem(runnerId, session, remoteSeq, item);
  }

  /**
   * Reconciles any missed remote turn items after {@code runnerId} reconnects by querying {@code
   * turn.items} for each currently open remote chat session owned by {@code runnerId}.
   */
  @SuppressWarnings("unchecked")
  void reconcile(String runnerId) {
    if (runnerId == null || !registry.isOnline(runnerId) || !activeReconciles.add(runnerId)) {
      return;
    }
    try {
      for (var sessionId : List.copyOf(logsBySession.keySet())) {
        var chat = chatStore.find(sessionId).orElse(null);
        if (chat == null || chat.ended() || chat.thread() == null) {
          forgetSession(sessionId);
          continue;
        }
        if (!runners.runnerOfThread(chat.thread()).filter(runnerId::equals).isPresent()) {
          continue;
        }
        var after = lastRemoteSeq.getOrDefault(sessionId, 0L);
        try {
          var page =
              RunnerRpc.invoke(
                  registry,
                  runnerId,
                  "turn.items",
                  Map.of(
                      "session",
                      sessionId,
                      "thread_id",
                      chat.thread(),
                      "after",
                      after,
                      "limit",
                      500),
                  RECONCILE_TIMEOUT);
          if (page.get("items") instanceof List<?> rawItems) {
            for (var raw : rawItems) {
              if (raw instanceof Map<?, ?> map) {
                var item = (Map<String, Object>) map;
                var seq = item.get("seq") instanceof Number n ? n.longValue() : 0L;
                ingestItem(runnerId, sessionId, seq, item);
              }
            }
          }
        } catch (Exception ignored) {
          var unused = ignored;
        }
      }
    } finally {
      activeReconciles.remove(runnerId);
    }
  }

  /** Resolves the owner's stored default login environment for {@code harnessName}, if any. */
  static Map<String, String> resolveLoginEnv(
      LoginStore logins, String ownerId, String harnessName) {
    if (logins == null || ownerId == null) {
      return Map.of();
    }
    var harness = Harnesses.of(harnessName);
    var login = logins.defaultFor(ownerId, harness);
    if (login.isEmpty()) {
      return Map.of();
    }
    var out = new LinkedHashMap<String, String>();
    out.putAll(login.get().kind().fixed());
    out.put(login.get().kind().variable(), login.get().value());
    return out;
  }

  void forgetSession(String sessionId) {
    if (sessionId == null) {
      return;
    }
    logsBySession.remove(sessionId);
    lastRemoteSeq.remove(sessionId);
    sessionLocks.remove(sessionId);
  }

  private void ingestItem(
      String runnerId, String session, long remoteSeq, Map<String, Object> item) {
    var chat = chatStore.find(session).orElse(null);
    if (chat == null || chat.thread() == null) {
      return;
    }
    if (!runners.runnerOfThread(chat.thread()).filter(runnerId::equals).isPresent()) {
      return;
    }
    var lock = sessionLocks.computeIfAbsent(session, ignored -> new Object());
    var turnCompleted = false;
    synchronized (lock) {
      var prev = lastRemoteSeq.getOrDefault(session, 0L);
      if (remoteSeq > 0 && remoteSeq <= prev) {
        return;
      }
      var parsed = RemoteChatItemParser.parse(item);
      if (parsed == null) {
        if (remoteSeq > prev) {
          lastRemoteSeq.put(session, remoteSeq);
        }
        return;
      }
      var log = logsBySession.computeIfAbsent(session, chatLogs::of);
      if (parsed instanceof ChatWire.Message msg) {
        if (msg.clientId() != null
            && chatStore.byClientId(session, ChatLog.MESSAGE, msg.clientId()).isPresent()) {
          if (remoteSeq > prev) {
            lastRemoteSeq.put(session, remoteSeq);
          }
          return;
        }
        var localSeq = log.opens(msg);
        log.handed(localSeq);
      } else if (parsed instanceof ChatItem.TurnEnded ended) {
        log.turnEnded(ended);
        turnCompleted = true;
      } else if (parsed instanceof ChatItem.Interrupted) {
        log.cut(null);
        turnCompleted = true;
      } else if (parsed instanceof ChatWire.Answered answered) {
        if (log.about(answered.request()).stream().noneMatch(ChatLog::answers)) {
          log.log(answered);
        }
      } else {
        log.log(parsed);
      }
      if (remoteSeq > prev) {
        lastRemoteSeq.put(session, remoteSeq);
      }
    }
    if (turnCompleted) {
      onTurnFinished.accept(runnerId, chat.thread());
    }
  }
}
