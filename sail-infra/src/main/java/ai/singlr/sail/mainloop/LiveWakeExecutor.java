/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import java.time.Duration;
import java.util.Objects;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.BooleanSupplier;

/**
 * Production {@link WakeExecutor} that dispatches a claimed proactive turn into the live thread
 * turn coordinator, awaits turn completion or Inbox approval suspension via {@link
 * MainLoopLifecycle}, and translates observed outcomes into {@link WakeOutcome}.
 */
public final class LiveWakeExecutor implements WakeExecutor {

  /** Default wall-clock ceiling for a single proactive turn before marking transient failure. */
  public static final Duration DEFAULT_TURN_TIMEOUT = Duration.ofMinutes(30);

  private static final String SILENT_ON_NOOP_GUIDANCE =
      "\n\nIf nothing warrants attention or action right now, update your working notes quietly and"
          + " keep your reply brief or silent.";

  /** Seam dispatching a claimed proactive turn onto the thread's open chat session. */
  @FunctionalInterface
  public interface ProactiveDispatcher {
    void dispatch(
        ThreadStore.Thread thread, TurnStore.Claimed turn, String container, String prompt);
  }

  private final ProactiveDispatcher dispatcher;
  private final MainLoopLifecycle lifecycle;
  private final BooleanSupplier isClosing;
  private final Duration turnTimeout;

  public LiveWakeExecutor(
      ProactiveDispatcher dispatcher, MainLoopLifecycle lifecycle, BooleanSupplier isClosing) {
    this(dispatcher, lifecycle, isClosing, DEFAULT_TURN_TIMEOUT);
  }

  public LiveWakeExecutor(
      ProactiveDispatcher dispatcher,
      MainLoopLifecycle lifecycle,
      BooleanSupplier isClosing,
      Duration turnTimeout) {
    this.dispatcher = Objects.requireNonNull(dispatcher, "dispatcher");
    this.lifecycle = Objects.requireNonNull(lifecycle, "lifecycle");
    this.isClosing = Objects.requireNonNull(isClosing, "isClosing");
    this.turnTimeout = Objects.requireNonNull(turnTimeout, "turnTimeout");
    if (turnTimeout.toMillis() < 1L) {
      throw new IllegalArgumentException("turnTimeout must be at least 1ms: " + turnTimeout);
    }
  }

  @Override
  public WakeOutcome execute(WakeContext context) {
    Objects.requireNonNull(context, "context");
    if (isClosing.getAsBoolean()) {
      return WakeOutcome.transientFailure("Server shutting down.");
    }
    var prompt = buildPrompt(context);
    var container = resolveContainer(context);
    var thread = context.thread();
    var session = context.turn().session();
    var approvedKey = WakeDispatch.stringField(context.payload(), "approved_key", null);
    var editedKey = WakeDispatch.stringField(context.payload(), "approved_edited_key", null);
    var editedText = WakeDispatch.stringField(context.payload(), "approved_edited_text", null);
    if (approvedKey != null) {
      lifecycle.grantApproval(thread.id(), approvedKey, editedKey, editedText);
    }
    var waiter = lifecycle.registerAwaiting(thread.id());
    try {
      dispatcher.dispatch(thread, context.turn(), container, prompt);
    } catch (RuntimeException failed) {
      lifecycle.clearAwaiting(thread.id(), waiter);
      lifecycle.closeSocket(thread.id(), session);
      var msg =
          Strings.isBlank(failed.getMessage())
              ? failed.getClass().getSimpleName()
              : failed.getMessage();
      return WakeOutcome.transientFailure(msg);
    }
    try {
      var observed = waiter.get(turnTimeout.toMillis(), TimeUnit.MILLISECONDS);
      return toWakeOutcome(observed);
    } catch (TimeoutException timedOut) {
      lifecycle.clearAwaiting(thread.id(), waiter);
      lifecycle.closeSocket(thread.id(), session);
      return WakeOutcome.transientFailure("Proactive turn timed out after " + turnTimeout + ".");
    } catch (InterruptedException interrupted) {
      lifecycle.clearAwaiting(thread.id(), waiter);
      lifecycle.closeSocket(thread.id(), session);
      Thread.currentThread().interrupt();
      return WakeOutcome.transientFailure("Interrupted while awaiting proactive turn.");
    } catch (ExecutionException failed) {
      lifecycle.clearAwaiting(thread.id(), waiter);
      lifecycle.closeSocket(thread.id(), session);
      var cause = failed.getCause() == null ? failed : failed.getCause();
      var msg =
          Strings.isBlank(cause.getMessage())
              ? cause.getClass().getSimpleName()
              : cause.getMessage();
      return WakeOutcome.hardFailure(msg);
    }
  }

  /** Builds the proactive turn prompt from {@code context}, honoring {@code silent_on_noop}. */
  public static String buildPrompt(WakeContext context) {
    var payload = context.payload();
    if (context.wake().triggerKind() == WakeStore.TriggerKind.CHILD_SETTLED) {
      var childId = WakeDispatch.stringField(payload, "child_thread_id", "unknown");
      var status = WakeDispatch.stringField(payload, "status", "done");
      return "Child thread "
          + childId
          + " settled ("
          + status
          + "). Inspect it with `"
          + OperatorCommand.client("company thread " + childId)
          + "` and synthesize or report if needed.";
    }
    var fromPayload = WakeDispatch.stringField(payload, "prompt", null);
    var base =
        fromPayload != null
            ? fromPayload
            : (context.routine() != null ? context.routine().prompt() : "");
    if (Strings.isBlank(base)) {
      base = "Proactive wake (" + context.wake().triggerKind().wire() + ").";
    }
    var instructions = WakeDispatch.stringField(payload, "instructions_md", null);
    if (instructions == null && context.routine() != null) {
      instructions =
          Strings.isBlank(context.routine().instructionsMd())
              ? null
              : context.routine().instructionsMd().trim();
    }
    if (instructions != null
        && !"helios"
            .equalsIgnoreCase(WakeDispatch.stringField(payload, "runtime_kind", "harness"))) {
      base = "Instructions:\n" + instructions + "\n\n" + base;
    }
    var silent =
        Boolean.TRUE.equals(payload.get("silent_on_noop"))
            || (context.routine() != null && context.routine().silentOnNoop());
    return silent ? base + SILENT_ON_NOOP_GUIDANCE : base;
  }

  private static String resolveContainer(WakeContext context) {
    var fromPayload = WakeDispatch.stringField(context.payload(), "container", null);
    if (fromPayload != null) {
      return fromPayload;
    }
    var computer = context.thread().computer();
    if (computer == null
        || Strings.isBlank(computer.project())
        || Strings.isBlank(computer.workspace())) {
      return null;
    }
    return computer.project() + "-" + computer.workspace();
  }

  private static WakeOutcome toWakeOutcome(MainLoopLifecycle.ObservedTurn observed) {
    if (observed == null) {
      return WakeOutcome.hardFailure("Observed turn outcome was null.");
    }
    return switch (observed.kind()) {
      case DONE ->
          new WakeOutcome(
              WakeResult.DONE,
              null,
              observed.tokensIn(),
              observed.tokensOut(),
              observed.costMicroUsd(),
              null,
              observed.lastChatItemSeq());
      case SUSPENDED_ON_APPROVAL -> WakeOutcome.suspendedOnApproval();
      case CUT, SHUTTING_DOWN -> WakeOutcome.transientFailure(observed.error());
      case FAILED ->
          WakeOutcome.hardFailure(
              Strings.isBlank(observed.error()) ? "Proactive turn failed." : observed.error());
    };
  }
}
