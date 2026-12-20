/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.store.WakeStore.ChannelState;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Live {@link TurnLifecycle} coordinating scoped {@link CompanySocketHub} sockets across
 * interactive and proactive thread turns, automatic {@code child_settled} parent wakes for
 * interactive child turns (while lease-fenced {@link WakeSettlement} remains the single owner for
 * proactive child turns), durable company-ask resumption, and one-shot completion futures backing
 * {@link LiveWakeExecutor}.
 */
public final class MainLoopLifecycle implements TurnLifecycle, AutoCloseable {

  private static final double MICRO_USD_PER_USD = 1_000_000.0;

  /** Outcome observed on a proactive turn's live lifecycle callbacks. */
  public enum OutcomeKind {
    DONE,
    SUSPENDED_ON_APPROVAL,
    CUT,
    FAILED,
    SHUTTING_DOWN
  }

  /** Structured turn completion delivered to an awaiting {@link LiveWakeExecutor}. */
  public record ObservedTurn(
      OutcomeKind kind,
      long tokensIn,
      long tokensOut,
      long costMicroUsd,
      long lastChatItemSeq,
      String error) {

    public static ObservedTurn done(
        long tokensIn, long tokensOut, long costMicroUsd, long lastChatItemSeq) {
      return new ObservedTurn(
          OutcomeKind.DONE, tokensIn, tokensOut, costMicroUsd, lastChatItemSeq, null);
    }

    public static ObservedTurn suspendedOnApproval() {
      return new ObservedTurn(OutcomeKind.SUSPENDED_ON_APPROVAL, 0L, 0L, 0L, 0L, null);
    }

    public static ObservedTurn cut(String error) {
      return new ObservedTurn(OutcomeKind.CUT, 0L, 0L, 0L, 0L, error);
    }

    public static ObservedTurn failed(String error) {
      return new ObservedTurn(OutcomeKind.FAILED, 0L, 0L, 0L, 0L, error);
    }

    public static ObservedTurn shuttingDown() {
      return new ObservedTurn(
          OutcomeKind.SHUTTING_DOWN, 0L, 0L, 0L, 0L, "Server shutting down during wake.");
    }
  }

  private final ThreadStore threads;
  private final WakeStore wakes;
  private final CompanySocketHub sockets;
  private final InstantSource clock;
  private final ConcurrentHashMap<String, CompletableFuture<ObservedTurn>> awaiting =
      new ConcurrentHashMap<>();

  public MainLoopLifecycle(
      ThreadStore threads, WakeStore wakes, CompanySocketHub sockets, InstantSource clock) {
    this.threads = Objects.requireNonNull(threads, "threads");
    this.wakes = wakes;
    this.sockets = sockets;
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Registers a one-shot completion future for {@code threadId} prior to dispatching a turn. */
  public CompletableFuture<ObservedTurn> registerAwaiting(String threadId) {
    var future = new CompletableFuture<ObservedTurn>();
    var prior = awaiting.put(threadId, future);
    if (prior != null) {
      prior.complete(ObservedTurn.failed("Superseded by a newer proactive turn."));
    }
    return future;
  }

  /** Removes {@code future} if it is still the registered waiter for {@code threadId}. */
  public void clearAwaiting(String threadId, CompletableFuture<ObservedTurn> future) {
    awaiting.remove(threadId, future);
  }

  /** Grants a single-use approved action key for {@code threadId}'s next turn. */
  public void grantApprovalKey(String threadId, String approvalKey) {
    grantApproval(threadId, approvalKey, null, null);
  }

  /** Grants a single-use approved action key and optional {@code edited_text} override (K3c). */
  public void grantApproval(
      String threadId, String approvalKey, String editedKey, String editedText) {
    if (sockets != null) {
      sockets.grantApproval(threadId, approvalKey, editedKey, editedText);
    }
  }

  /**
   * Session-fenced socket cleanup without triggering turn-failure or child-settlement side effects.
   */
  public void closeSocket(String threadId, String session) {
    if (sockets != null) {
      sockets.closeForThread(threadId, session);
    }
  }

  @Override
  public boolean hasPendingApproval(String threadId) {
    return sockets != null
        && sockets.activeActions(threadId).map(SailCompanyActions::pendingApproval).isPresent();
  }

  /** Whether {@code threadId}'s active company socket performed a visible mutating action. */
  public boolean performedSideEffect(String threadId) {
    return sockets != null
        && sockets
            .activeActions(threadId)
            .map(SailCompanyActions::performedSideEffect)
            .orElse(false);
  }

  @Override
  public boolean isAwaitingProactive(String threadId) {
    return threadId != null && awaiting.containsKey(threadId);
  }

  @Override
  public void onTurnStarting(String threadId, String session, String container) {
    if (sockets != null) {
      sockets.openForTurn(threadId, session, container);
    }
  }

  @Override
  public void onAskOpened(String threadId) {
    var waiter = awaiting.remove(threadId);
    if (waiter != null) {
      waiter.complete(ObservedTurn.suspendedOnApproval());
    }
  }

  @Override
  public void onAskAnswered(String threadId) {
    onAskAnswered(threadId, null, null, null);
  }

  @Override
  public void onAskAnswered(String threadId, String approvedKey) {
    onAskAnswered(threadId, approvedKey, null, null);
  }

  @Override
  public void onAskAnswered(
      String threadId, String approvedKey, String editedKey, String editedText) {
    if (Strings.isBlank(threadId)) {
      return;
    }
    if (wakes == null) {
      if (!Strings.isBlank(approvedKey)) {
        grantApproval(threadId, approvedKey, editedKey, editedText);
      }
      return;
    }
    var threadOpt = threads.findShared(threadId);
    if (threadOpt.isEmpty()) {
      return;
    }
    var thread = threadOpt.get();
    if (thread.turnOpen() || wakes.channelState(thread.channelId()) != ChannelState.ACTIVE) {
      return;
    }
    var payloadMap = new LinkedHashMap<String, Object>();
    var priorWake = carryRuntimeMetadata(thread.id(), payloadMap);
    var agent = resolveResumeAgent(thread, priorWake);
    if (agent == null) {
      return;
    }
    payloadMap.put(
        "prompt",
        !Strings.isBlank(editedText)
            ? "The owner approved your pending Sail Inbox request with edited text. Read the"
                + " latest thread messages and proceed using the owner's edited text."
            : "The owner answered your pending Sail Inbox request in this thread. Read the latest"
                + " thread messages and continue accordingly.");
    if (!Strings.isBlank(approvedKey)) {
      payloadMap.put("approved_key", approvedKey);
    }
    if (!Strings.isBlank(editedKey) && !Strings.isBlank(editedText)) {
      payloadMap.put("approved_edited_key", editedKey);
      payloadMap.put("approved_edited_text", editedText);
    }
    var coalesceKey =
        "ask_answered:"
            + thread.id()
            + ":"
            + (Strings.isBlank(approvedKey) ? "reply" : approvedKey);
    wakes.enqueue(
        agent,
        thread.id(),
        WakeStore.TriggerKind.EVENT,
        coalesceKey,
        YamlUtil.dumpJson(payloadMap),
        clock.instant(),
        WakeStore.DEFAULT_MAX_ATTEMPTS);
  }

  @Override
  public boolean onCompanyAgentMentioned(
      Routine routine, TurnStore.Waiting waiting, long handedTo, String prompt) {
    if (wakes == null || routine == null || waiting == null) {
      return false;
    }
    var payload = new LinkedHashMap<String, Object>();
    payload.put("routine_id", routine.id());
    payload.put("routine_name", routine.name());
    payload.put("session_harness", routine.agent());
    payload.put("runtime_kind", routine.runtimeKind().wire());
    if (routine.model() != null) {
      payload.put("model", routine.model());
    }
    payload.put("cloak_mode", routine.cloakMode().wire());
    if (routine.instructionsMd() != null) {
      payload.put("instructions_md", routine.instructionsMd());
    }
    payload.put("approval_policy", routine.approvalPolicy().wire());
    payload.put("trigger_kind", "mention");
    payload.put("silent_on_noop", false);
    payload.put("prompt", prompt);
    var coalesceKey = "mention:" + waiting.threadId() + ":" + routine.id() + ":" + handedTo;
    wakes.enqueue(
        routine.id(),
        waiting.threadId(),
        WakeStore.TriggerKind.EVENT,
        coalesceKey,
        YamlUtil.dumpJson(payload),
        clock.instant(),
        WakeStore.DEFAULT_MAX_ATTEMPTS);
    return true;
  }

  private static String resolveResumeAgent(ThreadStore.Thread thread, WakeStore.Wake priorWake) {
    if (priorWake != null && thread.agents().contains(priorWake.agentId())) {
      return priorWake.agentId();
    }
    if (!Strings.isBlank(thread.agent())) {
      return thread.agent();
    }
    return thread.agents().isEmpty() ? null : thread.agents().getFirst();
  }

  private WakeStore.Wake carryRuntimeMetadata(
      String threadId, LinkedHashMap<String, Object> target) {
    var prior = wakes.listByThread(threadId);
    if (prior.isEmpty()) {
      return null;
    }
    var chosen = prior.getLast();
    var chosenPayload = WakeDispatch.parsePayload(chosen.payloadJson());
    for (var i = prior.size() - 1; i >= 0; i--) {
      var candidate = prior.get(i);
      var parsed = WakeDispatch.parsePayload(candidate.payloadJson());
      if (parsed.containsKey("runtime_kind") || parsed.containsKey("routine_id")) {
        chosen = candidate;
        chosenPayload = parsed;
        break;
      }
    }
    for (var key :
        java.util.List.of(
            "runtime_kind",
            "session_harness",
            "trigger_kind",
            "model",
            "cloak_mode",
            "instructions_md",
            "routine_id",
            "run_id",
            "trigger_id",
            "max_budget_micro_usd",
            "silent_on_noop")) {
      var value = chosenPayload.get(key);
      if (value != null) {
        target.put(key, value);
      }
    }
    return chosen;
  }

  @Override
  public void onTurnClosed(
      String threadId, String session, long lastItemSeq, TurnStore.Usage usage) {
    var pendingApproval = hasPendingApproval(threadId);
    if (sockets != null) {
      sockets.closeForThread(threadId, session);
    }
    var waiter = awaiting.remove(threadId);
    if (pendingApproval) {
      if (waiter != null) {
        waiter.complete(ObservedTurn.suspendedOnApproval());
      }
      return;
    }
    if (waiter == null) {
      threads
          .findShared(threadId)
          .ifPresent(
              child ->
                  ChildSettlement.enqueueIfNeeded(threads, wakes, child, "done", clock.instant()));
      return;
    }
    var tokensIn = usage != null && usage.tokensIn() != null ? usage.tokensIn() : 0L;
    var tokensOut = usage != null && usage.tokensOut() != null ? usage.tokensOut() : 0L;
    var costMicro =
        usage != null && usage.costUsd() != null
            ? Math.round(usage.costUsd() * MICRO_USD_PER_USD)
            : 0L;
    waiter.complete(ObservedTurn.done(tokensIn, tokensOut, costMicro, lastItemSeq));
  }

  @Override
  public void onTurnCut(String threadId, String session, String reason) {
    if (sockets != null) {
      sockets.closeForThread(threadId, session);
    }
    var waiter = awaiting.remove(threadId);
    if (waiter != null) {
      waiter.complete(
          ObservedTurn.cut(Strings.isBlank(reason) ? "Turn was cut or interrupted." : reason));
      return;
    }
    threads
        .findShared(threadId)
        .ifPresent(
            child ->
                ChildSettlement.enqueueIfNeeded(threads, wakes, child, "failed", clock.instant()));
  }

  @Override
  public void onTurnFailed(String threadId, String reason) {
    onTurnFailed(threadId, null, reason);
  }

  @Override
  public void onTurnFailed(String threadId, String session, String reason) {
    if (sockets != null) {
      sockets.closeForThread(threadId, session);
    }
    var waiter = awaiting.remove(threadId);
    if (waiter != null) {
      waiter.complete(ObservedTurn.failed(reason));
      return;
    }
    threads
        .findShared(threadId)
        .ifPresent(
            child ->
                ChildSettlement.enqueueIfNeeded(threads, wakes, child, "failed", clock.instant()));
  }

  @Override
  public void close() {
    for (var threadId : Set.copyOf(awaiting.keySet())) {
      var waiter = awaiting.remove(threadId);
      if (waiter != null) {
        waiter.complete(ObservedTurn.shuttingDown());
      }
    }
    if (sockets != null) {
      sockets.close();
    }
  }
}
