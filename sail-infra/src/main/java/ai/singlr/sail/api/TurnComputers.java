/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.Consumer;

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
  static final String SIGN_IN_TAG_PREFIX = ChannelComputers.SIGN_IN_TAG_PREFIX;

  private final MessagingRouter.Stores stores;
  private final ThreadTurns.WorkspaceHolder holder;
  private final ComputerMaker maker;
  private final ComputerStarts computers;
  private final ComputerEnds ends;
  private final ComputerLifecycle lifecycle;
  private final PreTurnHook preTurn;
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
    this.maker = machines.maker();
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
    this.preTurn = machines.preTurn();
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
    if (runnerId == null) {
      return;
    }
    if (RunnerStore.LOCAL_RUNNER_ID.equals(runnerId)) {
      if (!maker.localAvailable()) {
        throw new MessagingConflictException("Local Incus is not available on this server.");
      }
      return;
    }
    stores.runners().requireUsableBy(personId, runnerId);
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
    var updated = stores.computers().setKeepAlive(personId, threadId, keepAlive);
    return new Positioned<>(
        ai.singlr.sail.store.MessagingObjects.ownComputerObject(
            updated.value().computer(), updated.value().reason(), updated.value().ended()),
        updated.seq());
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
    if (threadId != null) {
      return prepareThreadSignIn(personId, harness, threadId);
    }
    return prepareStandaloneSignIn(personId, harness);
  }

  /** Rejects {@code personal_mac} and revoked runners with exact {@code 409} sign-in copy. */
  static void requireSignInRunner(RunnerStore runners, String runnerId, String harness) {
    var runnerOpt = runners.findById(runnerId);
    if (runnerOpt.filter(r -> r.kind() == RunnerStore.Kind.PERSONAL_MAC).isPresent()) {
      throw new MessagingConflictException(
          "This thread runs on your Mac; sign in to "
              + Harnesses.displayName(harness)
              + " locally on your Mac.");
    }
    if (runnerOpt.isEmpty()) {
      throw new MessagingConflictException(
          "This thread's assigned runner has been revoked; delete this computer first.");
    }
  }

  private SignInPlace prepareThreadSignIn(String personId, String harness, String threadId) {
    var owned =
        stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
    var runnerId = owned.value().runnerId();
    if (runnerId != null) {
      requireSignInRunner(stores.runners(), runnerId, harness);
      var held = owned.value().computer();
      if (held != null && held.state() == ComputerStore.State.RUNNING) {
        return new SignInPlace(held.project(), held.workspace(), owned.seq(), runnerId);
      }
      computers.start(personId, threadId, null);
      computers.runNow(threadId);
      var after =
          stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
      var computer = after.value().computer();
      if (computer == null || computer.state() != ComputerStore.State.RUNNING) {
        var reason = after.value().reason();
        throw new MessagingConflictException(
            reason != null ? reason : ThreadComputers.COULD_NOT_START);
      }
      return new SignInPlace(computer.project(), computer.workspace(), after.seq(), runnerId);
    }
    var held = owned.value().computer();
    var offering = Set.copyOf(AgentAuthStore.projectsOffering(stores.db(), personId, harness));
    if (held != null
        && held.state() == ComputerStore.State.RUNNING
        && offering.contains(held.project())
        && holder.holds(
            personId, held.project(), held.workspace(), held.shared() ? null : threadId)) {
      return new SignInPlace(held.project(), held.workspace(), owned.seq());
    }
    var warm = findWarmSignInPlace(personId, offering);
    if (warm != null) {
      return new SignInPlace(warm.project(), warm.workspace(), owned.seq());
    }
    if (owned.value().project() != null && !offering.contains(owned.value().project())) {
      return prepareStandaloneSignIn(personId, harness);
    }
    computers.start(personId, threadId, null);
    computers.runNow(threadId);
    var after =
        stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
    var computer = after.value().computer();
    if (computer == null || computer.state() != ComputerStore.State.RUNNING) {
      var reason = after.value().reason();
      throw new MessagingConflictException(
          reason != null ? reason : ThreadComputers.COULD_NOT_START);
    }
    return new SignInPlace(computer.project(), computer.workspace(), after.seq());
  }

  private SignInPlace prepareStandaloneSignIn(String personId, String harness) {
    var offeringList = AgentAuthStore.projectsOffering(stores.db(), personId, harness);
    var warm = findWarmSignInPlace(personId, Set.copyOf(offeringList));
    if (warm != null) {
      return warm;
    }
    var project = pickReadySignInProject(offeringList, harness);
    var workspace = signInWorkspaceName(personId);
    var tag = SIGN_IN_TAG_PREFIX + personId;
    var place = new ComputerMaker.Place(project, workspace);
    var actor = Actor.current();
    computers.exclusive(
        tag,
        () -> {
          try {
            Actor.call(actor, () -> maker.bringUp(place, tag, "Agent sign-in", false));
          } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            throw new MessagingConflictException("Sign-in container startup was interrupted.");
          } catch (Exception failed) {
            throw new MessagingConflictException(ComputerStarts.reasonOf(failed));
          }
        });
    lifecycle.touchSignIn(place);
    return new SignInPlace(project, workspace, stores.streamLog().position());
  }

  private String pickReadySignInProject(java.util.List<String> offering, String harness) {
    String firstRefusal = null;
    for (var candidate : offering) {
      if (!maker.hasProject(candidate)) {
        continue;
      }
      var readiness = maker.readiness(candidate);
      if (readiness instanceof ComputerMaker.Ready) {
        return candidate;
      }
      if (firstRefusal == null) {
        firstRefusal =
            readiness instanceof ComputerMaker.Unavailable(var words)
                ? words
                : "The environment for "
                    + Harnesses.displayName(harness)
                    + " has no template built yet.";
      }
    }
    throw new MessagingConflictException(
        firstRefusal != null
            ? firstRefusal
            : "No channel environment on this box offers "
                + Harnesses.displayName(harness)
                + " yet.");
  }

  private SignInPlace findWarmSignInPlace(String personId, Set<String> offering) {
    if (offering.isEmpty()) {
      return null;
    }
    for (var running : AgentAuthStore.runningLocalComputers(stores.db(), personId)) {
      if (offering.contains(running.project())
          && holder.holds(
              personId,
              running.project(),
              running.workspace(),
              running.shared() ? null : running.threadId())) {
        return new SignInPlace(
            running.project(), running.workspace(), stores.streamLog().position());
      }
    }
    return null;
  }

  static String signInWorkspaceName(String personId) {
    return ChannelComputers.signInWorkspaceName(personId);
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
    preTurn.beforeTurn(threadId, project, workspace, ownerId, turnId, agent);
  }
}
