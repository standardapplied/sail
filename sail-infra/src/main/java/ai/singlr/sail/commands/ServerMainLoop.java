/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.api.ProactiveTurns;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.api.ThreadTurns;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.mainloop.MainLoopLifecycle;
import ai.singlr.sail.mainloop.MainLoopOnTheBox;
import ai.singlr.sail.mainloop.SessionPreparer;
import ai.singlr.sail.mainloop.WakeWorker;
import ai.singlr.sail.traces.ColdTraceStore;
import java.nio.file.Path;
import java.util.Objects;
import java.util.function.BiConsumer;
import java.util.function.Function;

/**
 * Thin command-layer adapter for {@link ServerStartCommand} delegating all store and main-loop
 * resource construction to {@link MainLoopOnTheBox}.
 */
final class ServerMainLoop implements AutoCloseable {

  private final MainLoopOnTheBox delegate;

  private ServerMainLoop(MainLoopOnTheBox delegate) {
    this.delegate = delegate;
  }

  static ServerMainLoop open(
      MessagingRouter.Stores messaging,
      SailApiServer.Automation automation,
      ShellExec shell,
      Path locksDir,
      Path companySocketsDir,
      Path tracesDir,
      BiConsumer<String, String> wakeSpawnedChild) {
    Objects.requireNonNull(messaging, "messaging");
    Objects.requireNonNull(automation, "automation");
    Objects.requireNonNull(shell, "shell");
    var oauthClient =
        automation.connectors() != null ? automation.connectors().oauthClient() : null;
    var inputs =
        new MainLoopOnTheBox.Inputs(
            messaging.db(),
            messaging.streamLog(),
            automation.routines(),
            automation.wakes(),
            messaging.clock(),
            shell,
            locksDir,
            companySocketsDir,
            tracesDir,
            wakeSpawnedChild,
            threadId -> messaging.runners().runnerOfThread(threadId).isPresent(),
            oauthClient);
    return new ServerMainLoop(MainLoopOnTheBox.open(inputs));
  }

  MainLoopLifecycle lifecycle() {
    return delegate.lifecycle();
  }

  ColdTraceStore traces() {
    return delegate.traces();
  }

  Function<String, String> companySocketResolver() {
    return delegate.companySocketResolver();
  }

  WakeWorker createWakeWorker(ThreadTurns threadTurns, String leaseOwner) {
    Objects.requireNonNull(threadTurns, "threadTurns");
    var proactive = ProactiveTurns.of(threadTurns);
    return delegate.createWakeWorker(
        SessionPreparer.of(
            (thread, agentId, sessionHarness) ->
                proactive.prepare(thread.id(), agentId, sessionHarness),
            (thread, agentId) -> proactive.prepareContainerOnly(thread.id(), agentId)),
        proactive::dispatch,
        proactive::isClosing,
        leaseOwner);
  }

  @Override
  public void close() {
    delegate.close();
  }
}
