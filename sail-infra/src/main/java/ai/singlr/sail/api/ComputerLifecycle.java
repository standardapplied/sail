/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Task;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.Callable;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Collectors;

/**
 * Keeps threads' computers to what their threads still need, from what the store and Incus say now,
 * on a pass of its own ({@link ComputerRules#PASS}), as {@link SpecWorkspaces} keeps spec
 * workspaces. Each pass lists the rows, reads every workspace once and tells each thread what
 * changed outside the server (a stop, a start, a delete; a computer of its own only while Incus
 * labels it for its thread); then stops a computer whose owner no longer acts in its thread (rule
 * 11), deletes one whose task was done or dropped {@link ComputerRules#DONE_KEPT} ago when it holds
 * nothing unpushed, else keeps it and looks again each {@link ComputerRules#KEPT_RECHECK} (rule
 * 10), and stops one idle {@link ComputerRules#IDLE} (rule 12): no turn open and nobody at it
 * ({@link Presence}), asked again under the workspace's lock with the stop. When who is at the
 * computers cannot be read, none is stopped idle or retired, and no idle time starts again for it.
 * A place an owner's look had started while the pass read Incus, or has looked at since ({@link
 * #looking}), is left for the next pass, with every thread that uses it: Incus's word of it is
 * older than the look, which wrote nothing. A computer that shares its owner's workspace is only
 * told. Each thread is decided under the lock its make takes, when free ({@link
 * ComputerStarts#tryExclusive}): one a make holds waits for the next pass. A computer that goes, or
 * stops counting to its owner's cap, wakes the threads waiting on it. A failure decides nothing and
 * is said on the server's log, again each {@link ComputerRules#LOG_AGAIN} while it lasts.
 */
final class ComputerLifecycle {

  /**
   * The looks at a place: how many are under way, and the turn the last one ended at ({@link
   * #lookTurns}).
   */
  private record Looks(int underWay, long ended) {}

  /** Idle duration before a standalone per-person sign-in container is stopped. */
  static final Duration SIGN_IN_IDLE = Duration.ofMinutes(15);

  private final ComputerStore store;
  private final ComputerMaker maker;
  private final ComputerStarts starts;
  private final InstantSource clock;
  private final ComputerMemory memory;
  private final AtomicLong lookTurns = new AtomicLong();
  private final Map<ComputerMaker.Place, Looks> looks = new ConcurrentHashMap<>();
  private final Map<ComputerMaker.Place, Instant> signInIdleSince = new ConcurrentHashMap<>();

  /**
   * {@code clock}, the store's own, is read once here as this process's start, which an idle time
   * counts from.
   */
  ComputerLifecycle(
      ComputerStore store, ComputerMaker maker, ComputerStarts starts, InstantSource clock) {
    this.store = Objects.requireNonNull(store, "store");
    this.maker = Objects.requireNonNull(maker, "maker");
    this.starts = Objects.requireNonNull(starts, "starts");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.memory = new ComputerMemory(clock);
  }

  /** One pass over every running or stopped computer, as this box's machinery; never throws. */
  void sweep() {
    Actor.run(Actor.system(), this::sweepAll);
  }

  /**
   * Stops, at once, each running computer whose owner no longer acts in its thread: what a removal
   * from a channel or the roster settles, without waiting for the pass. Never throws.
   */
  void ownersGone() {
    Actor.run(
        Actor.system(),
        () -> {
          List<ComputerStore.Tended> listed;
          try {
            listed = store.tended();
          } catch (RuntimeException failed) {
            memory.logAgain(
                "", "could not stop the computers of owners gone: " + failed.getMessage());
            return;
          }
          listed.stream()
              .filter(ComputerLifecycle::ownerless)
              .forEach(
                  each ->
                      starts.tryExclusive(each.threadId(), () -> stopOwnerless(each.threadId())));
        });
  }

  /**
   * Runs {@code look}, which starts stopped {@code place} for an owner's look at it and stops it
   * again after, holding the workspace's lock but not the lock of every thread that uses it: no
   * pass decides {@code place} on a read of Incus made while a look of it was under way, which
   * would take it for running.
   */
  <T> T looking(ComputerMaker.Place place, Callable<T> look) throws Exception {
    looks.merge(place, new Looks(1, 0L), (was, one) -> new Looks(was.underWay() + 1, was.ended()));
    try {
      return look.call();
    } finally {
      looks.computeIfPresent(
          place, (at, was) -> new Looks(was.underWay() - 1, lookTurns.incrementAndGet()));
    }
  }

  /** Whether a look at {@code place} is under way, or ended after turn {@code read}. */
  private boolean lookedAt(ComputerMaker.Place place, long read) {
    var at = looks.get(place);
    return at != null && (at.underWay() > 0 || at.ended() > read);
  }

  private void sweepAll() {
    var now = clock.instant();
    var read = lookTurns.get();
    ComputerMaker.Seen seen;
    List<ComputerStore.Tended> listed;
    try {
      listed = store.tended();
      seen = maker.seen();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return;
    } catch (Exception unread) {
      memory.logAgain("", "could not read this box's workspaces: " + unread.getMessage());
      return;
    }
    memory.forgetAllBut(
        listed.stream().map(ComputerStore.Tended::threadId).collect(Collectors.toSet()));
    seen.unattended()
        .ifPresent(
            why ->
                memory.logAgain(
                    "",
                    "could not read who is at the computers, so none is stopped idle or"
                        + " retired: "
                        + why));
    for (var each : listed) {
      starts.tryExclusive(each.threadId(), () -> tend(each, seen, read, now));
    }
    tendSignInContainers(seen, now);
    looks.values().removeIf(at -> at.underWay() == 0 && at.ended() <= read);
  }

  /** Resets idle tracking for a standalone sign-in container that just issued a fresh ticket. */
  void touchSignIn(ComputerMaker.Place place) {
    signInIdleSince.remove(place);
  }

  private void tendSignInContainers(ComputerMaker.Seen seen, Instant now) {
    signInIdleSince.keySet().retainAll(seen.running().keySet());
    if (seen.unattended().isPresent()) {
      return;
    }
    for (var entry : seen.threads().entrySet()) {
      var place = entry.getKey();
      var tag = entry.getValue();
      if (tag == null || !tag.startsWith(TurnComputers.SIGN_IN_TAG_PREFIX)) {
        continue;
      }
      if (!Boolean.TRUE.equals(seen.running().get(place)) || seen.attended().contains(place)) {
        signInIdleSince.remove(place);
        continue;
      }
      var since = signInIdleSince.computeIfAbsent(place, ignored -> now);
      if (Duration.between(since, now).compareTo(SIGN_IN_IDLE) >= 0) {
        starts.tryExclusive(
            tag,
            () -> {
              try {
                if (maker.rest(place, tag)) {
                  signInIdleSince.remove(place);
                }
              } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
              } catch (Exception failed) {
                memory.logAgain(tag, "sign-in container left running: " + failed.getMessage());
              }
            });
      }
    }
  }

  /**
   * Decides {@code listed}, listed before Incus was read, by {@code seen}, read at look turn {@code
   * read}, under its thread's lock: read again there, and left as it is when it changed since it
   * was listed (a start, a stop or a make that ended while Incus was read), or when its place was
   * looked at since Incus was read, so no word older than the store's, or than a look, is acted on.
   */
  private void tend(ComputerStore.Tended listed, ComputerMaker.Seen seen, long read, Instant now) {
    try {
      var fresh = store.tended(listed.threadId());
      if (fresh.isEmpty() || !fresh.get().computer().equals(listed.computer())) {
        return;
      }
      var tended = fresh.get();
      var computer = tended.computer();
      var place = new ComputerMaker.Place(computer.project(), computer.workspace());
      if (lookedAt(place, read)) {
        return;
      }
      if (computer.runnerId() != null && seen.unreachableRunners().contains(computer.runnerId())) {
        return;
      }
      var scoped = seen.forRunner(computer.runnerId());
      var running = scoped.running().get(place);
      if (running == null
          || !computer.shared() && !tended.threadId().equals(scoped.threads().get(place))) {
        goneOnceMore(tended);
        return;
      }
      memory.found(tended.threadId());
      var seenAs = running ? ComputerStore.State.RUNNING : ComputerStore.State.STOPPED;
      var effectiveSince = computer.since();
      if (computer.state() != seenAs) {
        store.moved(tended.threadId(), computer.state(), seenAs);
        freedWhenStopped(tended, seenAs);
        effectiveSince = now;
      }
      if (!computer.shared()) {
        decide(tended, place, running, effectiveSince, scoped, now);
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      memory.logAgain(listed.threadId(), "left as it is: " + failed.getMessage());
    }
  }

  /**
   * A computer Incus did not list as its thread's is gone only when the pass before did not either:
   * Incus lists a workspace another change holds with none of its keys, which is no workspace once.
   * One gone wakes its thread, whose turn asks for another, and frees its owner's cap.
   */
  private void goneOnceMore(ComputerStore.Tended tended) {
    if (memory.missedFirst(tended.threadId())) {
      return;
    }
    if (store.moved(tended.threadId(), tended.computer().state(), ComputerStore.State.GONE)) {
      starts.woken(tended.threadId());
      freedWhenStopped(tended, ComputerStore.State.GONE);
    }
  }

  private void decide(
      ComputerStore.Tended tended,
      ComputerMaker.Place place,
      boolean running,
      Instant effectiveSince,
      ComputerMaker.Seen seen,
      Instant now)
      throws Exception {
    var busy = tended.turnOpen() || seen.attended().contains(place);
    if (busy) {
      memory.held(tended.threadId(), now);
    }
    var free = !busy && seen.unattended().isEmpty();
    var retireDue =
        free && !tended.computer().keepAlive()
            ? retireMark(tended, running, effectiveSince, now)
            : Optional.<Instant>empty();
    if (running && !tended.ownerActs()) {
      stop(tended, place);
    } else if (retireDue.isPresent()
        && memory.mayRetire(tended.threadId(), seen.kept().contains(place), now)) {
      retire(tended, place, running, retireDue.get(), now);
    } else if (running
        && free
        && !tended.computer().keepAlive()
        && memory.idleSince(tended).plus(ComputerRules.IDLE).compareTo(now) <= 0) {
      rest(tended, place, now);
    }
  }

  /**
   * Stops {@code tended}'s idle computer unless someone came to it since the pass read the box
   * ({@link ComputerMaker#rest}), which holds it from {@code now} on as finding them would.
   */
  private void rest(ComputerStore.Tended tended, ComputerMaker.Place place, Instant now)
      throws Exception {
    if (maker.rest(place, tended.threadId())) {
      stopped(tended);
    } else {
      memory.held(tended.threadId(), now);
    }
  }

  private void stopOwnerless(String threadId) {
    try {
      var tended = store.tended(threadId).filter(ComputerLifecycle::ownerless);
      if (tended.isPresent()) {
        var computer = tended.get().computer();
        stop(tended.get(), new ComputerMaker.Place(computer.project(), computer.workspace()));
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      memory.logAgain(threadId, "not stopped, its owner gone: " + failed.getMessage());
    }
  }

  private void stop(ComputerStore.Tended tended, ComputerMaker.Place place) throws Exception {
    maker.ends().stop(place, ComputerMaker.Whose.thread(tended.threadId()));
    stopped(tended);
  }

  /** Says {@code tended}'s running computer stopped, which frees a place under its owner's cap. */
  private void stopped(ComputerStore.Tended tended) {
    if (store.moved(tended.threadId(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED)) {
      starts.freed(tended.ownerId());
    }
  }

  /**
   * Retires {@code tended}'s computer: deleted, or kept and stopped. The thread is told of a keep
   * first, in the words for why ({@link ComputerRules#keptNote}), once for its retirement mark as
   * the store records it with the note ({@link ComputerStore#keptTold}): not again at each look,
   * nor after a restart, which a mark on the workspace alone could not promise.
   */
  private void retire(
      ComputerStore.Tended tended,
      ComputerMaker.Place place,
      boolean running,
      Instant mark,
      Instant now)
      throws Exception {
    memory.retiring(tended.threadId(), now);
    var kept = maker.retire(place, tended.threadId());
    var was = running ? ComputerStore.State.RUNNING : ComputerStore.State.STOPPED;
    if (kept.isEmpty()) {
      if (store.moved(tended.threadId(), was, ComputerStore.State.GONE) && running) {
        starts.freed(tended.ownerId());
      }
      return;
    }
    store.keptTold(tended.threadId(), mark, ComputerRules.keptNote(kept.get().why()));
    if (running
        && store.moved(
            tended.threadId(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED)) {
      starts.freed(tended.ownerId());
    }
    memory.logAgain(tended.threadId(), "kept, stopped: " + kept.get().detail());
  }

  /** Wakes the owner's waiting threads when a computer of their own stopped counting to the cap. */
  private void freedWhenStopped(ComputerStore.Tended tended, ComputerStore.State now) {
    if (!tended.computer().shared()
        && tended.computer().state() == ComputerStore.State.RUNNING
        && now != ComputerStore.State.RUNNING) {
      starts.freed(tended.ownerId());
    }
  }

  private static boolean ownerless(ComputerStore.Tended tended) {
    return !tended.ownerActs()
        && !tended.computer().shared()
        && tended.computer().state() == ComputerStore.State.RUNNING;
  }

  private static Optional<Instant> retireMark(
      ComputerStore.Tended tended, boolean running, Instant effectiveSince, Instant now) {
    if (tended.routineDesk() || tended.activeRoutineRun()) {
      return Optional.empty();
    }
    if (tended.stage() == Task.Stage.DONE || tended.stage() == Task.Stage.DROPPED) {
      return !tended.stageAt().plus(ComputerRules.DONE_KEPT).isAfter(now)
          ? Optional.of(tended.stageAt())
          : Optional.empty();
    }
    if (tended.ownerDoneAt() != null) {
      var doneRef =
          running
              ? latest(latest(tended.ownerDoneAt(), effectiveSince), tended.lastTurn())
              : latest(tended.ownerDoneAt(), tended.lastTurn());
      return !doneRef.plus(ComputerRules.DONE_KEPT).isAfter(now)
          ? Optional.of(tended.ownerDoneAt())
          : Optional.empty();
    }
    if (running) {
      return Optional.empty();
    }
    var stoppedAt = latest(effectiveSince, tended.lastTurn());
    var ttl =
        tended.routineNewThread() ? ComputerRules.ROUTINE_RUN_KEPT : ComputerRules.STOPPED_KEPT;
    return !stoppedAt.plus(ttl).isAfter(now) ? Optional.of(stoppedAt) : Optional.empty();
  }

  private static Instant latest(Instant a, Instant b) {
    return b != null && b.isAfter(a) ? b : a;
  }
}
