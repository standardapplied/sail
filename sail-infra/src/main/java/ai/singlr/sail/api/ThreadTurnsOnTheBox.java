/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;

/** The production {@link ThreadTurns}, wired to this box's chats, database and Incus. */
public final class ThreadTurnsOnTheBox {

  private ThreadTurnsOnTheBox() {}

  /**
   * Builds and wires a production {@link ThreadTurns}: installs its tap on {@code chats} (call
   * before {@link ChatHost#start}) and subscribes to {@link StreamHub#onPersonEnded}. Threads'
   * computers are made by {@code maker}, each as its owner, whom {@code people} says acts as whom.
   */
  public static ThreadTurns open(
      MessagingRouter.Stores stores,
      ChatHost chats,
      Sqlite db,
      BoxInstances instances,
      ThreadMachines machines) {
    Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(chats, "chats");
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(instances, "instances");
    Objects.requireNonNull(machines, "machines");
    var turns =
        new ThreadTurns(
            stores,
            new TurnStore(db, stores.streamLog()),
            chats.forThreads(),
            task -> Thread.ofVirtual().name("sail-thread-turn").start(task),
            ThreadWorkspaces.holder(instances),
            machines,
            Thread::sleep,
            (pass, interval) -> PeriodicPass.start("thread-turns", pass, interval));
    chats.logs().setTap(turns.tap());
    stores.hub().onPersonEnded(turns::settle);
    return turns;
  }
}
