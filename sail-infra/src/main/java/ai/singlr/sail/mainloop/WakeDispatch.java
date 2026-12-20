/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.store.WakeStore.ChannelState;
import ai.singlr.sail.store.WakeStore.FailureOutcome;
import ai.singlr.sail.traces.ColdTraceStore;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Proactive turn claiming, cold trace opening, and executor invocation backing {@link WakeWorker}.
 */
final class WakeDispatch {

  private final WakeStores stores;
  private final WakeExecutor executor;
  private final SessionPreparer sessionPreparer;
  private final WakeSettlement settlement;
  private final Duration turnBusyBackoff;

  WakeDispatch(
      WakeStores stores,
      WakeExecutor executor,
      SessionPreparer sessionPreparer,
      Duration turnBusyBackoff,
      int autoPauseThreshold) {
    this.stores = stores;
    this.executor = executor;
    this.sessionPreparer = sessionPreparer;
    this.turnBusyBackoff = turnBusyBackoff;
    this.settlement = new WakeSettlement(stores, autoPauseThreshold);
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

  void executeClaimed(
      WakeStore.Wake wake, Routine routine, Map<String, Object> payload, String workerLeaseOwner) {
    var runId = stringField(payload, "run_id", null);
    var threadOpt = stores.threads().findShared(wake.threadId());
    if (threadOpt.isEmpty()) {
      failPermanent(
          wake, routine, null, runId, workerLeaseOwner, "Thread not found: " + wake.threadId());
      return;
    }
    var thread = threadOpt.get();
    var channelState = channelStateForWake(thread, routine);
    if (channelState != ChannelState.ACTIVE) {
      var reason =
          channelState == ChannelState.PAUSED ? "Channel agents are paused" : "Channel archived";
      if (stores.wakes().markSkippedPrecheck(wake.id(), workerLeaseOwner, reason)
          && runId != null
          && stores.routines() != null) {
        stores
            .routines()
            .completeActiveRun(
                runId,
                RunStatus.CANCELLED,
                0L,
                "Skipped: " + reason,
                null,
                stores.clock().instant());
      }
      return;
    }
    if (thread.turnOpen()) {
      stores
          .wakes()
          .reschedule(
              wake.id(), workerLeaseOwner, turnBusyBackoff, "Thread has an active open turn");
      return;
    }
    var permanentMiss = permanentClaimBlock(thread, wake.agentId());
    if (permanentMiss != null) {
      if (isMentionWake(wake)) {
        stores.wakes().markSkippedPrecheck(wake.id(), workerLeaseOwner, permanentMiss);
      } else {
        failPermanent(wake, routine, thread, runId, workerLeaseOwner, permanentMiss);
      }
      return;
    }

    var effectivePayload = payload;
    var runtimeKind = stringField(payload, "runtime_kind", "harness");
    var sessionHarness =
        stringField(payload, "session_harness", routine != null ? routine.agent() : wake.agentId());
    var ownerAgent = wake.agentId().equals(sessionHarness) ? null : wake.agentId();
    String sessionId;
    if ("helios".equalsIgnoreCase(runtimeKind)) {
      if (sessionPreparer != null) {
        var prepared = sessionPreparer.prepareContainerOnly(thread, sessionHarness);
        if (prepared.status() == SessionPreparer.Status.STARTING) {
          var detail =
              Strings.isBlank(prepared.detail())
                  ? "Waiting for thread computer to start"
                  : prepared.detail();
          stores.wakes().reschedule(wake.id(), workerLeaseOwner, turnBusyBackoff, detail);
          return;
        }
        if (prepared.status() == SessionPreparer.Status.UNAVAILABLE) {
          var detail =
              Strings.isBlank(prepared.detail())
                  ? "Thread computer unavailable for Helios wake"
                  : prepared.detail();
          failPermanent(wake, routine, thread, runId, workerLeaseOwner, detail);
          return;
        }
        thread = stores.threads().findShared(thread.id()).orElse(thread);
      } else if (thread.computer() != null) {
        if (thread.computer().state() == ComputerStore.State.STARTING) {
          stores
              .wakes()
              .reschedule(
                  wake.id(),
                  workerLeaseOwner,
                  turnBusyBackoff,
                  "Waiting for thread computer to start");
          return;
        }
        if (thread.computer().state() != ComputerStore.State.RUNNING) {
          failPermanent(
              wake,
              routine,
              thread,
              runId,
              workerLeaseOwner,
              "Thread computer is not running (" + thread.computer().state() + ").");
          return;
        }
      }
      sessionId = ensureChatSession(thread, sessionHarness, ownerAgent);
    } else if (sessionPreparer != null) {
      var prepared = sessionPreparer.prepare(thread, wake.agentId(), sessionHarness);
      if (prepared.status() == SessionPreparer.Status.STARTING) {
        var detail =
            Strings.isBlank(prepared.detail())
                ? "Waiting for thread computer to start"
                : prepared.detail();
        stores.wakes().reschedule(wake.id(), workerLeaseOwner, turnBusyBackoff, detail);
        return;
      }
      if (prepared.status() == SessionPreparer.Status.UNAVAILABLE) {
        var detail =
            Strings.isBlank(prepared.detail())
                ? "Thread session unavailable for proactive wake"
                : prepared.detail();
        failPermanent(wake, routine, thread, runId, workerLeaseOwner, detail);
        return;
      }
      sessionId = prepared.sessionId();
      thread = stores.threads().findShared(thread.id()).orElse(thread);
      if (!Strings.isBlank(prepared.container())) {
        var enriched = new LinkedHashMap<>(payload);
        enriched.put("container", prepared.container());
        effectivePayload = Map.copyOf(enriched);
      }
    } else {
      sessionId = ensureChatSession(thread, sessionHarness, ownerAgent);
    }

    var billingSource = billingSourceFor("helios".equalsIgnoreCase(runtimeKind), sessionId);
    if (stores.routines() != null && runId != null && billingSource != null) {
      stores.routines().setRunBillingSource(runId, billingSource);
    }

    var claimToken = wake.id() + "#" + wake.attempt();
    var claimedOpt =
        stores
            .turns()
            .claimProactive(thread.id(), wake.agentId(), sessionId, claimToken, billingSource);
    if (claimedOpt.isEmpty()) {
      handleClaimMiss(wake, routine, thread, runId, workerLeaseOwner);
      return;
    }

    runClaimedTurn(
        wake,
        thread,
        routine,
        claimedOpt.get(),
        effectivePayload,
        runId,
        workerLeaseOwner,
        billingSource);
  }

  private void runClaimedTurn(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      Routine routine,
      TurnStore.Claimed claimedTurn,
      Map<String, Object> payload,
      String runId,
      String workerLeaseOwner,
      String billingSource) {
    ColdTraceStore.TraceRecord trace = null;
    try {
      trace = openColdTrace(wake, thread, claimedTurn, payload, billingSource);
      var raw =
          executor.execute(
              new WakeExecutor.WakeContext(wake, thread, routine, claimedTurn, trace, payload));
      var outcome =
          raw != null
              ? raw
              : WakeExecutor.WakeOutcome.hardFailure("WakeExecutor returned null outcome");
      settlement.settle(
          wake,
          thread,
          routine,
          runId,
          payload,
          billingSource,
          workerLeaseOwner,
          claimedTurn,
          trace,
          outcome);
    } catch (Throwable failure) {
      var msg =
          Strings.isBlank(failure.getMessage())
              ? failure.getClass().getSimpleName()
              : failure.getMessage();
      settlement.settle(
          wake,
          thread,
          routine,
          runId,
          payload,
          billingSource,
          workerLeaseOwner,
          claimedTurn,
          trace,
          WakeExecutor.WakeOutcome.hardFailure(msg));
      if (failure instanceof Error err) {
        throw err;
      }
    }
  }

  private void handleClaimMiss(
      WakeStore.Wake wake,
      Routine routine,
      ThreadStore.Thread original,
      String runId,
      String workerLeaseOwner) {
    var refreshed = stores.threads().findShared(original.id());
    if (refreshed.isEmpty()) {
      failPermanent(
          wake, routine, original, runId, workerLeaseOwner, "Thread not found: " + original.id());
      return;
    }
    var current = refreshed.get();
    var channelState = channelStateForWake(current, routine);
    if (channelState != ChannelState.ACTIVE) {
      var reason =
          channelState == ChannelState.PAUSED ? "Channel agents are paused" : "Channel archived";
      if (stores.wakes().markSkippedPrecheck(wake.id(), workerLeaseOwner, reason)
          && runId != null
          && stores.routines() != null) {
        stores
            .routines()
            .completeActiveRun(
                runId,
                RunStatus.CANCELLED,
                0L,
                "Skipped: " + reason,
                null,
                stores.clock().instant());
      }
      return;
    }
    var permanentMiss = permanentClaimBlock(current, wake.agentId());
    if (permanentMiss != null) {
      if (isMentionWake(wake)) {
        stores.wakes().markSkippedPrecheck(wake.id(), workerLeaseOwner, permanentMiss);
      } else {
        failPermanent(wake, routine, current, runId, workerLeaseOwner, permanentMiss);
      }
      return;
    }
    stores
        .wakes()
        .reschedule(wake.id(), workerLeaseOwner, turnBusyBackoff, "Concurrent turn collision");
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
      WakeStore.Wake wake,
      Routine routine,
      ThreadStore.Thread thread,
      String runId,
      String workerLeaseOwner,
      String reason) {
    var fail = stores.wakes().markFailed(wake.id(), workerLeaseOwner, reason, false);
    if (fail.outcome() == FailureOutcome.DEAD_LETTER) {
      settlement.failActiveRoutineRun(runId, reason, stores.clock().instant());
      if (thread != null) {
        settlement.recordRoutineHardFailure(routine, thread, reason);
      }
    }
  }

  private ChannelState channelStateForWake(ThreadStore.Thread thread, Routine routine) {
    var channelState = stores.wakes().channelState(thread.channelId());
    if (channelState == ChannelState.ACTIVE
        && routine != null
        && !routine.channelId().equals(thread.channelId())) {
      channelState = stores.wakes().channelState(routine.channelId());
    }
    return channelState;
  }

  static boolean isMentionWake(WakeStore.Wake wake) {
    return wake.coalesceKey() != null && wake.coalesceKey().startsWith("mention:");
  }

  private String ensureChatSession(ThreadStore.Thread thread, String harness, String ownerAgent) {
    var logicalAgent = ownerAgent != null ? ownerAgent : harness;
    var existing = ChatStore.ThreadSessions.openFor(stores.chats(), thread.id(), logicalAgent);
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
                harness,
                "default",
                false,
                null,
                false,
                false,
                0L,
                stores.clock().instant(),
                null,
                thread.id(),
                ownerAgent));
    return sessionId;
  }

  private String billingSourceFor(boolean isHelios, String sessionId) {
    if (isHelios) {
      return "api_key";
    }
    return stores
        .chats()
        .find(sessionId)
        .map(chat -> chat.inside() ? "subscription" : "api_key")
        .orElse(null);
  }

  private ColdTraceStore.TraceRecord openColdTrace(
      WakeStore.Wake wake,
      ThreadStore.Thread thread,
      TurnStore.Claimed claimedTurn,
      Map<String, Object> payload,
      String billingSource) {
    if (stores.traces() == null) {
      return null;
    }
    var meta = stores.catalog().metadata();
    var restricted = thread.visibility() == ThreadStore.Visibility.RESTRICTED;
    var cloakMode = stringField(payload, "cloak_mode", null);
    var cloaked =
        ThreadStore.effectiveCloak(meta.cloakDefault(), cloakMode, thread.cloakOverride());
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
                restricted,
                billingSource));
  }
}
