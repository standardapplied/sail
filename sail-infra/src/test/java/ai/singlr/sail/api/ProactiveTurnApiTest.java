/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.mainloop.CompanySocketClient;
import ai.singlr.sail.mainloop.LiveWakeExecutor;
import ai.singlr.sail.mainloop.MainLoopLifecycle;
import ai.singlr.sail.mainloop.PrecheckRunner;
import ai.singlr.sail.mainloop.SessionPreparer;
import ai.singlr.sail.mainloop.TurnLifecycle;
import ai.singlr.sail.mainloop.WakeStores;
import ai.singlr.sail.mainloop.WakeWorker;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class ProactiveTurnApiTest {

  @TempDir Path tempDir;

  @Test
  void proactivePrepareDispatchLifecycleHooksAndCompanySocketEnvWorkEndToEnd() throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var events = new CopyOnWriteArrayList<String>();
      var pendingApproval = new AtomicBoolean(false);
      var awaitingProactive = new AtomicBoolean(false);
      var lifecycle =
          new TurnLifecycle() {
            @Override
            public void onTurnStarting(String threadId, String session, String container) {
              events.add("starting:" + threadId + ":" + session + ":" + container);
            }

            @Override
            public boolean hasPendingApproval(String threadId) {
              return pendingApproval.get();
            }

            @Override
            public boolean isAwaitingProactive(String threadId) {
              return awaitingProactive.get();
            }

            @Override
            public void onAskOpened(String threadId) {
              events.add("ask:" + threadId);
            }

            @Override
            public void onAskAnswered(String threadId) {
              events.add("answered:" + threadId);
            }

            @Override
            public void onTurnClosed(
                String threadId, String session, long lastItemSeq, TurnStore.Usage usage) {
              events.add("closed:" + threadId + ":" + session + ":" + lastItemSeq);
            }

            @Override
            public void onTurnCut(String threadId, String session, String reason) {
              events.add("cut:" + threadId + ":" + session + ":" + reason);
            }

            @Override
            public void onTurnFailed(String threadId, String reason) {
              events.add("failed:" + threadId + ":" + reason);
            }
          };

      TurnPolicy.DEFAULT.onTurnStarting("t", "s", "c");
      assertFalse(TurnPolicy.DEFAULT.hasPendingApproval("t"));
      TurnPolicy.DEFAULT.onAskAnswered("t", "k", null, null);
      TurnPolicy.DEFAULT.onTurnClosed("t", "s", 1L, null, true);
      TurnPolicy.DEFAULT.onTurnCut("t", "s", "cut");
      TurnPolicy.DEFAULT.onTurnFailed("t", "s", "failed");

      var db = bench.chat.db;
      var clock = bench.chat.clock;
      var routines = new RoutineStore(db, clock);
      var integrations =
          new IntegrationStore(
              db,
              IntegrationSecrets.at(tempDir.resolve("s.key")),
              TransportValidator.strict(),
              clock);
      var policy =
          new ChannelTurnPolicy(
              db, routines, integrations, bench.stores.messages(), clock, null, null, lifecycle);
      bench.turns.asks().usePolicy(policy);
      bench
          .chat
          .host
          .getLaunch()
          .useCompanySocket(sessionId -> "/var/lib/sail/co/" + sessionId + ".sock");

      var thread =
          bench
              .stores
              .threads()
              .createProactiveThread(
                  bench.samId,
                  bench.acmeChannel.id(),
                  "Proactive check",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code");

      var proactive = ProactiveTurns.of(bench.turns);
      var missing = proactive.prepare(Ids.newId().toString(), "claude-code");
      assertEquals(SessionPreparer.Status.UNAVAILABLE, missing.status());

      bench.stores.channels().updateChannel(bench.samId, bench.acmeChannel.id(), false, null, true);
      var paused = proactive.prepare(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.UNAVAILABLE, paused.status());
      bench
          .stores
          .channels()
          .updateChannel(bench.samId, bench.acmeChannel.id(), false, null, false);

      var starting = proactive.prepare(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.STARTING, starting.status());
      bench.executor.quiesce();

      var ready = proactive.prepare(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.READY, ready.status());
      assertNotNull(ready.sessionId());
      assertNotNull(ready.container());

      var claimed =
          bench
              .turnStore
              .claimProactive(thread.id(), "claude-code", ready.sessionId(), "wake_1#1", null)
              .orElseThrow();
      var refreshed = bench.stores.threads().findShared(thread.id()).orElseThrow();
      proactive.dispatch(refreshed, claimed, ready.container(), "Run morning check");
      var startedMeta = bench.chat.processes.starts.getFirst();
      var startedProc = bench.chat.processes.processes.getFirst();
      assertEquals(
          "/var/lib/sail/co/" + ready.sessionId() + ".sock",
          startedMeta.env().get(CompanySocketClient.SOCKET_ENV));
      assertTrue(events.stream().anyMatch(e -> e.startsWith("starting:" + thread.id() + ":")));

      startedProc.says(
          "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"All clear\"}]}}",
          "{\"type\":\"result\",\"subtype\":\"success\",\"usage\":{\"input_tokens\":10,\"output_tokens\":4},\"total_cost_usd\":0.01,\"duration_ms\":50}");
      awaitTurnClosed(bench, thread.id());
      assertTrue(events.stream().anyMatch(e -> e.startsWith("closed:" + thread.id() + ":")));

      policy.onAskOpened(thread.id());
      assertTrue(events.contains("ask:" + thread.id()));
      assertFalse(policy.hasPendingApproval(thread.id()));
      pendingApproval.set(true);
      assertTrue(policy.hasPendingApproval(thread.id()));
      policy.onTurnClosed(thread.id(), ready.sessionId(), 99L, null, true);
      pendingApproval.set(false);

      var secondClaim =
          bench
              .turnStore
              .claimProactive(thread.id(), "claude-code", ready.sessionId(), "wake_2#1", null)
              .orElseThrow();
      var companyAsk =
          bench
              .turnStore
              .asks()
              .asked(
                  ready.sessionId(),
                  AskStore.COMPANY_APPROVAL_PREFIX + "post_message:abc123@" + Ids.newId(),
                  "Approve external post?",
                  List.of("Allow", "Deny"),
                  Map.of("kind", "permission"),
                  clock.instant())
              .orElseThrow();
      var waitingRoutine =
          routines
              .create(
                  bench.samId,
                  new RoutineTypes.CreateSpec(
                      "wait-approval",
                      "Wait Approval",
                      null,
                      true,
                      RoutineTypes.TriggerKind.SCHEDULE,
                      "0 9 * * *",
                      "UTC",
                      bench.acmeChannel.id(),
                      bench.samId,
                      "claude-code",
                      "Post summary",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      100L,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      true),
                  true)
              .value()
              .routine();
      var waitingClaim =
          routines
              .claimManual(bench.samId, waitingRoutine.id(), true, clock.instant())
              .orElseThrow();
      routines.attachThread(waitingClaim.run().id(), waitingRoutine.id(), thread.id(), true);
      awaitingProactive.set(true);
      proactive.dispatch(refreshed, secondClaim, ready.container(), "Trigger cut");
      startedProc.exits(1, "oom");
      awaitTurnClosed(bench, thread.id());
      assertTrue(events.stream().anyMatch(e -> e.startsWith("cut:" + thread.id() + ":")));
      assertEquals(
          RoutineTypes.RunStatus.RUNNING,
          routines.findRunById(waitingClaim.run().id()).orElseThrow().status());
      awaitingProactive.set(false);
      routines.markWaitingApproval(thread.id());
      clock.advance(Duration.ofMinutes(5));
      routines.claimDue(clock.instant(), 4);
      assertEquals(
          RoutineTypes.RunStatus.WAITING_APPROVAL,
          routines.findRunById(waitingClaim.run().id()).orElseThrow().status());
      var answer =
          bench.turns.answer(
              bench.samId,
              thread.id(),
              thread.id() + "." + companyAsk.seq(),
              "ans-company-1",
              new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()));
      assertTrue(answer.answer().created());
      assertTrue(events.contains("answered:" + thread.id()));

      var neverTakenClaim =
          bench
              .turnStore
              .claimProactive(thread.id(), "claude-code", ready.sessionId(), "wake_3#1", null)
              .orElseThrow();
      var neverTakenClient = ThreadWorkspaces.clientIdOf(neverTakenClaim.turnId());
      new ChatStore(db)
          .append(
              ready.sessionId(),
              ChatWire.kind(ChatWire.Message.class),
              "{\"client_id\":\"" + neverTakenClient + "\",\"text\":\"never taken\"}",
              clock.instant());
      bench.turns.settleNow();
      assertFalse(bench.stores.threads().findShared(thread.id()).orElseThrow().turnOpen());

      var badClaim =
          new TurnStore.Claimed(
              thread.id(),
              99L,
              "claude-code",
              "sess_missing",
              0L,
              0L,
              clock.instant(),
              List.of(),
              "w#1");
      assertThrows(
          ApiException.class,
          () -> proactive.dispatch(refreshed, badClaim, ready.container(), "boom"));
      assertTrue(events.stream().anyMatch(e -> e.startsWith("failed:" + thread.id() + ":")));

      var failedThread =
          bench
              .stores
              .threads()
              .createProactiveThread(
                  bench.samId,
                  bench.acmeChannel.id(),
                  "Failed box",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code");
      var begun =
          bench
              .stores
              .computers()
              .begin(bench.samId, failedThread.id(), List.of("broken"), 10, true)
              .value();
      bench.stores.computers().failed(failedThread.id(), begun.attempt(), "boom", "Failed");
      var failedPrep = proactive.prepare(failedThread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.UNAVAILABLE, failedPrep.status());

      bench
          .turns
          .asks()
          .usePolicy(
              new TurnPolicy() {
                @Override
                public Decision decide(String threadId, ChatItem.Request req) {
                  return Decision.ASK_INBOX;
                }

                @Override
                public boolean prepareTurn(
                    String channelId, String container, String harness, boolean force) {
                  throw new ApiException(ErrorCode.CONTAINER_ERROR, "materialization failed");
                }

                @Override
                public void onAskOpened(String threadId) {}

                @Override
                public void onAskAnswered(String threadId) {}

                @Override
                public void onAskWithdrawn(String threadId) {}

                @Override
                public void onTurnClosed(String threadId, TurnStore.Usage usage) {}

                @Override
                public void onTurnFailed(String threadId, String reason) {}
              });
      var refusedPrep = proactive.prepare(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.UNAVAILABLE, refusedPrep.status());
      assertEquals("materialization failed", refusedPrep.detail());
      bench.turns.asks().usePolicy(policy);

      assertFalse(proactive.isClosing());
      bench.turns.close();
      assertTrue(proactive.isClosing());
      var closingPrep = proactive.prepare(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.STARTING, closingPrep.status());
    }
  }

  @Test
  void endToEndRoutineWakeSurvivesOrphanGraceAndCompletesViaLiveWakeWorker() throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var db = bench.chat.db;
      var clock = bench.chat.clock;
      var routines = new RoutineStore(db, clock);
      var wakes = new WakeStore(db, clock);
      var integrations =
          new IntegrationStore(
              db,
              IntegrationSecrets.at(tempDir.resolve("e2e.key")),
              TransportValidator.strict(),
              clock);
      var lifecycle = new MainLoopLifecycle(bench.stores.threads(), wakes, null, clock);
      var policy =
          new ChannelTurnPolicy(
              db, routines, integrations, bench.stores.messages(), clock, null, null, lifecycle);
      bench.turns.asks().usePolicy(policy);

      var routine =
          routines
              .create(
                  bench.samId,
                  new RoutineTypes.CreateSpec(
                      "e2e-wake",
                      "E2E Wake",
                      null,
                      true,
                      RoutineTypes.TriggerKind.SCHEDULE,
                      "0 9 * * *",
                      "UTC",
                      bench.acmeChannel.id(),
                      bench.samId,
                      "claude-code",
                      "Check daily status",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      100L,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      true),
                  true)
              .value()
              .routine();
      var claimed =
          routines.claimManual(bench.samId, routine.id(), true, clock.instant()).orElseThrow();
      var routineRunner =
          new RoutineRunner(
              routines,
              bench.stores.threads(),
              bench.stores.messages(),
              bench.stores.agents(),
              bench.turns::posted,
              wakes,
              clock);
      var threadId = routineRunner.execute(claimed, null);
      assertNotNull(threadId);

      clock.advance(Duration.ofMinutes(5));
      assertEquals(0, routines.recoverStaleRuns(clock.instant()));
      assertEquals(
          RoutineTypes.RunStatus.RUNNING,
          routines.findRunById(claimed.run().id()).orElseThrow().status());

      var wakeStores =
          new WakeStores(
              wakes,
              routines,
              bench.stores.threads(),
              bench.turnStore,
              new ChatStore(db),
              new DatabaseCatalog(db),
              null,
              bench.stores.inbox(),
              clock);
      var e2eProactive = ProactiveTurns.of(bench.turns);
      var executor =
          new LiveWakeExecutor(
              e2eProactive::dispatch, lifecycle, e2eProactive::isClosing, Duration.ofSeconds(5));
      bench.chat.processes.onStart(
          fake ->
              Thread.ofVirtual()
                  .start(
                      () -> {
                        try {
                          Thread.sleep(20);
                        } catch (InterruptedException ignored) {
                          Thread.currentThread().interrupt();
                        }
                        fake.says(
                            "{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}}",
                            "{\"type\":\"stream_event\",\"event\":{\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"All clear\"}}}",
                            "{\"type\":\"result\",\"subtype\":\"success\",\"usage\":{\"input_tokens\":12,\"output_tokens\":6},\"total_cost_usd\":0.01,\"duration_ms\":40}");
                      }));
      try (var worker =
          new WakeWorker(
              wakeStores,
              PrecheckRunner.local(),
              executor,
              (t, agent) -> e2eProactive.prepare(t.id(), agent),
              "e2e-w",
              Duration.ofSeconds(30),
              Duration.ofSeconds(5),
              Duration.ofMillis(20),
              Duration.ofMillis(10),
              3,
              1)) {
        assertTrue(worker.processOne());
        bench.executor.quiesce();
        clock.advance(Duration.ofSeconds(1));
        assertTrue(worker.processOne());
      }
      assertEquals(
          RoutineTypes.RunStatus.COMPLETED,
          routines.findRunById(claimed.run().id()).orElseThrow().status());
      lifecycle.close();
    }
  }

  @Test
  void prepareContainerOnlyStartsComputerWithoutOpeningHarnessChatProcess() throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var thread =
          bench
              .stores
              .threads()
              .createProactiveThread(
                  bench.samId,
                  bench.acmeChannel.id(),
                  "Helios container-only check",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code");
      var proactive = ProactiveTurns.of(bench.turns);

      var starting = proactive.prepareContainerOnly(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.STARTING, starting.status());
      bench.executor.quiesce();

      var ready = proactive.prepareContainerOnly(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.READY, ready.status());
      assertEquals(null, ready.sessionId());
      assertNotNull(ready.container());
      assertTrue(
          bench.chat.processes.starts.isEmpty(),
          "prepareContainerOnly must never spawn a harness CLI chat process");

      Actor.run(
          Actor.system(), () -> bench.turns.runner().computers().stop(bench.samId, thread.id()));
      bench.executor.quiesce();

      var restarting = proactive.prepareContainerOnly(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.STARTING, restarting.status());
      bench.executor.quiesce();

      var resumed = proactive.prepareContainerOnly(thread.id(), "claude-code");
      assertEquals(SessionPreparer.Status.READY, resumed.status());
      assertEquals(ready.container(), resumed.container());
      assertTrue(bench.chat.processes.starts.isEmpty());
    }
  }

  @Test
  void threadTurnsOnTheBoxWiresLifecycleAndCompanySocketResolverAndAutomationWakes() {
    try (var bench = new ThreadBench(tempDir)) {
      var automation = SailApiServer.Automation.open(bench.stores);
      assertNotNull(automation.wakes());
      var stubShell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
      try (var wired =
          ThreadTurnsOnTheBox.open(
              bench.stores,
              bench.chat.host,
              bench.chat.db,
              new BoxInstances(bench.chat.incus),
              bench.computers.machines(),
              RunnerRegistry.defaultSinks(bench.stores.runners()::markOffline),
              automation,
              stubShell,
              new TurnLifecycle() {},
              sessionId -> "/var/lib/sail/co/" + sessionId + ".sock")) {
        assertFalse(ProactiveTurns.of(wired).isClosing());
      }
    }
  }

  private static void awaitTurnClosed(ThreadBench bench, String threadId) throws Exception {
    var deadline = System.nanoTime() + 5_000_000_000L;
    while (System.nanoTime() < deadline) {
      if (!bench.stores.threads().findShared(threadId).orElseThrow().turnOpen()) {
        return;
      }
      Thread.sleep(10);
    }
    throw new AssertionError("Turn did not close for thread " + threadId);
  }
}
