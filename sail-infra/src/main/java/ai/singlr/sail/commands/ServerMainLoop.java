/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.api.ProactiveTurns;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.api.ThreadTurns;
import ai.singlr.sail.api.TurnWords;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.helios.HeliosWakeExecutor;
import ai.singlr.sail.mainloop.MainLoopInputs;
import ai.singlr.sail.mainloop.MainLoopLifecycle;
import ai.singlr.sail.mainloop.MainLoopOnTheBox;
import ai.singlr.sail.mainloop.SessionPreparer;
import ai.singlr.sail.mainloop.WakeWorker;
import ai.singlr.sail.store.TurnItems;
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
      DocumentBackend documents,
      Path locksDir,
      Path companySocketsDir,
      Path tracesDir,
      BiConsumer<String, String> wakeSpawnedChild) {
    Objects.requireNonNull(messaging, "messaging");
    Objects.requireNonNull(automation, "automation");
    Objects.requireNonNull(shell, "shell");
    var oauthClient =
        automation.connectors() != null ? automation.connectors().oauthClient() : null;
    HeliosWakeExecutor.WordsStreamFactory wordsStreamFactory =
        (threadId, agent, turnId) -> {
          var words = TurnWords.of(messaging, threadId, agent, turnId);
          var turnSeq = parseTurnSeq(turnId);
          return new HeliosWakeExecutor.WordsSink() {
            @Override
            public void say(String text) {
              words.say(text);
            }

            @Override
            public void flush() {
              words.flush();
            }

            @Override
            public void doing(String label) {
              if (turnSeq > 0L) {
                TurnItems.updateDoingForThread(
                    messaging.db(),
                    messaging.streamLog(),
                    threadId,
                    turnSeq,
                    label,
                    messaging.clock().instant());
              }
            }
          };
        };
    var inputs =
        new MainLoopInputs(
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
            oauthClient,
            documents,
            wordsStreamFactory);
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

  java.util.Map<String, Object> handleRemoteCompanyCall(
      ai.singlr.sail.store.RunnerStore runners,
      String runnerId,
      java.util.Map<String, Object> params) {
    var threadId = params.get("thread_id") instanceof String t ? t : "";
    var sessionId = params.get("session_id") instanceof String s ? s : "";
    var request = params.get("request") instanceof String r ? r : "";
    if (threadId.isBlank()
        || !runners.runnerOfThread(threadId).filter(runnerId::equals).isPresent()) {
      return java.util.Map.of(
          "response",
          ai.singlr.sail.config.YamlUtil.dumpJson(
              java.util.Map.of(
                  "ok", false, "error", "Runner does not own thread " + threadId + ".")));
    }
    var response = delegate.companySockets().executeRemoteCall(threadId, sessionId, request);
    return java.util.Map.of("response", response);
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

  private static long parseTurnSeq(String turnId) {
    if (turnId == null) {
      return 0L;
    }
    var dot = turnId.lastIndexOf('.');
    if (dot < 0 || dot + 1 >= turnId.length()) {
      return 0L;
    }
    try {
      var parsed = Long.parseLong(turnId.substring(dot + 1));
      return parsed > 0L ? parsed : 0L;
    } catch (NumberFormatException ignored) {
      return 0L;
    }
  }
}
