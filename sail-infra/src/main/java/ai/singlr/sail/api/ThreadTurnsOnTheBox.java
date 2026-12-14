/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.runner.CompositeComputerMaker;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;

/**
 * The production {@link ThreadTurns}, wired to this box's chats, database, Incus, unified runner
 * registry ({@link CompositeComputerMaker} + {@link ai.singlr.sail.runner.HybridChatOfThread}), and
 * capability/routine policy ({@link ChannelTurnPolicy} + {@link CapabilityMaterializer}).
 */
public final class ThreadTurnsOnTheBox {

  private ThreadTurnsOnTheBox() {}

  /**
   * Builds and wires a production {@link ThreadTurns} using default runner sinks, default
   * automation stores, and no container materialization shell.
   */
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
        RunnerRegistry.defaultSinks(stores.runners()::markOffline),
        SailApiServer.Automation.open(stores),
        null);
  }

  /**
   * Builds and wires a production {@link ThreadTurns}: installs its tap on {@code chats} (call
   * before {@link ChatHost#start}), wires {@code runnerRegistry}, shared {@code automation} stores,
   * and {@link CapabilityMaterializer} (when {@code shell != null}), and subscribes to {@link
   * StreamHub#onPersonEnded}.
   */
  public static ThreadTurns open(
      MessagingRouter.Stores stores,
      ChatHost chats,
      Sqlite db,
      BoxInstances instances,
      ThreadMachines machines,
      RunnerRegistry runnerRegistry,
      SailApiServer.Automation automation,
      ShellExec shell) {
    Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(chats, "chats");
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(instances, "instances");
    Objects.requireNonNull(machines, "machines");
    Objects.requireNonNull(runnerRegistry, "runnerRegistry");
    Objects.requireNonNull(automation, "automation");
    var compositeMachines =
        new ThreadMachines(
            new CompositeComputerMaker(machines.maker(), stores.runners(), runnerRegistry),
            machines.people(),
            machines.runningCap(),
            machines.defaultTemplateWarming());
    var materializer =
        shell != null
            ? new CapabilityMaterializer(automation.skills(), automation.integrations())
            : null;
    if (materializer != null) {
      chats.getLaunch().useMcpConfig(materializer::mcpConfigPath);
    }
    var policy =
        new ChannelTurnPolicy(
            db,
            automation.routines(),
            automation.integrations(),
            stores.messages(),
            stores.clock(),
            materializer,
            shell);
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
    turns.asks().usePolicy(policy);
    chats.logs().setTap(turns.tap());
    stores.hub().onPersonEnded(turns::settle);
    return turns;
  }
}
