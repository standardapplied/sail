/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class MainLoopLiveWiringTest {

  @TempDir Path tempDir;

  @Test
  void companySocketHubServesContainerSocketSpawnsChildWithAgentAndClosesOnTurnEnd()
      throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      seedDefaultHarnesses(world);
      var streamLog = new StreamLog(world.db, (event, audience) -> {});
      var agents = new ThreadAgents(world.db, streamLog);
      world.stores.channels().updateChannel(world.adaId, world.opsChannelId, "claude-code");
      var locks = tempDir.resolve("locks");
      var root = Files.createTempDirectory(Path.of("/tmp").toRealPath(), "sc");
      try {
        var expectedDir = CompanySocketMount.hostDirFor(root, "acme-main");
        var shell =
            new ScriptedShellExecutor()
                .onOk("incus config device show acme-main", "")
                .onOk(
                    "incus config device add acme-main sail-company-sock disk source="
                        + expectedDir
                        + " path="
                        + CompanySocketMount.CONTAINER_DIR,
                    "");
        var wokenChildren = new CopyOnWriteArrayList<String>();
        var routines = new RoutineStore(world.db, world.clock);
        try (var hub =
            new CompanySocketHub(
                world.stores,
                agents,
                routines,
                shell,
                locks,
                root,
                (childId, ownerId) -> wokenChildren.add(childId + ":" + ownerId),
                "remote-thread"::equals)) {
          assertEquals(
              CompanySocketMount.containerSocketPath("sess-1"), hub.containerSocketPath("sess-1"));
          assertNull(hub.containerSocketPath(" "));

          hub.openForTurn("remote-thread", "sess-remote", "acme-main");
          assertTrue(hub.activeActions("remote-thread").isEmpty());
          hub.openForTurn(world.mainThreadId, "sess-tmpl", "acme--tmpl");
          assertTrue(hub.activeActions(world.mainThreadId).isEmpty());

          hub.openForTurn(world.mainThreadId, "sess-1", "acme-main");
          assertTrue(hub.activeActions(world.mainThreadId).isPresent());
          var hostSock = expectedDir.resolve(CompanySocketMount.socketFileName("sess-1"));
          assertTrue(
              hostSock.toString().length() <= 90,
              "Socket path must stay safely under macOS 104-byte sun_path limit: " + hostSock);
          assertTrue(Files.exists(hostSock));
          assertEquals(
              "rw-rw-rw-", PosixFilePermissions.toString(Files.getPosixFilePermissions(hostSock)));

          var channelsRes = CompanySocketClient.call(hostSock, "channels", Map.of());
          assertTrue(channelsRes.ok());

          var spawnRes =
              CompanySocketClient.call(
                  hostSock,
                  "spawn_thread",
                  Map.of(
                      "channel_id", world.opsChannelId,
                      "title", "Sub-task",
                      "prompt", "Investigate logs"));
          assertTrue(spawnRes.ok(), spawnRes.rawJson());
          var parsed = YamlUtil.parseJsonLine(spawnRes.rawJson(), 65536);
          @SuppressWarnings("unchecked")
          var data = (Map<String, Object>) parsed.get("data");
          var childId = String.valueOf(data.get("thread_id"));
          var child = world.stores.threads().findShared(childId).orElseThrow();
          assertEquals(List.of("claude-code"), child.agents());
          assertEquals(List.of(childId + ":" + world.adaId), wokenChildren);

          var countBeforeInvalid =
              world.stores.threads().listChildren(world.adaId, world.mainThreadId).size();
          var badAgentRes =
              CompanySocketClient.call(
                  hostSock,
                  "spawn_thread",
                  Map.of(
                      "channel_id", world.opsChannelId,
                      "title", "Bad agent",
                      "prompt", "Should rollback",
                      "agent", "no-such-agent"));
          assertFalse(badAgentRes.ok());
          assertEquals(
              countBeforeInvalid,
              world.stores.threads().listChildren(world.adaId, world.mainThreadId).size(),
              "invalid agent must roll back child creation atomically without leaving orphan"
                  + " threads");

          hub.closeForThread(world.mainThreadId, "sess-wrong");
          assertTrue(
              hub.activeActions(world.mainThreadId).isPresent(),
              "mismatched session id must not close active socket");
          hub.closeForThread(world.mainThreadId, "sess-1");
          assertFalse(Files.exists(hostSock));
          assertTrue(hub.activeActions(world.mainThreadId).isEmpty());

          var shell2 =
              new ScriptedShellExecutor()
                  .onOk("incus config device show acme-main", "")
                  .onOk(
                      "incus config device add acme-main sail-company-sock disk source="
                          + expectedDir
                          + " path="
                          + CompanySocketMount.CONTAINER_DIR,
                      "");
          try (var approvalHub =
              new CompanySocketHub(
                  world.stores, agents, routines, shell2, locks, root, (c, o) -> {})) {
            approvalHub.openForTurn(world.mainThreadId, world.chatSessionId, "acme-main");
            var sock1 = expectedDir.resolve(CompanySocketMount.socketFileName(world.chatSessionId));
            assertTrue(
                sock1.toString().length() <= 90,
                "Socket path must stay safely under macOS 104-byte sun_path limit: " + sock1);
            var gated =
                CompanySocketClient.call(
                    sock1,
                    "post_message",
                    Map.of("thread_id", world.otherThreadId, "text", "Approved note"));
            assertFalse(gated.ok());
            assertEquals("approval_required", gated.status());
            var gatedParsed = YamlUtil.parseJsonLine(gated.rawJson(), 65536);
            var reqId = String.valueOf(gatedParsed.get("approval_request_id"));
            var extractedKey = AskStore.approvalKeyOf(reqId);
            assertEquals(gatedParsed.get("approval_key"), extractedKey);
            approvalHub.closeForThread(world.mainThreadId, world.chatSessionId);

            approvalHub.grantApprovalKey(world.mainThreadId, extractedKey);
            approvalHub.openForTurn(world.mainThreadId, world.chatSessionId, "acme-main");
            var allowed =
                CompanySocketClient.call(
                    sock1,
                    "post_message",
                    Map.of("thread_id", world.otherThreadId, "text", "Approved note"));
            assertTrue(allowed.ok(), allowed.rawJson());
            approvalHub.closeForThread(world.mainThreadId, world.chatSessionId);
          }
        }
      } finally {
        deleteRecursively(root);
      }
      assertEquals(
          ApprovalPolicy.AUTO, CompanySocketHub.mapPolicy(RoutineTypes.ApprovalPolicy.AUTO));
      assertEquals(
          ApprovalPolicy.ASK_BLUEPRINT,
          CompanySocketHub.mapPolicy(RoutineTypes.ApprovalPolicy.ASK_BLUEPRINT));
      assertEquals(
          ApprovalPolicy.ASK_OUTBOUND,
          CompanySocketHub.mapPolicy(RoutineTypes.ApprovalPolicy.ASK_OUTBOUND));
      assertEquals(
          ApprovalPolicy.ASK_ALL, CompanySocketHub.mapPolicy(RoutineTypes.ApprovalPolicy.ASK_ALL));
      assertEquals(ApprovalPolicy.ASK_OUTBOUND, CompanySocketHub.mapPolicy(null));
    }
  }

  @Test
  void containerPrecheckRunnerRunsInsideRunningContainerAndWakesOtherwise() {
    var runner =
        new ContainerPrecheckRunner(
            Duration.ofSeconds(5),
            1024,
            (container, cmd) ->
                List.of("sh", "-c", "test \"" + container + "\" = acme-main && " + cmd),
            "remote-1"::equals);
    assertTrue(runner.run("false").shouldWake());
    assertTrue(runner.run(null, "false").shouldWake());

    var running = threadWithComputer("t1", "acme", "main", ComputerStore.State.RUNNING);
    assertTrue(runner.run(running, "true").shouldWake());
    assertFalse(runner.run(running, "false").shouldWake());

    var stopped = threadWithComputer("t2", "acme", "main", ComputerStore.State.STOPPED);
    assertTrue(runner.run(stopped, "false").shouldWake());

    var remote = threadWithComputer("remote-1", "acme", "main", ComputerStore.State.RUNNING);
    assertTrue(runner.run(remote, "false").shouldWake());

    var argv = ContainerPrecheckRunner.incusCommand("acme-main", "git status --porcelain");
    var cwdIdx = argv.indexOf("--cwd");
    assertTrue(cwdIdx >= 0 && ContainerExec.DEV_WORKSPACE.equals(argv.get(cwdIdx + 1)));
    var template = threadWithComputer("t3", "acme", "-tmpl", ComputerStore.State.RUNNING);
    assertTrue(runner.run(template, "false").shouldWake());
  }

  @Test
  void lifecycleAndLiveWakeExecutorHandleDoneApprovalFailureShutdownAndChildSettled()
      throws Exception {
    try (var world = new CompanyTestWorld(tempDir);
        var traces = new ColdTraceStore(tempDir.resolve("traces"), world.clock)) {
      seedDefaultHarnesses(world);
      var parent =
          world
              .stores
              .threads()
              .createProactiveThread(
                  world.adaId,
                  world.opsChannelId,
                  "Parent loop",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code");
      var child =
          world
              .stores
              .threads()
              .createChild(world.opsChannelId, parent.id(), "Child work", world.adaId);
      var wakes = new WakeStore(world.db, world.clock);
      var routines = new RoutineStore(world.db, world.clock);
      var catalog = new DatabaseCatalog(world.db);
      try (var lifecycle =
          new MainLoopLifecycle(world.stores.threads(), wakes, null, world.clock)) {
        lifecycle.onTurnClosed(child.id(), "s-child", 10L, new TurnStore.Usage(5L, 3L, 0.01, 50L));
        var parentWakes = wakes.listByThread(parent.id());
        assertEquals(1, parentWakes.size());
        assertEquals(WakeStore.TriggerKind.CHILD_SETTLED, parentWakes.getFirst().triggerKind());

        var prompts = new CopyOnWriteArrayList<String>();
        var executor =
            new LiveWakeExecutor(
                (thread, claimed, container, prompt) -> {
                  prompts.add(prompt);
                  Thread.ofVirtual()
                      .start(
                          () ->
                              lifecycle.onTurnClosed(
                                  thread.id(),
                                  claimed.session(),
                                  42L,
                                  new TurnStore.Usage(100L, 50L, 0.02, 200L)));
                },
                lifecycle,
                () -> false,
                Duration.ofSeconds(5));
        var wakeStores =
            new WakeStores(
                wakes,
                routines,
                world.stores.threads(),
                world.turnStore,
                world.chatStore,
                catalog,
                traces,
                world.stores.inbox(),
                world.clock);
        try (var worker =
            new WakeWorker(
                wakeStores,
                PrecheckRunner.local(),
                executor,
                (thread, agentId) -> {
                  openChat(world, thread.id(), "live-sess-1", agentId);
                  return SessionPreparer.Result.ready("live-sess-1", "acme-main");
                },
                "worker-live",
                1)) {
          assertTrue(worker.processOne());
        }
        assertEquals(1, prompts.size());
        assertTrue(prompts.getFirst().contains(child.id()));
        var doneWake = wakes.findById(parentWakes.getFirst().id()).orElseThrow();
        assertEquals(WakeStore.WakeStatus.DONE, doneWake.status());

        var askExecutor =
            new LiveWakeExecutor(
                (thread, claimed, container, prompt) ->
                    Thread.ofVirtual().start(() -> lifecycle.onAskOpened(thread.id())),
                lifecycle,
                () -> false,
                Duration.ofSeconds(5));
        var w2 =
            wakes
                .enqueue(
                    "claude-code",
                    parent.id(),
                    WakeStore.TriggerKind.MANUAL,
                    "manual-ask",
                    "{\"prompt\":\"Check prod\",\"silent_on_noop\":true}",
                    CompanyTestWorld.NOW,
                    3)
                .wake();
        try (var worker2 = new WakeWorker(wakeStores, PrecheckRunner.local(), askExecutor, "w2")) {
          assertTrue(worker2.processOne());
        }
        assertEquals(WakeStore.WakeStatus.DONE, wakes.findById(w2.id()).orElseThrow().status());

        var closingExecutor =
            new LiveWakeExecutor(
                (t, c, ctr, p) -> {}, lifecycle, () -> true, Duration.ofSeconds(5));
        var fakeClaim =
            new TurnStore.Claimed(
                parent.id(),
                9L,
                "claude-code",
                "s9",
                0L,
                0L,
                CompanyTestWorld.NOW,
                List.of(),
                "w#1");
        var closingOutcome =
            closingExecutor.execute(
                new WakeExecutor.WakeContext(
                    w2,
                    world.stores.threads().findShared(parent.id()).orElseThrow(),
                    null,
                    fakeClaim,
                    null,
                    Map.of()));
        assertEquals(WakeExecutor.WakeResult.TRANSIENT_FAILURE, closingOutcome.result());

        var cutExecutor =
            new LiveWakeExecutor(
                (thread, claimed, container, prompt) ->
                    Thread.ofVirtual()
                        .start(
                            () ->
                                lifecycle.onTurnCut(
                                    thread.id(), claimed.session(), "process crashed")),
                lifecycle,
                () -> false,
                Duration.ofSeconds(5));
        var cutOutcome =
            cutExecutor.execute(
                new WakeExecutor.WakeContext(
                    w2,
                    world.stores.threads().findShared(parent.id()).orElseThrow(),
                    null,
                    fakeClaim,
                    null,
                    Map.of()));
        assertEquals(WakeExecutor.WakeResult.TRANSIENT_FAILURE, cutOutcome.result());

        world.turnStore.releaseTurn(
            parent.id(),
            world.stores.threads().findShared(parent.id()).orElseThrow().turn(),
            CompanyTestWorld.NOW);
        lifecycle.onAskAnswered(parent.id());
        assertTrue(
            wakes.listByThread(parent.id()).stream()
                .anyMatch(w -> w.triggerKind() == WakeStore.TriggerKind.EVENT));
      }
    }
  }

  @Test
  void wakeWorkerRunsMultipleAgentsConcurrentlyAndCompletesSkippedRoutineRuns() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      seedDefaultHarnesses(world);
      var thread1 =
          world
              .stores
              .threads()
              .createProactiveThread(
                  world.adaId,
                  world.opsChannelId,
                  "First agent loop",
                  ThreadStore.Visibility.CHANNEL,
                  "claude-code");
      var thread2 =
          world
              .stores
              .threads()
              .createProactiveThread(
                  world.adaId,
                  world.opsChannelId,
                  "Second agent loop",
                  ThreadStore.Visibility.CHANNEL,
                  "codex");
      var wakes = new WakeStore(world.db, world.clock);
      var routines = new RoutineStore(world.db, world.clock);
      var catalog = new DatabaseCatalog(world.db);
      var routine =
          routines
              .create(
                  world.adaId,
                  new RoutineTypes.CreateSpec(
                      "precheck-loop",
                      "Precheck Loop",
                      null,
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      world.opsChannelId,
                      world.adaId,
                      "claude-code",
                      "Summarize alerts",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      50L,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      "exit 1",
                      true),
                  true)
              .value()
              .routine();
      var claimedRun =
          routines.claimManual(world.adaId, routine.id(), true, CompanyTestWorld.NOW).orElseThrow();
      var wakeStores =
          new WakeStores(
              wakes,
              routines,
              world.stores.threads(),
              world.turnStore,
              world.chatStore,
              catalog,
              null,
              world.stores.inbox(),
              world.clock);

      var skipPayload = new LinkedHashMap<String, Object>();
      skipPayload.put("routine_id", routine.id());
      skipPayload.put("run_id", claimedRun.run().id());
      skipPayload.put("prompt", "Hi");
      wakes.enqueue(
          "claude-code",
          thread1.id(),
          WakeStore.TriggerKind.MANUAL,
          "skip-precheck",
          YamlUtil.dumpJson(skipPayload),
          CompanyTestWorld.NOW,
          3);
      PrecheckRunner skippingPrecheck =
          new PrecheckRunner() {
            @Override
            public PrecheckOutcome run(String command) {
              return PrecheckOutcome.skip(1, "nothing new");
            }
          };
      try (var skipWorker =
          new WakeWorker(
              wakeStores, skippingPrecheck, ctx -> WakeExecutor.WakeOutcome.done(), "skip-w")) {
        assertTrue(skipWorker.processOne());
      }
      var skippedRun = routines.findRunById(claimedRun.run().id()).orElseThrow();
      assertEquals(RoutineTypes.RunStatus.SKIPPED_PRECHECK, skippedRun.status());

      var bothRunning = new CountDownLatch(2);
      var release = new CountDownLatch(1);
      var completed = new AtomicInteger();
      wakes.enqueue(
          "claude-code",
          thread1.id(),
          WakeStore.TriggerKind.MANUAL,
          "c1",
          "{}",
          CompanyTestWorld.NOW,
          3);
      wakes.enqueue(
          "codex", thread2.id(), WakeStore.TriggerKind.MANUAL, "c2", "{}", CompanyTestWorld.NOW, 3);
      try (var multiWorker =
          new WakeWorker(
              wakeStores,
              PrecheckRunner.local(),
              ctx -> {
                bothRunning.countDown();
                try {
                  release.await(5, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
                completed.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              null,
              "multi",
              Duration.ofSeconds(30),
              Duration.ofSeconds(5),
              Duration.ofMillis(20),
              Duration.ofSeconds(1),
              3,
              2)) {
        multiWorker.start();
        assertTrue(
            bothRunning.await(5, TimeUnit.SECONDS),
            "2 distinct agents should execute concurrently across 2 wake workers");
        release.countDown();
      }
      assertEquals(2, completed.get());
    }
  }

  private static void seedDefaultHarnesses(CompanyTestWorld world) {
    Actor.run(
        Actor.system(),
        () -> new ProjectStore(world.db).upsert(DefaultCompanyTemplate.definition()));
    DefaultCompanyTemplate.register(world.db, DefaultCompanyTemplate.PROJECT, "v1");
  }

  private static void openChat(
      CompanyTestWorld world, String threadId, String sessionId, String agentId) {
    world.chatStore.open(
        new ChatStore.Chat(
            sessionId,
            world.adaId,
            "acme",
            "main",
            agentId,
            "default",
            false,
            null,
            false,
            false,
            0L,
            CompanyTestWorld.NOW,
            null,
            threadId));
  }

  private static ThreadStore.Thread threadWithComputer(
      String id, String project, String workspace, ComputerStore.State state) {
    var now = Instant.parse("2026-12-17T00:00:00Z");
    return new ThreadStore.Thread(
        id,
        null,
        "ch_1",
        "Loop",
        ThreadStore.Visibility.CHANNEL,
        "fde_1",
        List.of("fde_1"),
        "claude-code",
        List.of("claude-code"),
        ThreadAgents.Direct.OWNER,
        0L,
        null,
        null,
        null,
        new ThreadStore.Computer(
            project, workspace, state, "v1", now, false, "v1", null, null, null, 0, false),
        null,
        new ThreadStore.LastMessage(0L, "fde_1", "", now),
        0L,
        0L,
        now,
        false,
        null,
        0,
        null,
        null,
        false,
        null);
  }

  private static void deleteRecursively(Path root) throws IOException {
    if (!Files.exists(root)) {
      return;
    }
    try (var walk = Files.walk(root)) {
      for (var path : walk.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(path);
      }
    }
  }

  @Test
  void mainLoopOnTheBoxPurgesExpiredKnowledgeTrashAtBootAndPeriodically() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var now =
          new java.util.concurrent.atomic.AtomicReference<>(Instant.parse("2026-12-01T00:00:00Z"));
      var streamLog = new StreamLog(world.db, (event, audience) -> {});
      var knowledge =
          new ai.singlr.sail.store.KnowledgeStore(
              world.db, new ai.singlr.sail.store.BlobStore(world.db), streamLog, now::get);

      // File 1 trashed 31 days before boot -> purged immediately on open().
      now.set(Instant.parse("2026-10-30T00:00:00Z"));
      var oldFile =
          knowledge.write(
              new ai.singlr.sail.store.KnowledgeTypes.WriteRequest(
                  ai.singlr.sail.store.KnowledgePath.Scope.COMPANY,
                  "",
                  "",
                  "old.md",
                  0,
                  "old\n",
                  null,
                  null,
                  "",
                  null,
                  world.adaId,
                  true,
                  false));
      knowledge.softDelete(oldFile.file().id(), null, world.adaId, true);

      // File 2 trashed 5 days before boot -> retained on boot, purged after clock advances 26 days.
      now.set(Instant.parse("2026-11-26T00:00:00Z"));
      var recentFile =
          knowledge.write(
              new ai.singlr.sail.store.KnowledgeTypes.WriteRequest(
                  ai.singlr.sail.store.KnowledgePath.Scope.COMPANY,
                  "",
                  "",
                  "recent.md",
                  0,
                  "recent\n",
                  null,
                  null,
                  "",
                  null,
                  world.adaId,
                  true,
                  false));
      knowledge.softDelete(recentFile.file().id(), null, world.adaId, true);

      // Boot at Dec 1 with a fast 25ms periodic interval for deterministic testing.
      now.set(Instant.parse("2026-12-01T00:00:00Z"));
      var inputs =
          new MainLoopInputs(
              world.db,
              streamLog,
              new RoutineStore(world.db, now::get),
              new WakeStore(world.db, now::get),
              now::get,
              new ScriptedShellExecutor(),
              tempDir.resolve("locks"),
              tempDir.resolve("socks"),
              tempDir.resolve("traces"),
              (c, o) -> {},
              id -> false,
              null,
              null,
              null);
      try (var box = MainLoopOnTheBox.open(inputs, Duration.ofMillis(25))) {
        var access = ai.singlr.sail.store.KnowledgeTypes.AccessContext.forPerson(world.adaId);
        assertTrue(knowledge.findById(access, oldFile.file().id(), true).isEmpty());
        assertTrue(knowledge.findById(access, recentFile.file().id(), true).isPresent());

        // Advance clock past 30-day retention for recentFile and wait for the periodic pass.
        now.set(Instant.parse("2026-12-27T00:00:00Z"));
        var deadline = System.nanoTime() + Duration.ofSeconds(3).toNanos();
        while (knowledge.findById(access, recentFile.file().id(), true).isPresent()
            && System.nanoTime() < deadline) {
          Thread.sleep(15);
        }
        assertTrue(
            knowledge.findById(access, recentFile.file().id(), true).isEmpty(),
            "Periodic purge must remove trashed files once past 30-day retention");
      }
    }
  }
}
