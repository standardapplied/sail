/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineTypes.ClaimedRun;
import ai.singlr.sail.routine.RoutineTypes.ClaimedTriggerRun;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RoutineTrigger;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WakeStore;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;

/**
 * Executes a claimed routine run by validating channel pause state and owner membership, creating
 * or reusing the routine's thread as its owner, and waking the thread's agent turn.
 */
public final class RoutineRunner {

  /** Seam that wakes a thread's agent turn once a routine message is posted. */
  @FunctionalInterface
  public interface TurnTrigger {
    void posted(String threadId, String authorId, boolean now);
  }

  private final RoutineStore routines;
  private final ThreadStore threads;
  private final ThreadMessages messages;
  private final ThreadAgents agents;
  private final TurnTrigger turns;
  private final WakeStore wakes;
  private final InstantSource clock;

  public RoutineRunner(
      RoutineStore routines,
      ThreadStore threads,
      ThreadMessages messages,
      ThreadAgents agents,
      TurnTrigger turns,
      InstantSource clock) {
    this(routines, threads, messages, agents, turns, null, clock);
  }

  public RoutineRunner(
      RoutineStore routines,
      ThreadStore threads,
      ThreadMessages messages,
      ThreadAgents agents,
      TurnTrigger turns,
      WakeStore wakes,
      InstantSource clock) {
    this.routines = Objects.requireNonNull(routines, "routines");
    this.threads = Objects.requireNonNull(threads, "threads");
    this.messages = Objects.requireNonNull(messages, "messages");
    this.agents = Objects.requireNonNull(agents, "agents");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.wakes = wakes;
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Executes {@code claimed}, optionally appending {@code triggerPayload} to the routine prompt.
   * Returns the thread id when dispatched, or {@code null} when skipped or failed.
   */
  public String execute(ClaimedRun claimed, String triggerPayload) {
    Objects.requireNonNull(claimed, "claimed");
    return executeInternal(claimed.routine(), claimed.run(), null, triggerPayload, null);
  }

  /**
   * Executes a multi-trigger {@code claimed} run with optional trigger prompt/precheck overrides
   * and an optional coalesce suffix (for event triggers).
   */
  public String executeTrigger(
      ClaimedTriggerRun claimed, String triggerPayload, String coalesceSuffix) {
    Objects.requireNonNull(claimed, "claimed");
    return executeInternal(
        claimed.routine(), claimed.run(), claimed.trigger(), triggerPayload, coalesceSuffix);
  }

  private String executeInternal(
      Routine routine,
      RoutineTypes.RoutineRun run,
      RoutineTrigger trigger,
      String triggerPayload,
      String coalesceSuffix) {
    if (routines.isCompanyPaused()) {
      routines.completeRun(
          run.id(),
          RunStatus.CANCELLED,
          0L,
          "Skipped: company agents are paused.",
          null,
          clock.instant());
      return null;
    }
    if (routines.isChannelPaused(routine.channelId())
        || (trigger != null
            && trigger.eventChannelId() != null
            && routines.isChannelPaused(trigger.eventChannelId()))) {
      routines.completeRun(
          run.id(),
          RunStatus.CANCELLED,
          0L,
          "Skipped: channel agents are paused.",
          null,
          clock.instant());
      return null;
    }
    if (Strings.isBlank(routine.ownerId())
        || !routines.isActiveMember(routine.channelId(), routine.ownerId())) {
      routines.completeRun(
          run.id(),
          RunStatus.CANCELLED,
          0L,
          "Skipped: routine owner is no longer an active member of the channel.",
          null,
          clock.instant());
      return null;
    }
    var budgetRefusal =
        routines.db.read(
            () -> RoutineSupport.checkDailyBudgetExceeded(routines.db, routine, clock.instant()));
    if (budgetRefusal.isPresent()) {
      routines.completeRun(
          run.id(),
          RunStatus.BUDGET_EXCEEDED,
          0L,
          budgetRefusal.get(),
          budgetRefusal.get(),
          clock.instant());
      return null;
    }
    var basePrompt =
        trigger != null && !Strings.isBlank(trigger.promptOverride())
            ? trigger.promptOverride()
            : routine.prompt();
    var promptText = buildPrompt(basePrompt, triggerPayload);
    try {
      if (wakes != null) {
        var threadId = ensureThreadForWake(routine);
        routines.attachThread(
            run.id(), routine.id(), threadId, routine.threadMode() == ThreadMode.REUSE_THREAD);
        enqueueWake(
            routine, run.id(), run.triggerSource(), trigger, threadId, promptText, coalesceSuffix);
        return threadId;
      }
      var threadId = dispatchToThread(routine, promptText);
      routines.attachThread(
          run.id(), routine.id(), threadId, routine.threadMode() == ThreadMode.REUSE_THREAD);
      turns.posted(threadId, routine.ownerId(), false);
      return threadId;
    } catch (RuntimeException failure) {
      routines.completeRun(
          run.id(),
          RunStatus.FAILED,
          0L,
          null,
          Strings.isBlank(failure.getMessage())
              ? failure.getClass().getSimpleName()
              : failure.getMessage(),
          clock.instant());
      return null;
    }
  }

  private String ensureThreadForWake(Routine routine) {
    if (routine.threadMode() == ThreadMode.REUSE_THREAD && routine.threadId() != null) {
      try {
        var existing = threads.thread(routine.ownerId(), routine.threadId()).value();
        if (!existing.agents().contains(routine.agent())) {
          agents.addAgent(routine.ownerId(), existing.id(), routine.agent());
        }
        return existing.id();
      } catch (MessagingNotFoundException | MessagingRefusedException gone) {
        return createProactiveThread(routine, routine.name());
      }
    }
    var fallbackTitle = routine.threadMode() == ThreadMode.REUSE_THREAD ? routine.name() : "";
    return createProactiveThread(routine, fallbackTitle);
  }

  private String createProactiveThread(Routine routine, String title) {
    return threads
        .createProactiveThread(
            routine.ownerId(),
            routine.channelId(),
            title,
            ThreadStore.Visibility.CHANNEL,
            routine.agent())
        .id();
  }

  private void enqueueWake(
      Routine routine,
      String runId,
      String triggerSource,
      RoutineTrigger trigger,
      String threadId,
      String promptText,
      String coalesceSuffix) {
    var wakeKind = RoutineSupport.mapWakeTriggerKind(triggerSource);
    var payload = new LinkedHashMap<String, Object>();
    payload.put("routine_id", routine.id());
    payload.put("run_id", runId);
    payload.put("prompt", promptText);
    payload.put("silent_on_noop", routine.silentOnNoop());
    payload.put("trigger_kind", wakeKind.wire());
    payload.put("runtime_kind", routine.runtimeKind().wire());
    if (!Strings.isBlank(routine.model())) {
      payload.put("model", routine.model());
    }
    if (routine.cloakMode() != RoutineTypes.CloakMode.INHERIT) {
      payload.put("cloak_mode", routine.cloakMode().wire());
    }
    if (!Strings.isBlank(routine.instructionsMd())) {
      payload.put("instructions_md", routine.instructionsMd());
    }
    if (trigger != null) {
      payload.put("trigger_id", trigger.id());
    }
    var triggerLabel = RoutineSupport.triggerLabel(wakeKind, routine, trigger);
    if (!Strings.isBlank(triggerLabel)) {
      payload.put("trigger_label", triggerLabel);
    }
    var coalesceKey =
        trigger != null && !Strings.isBlank(coalesceSuffix)
            ? "trigger:" + trigger.id() + ":" + coalesceSuffix
            : "routine:" + routine.id() + ":" + threadId;
    wakes.enqueue(
        routine.agent(),
        threadId,
        wakeKind,
        coalesceKey,
        YamlUtil.dumpJson(payload),
        clock.instant(),
        WakeStore.DEFAULT_MAX_ATTEMPTS);
  }

  private String dispatchToThread(Routine routine, String promptText) {
    var clientId = Ids.newId().toString();
    if (routine.threadMode() == ThreadMode.REUSE_THREAD && routine.threadId() != null) {
      try {
        var existing = threads.thread(routine.ownerId(), routine.threadId()).value();
        if (!existing.agents().contains(routine.agent())) {
          agents.addAgent(routine.ownerId(), existing.id(), routine.agent());
        }
        messages.postMessage(
            routine.ownerId(),
            existing.id(),
            clientId,
            promptText,
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of());
        return existing.id();
      } catch (MessagingNotFoundException | MessagingRefusedException gone) {
        return createFreshThread(routine, clientId, promptText, routine.name());
      }
    }
    var fallbackTitle = routine.threadMode() == ThreadMode.REUSE_THREAD ? routine.name() : "";
    return createFreshThread(routine, clientId, promptText, fallbackTitle);
  }

  private String createFreshThread(
      Routine routine, String clientId, String promptText, String title) {
    return threads
        .createThread(
            routine.ownerId(),
            routine.channelId(),
            clientId,
            title,
            promptText,
            ThreadStore.Visibility.CHANNEL,
            List.of(),
            routine.agent())
        .value()
        .id();
  }

  private static String buildPrompt(String basePrompt, String triggerPayload) {
    if (Strings.isBlank(triggerPayload)) {
      return basePrompt;
    }
    return basePrompt + "\n\nTrigger payload:\n" + triggerPayload.trim();
  }
}
