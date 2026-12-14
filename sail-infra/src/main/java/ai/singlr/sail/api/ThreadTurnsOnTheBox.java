/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.runner.CompositeComputerMaker;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;

/**
 * The production {@link ThreadTurns}, wired to this box's chats, database, Incus, and unified
 * runner registry ({@link CompositeComputerMaker} + {@link
 * ai.singlr.sail.runner.HybridChatOfThread}).
 */
public final class ThreadTurnsOnTheBox {

  private ThreadTurnsOnTheBox() {}

  public static ThreadTurns open(
      MessagingRouter.Stores stores,
      ChatHost chats,
      Sqlite db,
      BoxInstances instances,
      ThreadMachines machines) {
    return open(
        stores,
        chats,
        db,
        instances,
        machines,
        RunnerRegistry.defaultSinks(stores.runners()::markOffline));
  }

  public static ThreadTurns open(
      MessagingRouter.Stores stores,
      ChatHost chats,
      Sqlite db,
      BoxInstances instances,
      ThreadMachines machines,
      RunnerRegistry runnerRegistry) {
    Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(chats, "chats");
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(instances, "instances");
    Objects.requireNonNull(machines, "machines");
    Objects.requireNonNull(runnerRegistry, "runnerRegistry");
    var compositeMachines =
        new ThreadMachines(
            new CompositeComputerMaker(machines.maker(), stores.runners(), runnerRegistry),
            machines.people(),
            machines.runningCap(),
            machines.defaultTemplateWarming());
    var turns =
        new ThreadTurns(
            stores,
            new TurnStore(db, stores.streamLog()),
            chats.forThreads().withRemote(stores.runners(), runnerRegistry),
            task -> Thread.ofVirtual().name("sail-thread-turn").start(task),
            ThreadWorkspaces.holder(instances),
            compositeMachines,
            Thread::sleep,
            (pass, interval) -> PeriodicPass.start("thread-turns", pass, interval));
    chats.logs().setTap(turns.tap());
    stores.hub().onPersonEnded(turns::settle);
    return turns;
  }
}
