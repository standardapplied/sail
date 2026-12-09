/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;

/**
 * Coordinates agent turns in messaging threads over the shared chat engine ({@link ChatOfThread})
 * and {@link TurnStore}. Requests never wait for an agent: posts, interrupts and settlements hand
 * work to the configured {@link Executor}, serialized per thread without ever taking a thread lock
 * from inside {@link ThreadTurnTap}.
 */
public final class ThreadTurns implements MessagingRouter.Turns, AutoCloseable {

  /** One page of a {@code steps} message's backing chat items, with the current stream position. */
  public record Steps(List<Map<String, Object>> items, Long next, long seq) {}

  /** Locates an owner's workspace in {@code project}, or empty when they have none. */
  @FunctionalInterface
  interface WorkspaceFinder {
    Optional<String> find(String ownerId, String project);
  }

  private final MessagingRouter.Stores stores;
  private final TurnStore turnStore;
  private final ChatOfThread seam;
  private final Executor executor;
  private final WorkspaceFinder workspaces;
  private final ThreadTurnTap tap;
  private final TurnSettling settling;
  private final ConcurrentHashMap<String, Object> threadLocks = new ConcurrentHashMap<>();
  private final PeriodicPass sweepPass;
  private volatile boolean closing;

  /**
   * Builds and wires a production {@link ThreadTurns}: installs its tap on {@code chats} (call
   * before {@link ChatHost#start}) and subscribes to {@link StreamHub#onPersonEnded}.
   */
  public static ThreadTurns open(
      MessagingRouter.Stores stores, ChatHost chats, Sqlite db, BoxInstances instances) {
    Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(chats, "chats");
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(instances, "instances");
    var turns =
        new ThreadTurns(
            stores,
            new TurnStore(db, stores.streamLog()),
            chats.forThreads(),
            task -> Thread.ofVirtual().name("sail-thread-turn").start(task),
            ThreadWorkspaces.finder(instances),
            Thread::sleep);
    chats.logs().setTap(turns.tap());
    stores.hub().onPersonEnded(turns::settle);
    return turns;
  }

  ThreadTurns(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      ChatOfThread seam,
      Executor executor,
      WorkspaceFinder workspaces,
      RoomWakeReactor.Delay wordsDelay) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.seam = Objects.requireNonNull(seam, "seam");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.tap =
        new ThreadTurnTap(stores, turnStore, this::wake, stores.clock()::instant, wordsDelay);
    this.settling =
        new TurnSettling(turnStore, seam, tap, stores.clock()::instant, this::threadLock);
    this.sweepPass = new PeriodicPass("thread-turns", this::settleNow);
  }

  ThreadTurnTap tap() {
    return tap;
  }

  /** Starts the periodic settlement pass catching roster or membership changes made out-of-band. */
  public void start(Duration interval) {
    sweepPass.start(interval);
  }

  /**
   * Sail is stopping: from now on no turn is started, so the turns the chat host cuts as it stops
   * leave their waiting messages for the next start ({@link #recover}), not for a process this sail
   * would start and abandon.
   */
  @Override
  public void close() {
    closing = true;
    sweepPass.close();
  }

  @Override
  public void posted(String threadId, String authorId, boolean now) {
    executor.execute(() -> onPost(threadId, authorId, now));
  }

  /** Schedules a turn start attempt for {@code threadId} on the executor. */
  public void wake(String threadId) {
    executor.execute(() -> start(threadId));
  }

  @Override
  public void settle() {
    executor.execute(this::settleNow);
  }

  /**
   * Reconciles unowned turns/conversations, unclaims turns interrupted before the chat logged their
   * message, and wakes every thread with waiting messages. Call after {@link ChatHost#start} and
   * before {@link ChatHost#deliverWaiting}, so no message left waiting in a conversation that
   * should have ended (its agent taken out, its owner gone) is delivered.
   */
  public void recover() {
    settling.settle();
    settling.undoUnsaid();
    for (var threadId : turnStore.waitingThreads()) {
      wake(threadId);
    }
  }

  @Override
  public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
    var thread = authorizeInterrupt(stores.threads(), personId, threadId);
    if (thread.value().agent() != null) {
      executor.execute(
          () -> {
            synchronized (threadLock(threadId)) {
              stopFor(personId, threadId);
            }
          });
    }
    return thread;
  }

  @Override
  public Map<String, Object> turnOf(ThreadStore.Thread thread) {
    return tap.turnOf(thread);
  }

  @Override
  public Steps steps(String personId, String threadId, String messageId, long after) {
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
    return new Steps(page.items(), page.next(), ref.seq());
  }

  /** One settling pass, now ({@link TurnSettling#settle}). */
  void settleNow() {
    settling.settle();
  }

  private void onPost(String threadId, String authorId, boolean now) {
    synchronized (threadLock(threadId)) {
      if (now) {
        stopFor(authorId, threadId);
      }
      startLocked(threadId);
    }
  }

  /**
   * Stops the thread's open turn for {@code personId}, asked again here whether they may direct:
   * what was true when they asked may not be by the time the thread's lock is theirs.
   */
  private void stopFor(String personId, String threadId) {
    if (stores.threads().mayDirect(personId, threadId)) {
      seam.openSession(threadId).map(ChatStore.Chat::id).ifPresent(seam::stop);
    }
  }

  private void start(String threadId) {
    synchronized (threadLock(threadId)) {
      startLocked(threadId);
    }
  }

  private void startLocked(String threadId) {
    var waitingOpt = closing ? Optional.<TurnStore.Waiting>empty() : turnStore.waiting(threadId);
    if (waitingOpt.isEmpty()) {
      return;
    }
    var waiting = waitingOpt.get();
    if (waiting.messages().stream().noneMatch(TurnStore.WaitingMessage::mayDirect)) {
      return;
    }
    var session = ensureSession(waiting);
    if (session == null || closing) {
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
      seam.say(session, ThreadWorkspaces.batch(waiting.messages()), clientId);
    } catch (ApiException | IllegalArgumentException refused) {
      if (!seam.sent(session, clientId) && turnStore.unclaim(threadId, claimed.turn())) {
        turnStore.note(threadId, waiting.agent(), refused.getMessage());
      }
    }
  }

  private String ensureSession(TurnStore.Waiting waiting) {
    var existing = seam.openSession(waiting.threadId()).orElse(null);
    if (existing != null && existing.harness().equals(waiting.agent())) {
      return existing.id();
    }
    if (existing != null) {
      seam.end(existing.id());
    }
    String workspace;
    try {
      workspace = workspaces.find(waiting.ownerId(), waiting.channelName()).orElse(null);
    } catch (ApiException | IllegalArgumentException refused) {
      turnStore.note(waiting.threadId(), waiting.agent(), refused.getMessage());
      return null;
    }
    if (workspace == null) {
      turnStore.note(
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
      turnStore.note(waiting.threadId(), waiting.agent(), refused.getMessage());
      return null;
    }
  }

  private Object threadLock(String threadId) {
    return threadLocks.computeIfAbsent(threadId, ignored -> new Object());
  }

  static Positioned<ThreadStore.Thread> authorizeInterrupt(
      ThreadStore threads, String personId, String threadId) {
    var thread = threads.thread(personId, threadId);
    if (thread.value().agent() != null && !threads.mayDirect(personId, threadId)) {
      throw new MessagingRefusedException("Only someone who directs this thread's agent stops it.");
    }
    return thread;
  }
}
