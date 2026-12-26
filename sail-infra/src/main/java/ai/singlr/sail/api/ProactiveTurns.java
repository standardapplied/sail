/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.mainloop.SessionPreparer;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;

/**
 * Proactive turn preparation and dispatch seam backing {@link ThreadTurns#proactive()}, sharing
 * {@link TurnRunner}'s per-thread and per-computer locks and session resolution logic.
 */
public final class ProactiveTurns {

  private final MessagingRouter.Stores stores;
  private final TurnRunner runner;
  private final TurnComputers computers;
  private final ChatOfThread seam;
  private final ThreadTurnTap tap;
  private final BooleanSupplier closing;

  private ProactiveTurns(
      MessagingRouter.Stores stores,
      TurnRunner runner,
      TurnComputers computers,
      ChatOfThread seam,
      ThreadTurnTap tap,
      BooleanSupplier closing) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.runner = Objects.requireNonNull(runner, "runner");
    this.computers = Objects.requireNonNull(computers, "computers");
    this.seam = Objects.requireNonNull(seam, "seam");
    this.tap = Objects.requireNonNull(tap, "tap");
    this.closing = Objects.requireNonNull(closing, "closing");
  }

  /** Creates a proactive turn coordinator bound to {@code turns}. */
  public static ProactiveTurns of(ThreadTurns turns) {
    Objects.requireNonNull(turns, "turns");
    var runner = turns.runner();
    return new ProactiveTurns(
        runner.stores(), runner, runner.computers(), runner.seam(), turns.tap(), turns::isClosing);
  }

  /** Prepares a running computer and open chat session for a proactive wake turn. */
  public SessionPreparer.Result prepare(String threadId, String agentId) {
    return prepare(threadId, agentId, agentId, false);
  }

  /**
   * Prepares a running computer and open chat session for logical {@code agentId} (harness or
   * Company Agent id) backed by harness {@code sessionHarness}.
   */
  public SessionPreparer.Result prepare(String threadId, String agentId, String sessionHarness) {
    return prepare(threadId, agentId, sessionHarness, false);
  }

  /** Prepares only a running workspace computer (no harness CLI chat process) for Helios wakes. */
  public SessionPreparer.Result prepareContainerOnly(String threadId, String agentId) {
    return prepare(threadId, agentId, agentId, true);
  }

  private SessionPreparer.Result prepare(
      String threadId, String agentId, String sessionHarness, boolean containerOnly) {
    var out = new AtomicReference<SessionPreparer.Result>();
    runner.underLocks(
        threadId, () -> out.set(prepareOwned(threadId, agentId, sessionHarness, containerOnly)));
    return out.get();
  }

  /** Runs pre-turn checkpoint, opens scoped company socket, and hands {@code prompt} to session. */
  public void dispatch(
      ThreadStore.Thread thread, TurnStore.Claimed claimed, String container, String prompt) {
    runner.underLocks(
        thread.id(),
        () -> {
          var computer = thread.computer();
          if (computer != null) {
            computers.beforeTurn(
                thread.id(),
                computer.project(),
                computer.workspace(),
                thread.ownerId(),
                claimed.turnId(),
                claimed.agent());
          }
          tap.policy().onTurnStarting(thread.id(), claimed.session(), container);
          try {
            seam.say(claimed.session(), prompt, ThreadWorkspaces.clientIdOf(claimed.turnId()));
          } catch (RuntimeException refused) {
            tap.policy().onTurnFailed(thread.id(), claimed.session(), refused.getMessage());
            throw refused;
          }
        });
  }

  /** Returns whether the owning turn coordinator is shutting down. */
  public boolean isClosing() {
    return closing.getAsBoolean();
  }

  private SessionPreparer.Result prepareOwned(
      String threadId, String agentId, String sessionHarness, boolean containerOnly) {
    if (closing.getAsBoolean()) {
      return SessionPreparer.Result.starting("Server shutting down.");
    }
    var threadOpt = stores.threads().findShared(threadId);
    if (threadOpt.isEmpty()) {
      return SessionPreparer.Result.unavailable("Thread not found: " + threadId);
    }
    var thread = threadOpt.get();
    if (tap.policy().isChannelPaused(thread.channelId())) {
      return SessionPreparer.Result.unavailable("Channel agents are paused.");
    }
    var synthetic =
        new TurnStore.Waiting(
            thread.id(),
            thread.channelId(),
            thread.ownerId(),
            agentId,
            0L,
            thread.computer(),
            List.of());
    if (containerOnly) {
      var computer = computers.of(synthetic);
      if (computer == null) {
        return unavailableOrStarting(threadId);
      }
      return SessionPreparer.Result.containerReady(computer.project() + "-" + computer.workspace());
    }
    var resolution = runner.sessions().resolve(synthetic, sessionHarness, false);
    if (resolution.refusedReason() != null) {
      return SessionPreparer.Result.unavailable(resolution.refusedReason());
    }
    var target = resolution.target();
    if (target == null) {
      return unavailableOrStarting(threadId);
    }
    var container = target.computer().project() + "-" + target.computer().workspace();
    return SessionPreparer.Result.ready(target.session(), container);
  }

  private SessionPreparer.Result unavailableOrStarting(String threadId) {
    var current =
        stores.threads().findShared(threadId).map(ThreadStore.Thread::computer).orElse(null);
    if (current != null && current.state() == ComputerStore.State.STARTING) {
      return SessionPreparer.Result.starting("Waiting for thread computer to start.");
    }
    return SessionPreparer.Result.unavailable("Thread computer could not be started.");
  }
}
