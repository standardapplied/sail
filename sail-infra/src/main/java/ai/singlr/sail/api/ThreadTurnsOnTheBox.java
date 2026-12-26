/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.PersonAuthBundle;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.mainloop.CompanySkill;
import ai.singlr.sail.mainloop.OfficeSkill;
import ai.singlr.sail.mainloop.TurnLifecycle;
import ai.singlr.sail.runner.CompositeComputerMaker;
import ai.singlr.sail.runner.CompositeDocumentBackend;
import ai.singlr.sail.runner.CompositeSnapshotBackend;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerRpc;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.function.Function;

/**
 * The production {@link ThreadTurns}, wired to this box's chats, database, Incus, unified runner
 * registry ({@link CompositeComputerMaker} + {@link ai.singlr.sail.runner.HybridChatOfThread}),
 * pre-turn auto-checkpoints ({@link CheckpointService#autoHook}), and capability/routine policy
 * ({@link ChannelTurnPolicy} + {@link CapabilityMaterializer}).
 */
public final class ThreadTurnsOnTheBox {

  private ThreadTurnsOnTheBox() {}

  /**
   * Builds and wires a production {@link ThreadTurns} using default runner sinks, default
   * automation stores, and {@code checkpointShell} for pre-turn auto-checkpoints and container
   * capability materialization.
   */
  public static ThreadTurns open(
      MessagingRouter.Stores stores,
      ChatHost chats,
      Sqlite db,
      BoxInstances instances,
      ThreadMachines machines,
      ShellExec checkpointShell) {
    Objects.requireNonNull(checkpointShell, "checkpointShell");
    return open(
        stores,
        chats,
        db,
        instances,
        machines,
        RunnerRegistry.defaultSinks(stores.runners()::markOffline),
        SailApiServer.Automation.open(stores),
        checkpointShell);
  }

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
   * pre-turn auto-checkpoints and {@link CapabilityMaterializer} (when {@code shell != null}), and
   * subscribes to {@link StreamHub#onPersonEnded}.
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
    return open(
        stores,
        chats,
        db,
        instances,
        machines,
        runnerRegistry,
        automation,
        shell,
        TurnLifecycle.NOOP,
        null);
  }

  /**
   * Builds and wires a production {@link ThreadTurns} with live main-loop {@code lifecycle} hooks
   * and an optional {@code companySocket} resolver for {@code SAIL_COMPANY_SOCKET} injection.
   */
  public static ThreadTurns open(
      MessagingRouter.Stores stores,
      ChatHost chats,
      Sqlite db,
      BoxInstances instances,
      ThreadMachines machines,
      RunnerRegistry runnerRegistry,
      SailApiServer.Automation automation,
      ShellExec shell,
      TurnLifecycle lifecycle,
      Function<String, String> companySocket) {
    Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(chats, "chats");
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(instances, "instances");
    Objects.requireNonNull(machines, "machines");
    Objects.requireNonNull(runnerRegistry, "runnerRegistry");
    Objects.requireNonNull(automation, "automation");
    Objects.requireNonNull(lifecycle, "lifecycle");
    var documentBackend =
        shell != null
            ? new CompositeDocumentBackend(
                new IncusDocumentBackend(shell), stores.runners(), runnerRegistry)
            : null;
    var withHook =
        shell != null
            ? machines.withPreTurn(
                CheckpointService.autoHook(
                    new CheckpointStore(db, stores.clock()),
                    new CompositeSnapshotBackend(
                        new SnapshotManager(shell), stores.runners(), runnerRegistry),
                    documentBackend,
                    stores.streamLog(),
                    stores.clock()))
            : machines;
    var compositeMachines =
        new ThreadMachines(
            new CompositeComputerMaker(withHook.maker(), stores.runners(), runnerRegistry),
            withHook.people(),
            withHook.runningCap(),
            withHook.defaultTemplateWarming(),
            withHook.preTurn());
    var materializer =
        shell != null
            ? new CapabilityMaterializer(
                automation.skills(),
                automation.integrations(),
                Map.of("sail-company", CompanySkill.SKILL_MD, "sail-office", OfficeSkill.SKILL_MD))
            : null;
    if (materializer != null) {
      chats.getLaunch().useMcpConfig(materializer::mcpConfigPath);
    }
    if (companySocket != null) {
      chats.getLaunch().useCompanySocket(companySocket);
    }
    var policy =
        new ChannelTurnPolicy(
            db,
            automation.routines(),
            automation.integrations(),
            stores.messages(),
            stores.clock(),
            materializer,
            shell,
            lifecycle,
            stores.runners(),
            runnerRegistry);
    var ingest =
        new RemoteTurnIngest(
            new ChatStore(db),
            chats.logs(),
            stores.runners(),
            runnerRegistry,
            authCapturer(stores, runnerRegistry));
    runnerRegistry.setTurnEventSink(ingest::onTurnEvent);
    runnerRegistry.setOnConnect(ingest::reconcile);
    var turns =
        new ThreadTurns(
            stores,
            new TurnStore(db, stores.streamLog()),
            chats
                .forThreads()
                .withRemote(
                    stores.runners(),
                    runnerRegistry,
                    stores.fdes().logins(),
                    chats.logs(),
                    companySocket != null),
            task -> Thread.ofVirtual().name("sail-thread-turn").start(task),
            ThreadWorkspaces.holder(instances, stores.runners(), runnerRegistry),
            compositeMachines,
            Thread::sleep,
            (pass, interval) -> PeriodicPass.start("thread-turns", pass, interval));
    turns.asks().usePolicy(policy);
    chats.logs().setTap(turns.tap());
    stores.hub().onPersonEnded(turns::settle);
    return turns;
  }

  static java.util.function.BiConsumer<String, String> authCapturer(
      MessagingRouter.Stores stores, RunnerRegistry registry) {
    return (runnerId, threadId) -> captureRemoteAuthAsync(stores, registry, runnerId, threadId);
  }

  static void captureRemoteAuthAsync(
      MessagingRouter.Stores stores, RunnerRegistry registry, String runnerId, String threadId) {
    Thread.ofVirtual()
        .name("sail-remote-auth-capture")
        .start(
            () ->
                captureRemoteAuth(
                    stores, registry, runnerId, threadId, PersonAuthStore.onThisBox()));
  }

  static void captureRemoteAuth(
      MessagingRouter.Stores stores,
      RunnerRegistry registry,
      String runnerId,
      String threadId,
      PersonAuthStore personAuth) {
    var runner = stores.runners().findById(runnerId).orElse(null);
    if (runner == null || runner.kind() != RunnerStore.Kind.CLOUD_INCUS) {
      return;
    }
    var ownerId = stores.runners().threadOwner(threadId).orElse(null);
    if (ownerId == null) {
      return;
    }
    try {
      var owned = stores.computers().owned(ownerId, threadId, "owner").value();
      var computer = owned.computer();
      if (computer == null || !computer.present() || !runnerId.equals(computer.runnerId())) {
        return;
      }
      var res =
          RunnerRpc.invoke(
              registry,
              runnerId,
              "auth.capture",
              Map.of(
                  "project",
                  computer.project(),
                  "workspace",
                  computer.workspace(),
                  "thread_id",
                  threadId),
              Duration.ofSeconds(15));
      if (res.get("files") instanceof Map<?, ?> files && !files.isEmpty()) {
        var updated = PersonAuthBundle.unpack(personAuth.personDir(ownerId), files);
        if (updated > 0) {
          var now = stores.clock().instant();
          for (var harness : java.util.List.of("claude-code", "codex", "antigravity")) {
            AgentAuthStore.recordCaptured(
                stores.db(),
                stores.streamLog(),
                ownerId,
                harness,
                stores.fdes().logins(),
                personAuth,
                now);
          }
        }
      }
    } catch (Exception ignored) {
      var unused = ignored;
    }
  }
}
