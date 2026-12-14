/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Task;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Objects;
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
 * A computer that shares its owner's workspace is only told. Each thread is decided under the lock
 * its make takes, when free ({@link ComputerStarts#tryExclusive}): one a make holds waits for the
 * next pass. A computer that goes, or stops counting to its owner's cap, wakes the threads waiting
 * on it. A failure decides nothing and is said on the server's log, again each {@link
 * ComputerRules#LOG_AGAIN} while it lasts.
 */
final class ComputerLifecycle {

  private final ComputerStore store;
  private final ComputerMaker maker;
  private final ComputerStarts starts;
  private final InstantSource clock;
  private final ComputerMemory memory;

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

  private void sweepAll() {
    var now = clock.instant();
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
      starts.tryExclusive(each.threadId(), () -> tend(each, seen, now));
    }
  }

  /**
   * Decides {@code listed}, listed before Incus was read, by {@code seen}, under its thread's lock:
   * read again there, and left as it is when it changed since it was listed (a start, a stop or a
   * make that ended while Incus was read), so no word older than the store's is acted on.
   */
  private void tend(ComputerStore.Tended listed, ComputerMaker.Seen seen, Instant now) {
    try {
      var fresh = store.tended(listed.threadId());
      if (fresh.isEmpty() || !fresh.get().computer().equals(listed.computer())) {
        return;
      }
      var tended = fresh.get();
      var computer = tended.computer();
      var place = new ComputerMaker.Place(computer.project(), computer.workspace());
      var running = seen.running().get(place);
      if (running == null
          || !computer.shared() && !tended.threadId().equals(seen.threads().get(place))) {
        goneOnceMore(tended);
        return;
      }
      memory.found(tended.threadId());
      var seenAs = running ? ComputerStore.State.RUNNING : ComputerStore.State.STOPPED;
      if (computer.state() != seenAs) {
        store.moved(tended.threadId(), computer.state(), seenAs);
        freedWhenStopped(tended, seenAs);
      }
      if (!computer.shared()) {
        decide(tended, place, running, seen, now);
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
      ComputerMaker.Seen seen,
      Instant now)
      throws Exception {
    var busy = tended.turnOpen() || seen.attended().contains(place);
    if (busy) {
      memory.held(tended.threadId(), now);
    }
    var free = !busy && seen.unattended().isEmpty();
    if (running && !tended.ownerActs()) {
      stop(tended, place);
    } else if (free
        && done(tended, now)
        && memory.mayRetire(tended.threadId(), seen.kept().contains(place), now)) {
      retire(tended, place, running, now);
    } else if (running
        && free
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
   * first, in the words for why ({@link ComputerRules#keptNote}), once for its task's stage as the
   * store records it with the note ({@link ComputerStore#keptTold}): not again at each look, nor
   * after a restart, which a mark on the workspace alone could not promise.
   */
  private void retire(
      ComputerStore.Tended tended, ComputerMaker.Place place, boolean running, Instant now)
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
    store.keptTold(tended.threadId(), tended.stageAt(), ComputerRules.keptNote(kept.get().why()));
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

  private static boolean done(ComputerStore.Tended tended, Instant now) {
    return (tended.stage() == Task.Stage.DONE || tended.stage() == Task.Stage.DROPPED)
        && tended.stageAt().plus(ComputerRules.DONE_KEPT).compareTo(now) <= 0;
  }
}
