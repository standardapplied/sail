/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.UnsettledTurns;
import java.time.Instant;
import java.util.Objects;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;

/**
 * What ends, closes or undoes the conversations and turns of threads that nothing else will: a
 * conversation whose agent was taken out of its thread or whose owner no longer acts is ended, its
 * process with it; a turn whose chat is gone is closed or undone; a turn its conversation will
 * never open is undone, said so. One pass ({@link #settle}) does all of it from what the stores
 * say, so it is the same whoever asks: a route that took an agent or a member out, the hub when a
 * person ends, the periodic pass that catches what another process did, and a start of sail.
 */
final class TurnSettling {

  private final TurnStore turnStore;
  private final UnsettledTurns unsettled;
  private final ThreadMessages messages;
  private final ChatOfThread seam;
  private final ThreadTurnTap tap;
  private final Supplier<Instant> clock;
  private final Function<String, Object> lockOf;
  private final Consumer<String> wake;

  /**
   * Settles the turns {@code turnStore} holds, over the conversations {@code seam} reaches, on
   * {@code stores}' clock; a turn is undone under its thread's lock ({@code lockOf}), the one a
   * start of its turn holds, and {@code wake} wakes the thread when an unclaimed turn frees it.
   */
  TurnSettling(
      MessagingRouter.Stores stores,
      TurnStore turnStore,
      ChatOfThread seam,
      ThreadTurnTap tap,
      Function<String, Object> lockOf,
      Consumer<String> wake) {
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.unsettled = turnStore.unsettled();
    this.messages = Objects.requireNonNull(stores, "stores").messages();
    this.seam = Objects.requireNonNull(seam, "seam");
    this.tap = Objects.requireNonNull(tap, "tap");
    this.clock = stores.clock()::instant;
    this.lockOf = Objects.requireNonNull(lockOf, "lockOf");
    this.wake = Objects.requireNonNull(wake, "wake");
  }

  /**
   * One pass: ends every conversation whose thread no longer has its agent or whose owner no longer
   * acts (the process ends, the chat cuts its turn, and the tap closes it in the thread), closes or
   * undoes each open turn whose chat was erased, and undoes each turn its conversation will never
   * open.
   */
  void settle() {
    for (var unowned : unsettled.unowned()) {
      seam.end(unowned.session());
    }
    var now = clock.get();
    for (var orphan : unsettled.orphans()) {
      if (orphan.neverOpened()) {
        turnStore.unclaim(orphan.threadId(), orphan.turn());
      } else {
        turnStore.abandon(orphan.threadId(), orphan.turn(), now);
      }
      tap.dropTurn(orphan.threadId() + "." + orphan.turn());
      tap.policy().onTurnFailed(orphan.threadId(), "Turn orphaned because its chat ended.");
    }
    unsettled.unsent().forEach(this::settleNeverTaken);
  }

  /**
   * Undoes each turn that was claimed and never said to its conversation: what a sail that stopped
   * between the two left. Asked at a start, when no turn is being started.
   */
  void undoUnsaid() {
    for (var unsent : unsettled.unsent()) {
      synchronized (lockOf.apply(unsent.threadId())) {
        if (!seam.sent(unsent.session(), ThreadWorkspaces.clientIdOf(unsent.turnId()))) {
          turnStore.unclaim(unsent.threadId(), unsent.turn());
        }
      }
    }
  }

  /**
   * A turn whose message its conversation holds and will never hand on: the process it was said to
   * ended before it took it and none was started for it, so the conversation is at rest with the
   * turn unopened. The conversation is ended, its message with it, and the turn undone, said so:
   * the messages wait for the next one, which starts a conversation anew.
   */
  private void settleNeverTaken(TurnStore.Claimed claimed) {
    synchronized (lockOf.apply(claimed.threadId())) {
      var session = claimed.session();
      if (seam.sent(session, ThreadWorkspaces.clientIdOf(claimed.turnId())) && seam.idle(session)) {
        seam.end(session);
        var reason = ThreadWorkspaces.neverTaken(claimed.agent());
        if (claimed.proactive()) {
          if (turnStore.releaseTurn(claimed.threadId(), claimed.turn(), clock.get())) {
            tap.policy().onTurnFailed(claimed.threadId(), session, reason);
          }
        } else if (turnStore.unclaim(claimed.threadId(), claimed.turn())) {
          messages.note(claimed.threadId(), claimed.agent(), reason);
          tap.policy().onTurnFailed(claimed.threadId(), session, reason);
          wake.accept(claimed.threadId());
        }
      }
    }
  }
}
