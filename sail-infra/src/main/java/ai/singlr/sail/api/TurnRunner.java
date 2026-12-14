/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;

/**
 * Owns per-thread turn locking, starting, stopping, settlement, recovery and step reads for {@link
 * ThreadTurns}.
 */
final class TurnRunner {

  private record SessionTarget(String session, ThreadStore.Computer computer) {}

  private final MessagingRouter.Stores stores;
  private final TurnStore turnStore;
  private final ChatOfThread seam;
  private final TurnComputers computers;
  private final ThreadTurnTap tap;
  private final TurnSettling settling;
  private final BooleanSupplier closing;
  private final ConcurrentHashMap<String, Object> threadLocks = new ConcurrentHashMap<>();

  TurnRunner(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      ChatOfThread seam,
      TurnComputers computers,
      ThreadTurnTap tap,
      BooleanSupplier closing,
      Consumer<String> wake) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.seam = Objects.requireNonNull(seam, "seam");
    this.computers = Objects.requireNonNull(computers, "computers");
    this.tap = Objects.requireNonNull(tap, "tap");
    this.closing = Objects.requireNonNull(closing, "closing");
    this.settling = new TurnSettling(stores, turnStore, seam, tap, this::threadLock, wake);
  }

  void settle() {
    settling.settle();
  }

  void recover(Consumer<String> wake) {
    settling.settle();
    settling.undoUnsaid();
    for (var threadId : turnStore.unsettled().waitingThreads()) {
      wake.accept(threadId);
    }
  }

  void onPost(String threadId, String authorId, boolean now) {
    synchronized (threadLock(threadId)) {
      if (now) {
        stopFor(authorId, threadId);
      }
      startLocked(threadId);
    }
  }

  void start(String threadId) {
    synchronized (threadLock(threadId)) {
      startLocked(threadId);
    }
  }

  void stop(String personId, String threadId) {
    synchronized (threadLock(threadId)) {
      stopFor(personId, threadId);
    }
  }

  ThreadTurns.Steps steps(String personId, String threadId, String messageId, long after) {
    var seq = ThreadWorkspaces.messageSeqOf(threadId, messageId);
    if (seq.isEmpty()) {
      stores.threads().thread(personId, threadId);
      throw MessagingNotFoundException.steps();
    }
    var ref =
        turnStore
            .stepsOf(personId, threadId, seq.getAsLong())
            .orElseThrow(MessagingNotFoundException::steps);
    var page =
        seam.items(ref.session(), ref.firstItem(), ref.lastItem(), after)
            .orElseThrow(MessagingNotFoundException::stepsGone);
    return new ThreadTurns.Steps(page.items(), page.next(), ref.seq());
  }

  static Positioned<ThreadStore.Thread> authorizeInterrupt(
      MessagingRouter.Stores stores, String personId, String threadId) {
    var thread = stores.threads().thread(personId, threadId);
    var target = thread.value().turnOpen() ? thread.value().turnAgent() : thread.value().agent();
    if (target != null && !stores.agents().mayDirect(personId, threadId, target)) {
      throw new MessagingRefusedException(
          stores.agents().ownerActs(personId, threadId)
              ? "Only this thread's owner directs its agent. Ask them to stop it, or start a thread"
                  + " of your own."
              : "This thread's owner is no longer in it, so nobody directs its agent. Start a"
                  + " thread of your own.");
    }
    return thread;
  }

  /**
   * Stops the thread's open turn for {@code personId}, asked again here whether they may direct the
   * open turn's agent: what was true when they asked may not be by the time the thread's lock is
   * theirs.
   */
  private void stopFor(String personId, String threadId) {
    stores
        .agents()
        .directableOpenTurnAgent(personId, threadId)
        .ifPresent(agent -> seam.stopThread(threadId, agent));
  }

  /**
   * Starts {@code threadId}'s turn, from finding its computer to the claim, under the lock its
   * computer's make and the lifecycle take, so the lifecycle never stops a computer a turn is being
   * opened in.
   */
  private void startLocked(String threadId) {
    computers.exclusive(threadId, () -> startOwned(threadId));
  }

  private void startOwned(String threadId) {
    var waitingOpt =
        closing.getAsBoolean() ? Optional.<TurnStore.Waiting>empty() : turnStore.waiting(threadId);
    if (waitingOpt.isEmpty()) {
      return;
    }
    var waiting = waitingOpt.get();
    if (tap.policy().isChannelPaused(waiting.channelId())) {
      return;
    }
    var target = ensureSession(waiting);
    if (target == null || closing.getAsBoolean()) {
      return;
    }
    var handedTo = waiting.messages().getLast().seq();
    var claimedOpt =
        turnStore.claim(
            threadId, waiting.agent(), target.session(), waiting.agentHanded(), handedTo);
    if (claimedOpt.isEmpty()) {
      return;
    }
    var claimed = claimedOpt.get();
    var clientId = ThreadWorkspaces.clientIdOf(claimed.turnId());
    var computer = target.computer();
    computers.beforeTurn(
        threadId, computer.project(), computer.workspace(), waiting.ownerId(), claimed.turnId());
    try {
      seam.say(target.session(), ThreadWorkspaces.batch(claimed.handed()), clientId);
    } catch (ApiException | IllegalArgumentException refused) {
      if (!seam.sent(target.session(), clientId) && turnStore.unclaim(threadId, claimed.turn())) {
        stores.messages().note(threadId, waiting.agent(), refused.getMessage());
        tap.policy().onTurnFailed(threadId, refused.getMessage());
      }
    }
  }

  /**
   * The conversation to hand {@code waiting}'s turn to: the thread's open one while it is the
   * agent's and in the thread's computer; otherwise it is ended and one is opened in the computer
   * the thread has now. Null when the thread has no computer running yet, which is asked for, or
   * none can be had, the reason noted to the thread. An open conversation in the computer the
   * thread still has, though not running now (stopped, starting, a shared one Incus does not list
   * this once), is kept for when it runs, so the agent resumes it with all it was told; one in
   * another place, or of a computer gone, is ended.
   */
  private SessionTarget ensureSession(TurnStore.Waiting waiting) {
    for (var open : seam.openSessions(waiting.threadId())) {
      if (!open.harness().equals(waiting.agent())
          && !stores.agents().participating(waiting.threadId(), open.harness())) {
        seam.end(open.id());
      }
    }
    var existing = seam.openSession(waiting.threadId(), waiting.agent()).orElse(null);
    ThreadStore.Computer computer;
    try {
      computer = computers.of(waiting);
    } catch (ApiException | IllegalArgumentException refused) {
      stores.messages().note(waiting.threadId(), waiting.agent(), refused.getMessage());
      tap.policy().onTurnFailed(waiting.threadId(), refused.getMessage());
      return null;
    }
    if (computer == null) {
      if (existing != null && !waitsIn(existing, waiting)) {
        seam.end(existing.id());
      }
      return null;
    }
    var sameBox =
        existing != null
            && existing.harness().equals(waiting.agent())
            && existing.project().equals(computer.project())
            && existing.workspace().equals(computer.workspace());
    var mcpChanged = tap.prepareTurn(waiting, computer, !sameBox);
    if (mcpChanged == null) {
      return null;
    }
    if (sameBox && !mcpChanged) {
      return new SessionTarget(existing.id(), computer);
    }
    if (existing != null) {
      seam.end(existing.id());
    }
    try {
      var session =
          seam.open(
              waiting.threadId(),
              waiting.ownerId(),
              computer.project(),
              computer.workspace(),
              waiting.agent(),
              ThreadWorkspaces.hasStoredLogin(stores.fdes(), waiting.ownerId(), waiting.agent()));
      tap.track(session);
      return new SessionTarget(session, computer);
    } catch (ApiException | IllegalArgumentException refused) {
      stores.messages().note(waiting.threadId(), waiting.agent(), refused.getMessage());
      tap.policy().onTurnFailed(waiting.threadId(), refused.getMessage());
      return null;
    }
  }

  /**
   * Whether {@code existing} is the agent's, in the computer {@code waiting}'s thread still has.
   */
  private static boolean waitsIn(ChatStore.Chat existing, TurnStore.Waiting waiting) {
    var held = waiting.computer();
    return held != null
        && held.present()
        && existing.harness().equals(waiting.agent())
        && existing.project().equals(held.project())
        && existing.workspace().equals(held.workspace());
  }

  private Object threadLock(String threadId) {
    return threadLocks.computeIfAbsent(threadId, ignored -> new Object());
  }
}
