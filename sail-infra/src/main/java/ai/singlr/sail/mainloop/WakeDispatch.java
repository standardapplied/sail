/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.store.WakeStore.ChannelState;
import ai.singlr.sail.store.WakeStore.FailureOutcome;
import ai.singlr.sail.traces.ColdTraceStore;
import java.time.Duration;
import java.util.Map;

/**
 * Proactive turn claiming, cold trace opening, and executor invocation backing {@link WakeWorker}.
 */
final class WakeDispatch {

  private final WakeStores stores;
  private final WakeExecutor executor;
  private final WakeSettlement settlement;
  private final String leaseOwner;
  private final Duration turnBusyBackoff;

  WakeDispatch(
      WakeStores stores,
      WakeExecutor executor,
      String leaseOwner,
      Duration turnBusyBackoff,
      int autoPauseThreshold) {
    this.stores = stores;
    this.executor = executor;
    this.leaseOwner = leaseOwner;
    this.turnBusyBackoff = turnBusyBackoff;
    this.settlement = new WakeSettlement(stores, leaseOwner, autoPauseThreshold);
  }

  static Map<String, Object> parsePayload(String payloadJson) {
    if (Strings.isBlank(payloadJson)) {
      return Map.of();
    }
    try {
      var parsed = YamlUtil.parseMap(payloadJson);
      return parsed == null ? Map.of() : parsed;
    } catch (RuntimeException invalid) {
      return Map.of();
    }
  }

  static String stringField(Map<String, Object> map, String key, String fallback) {
    var raw = map.get(key);
    return raw instanceof String text && !Strings.isBlank(text) ? text.trim() : fallback;
  }

  void executeClaimed(WakeStore.Wake wake, Routine routine, Map<String, Object> payload) {
    var threadOpt = stores.threads().findShared(wake.threadId());
    if (threadOpt.isEmpty()) {
      failPermanent(wake, routine, null, "Thread not found: " + wake.threadId());
      return;
    }
    var thread = threadOpt.get();
    var channelState = stores.wakes().channelState(thread.channelId());
    if (channelState != ChannelState.ACTIVE) {
      var reason =
          channelState == ChannelState.PAUSED ? "Channel agents are paused" : "Channel archived";
      stores.wakes().markSkippedPrecheck(wake.id(), leaseOwner, reason);
      return;
    }
    if (thread.turnOpen()) {
      stores
          .wakes()
          .reschedule(wake.id(), leaseOwner, turnBusyBackoff, "Thread has an active open turn");
      return;
    }
    var permanentMiss = permanentClaimBlock(thread, wake.agentId());
    if (permanentMiss != null) {
      failPermanent(wake, routine, thread, permanentMiss);
      return;
    }

    var sessionId = ensureChatSession(thread, wake.agentId());
    var claimToken = wake.id() + "#" + wake.attempt();
    var claimedOpt =
        stores.turns().claimProactive(thread.id(), wake.agentId(), sessionId, claimToken);
    if (claimedOpt.isEmpty()) {
      handleClaimMiss(wake, routine, thread);
      return;
    }

    runClaimedTurn(wake, thread, routine, claimedOpt.get(), payload);
  }

  private void runClaimedTurn(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      TurnStore.Claimed claimedTurn,
      Map<String, Object> payload) {
    ColdTraceStore.TraceRecord trace = null;
    try {
      trace = openColdTrace(wake, thread, claimedTurn, payload);
      var raw =
          executor.execute(
              new WakeExecutor.WakeContext(wake, thread, routine, claimedTurn, trace, payload));
      var outcome =
          raw != null
              ? raw
              : WakeExecutor.WakeOutcome.hardFailure("WakeExecutor returned null outcome");
      settlement.settle(wake, thread, routine, claimedTurn, trace, outcome);
    } catch (Throwable failure) {
      var msg =
          Strings.isBlank(failure.getMessage())
              ? failure.getClass().getSimpleName()
              : failure.getMessage();
      settlement.settle(
          wake, thread, routine, claimedTurn, trace, WakeExecutor.WakeOutcome.hardFailure(msg));
      if (failure instanceof Error err) {
        throw err;
      }
    }
  }

  private void handleClaimMiss(WakeStore.Wake wake, Routine routine, ThreadStore.Thread original) {
    var refreshed = stores.threads().findShared(original.id());
    if (refreshed.isEmpty()) {
      failPermanent(wake, routine, original, "Thread not found: " + original.id());
      return;
    }
    var current = refreshed.get();
    var channelState = stores.wakes().channelState(current.channelId());
    if (channelState != ChannelState.ACTIVE) {
      var reason =
          channelState == ChannelState.PAUSED ? "Channel agents are paused" : "Channel archived";
      stores.wakes().markSkippedPrecheck(wake.id(), leaseOwner, reason);
      return;
    }
    var permanentMiss = permanentClaimBlock(current, wake.agentId());
    if (permanentMiss != null) {
      failPermanent(wake, routine, current, permanentMiss);
      return;
    }
    stores.wakes().reschedule(wake.id(), leaseOwner, turnBusyBackoff, "Concurrent turn collision");
  }

  private String permanentClaimBlock(ThreadStore.Thread thread, String agentId) {
    if (!thread.agents().contains(agentId)) {
      return "Agent '" + agentId + "' is not attached to thread " + thread.id();
    }
    if (!stores.wakes().ownerActsInThread(thread.id())) {
      return "Thread owner no longer acts in thread " + thread.id();
    }
    return null;
  }

  private void failPermanent(
      WakeStore.Wake wake, Routine routine, ThreadStore.Thread thread, String reason) {
    var fail = stores.wakes().markFailed(wake.id(), leaseOwner, reason, false);
    if (fail.outcome() == FailureOutcome.DEAD_LETTER && thread != null) {
      settlement.recordRoutineHardFailure(routine, thread, reason);
    }
  }

  private String ensureChatSession(ThreadStore.Thread thread, String agentId) {
    var existing = ChatStore.ThreadSessions.openFor(stores.chats(), thread.id(), agentId);
    if (existing.isPresent()) {
      return existing.get().id();
    }
    var sessionId = "wake-" + Ids.newId();
    var project = thread.computer() != null ? thread.computer().project() : "default";
    var workspace = thread.computer() != null ? thread.computer().workspace() : "main";
    stores
        .chats()
        .open(
            new ChatStore.Chat(
                sessionId,
                thread.ownerId(),
                project,
                workspace,
                agentId,
                "default",
                false,
                null,
                false,
                false,
                0L,
                stores.clock().instant(),
                null,
                thread.id()));
    return sessionId;
  }

  private ColdTraceStore.TraceRecord openColdTrace(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      TurnStore.Claimed claimedTurn,
      Map<String, Object> payload) {
    if (stores.traces() == null) {
      return null;
    }
    var meta = stores.catalog().metadata();
    var restricted = thread.visibility() == ThreadStore.Visibility.RESTRICTED;
    var cloaked = ThreadStore.effectiveCloak(meta.cloakDefault(), thread.cloakOverride());
    var runtimeKind = stringField(payload, "runtime_kind", "harness");
    var model = stringField(payload, "model", wake.agentId());
    return stores
        .traces()
        .openRun(
            new ColdTraceStore.OpenRun(
                Ids.newId().toString(),
                claimedTurn.turnId(),
                meta.id(),
                thread.id(),
                wake.agentId(),
                runtimeKind,
                model,
                cloaked,
                meta.rlOptIn(),
                restricted));
  }
}
