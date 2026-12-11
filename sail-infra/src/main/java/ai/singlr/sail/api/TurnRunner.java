/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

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

  private final MessagingRouter.Stores stores;
  private final TurnStore turnStore;
  private final ChatOfThread seam;
  private final ThreadTurns.WorkspaceFinder workspaces;
  private final ThreadTurnTap tap;
  private final TurnSettling settling;
  private final BooleanSupplier closing;
  private final ConcurrentHashMap<String, Object> threadLocks = new ConcurrentHashMap<>();

  TurnRunner(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      ChatOfThread seam,
      ThreadTurns.WorkspaceFinder workspaces,
      ThreadTurnTap tap,
      BooleanSupplier closing) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.seam = Objects.requireNonNull(seam, "seam");
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.tap = Objects.requireNonNull(tap, "tap");
    this.closing = Objects.requireNonNull(closing, "closing");
    this.settling = new TurnSettling(stores, turnStore, seam, tap, this::threadLock);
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
    if (thread.value().agent() != null && !stores.agents().mayDirect(personId, threadId)) {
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
   * Stops the thread's open turn for {@code personId}, asked again here whether they may direct:
   * what was true when they asked may not be by the time the thread's lock is theirs.
   */
  private void stopFor(String personId, String threadId) {
    if (stores.agents().mayDirect(personId, threadId)) {
      seam.stopThread(threadId);
    }
  }

  private void startLocked(String threadId) {
    var waitingOpt =
        closing.getAsBoolean() ? Optional.<TurnStore.Waiting>empty() : turnStore.waiting(threadId);
    if (waitingOpt.isEmpty()) {
      return;
    }
    var waiting = waitingOpt.get();
    var session = ensureSession(waiting);
    if (session == null || closing.getAsBoolean()) {
      return;
    }
    var handedTo = waiting.messages().getLast().seq();
    var claimedOpt =
        turnStore.claim(threadId, waiting.agent(), session, waiting.agentHanded(), handedTo);
    if (claimedOpt.isEmpty()) {
      return;
    }
    var claimed = claimedOpt.get();
    var clientId = ThreadWorkspaces.clientIdOf(claimed.turnId());
    try {
      seam.say(session, ThreadWorkspaces.batch(claimed.handed()), clientId);
    } catch (ApiException | IllegalArgumentException refused) {
      if (!seam.sent(session, clientId) && turnStore.unclaim(threadId, claimed.turn())) {
        stores.messages().note(threadId, waiting.agent(), refused.getMessage());
      }
    }
  }

  /**
   * The conversation to hand {@code waiting}'s turn to: the thread's open one while it is the
   * agent's, in the channel's project and in a workspace its owner still has; otherwise it is ended
   * and one is opened in the workspace the owner has now. Null, the reason noted to the thread,
   * when the workspace cannot be found, an open conversation then left as it is, or the owner has
   * none.
   */
  private String ensureSession(TurnStore.Waiting waiting) {
    var existing = seam.openSession(waiting.threadId()).orElse(null);
    String workspace;
    try {
      workspace =
          workspaces
              .find(waiting.ownerId(), waiting.channelName(), waiting.workspace())
              .orElse(null);
    } catch (ApiException | IllegalArgumentException refused) {
      stores.messages().note(waiting.threadId(), waiting.agent(), refused.getMessage());
      return null;
    }
    if (existing != null) {
      if (existing.harness().equals(waiting.agent())
          && existing.project().equals(waiting.channelName())
          && existing.workspace().equals(workspace)) {
        return existing.id();
      }
      seam.end(existing.id());
    }
    if (workspace == null) {
      stores
          .messages()
          .note(
              waiting.threadId(),
              waiting.agent(),
              ThreadWorkspaces.noWorkspaceSentence(
                  stores.fdes(), waiting.ownerId(), waiting.channelName(), waiting.agent()));
      return null;
    }
    try {
      var session =
          seam.open(
              waiting.threadId(),
              waiting.ownerId(),
              waiting.channelName(),
              workspace,
              waiting.agent(),
              ThreadWorkspaces.hasStoredLogin(stores.fdes(), waiting.ownerId(), waiting.agent()));
      tap.track(session);
      return session;
    } catch (ApiException | IllegalArgumentException refused) {
      stores.messages().note(waiting.threadId(), waiting.agent(), refused.getMessage());
      return null;
    }
  }

  private Object threadLock(String threadId) {
    return threadLocks.computeIfAbsent(threadId, ignored -> new Object());
  }
}
