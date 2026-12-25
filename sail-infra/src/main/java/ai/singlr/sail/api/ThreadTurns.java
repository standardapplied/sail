/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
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

  /**
   * Whether workspace {@code workspace} of {@code project} is still {@code ownerId}'s, as a thread
   * keeps the workspace it shares with its owner's other threads: not once it is gone, or its name
   * is another person's; and, for thread {@code threadId}'s own computer (null for a shared one),
   * only while it is labelled for that thread.
   */
  @FunctionalInterface
  interface WorkspaceHolder {
    boolean holds(String ownerId, String project, String workspace, String threadId);
  }

  /**
   * Starts the periodic settlement pass on {@code interval}, returning the action that stops it.
   */
  @FunctionalInterface
  interface PassRunner {
    Runnable start(Runnable pass, Duration interval);
  }

  private final MessagingRouter.Stores stores;
  private final Executor executor;
  private final ThreadTurnTap tap;
  private final TurnRunner runner;
  private final TurnComputers computers;
  private final ThreadAsks asks;
  private final PassRunner passRunner;
  private Runnable stopPass = () -> {};
  private volatile boolean closing;

  ThreadTurns(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      ChatOfThread seam,
      Executor executor,
      WorkspaceHolder holder,
      ThreadMachines machines,
      Gathering.Delay wordsDelay,
      PassRunner passRunner) {
    this.stores = Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(turnStore, "turnStore");
    Objects.requireNonNull(seam, "seam");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.passRunner = Objects.requireNonNull(passRunner, "passRunner");
    this.asks = new ThreadAsks(stores, turnStore.asks(), seam);
    this.tap =
        new ThreadTurnTap(
            stores,
            turnStore,
            this::wake,
            stores.clock()::instant,
            wordsDelay,
            asks,
            executor,
            this::endSignedOutThenWake);
    this.computers =
        new TurnComputers(
            stores,
            Objects.requireNonNull(holder, "holder"),
            Objects.requireNonNull(machines, "machines"),
            executor,
            this::wake);
    this.runner =
        new TurnRunner(stores, turnStore, seam, computers, tap, () -> closing, this::wake);
  }

  @Override
  public void underLock(String threadId, Runnable work) {
    computers.underLock(threadId, work);
  }

  @Override
  public boolean holds(String ownerId, String project, String workspace, String threadId) {
    return computers.holds(ownerId, project, workspace, threadId);
  }

  @Override
  public ComputerDoors computers() {
    return computers;
  }

  @Override
  public void ensureLocalSignInAuthMount(String container, String personId) {
    tap.policy().ensureLocalSignInAuthMount(container, personId);
  }

  @Override
  public boolean captureLocalSignInAuth(String container, String personId, String harness) {
    return tap.policy().captureLocalSignInAuth(container, personId, harness);
  }

  @Override
  public void onSignInCompletedForThread(String threadId, String harness) {
    if (threadId == null) {
      return;
    }
    tap.policy().seedThreadPersonAuth(threadId);
    runner.endSessionsForHarness(threadId, harness);
  }

  ThreadTurnTap tap() {
    return tap;
  }

  ThreadAsks asks() {
    return asks;
  }

  /**
   * Starts the periodic settlement pass catching roster or membership changes made out-of-band, on
   * {@code interval}, and the pass that keeps threads' computers ({@link ComputerLifecycle}).
   */
  public synchronized void start(Duration interval) {
    if (!closing) {
      stopPass.run();
      var settling = passRunner.start(this::settleNow, interval);
      var keeping = passRunner.start(computers::sweep, computers.sweepInterval());
      stopPass =
          () -> {
            settling.run();
            keeping.run();
          };
    }
  }

  /**
   * Sail is stopping: from now on no turn is started, so the turns the chat host cuts as it stops
   * leave their waiting messages for the next start ({@link #recover}), not for a process this sail
   * would start and abandon.
   */
  @Override
  public synchronized void close() {
    closing = true;
    stopPass.run();
    stopPass = () -> {};
  }

  @Override
  public void posted(String threadId, String authorId, boolean now) {
    executor.execute(() -> runner.onPost(threadId, authorId, now));
  }

  /** Schedules a turn start attempt for {@code threadId} on the executor. */
  public void wake(String threadId) {
    executor.execute(() -> runner.start(threadId));
  }

  private void endSignedOutThenWake(String session, String threadId) {
    executor.execute(
        () -> {
          runner.underLocks(threadId, () -> runner.seam().end(session));
          runner.start(threadId);
        });
  }

  TurnRunner runner() {
    return runner;
  }

  boolean isClosing() {
    return closing;
  }

  @Override
  public void settle() {
    executor.execute(this::settleNow);
  }

  /**
   * Makes again the threads' computers a restart left starting, reconciles unowned
   * turns/conversations, unclaims turns interrupted before the chat logged their message, and wakes
   * every thread with waiting messages. Call after {@link ChatHost#start} and before {@link
   * ChatHost#deliverWaiting}, so no message left waiting in a conversation that should have ended
   * (its agent taken out, its owner gone) is delivered.
   */
  public void recover() {
    computers.recover();
    runner.recover(this::wake);
  }

  @Override
  public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
    var thread = TurnRunner.authorizeInterrupt(stores, personId, threadId);
    if (thread.value().turnOpen() || !thread.value().agents().isEmpty()) {
      executor.execute(() -> runner.stop(personId, threadId));
    }
    return thread;
  }

  @Override
  public Map<String, Object> turnOf(ThreadStore.Thread thread) {
    return tap.turnOf(thread);
  }

  @Override
  public Steps steps(String personId, String threadId, String messageId, long after) {
    return runner.steps(personId, threadId, messageId, after);
  }

  @Override
  public ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
      String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply) {
    return asks.answer(personId, threadId, messageId, clientId, reply);
  }

  /**
   * One settling pass, now ({@link TurnSettling#settle}), and the computers of owners no longer in
   * their threads stopped ({@link ComputerLifecycle#ownersGone}).
   */
  void settleNow() {
    runner.settle();
    computers.ownersGone();
  }
}
