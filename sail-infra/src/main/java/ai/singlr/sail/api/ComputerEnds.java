/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ComputerEnd;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.Executor;

/**
 * A thread's computer stopped or deleted by its owner, from the thread (V8 rule 16, which reverses
 * V5 rule 14): each decided and answered at once, and done off the request, as this box's
 * machinery, under the thread's lock ({@link ComputerStarts#exclusive}), the thread then told
 * ({@code computer.changed}). A stop is asked of a running computer no agent's turn is in; a delete
 * only of a stopped one, and only when a look at what it holds ({@link Holdings}), made in the
 * request, finds nothing a delete would lose, or what it finds is what its owner confirmed losing
 * ({@code confirm}, the word {@link #holdings} answered). A computer its owner's threads share (V5
 * rule 9, and the workspaces the switch made threads of) is stopped and deleted alike: it is its
 * owner's workspace, and the thread is where they reach it. Either, done or not, ends with the
 * thread told its computer as it is then, so whoever waits on it is told.
 */
final class ComputerEnds {

  static final String NOT_OWNER_STOPS = "Only this thread's owner stops its computer.";
  static final String NOT_OWNER_DELETES = "Only this thread's owner deletes its computer.";

  static final String STOP_FIRST = "Stop this thread's computer before deleting it.";

  static final String TURN_OPEN =
      "An agent is working in this thread's computer: stop its turn first.";

  /**
   * A look at a thread's stopped computer: the computer looked at, at the cursor it is true at,
   * whether its owner's threads share it, and what it holds.
   */
  private record Looked(
      Positioned<ThreadStore.Computer> computer, boolean shared, Holdings holdings) {}

  private final ComputerStore store;
  private final ComputerMaker maker;
  private final ComputerStarts starts;
  private final ComputerLifecycle lifecycle;
  private final ThreadTurns.WorkspaceHolder holder;
  private final Executor executor;

  /**
   * @param lifecycle the pass that keeps computers, told of each look, which starts a stopped one
   */
  ComputerEnds(
      ComputerStore store,
      ComputerMaker maker,
      ComputerStarts starts,
      ComputerLifecycle lifecycle,
      ThreadTurns.WorkspaceHolder holder,
      Executor executor) {
    this.store = Objects.requireNonNull(store, "store");
    this.maker = Objects.requireNonNull(maker, "maker");
    this.starts = Objects.requireNonNull(starts, "starts");
    this.lifecycle = Objects.requireNonNull(lifecycle, "lifecycle");
    this.holder = Objects.requireNonNull(holder, "holder");
    this.executor = Objects.requireNonNull(executor, "executor");
  }

  /**
   * {@code PUT /v1/threads/{t}/computer/keep-alive} by {@code personId}, the bound actor: flips
   * whether idle eviction leaves this thread's sandbox running or stops it.
   */
  Positioned<Map<String, Object>> setKeepAlive(
      String personId, String threadId, boolean keepAlive) {
    var updated = store.setKeepAlive(personId, threadId, keepAlive);
    return new Positioned<>(
        MessagingObjects.ownComputerObject(
            updated.value().computer(), updated.value().reason(), updated.value().ended()),
        updated.seq());
  }

  /**
   * {@code POST /v1/threads/{t}/computer:stop} by {@code personId}, the bound actor: their thread's
   * running computer stopped off the request ({@code begun}), or as it is when stopped already.
   */
  Positioned<ComputerStore.Begun> stop(String personId, String threadId) {
    var owned = store.owned(personId, threadId, NOT_OWNER_STOPS);
    var held = present(owned.value(), "This thread has no computer to stop.");
    switch (held.state()) {
      case STOPPED -> {
        return new Positioned<>(new ComputerStore.Begun(held, false, 0L), owned.seq());
      }
      case STARTING ->
          throw new MessagingConflictException(
              "This thread's computer is starting: stop it once it runs.");
      case FAILED ->
          throw new MessagingConflictException(
              "This thread's computer could not start, so it is not running.");
      default -> {}
    }
    requireTheirs(personId, owned.value(), held);
    if (store.turnIn(held.project(), held.workspace())) {
      throw new MessagingConflictException(TURN_OPEN);
    }
    executor.execute(
        () -> starts.exclusive(threadId, () -> stopNow(threadId, owned.value().ownerId(), held)));
    return new Positioned<>(new ComputerStore.Begun(held, true, 0L), owned.seq());
  }

  /**
   * {@code GET /v1/threads/{t}/computer/holdings} by {@code personId}: what deleting their thread's
   * stopped computer would lose, looked at now under the thread's lock, and the word that confirms
   * losing it ({@link Holdings#confirm}).
   */
  Positioned<Map<String, Object>> holdings(String personId, String threadId) {
    var looked = looked(personId, threadId);
    var holdings = looked.holdings();
    var computer = looked.computer().value();
    var body = new LinkedHashMap<String, Object>();
    body.put("thread_id", threadId);
    body.put("computer", MessagingObjects.computerObject(computer));
    body.put("shared", looked.shared());
    body.put(
        "repositories", holdings.repositories().stream().map(ComputerEnds::repository).toList());
    holdings.unread().ifPresent(why -> body.put("unread", why));
    body.put("confirm", holdings.confirm(computer.since()));
    return new Positioned<>(body, looked.computer().seq());
  }

  /** The look at thread {@code threadId}'s stopped computer, made now under the thread's lock. */
  private Looked looked(String personId, String threadId) {
    var asked = deletable(personId, threadId);
    return starts.underLock(threadId, () -> look(personId, threadId, asked.value()));
  }

  /**
   * A repository as the look says it: its path, {@code missing} when it is not there, and each kind
   * of work it holds by the first it holds and how many: {@code uncommitted}, {@code untracked},
   * {@code stashes}, {@code unpushed}, a kind it holds none of left out.
   */
  private static Map<String, Object> repository(Holdings.Repository repository) {
    var map = new LinkedHashMap<String, Object>();
    map.put("path", repository.path());
    if (repository.missing()) {
      map.put("missing", true);
    }
    listed(map, "uncommitted", repository.uncommitted());
    listed(map, "untracked", repository.untracked());
    listed(map, "stashes", repository.stashes());
    listed(map, "unpushed", repository.unpushed());
    return map;
  }

  private static void listed(Map<String, Object> map, String key, Holdings.Listed listed) {
    if (listed.count() > 0) {
      map.put(key, Map.of("shown", listed.shown(), "count", listed.count()));
    }
  }

  /**
   * {@code POST /v1/threads/{t}/computer:delete} by {@code personId}: their thread's stopped
   * computer deleted off the request ({@code begun}) when a look made now finds nothing a delete
   * would lose, or finds what {@code confirm} (null for none) says its owner confirmed; refused
   * otherwise, naming what it holds.
   */
  Positioned<ComputerStore.Begun> delete(String personId, String threadId, String confirm) {
    var looked = looked(personId, threadId);
    var held = looked.computer().value();
    var holdings = looked.holdings();
    if (!holdings.nothing() && !holdings.confirm(held.since()).equals(confirm)) {
      throw new ApiException(
          ErrorCode.WORKSPACE_HOLDS_WORK,
          confirm == null
              ? "This thread's computer is not deleted: "
                  + holdings.said()
                  + ". Delete computer in the thread shows what it holds and deletes it once you"
                  + " confirm."
              : "This thread's computer is not deleted: what it holds changed since you looked. Now "
                  + holdings.said()
                  + ". Delete computer in the thread looks again.");
    }
    var word = holdings.confirm(held.since());
    executor.execute(
        () -> starts.exclusive(threadId, () -> deleteNow(threadId, personId, held, word)));
    return new Positioned<>(new ComputerStore.Begun(held, true, 0L), looked.computer().seq());
  }

  /** Thread {@code threadId}'s stopped computer as its owner {@code personId} may delete it. */
  private Positioned<ThreadStore.Computer> deletable(String personId, String threadId) {
    var owned = store.owned(personId, threadId, NOT_OWNER_DELETES);
    var held = stopped(owned);
    requireTheirs(personId, owned.value(), held);
    return new Positioned<>(held, owned.seq());
  }

  /** {@code owned}'s computer, refused unless it is stopped. */
  private static ThreadStore.Computer stopped(Positioned<ComputerStore.Owned> owned) {
    var held = present(owned.value(), "This thread has no computer to delete.");
    switch (held.state()) {
      case RUNNING -> throw new MessagingConflictException(STOP_FIRST);
      case STARTING ->
          throw new MessagingConflictException(
              "This thread's computer is starting: stop it once it runs, then delete it.");
      case FAILED -> throw new MessagingConflictException(ThreadComputers.COULD_NOT_START);
      default -> {}
    }
    return held;
  }

  /**
   * The look at {@code asked}, under the thread's lock: its row read again there first, and refused
   * as changed when it is not as it was, so no look is made of a computer started meanwhile. Whose
   * it is and whether its owner may enter it were decided as it was asked.
   */
  private Looked look(String personId, String threadId, ThreadStore.Computer asked) {
    var owned = store.owned(personId, threadId, NOT_OWNER_DELETES);
    var now = new Positioned<>(stopped(owned), owned.seq());
    if (!same(now.value(), asked)) {
      throw new ComputerStore.Changed();
    }
    var whose = whose(personId, threadId, asked);
    var holdings =
        WorkspaceDoors.answered(
            () -> {
              try {
                return lifecycle.looking(
                    placeOf(asked), () -> maker.ends().holdings(placeOf(asked), whose));
              } catch (ComputerMaker.Gone gone) {
                throw new ApiException(ErrorCode.CONFLICT, ThreadComputers.GONE);
              } catch (ComputerMaker.Running running) {
                throw new ApiException(ErrorCode.CONFLICT, STOP_FIRST);
              } catch (Workspaces.Busy busy) {
                throw new ApiException(ErrorCode.CONFLICT, ComputerStarts.BUSY);
              }
            });
    return new Looked(now, asked.shared(), holdings);
  }

  /**
   * Stops {@code asked}, owner {@code ownerId}'s, when it is still as it was asked and no turn is
   * in it; the thread is told it stopped, or, when nothing changed, its computer as it is with the
   * reason recorded for its owner.
   */
  private void stopNow(String threadId, String ownerId, ThreadStore.Computer asked) {
    ended(
        threadId,
        ComputerEnd.Verb.STOP,
        () -> {
          if (!still(threadId, asked)) {
            return "This thread's computer changed before it could be stopped.";
          }
          if (store.turnIn(asked.project(), asked.workspace())) {
            return TURN_OPEN;
          }
          maker.ends().stop(placeOf(asked), whose(ownerId, threadId, asked));
          var moved =
              store.moved(threadId, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
          if (moved && !asked.shared()) {
            starts.freed(ownerId);
          }
          return moved ? null : "This thread's computer changed before it could be stopped.";
        });
  }

  /**
   * Deletes {@code asked}, owner {@code ownerId}'s, when it is still as it was when it was looked
   * at, stopped, and a look made again under the workspace's lock the delete holds finds nothing,
   * or what {@code word} confirmed; the thread is told it is gone, or, when nothing changed, its
   * computer as it is with the reason recorded for its owner.
   */
  private void deleteNow(String threadId, String ownerId, ThreadStore.Computer asked, String word) {
    ended(
        threadId,
        ComputerEnd.Verb.DELETE,
        () -> {
          if (!still(threadId, asked)) {
            return "This thread's computer changed before it could be deleted.";
          }
          var moved =
              lifecycle.looking(
                  placeOf(asked),
                  () -> {
                    maker
                        .ends()
                        .delete(
                            placeOf(asked),
                            whose(ownerId, threadId, asked),
                            found -> found.nothing() || found.confirm(asked.since()).equals(word));
                    return store.moved(
                        threadId, ComputerStore.State.STOPPED, ComputerStore.State.GONE);
                  });
          return moved ? null : "This thread's computer changed before it could be deleted.";
        });
  }

  /**
   * A stop or delete off the request: {@code null} when it changed the computer (which told the
   * thread), or the reason it left the computer unchanged.
   */
  @FunctionalInterface
  private interface End {
    String unchanged() throws Exception;
  }

  /**
   * Runs {@code end}; unless it changed thread {@code threadId}'s computer, records why for the
   * owner and tells the thread its computer as it is, whatever ended it: changed meanwhile, found
   * running or gone, holding what was not confirmed, or failing (said on the server's log).
   */
  private void ended(String threadId, ComputerEnd.Verb verb, End end) {
    String reason = null;
    try {
      reason = end.unchanged();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      reason = "This thread's computer was interrupted before it could finish.";
    } catch (ComputerMaker.Gone | ComputerMaker.Running | ComputerMaker.Unconfirmed left) {
      System.err.println(
          "  [thread-computers] " + threadId + ": left as it is: " + left.getMessage());
      reason = left.getMessage();
    } catch (Exception failed) {
      ApiLog.unexpected("a thread's computer left as it is", failed);
      var text = failed.getMessage();
      reason = Strings.isBlank(text) ? "This thread's computer could not finish." : text;
    } finally {
      if (reason != null) {
        store.told(threadId, new ComputerEnd(verb, reason));
      }
    }
  }

  /** Whether thread {@code threadId}'s computer is still {@code asked}, read under its lock. */
  private boolean still(String threadId, ThreadStore.Computer asked) {
    return store.tended(threadId).filter(tended -> same(tended.computer(), asked)).isPresent();
  }

  /**
   * Whether {@code now} is the computer {@code asked} was, in the same state since the same
   * instant: any change of state, a start and a stop between included, moves when it entered it.
   * Its template's current version is the channel's, which says nothing of it.
   */
  private static boolean same(ThreadStore.Computer now, ThreadStore.Computer asked) {
    return now.project().equals(asked.project())
        && now.workspace().equals(asked.workspace())
        && now.state() == asked.state()
        && now.since().equals(asked.since())
        && now.shared() == asked.shared();
  }

  /**
   * Refuses {@code held}, {@code owned}'s computer, as gone when it is no longer its owner's
   * workspace, and in Access's words when its owner may not enter it.
   */
  private void requireTheirs(
      String personId, ComputerStore.Owned owned, ThreadStore.Computer held) {
    if (!holder.holds(
        personId, held.project(), held.workspace(), held.shared() ? null : owned.threadId())) {
      throw new MessagingConflictException(ThreadComputers.GONE);
    }
    ComputerRefusal.entering(Actor.current(), owned, placeOf(held), held.shared())
        .ifPresent(
            refusal -> {
              throw refusal.toOwner();
            });
  }

  private static ThreadStore.Computer present(ComputerStore.Owned owned, String none) {
    var held = owned.computer();
    if (held == null || !held.present()) {
      throw new MessagingConflictException(none);
    }
    return held;
  }

  private static ComputerMaker.Whose whose(
      String ownerId, String threadId, ThreadStore.Computer held) {
    return held.shared()
        ? ComputerMaker.Whose.sharedOf(ownerId)
        : ComputerMaker.Whose.thread(threadId);
  }

  private static ComputerMaker.Place placeOf(ThreadStore.Computer held) {
    return new ComputerMaker.Place(held.project(), held.workspace());
  }
}
