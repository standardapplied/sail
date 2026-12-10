/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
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
   * Locates an owner's workspace in {@code project}, {@code bound} (the thread's computer, null
   * before its first turn) while they still have it, or empty when they have none.
   */
  @FunctionalInterface
  interface WorkspaceFinder {
    Optional<String> find(String ownerId, String project, String bound);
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
  private final WorkspaceFinder workspaces;
  private final ThreadAsks asks;
  private final PassRunner passRunner;
  private Runnable stopPass = () -> {};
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
            Thread::sleep,
            (pass, interval) -> PeriodicPass.start("thread-turns", pass, interval));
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
      RoomWakeReactor.Delay wordsDelay,
      PassRunner passRunner) {
    this.stores = Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(turnStore, "turnStore");
    Objects.requireNonNull(seam, "seam");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.passRunner = Objects.requireNonNull(passRunner, "passRunner");
    this.asks = new ThreadAsks(stores, turnStore.asks(), seam);
    this.tap =
        new ThreadTurnTap(
            stores, turnStore, this::wake, stores.clock()::instant, wordsDelay, asks::record);
    this.runner = new TurnRunner(stores, turnStore, seam, workspaces, tap, () -> closing);
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
  }

  @Override
  public boolean holds(String ownerId, String project, String workspace) {
    return workspaces.find(ownerId, project, workspace).filter(workspace::equals).isPresent();
  }

  ThreadTurnTap tap() {
    return tap;
  }

  /** Starts the periodic settlement pass catching roster or membership changes made out-of-band. */
  public synchronized void start(Duration interval) {
    if (!closing) {
      stopPass.run();
      stopPass = passRunner.start(this::settleNow, interval);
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
    runner.recover(this::wake);
  }

  @Override
  public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
    var thread = TurnRunner.authorizeInterrupt(stores, personId, threadId);
    if (thread.value().agent() != null) {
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

  /** One settling pass, now ({@link TurnSettling#settle}). */
  void settleNow() {
    runner.settle();
  }
}
