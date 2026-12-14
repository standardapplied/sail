/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineTypes.ClaimedRun;
import ai.singlr.sail.routine.RoutineTypes.Routine;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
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
  private final InstantSource clock;

  public RoutineRunner(
      RoutineStore routines,
      ThreadStore threads,
      ThreadMessages messages,
      ThreadAgents agents,
      TurnTrigger turns,
      InstantSource clock) {
    this.routines = Objects.requireNonNull(routines, "routines");
    this.threads = Objects.requireNonNull(threads, "threads");
    this.messages = Objects.requireNonNull(messages, "messages");
    this.agents = Objects.requireNonNull(agents, "agents");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Executes {@code claimed}, optionally appending {@code triggerPayload} to the routine prompt.
   * Returns the thread id when dispatched, or {@code null} when skipped or failed.
   */
  public String execute(ClaimedRun claimed, String triggerPayload) {
    Objects.requireNonNull(claimed, "claimed");
    var routine = claimed.routine();
    var run = claimed.run();
    if (routines.isChannelPaused(routine.channelId())) {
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
    var promptText = buildPrompt(routine, triggerPayload);
    try {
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
        return createFreshThread(routine, clientId, promptText);
      }
    }
    return createFreshThread(routine, clientId, promptText);
  }

  private String createFreshThread(Routine routine, String clientId, String promptText) {
    return threads
        .createThread(
            routine.ownerId(),
            routine.channelId(),
            clientId,
            routine.name(),
            promptText,
            ThreadStore.Visibility.CHANNEL,
            List.of(),
            routine.agent())
        .value()
        .id();
  }

  private static String buildPrompt(Routine routine, String triggerPayload) {
    if (Strings.isBlank(triggerPayload)) {
      return routine.prompt();
    }
    return routine.prompt() + "\n\nTrigger payload:\n" + triggerPayload.trim();
  }
}
