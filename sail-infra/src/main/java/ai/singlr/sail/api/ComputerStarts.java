/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadStore;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;

/**
 * Begins a thread's computer for its owner, and makes or starts it off the request (rules 6 and 7):
 * a request, or the turn that needs it, is decided and written at once ({@link
 * ComputerStore#begin}), and the make runs on the executor as the thread's owner, their credentials
 * and their labels, never the caller's nor an admin's. One make or start of a thread runs at a
 * time, under the thread's own lock, which {@link ComputerLifecycle} takes too; a restart finds
 * what it left {@code starting} and makes it again ({@link #recover}). Whatever it ends in, the
 * thread's waiting turn is woken.
 */
final class ComputerStarts {

  static final String NOT_OWNER = "Only this thread's owner starts its computer.";

  /** A request that found the thread's computer held by a make, a stop or the lifecycle's pass. */
  static final String BUSY = "This thread's computer is busy: look again in a moment.";

  /** How many locks threads' computers share, a thread's by its id's hash: a bounded set. */
  private static final int LOCKS = 256;

  private final ComputerStore store;
  private final ComputerMaker maker;
  private final Function<String, Optional<Actor>> people;
  private final Executor executor;
  private final Consumer<String> wake;
  private final int runningCap;
  private final ReentrantLock[] locks = new ReentrantLock[LOCKS];
  private final Map<String, String> lastFailure = new ConcurrentHashMap<>();

  /**
   * @param people the actor each person acts as, by id, while they may act on this box
   * @param runningCap how many computers of their own a person has starting or running at most
   * @param wake wakes a thread's waiting turn once its computer's make or start has ended
   */
  ComputerStarts(
      ComputerStore store,
      ComputerMaker maker,
      Function<String, Optional<Actor>> people,
      int runningCap,
      Executor executor,
      Consumer<String> wake) {
    this.store = Objects.requireNonNull(store, "store");
    this.maker = Objects.requireNonNull(maker, "maker");
    this.people = Objects.requireNonNull(people, "people");
    this.runningCap = runningCap;
    this.executor = Objects.requireNonNull(executor, "executor");
    this.wake = Objects.requireNonNull(wake, "wake");
    for (var i = 0; i < LOCKS; i++) {
      locks[i] = new ReentrantLock();
    }
  }

  /**
   * {@code POST /v1/threads/{t}/computer:start} by {@code personId}, the bound actor: their
   * thread's computer begun, or as it is when it is starting or running already.
   */
  Positioned<ComputerStore.Begun> start(String personId, String threadId) {
    while (true) {
      var owned = store.owned(personId, threadId, NOT_OWNER);
      var held = owned.value().computer();
      if (held != null && held.state().up()) {
        return new Positioned<>(new ComputerStore.Begun(held, false, 0L), owned.seq());
      }
      refused(owned.value(), Actor.current())
          .ifPresent(
              refusal -> {
                throw refusal.toOwner();
              });
      try {
        var begun = begin(personId, owned.value());
        schedule(threadId);
        return begun;
      } catch (ComputerStore.Changed changed) {
        continue;
      }
    }
  }

  /**
   * Asks for thread {@code threadId}'s computer for its owner {@code ownerId}, as them, when its
   * agent's turn needs it: begun when it can be, nothing when it is starting or its owner no longer
   * acts here; what refuses it otherwise, for the thread to be told.
   */
  Optional<ComputerRefusal> forTurn(String threadId, String ownerId) {
    var owner = people.apply(ownerId);
    if (owner.isEmpty()) {
      return Optional.empty();
    }
    return Actor.call(
        owner.get(),
        () -> {
          try {
            var owned = store.owned(ownerId, threadId, NOT_OWNER).value();
            var refusal = refused(owned, owner.get());
            if (refusal.isEmpty()) {
              begin(ownerId, owned);
              schedule(threadId);
            }
            return refusal;
          } catch (MessagingNotFoundException
              | MessagingRefusedException
              | ComputerStore.Changed gone) {
            return Optional.empty();
          } catch (ComputerStore.OverCap over) {
            return Optional.of(new ComputerRefusal.OverCap(over));
          } catch (ComputerStore.NameTaken taken) {
            return Optional.of(new ComputerRefusal.NameTaken(taken));
          }
        });
  }

  /**
   * Begins {@code owned}'s computer for its owner {@code personId}: a new one only as {@link
   * #refused} decided on one; {@link ComputerStore.Changed} when it went since it was read.
   */
  private Positioned<ComputerStore.Begun> begin(String personId, ComputerStore.Owned owned) {
    var made = made(owned.computer());
    return store.begin(
        personId,
        owned.threadId(),
        ComputerRules.namesOf(
            made ? owned.computer().project() : owned.project(), owned.threadId()),
        runningCap,
        !made);
  }

  /** Whether {@code held} is a computer a start starts again rather than one it makes anew. */
  private static boolean made(ThreadStore.Computer held) {
    return held != null
        && held.present()
        && (held.shared() || held.state() != ComputerStore.State.FAILED);
  }

  /** Wakes thread {@code threadId}'s waiting turn: its computer went, so it asks for another. */
  void woken(String threadId) {
    wake.accept(threadId);
  }

  /**
   * One of person {@code ownerId}'s computers stopped counting to their cap: their threads that may
   * wait for one are woken, each to ask for its computer again.
   */
  void freed(String ownerId) {
    store.waitingOf(ownerId).forEach(wake);
  }

  /** Makes again every computer a restart left {@code starting}, so none stays so for ever. */
  void recover() {
    store.starting().forEach(threadId -> executor.execute(() -> run(threadId)));
  }

  /** Runs {@code work} on thread {@code threadId}'s computer alone: no make or start meanwhile. */
  void exclusive(String threadId, Runnable work) {
    var lock = lock(threadId);
    lock.lock();
    try {
      work.run();
    } finally {
      lock.unlock();
    }
  }

  /**
   * As {@link #exclusive}, answering what {@code work} answers, for a request: the lock is waited
   * for {@link ComputerRules#REQUEST_WAIT} at most (a make may hold it for minutes), and refused as
   * busy after, so no request outwaits its client.
   */
  <T> T underLock(String threadId, Supplier<T> work) {
    var lock = lock(threadId);
    try {
      if (!lock.tryLock(ComputerRules.REQUEST_WAIT.toMillis(), TimeUnit.MILLISECONDS)) {
        throw new MessagingConflictException(BUSY);
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new MessagingConflictException(BUSY);
    }
    try {
      return work.get();
    } finally {
      lock.unlock();
    }
  }

  /**
   * As {@link #exclusive}, but only when nothing holds thread {@code threadId}'s lock now (a make
   * may hold it for minutes): whether {@code work} ran.
   */
  boolean tryExclusive(String threadId, Runnable work) {
    var lock = lock(threadId);
    if (!lock.tryLock()) {
      return false;
    }
    try {
      work.run();
      return true;
    } finally {
      lock.unlock();
    }
  }

  /**
   * Why {@code owned}'s computer is not begun for {@code owner}: any needs the project it is a
   * workspace of and Access's word that its owner enters it, as a member of the channel when it is
   * a workspace of the channel's Environment (rule 5: membership is the grant), plainly when it is
   * another project's (a workspace shared from before, rule 9); a new one also a name Incus takes,
   * a box that makes computers and a template version to clone.
   */
  private Optional<ComputerRefusal> refused(ComputerStore.Owned owned, Actor owner) {
    var held = owned.computer();
    var made = made(held);
    var place =
        made
            ? new ComputerMaker.Place(held.project(), held.workspace())
            : new ComputerMaker.Place(owned.project(), ComputerRules.nameOf(owned.threadId()));
    if (place.project() == null || !maker.hasProject(place.project())) {
      return Optional.of(new ComputerRefusal.NoEnvironment());
    }
    var entering = entering(owner, owned, place, made && held.shared());
    if (entering.isPresent()) {
      return entering;
    }
    if (made) {
      return Optional.empty();
    }
    if (ComputerRules.namesOf(place.project(), owned.threadId()).isEmpty()) {
      return Optional.of(new ComputerRefusal.NameTooLong());
    }
    return switch (maker.readiness(place.project())) {
      case ComputerMaker.Ready ready -> Optional.empty();
      case ComputerMaker.NoTemplate none -> Optional.of(new ComputerRefusal.NoTemplate());
      case ComputerMaker.Unavailable unavailable ->
          Optional.of(new ComputerRefusal.Unavailable(unavailable.words()));
    };
  }

  /**
   * Access's word that {@code owner} enters {@code place}, {@code owned}'s thread's computer: as a
   * member of the channel when it is a workspace of the channel's Environment of its own (rule 5:
   * membership is the grant), plainly when it is one its owner's threads share ({@code shared}) or
   * another project's (rule 9). Empty when they may; a project they do not see is no Environment.
   */
  static Optional<ComputerRefusal> entering(
      Actor owner, ComputerStore.Owned owned, ComputerMaker.Place place, boolean shared) {
    var workspace = Resources.workspace(place.workspace(), place.project(), owner.handle());
    return switch (Access.decide(
        owner,
        Action.ENTER_WORKSPACE,
        place.project().equals(owned.project()) && !shared
            ? Resources.throughChannel(workspace)
            : workspace)) {
      case Decision.Allowed allowed -> Optional.empty();
      case Decision.Refused refused ->
          Optional.of(new ComputerRefusal.NotAllowed(refused.refusal()));
      case Decision.NotFound notFound -> Optional.of(new ComputerRefusal.NoEnvironment());
    };
  }

  /**
   * Runs thread {@code threadId}'s make or start, once it is begun: after a begin that found it up
   * already, it finds nothing starting to make ({@link #run}) and only wakes the turn.
   */
  private void schedule(String threadId) {
    executor.execute(() -> run(threadId));
  }

  private void run(String threadId) {
    exclusive(threadId, () -> store.job(threadId).ifPresent(this::bringUp));
    wake.accept(threadId);
  }

  /**
   * Makes or starts {@code job}'s computer as its owner: running once it is, gone when it shared
   * its owner's workspace and that is gone, and otherwise failed, with why, for its owner alone.
   */
  private void bringUp(ComputerStore.Job job) {
    var computer = job.computer();
    var place = new ComputerMaker.Place(computer.project(), computer.workspace());
    try {
      var owner =
          people
              .apply(job.ownerId())
              .orElseThrow(
                  () ->
                      new IllegalArgumentException(
                          "This thread's owner may no longer act on this box."));
      var version =
          Actor.call(
              owner, () -> maker.bringUp(place, job.threadId(), job.title(), computer.shared()));
      store.ran(job.threadId(), job.attempt(), version);
      lastFailure.remove(job.threadId());
    } catch (ComputerMaker.Gone gone) {
      store.moved(job.threadId(), ComputerStore.State.STARTING, ComputerStore.State.GONE);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      var reason = reasonOf(failed);
      var again = reason.equals(lastFailure.put(job.threadId(), reason));
      store.failed(job.threadId(), job.attempt(), reason, again ? null : ComputerRules.FAILED_NOTE);
      freed(job.ownerId());
    }
  }

  /**
   * {@code failed} in words a person reads: its own when it was written for one (a refusal, words
   * with their remedy, a busy box), else the runner's, the failure itself to the server's log.
   */
  static String reasonOf(Exception failed) {
    if (failed instanceof ApiException
        || failed instanceof IllegalArgumentException
        || failed instanceof Remedied
        || failed instanceof Workspaces.Busy) {
      return failed.getMessage();
    }
    ApiLog.unexpected("a thread's computer", failed);
    return PtyAdmission.Unavailable.UNFINISHED;
  }

  private ReentrantLock lock(String threadId) {
    return locks[Math.floorMod(threadId.hashCode(), LOCKS)];
  }
}
