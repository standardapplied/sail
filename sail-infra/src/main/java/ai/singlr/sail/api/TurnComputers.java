/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TemplateViews;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * Threads' computers as {@link ThreadTurns} holds them: which computer an agent's turn runs in, for
 * {@link TurnRunner} (the workspace a thread bound before V5 shares with its owner's other threads
 * while it is theirs, rule 9, else the thread's own, asked for as its owner, {@link
 * ComputerStarts#forTurn}, when none runs); their starts ({@link ComputerStarts}), their owners'
 * stops and deletes ({@link ComputerEnds}) and their lifecycle ({@link ComputerLifecycle}).
 */
final class TurnComputers implements ComputerDoors {

  /** Soft hook invoked under the thread computer's exclusive lock right before an agent turn. */
  @FunctionalInterface
  interface PreTurnHook {
    PreTurnHook NONE = (threadId, project, workspace, ownerId, turnId, agent) -> {};

    void beforeTurn(
        String threadId,
        String project,
        String workspace,
        String ownerId,
        String turnId,
        String agent);
  }

  /** Prefix of {@code user.sail.thread} labels on reusable per-person sign-in containers. */
  static final String SIGN_IN_TAG_PREFIX = SignInComputers.SIGN_IN_TAG_PREFIX;

  private final MessagingRouter.Stores stores;
  private final ThreadTurns.WorkspaceHolder holder;
  private final ThreadMachines machines;
  private final ComputerStarts computers;
  private final ComputerEnds ends;
  private final ComputerLifecycle lifecycle;
  private final SignInComputers signIn;
  private final Map<String, String> said = new ConcurrentHashMap<>();

  /**
   * @param machines the box's side, which makes them as their owners
   * @param executor where a make runs, off any request
   * @param wake wakes a thread's waiting turn once its computer's make or start has ended
   */
  TurnComputers(
      MessagingRouter.Stores stores,
      ThreadTurns.WorkspaceHolder holder,
      ThreadMachines machines,
      Executor executor,
      Consumer<String> wake) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.holder = Objects.requireNonNull(holder, "holder");
    this.machines = Objects.requireNonNull(machines, "machines");
    this.computers =
        new ComputerStarts(
            stores.computers(),
            machines.maker(),
            machines.people(),
            machines.runningCap(),
            executor,
            wake,
            machines.defaultTemplateWarming());
    this.lifecycle =
        new ComputerLifecycle(stores.computers(), machines.maker(), computers, stores.clock());
    this.ends =
        new ComputerEnds(
            stores.computers(), machines.maker(), computers, lifecycle, holder, executor);
    this.signIn = new SignInComputers(stores, holder, machines.maker(), computers, lifecycle);
  }

  /** Whether a thread's computer is still its owner's ({@link ThreadTurns#holds}). */
  boolean holds(String ownerId, String project, String workspace, String threadId) {
    return holder.holds(ownerId, project, workspace, threadId);
  }

  @Override
  public Positioned<ComputerStore.Begun> start(String personId, String threadId) {
    return computers.start(personId, threadId, null, null);
  }

  @Override
  public void requireUsableRunner(String personId, String runnerId) {
    ThreadSandboxStart.requireUsableRunner(stores, machines.maker(), personId, runnerId);
  }

  @Override
  public TemplateViews.ResolvedTemplate preflightThreadStart(
      String personId, String channelId, String runnerId, String template) {
    return ThreadSandboxStart.preflight(
        stores, machines.maker(), computers, personId, channelId, runnerId, template);
  }

  @Override
  public Created<ThreadStore.Thread> createThreadAndStartInTx(
      String personId,
      String channelId,
      String runnerId,
      boolean keepAlive,
      TemplateViews.ResolvedTemplate preflighted,
      Supplier<Created<ThreadStore.Thread>> creator) {
    return ThreadSandboxStart.createAndBeginInTx(
        stores, machines.maker(), computers, personId, runnerId, keepAlive, preflighted, creator);
  }

  @Override
  public void scheduleThreadStart(String threadId) {
    computers.schedule(threadId);
  }

  @Override
  public Positioned<ComputerStore.Begun> start(
      String personId, String threadId, String runnerId, Boolean keepAlive) {
    requireUsableRunner(personId, runnerId);
    return computers.start(personId, threadId, runnerId, keepAlive);
  }

  @Override
  public Positioned<Map<String, Object>> setKeepAlive(
      String personId, String threadId, boolean keepAlive) {
    return ends.setKeepAlive(personId, threadId, keepAlive);
  }

  @Override
  public Positioned<ComputerStore.Begun> stop(String personId, String threadId) {
    return ends.stop(personId, threadId);
  }

  @Override
  public Positioned<Map<String, Object>> holdings(String personId, String threadId) {
    return ends.holdings(personId, threadId);
  }

  @Override
  public Positioned<ComputerStore.Begun> delete(String personId, String threadId, String confirm) {
    return ends.delete(personId, threadId, confirm);
  }

  @Override
  public SignInPlace prepareSignIn(String personId, String harness, String threadId) {
    return signIn.prepare(personId, harness, threadId);
  }

  static String signInWorkspaceName(String personId) {
    return SignInComputers.signInWorkspaceName(personId);
  }

  /** {@link ComputerStarts#recover}. */
  void recover() {
    computers.recover();
  }

  /** How often the computer lifecycle sweep runs. */
  Duration sweepInterval() {
    return ComputerRules.PASS;
  }

  /** One lifecycle pass ({@link ComputerLifecycle#sweep}). */
  void sweep() {
    lifecycle.sweep();
  }

  /** {@link ComputerLifecycle#ownersGone}. */
  void ownersGone() {
    lifecycle.ownersGone();
  }

  /**
   * The computer {@code waiting}'s turn runs in: the workspace the thread shares with its owner's
   * other threads while it is still theirs (rule 9), else the thread's own while it runs. Null when
   * it has none running: a shared one not found now is left for the lifecycle to say gone (Incus
   * may list it without its keys once); one starting or failed waits, the failed one for its owner;
   * otherwise one is asked for, with no note, or the thread is told why none can be had, once for
   * each cause.
   */
  ThreadStore.Computer of(TurnStore.Waiting waiting) {
    var computer = waiting.computer();
    if (computer != null && computer.present() && computer.shared()) {
      return holder.holds(waiting.ownerId(), computer.project(), computer.workspace(), null)
          ? computer
          : null;
    }
    if (computer != null && computer.present() && computer.state() != ComputerStore.State.STOPPED) {
      return computer.state() == ComputerStore.State.RUNNING ? computer : null;
    }
    var refusal = computers.forTurn(waiting.threadId(), waiting.ownerId());
    if (refusal.isEmpty()) {
      said.remove(waiting.threadId());
      return null;
    }
    var words =
        refusal
            .get()
            .inThread(
                Harnesses.displayName(waiting.agent()),
                ThreadWorkspaces.ownerName(stores.fdes(), waiting.ownerId()));
    if (!words.equals(said.put(waiting.threadId(), words))) {
      stores.messages().note(waiting.threadId(), waiting.agent(), words);
    }
    return null;
  }

  /**
   * Runs {@code work} under thread {@code threadId}'s computer's lock ({@link
   * ComputerStarts#exclusive}).
   */
  void exclusive(String threadId, Runnable work) {
    computers.exclusive(threadId, work);
  }

  /**
   * Runs {@code work} under thread {@code threadId}'s computer's lock with request-bounded waiting
   * ({@link ComputerStarts#underLock}).
   */
  void underLock(String threadId, Runnable work) {
    computers.underLock(
        threadId,
        () -> {
          work.run();
          return null;
        });
  }

  void beforeTurn(
      String threadId,
      String project,
      String workspace,
      String ownerId,
      String turnId,
      String agent) {
    machines.preTurn().beforeTurn(threadId, project, workspace, ownerId, turnId, agent);
  }
}
