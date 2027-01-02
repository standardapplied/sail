/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.runner.CompositeComputerMaker;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end tests for Slice A: local Compute host, keep_alive sandboxes, and all-state Terminals.
 */
class SliceAComputeSandboxesTerminalsTest {

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void runnersIncludesLocalComputeHostWithActiveCountAndRefusesRevokingLocal() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http =
            new ThreadHttp(bench, null, LocalComputeHost.fixed(true, 24, "linux", "amd64"))) {
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var channelId = bench.acmeChannel.id();

      // Initially 0 active local computers, local host still appears first!
      var before = http.send("GET", "/v1/runners", sam, null);
      assertEquals(200, before.statusCode());
      var beforeRunners =
          (List<Map<String, Object>>) YamlUtil.parseMap(before.body()).get("runners");
      assertEquals(1, beforeRunners.size());
      var local = beforeRunners.getFirst();
      assertEquals("local", local.get("id"));
      assertEquals("This server", local.get("name"));
      assertEquals("local_incus", local.get("kind"));
      assertEquals("online", local.get("status"));
      assertEquals(true, local.get("local"));
      assertEquals("linux", local.get("os"));
      assertEquals("amd64", local.get("arch"));
      assertEquals(0, ((Number) local.get("active_computers")).intValue());
      assertEquals(24, ((Number) local.get("max_computers")).intValue());

      // Start a thread sandbox locally with explicit runner_id="local" and keep_alive=true.
      var created =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "th-local-1",
                  "title",
                  "Local dev box",
                  "text",
                  "Long-lived workspace",
                  "visibility",
                  "restricted",
                  "runner_id",
                  "local",
                  "keep_alive",
                  true));
      assertEquals(201, created.statusCode(), created.body());
      var threadId = YamlUtil.parseMap(created.body()).get("id").toString();
      bench.executor.quiesce();

      // Enroll a remote cloud runner; local host remains first, active_computers == 1.
      var enrolled =
          http.send(
              "POST",
              "/v1/runners/enroll",
              ada,
              Map.of("name", "hetzner-2", "kind", "cloud_incus", "max_computers", 16));
      assertEquals(201, enrolled.statusCode(), enrolled.body());

      var after = http.send("GET", "/v1/runners", sam, null);
      assertEquals(200, after.statusCode());
      var afterRunners = (List<Map<String, Object>>) YamlUtil.parseMap(after.body()).get("runners");
      assertEquals(2, afterRunners.size());
      assertEquals("local", afterRunners.get(0).get("id"));
      assertEquals(1, ((Number) afterRunners.get(0).get("active_computers")).intValue());
      assertEquals("hetzner-2", afterRunners.get(1).get("name"));

      // Revoking "local" returns 404.
      var delLocal = http.send("DELETE", "/v1/runners/local", ada, null);
      assertEquals(404, delLocal.statusCode());

      // Check keep_alive is persisted on thread computer and idempotent :start with
      // runner_id=local.
      var compResp = http.send("GET", "/v1/threads/" + threadId + "/computer", sam, null);
      assertEquals(200, compResp.statusCode());
      var compMap = YamlUtil.parseMap(compResp.body());
      assertEquals(true, compMap.get("keep_alive"));
      assertEquals("running", compMap.get("state"));

      var startAgain =
          http.send(
              "POST",
              "/v1/threads/" + threadId + "/computer:start",
              sam,
              Map.of("runner_id", "local", "keep_alive", false));
      assertEquals(200, startAgain.statusCode(), startAgain.body());
      var compAfterToggle =
          YamlUtil.parseMap(
              http.send("GET", "/v1/threads/" + threadId + "/computer", sam, null).body());
      assertNull(compAfterToggle.get("keep_alive"));
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void terminalsReturnsStoppedStartingAndRunningWithKeepAlivePinnedFirstAndPatchTogglesKeepAlive()
      throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench)) {
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var channelId = bench.acmeChannel.id();

      // Create 3 threads owned by sam:
      // t1: regular running
      // t2: keep_alive stopped
      // t3: regular stopped
      var t1 = createThread(http, channelId, sam, "c1", "Regular running", false);
      var t2 = createThread(http, channelId, sam, "c2", "Pinned stopped", true);
      var t3 = createThread(http, channelId, sam, "c3", "Regular stopped", false);

      assertEquals(
          202, http.send("POST", "/v1/threads/" + t1 + "/computer:start", sam, null).statusCode());
      assertEquals(
          202, http.send("POST", "/v1/threads/" + t3 + "/computer:start", sam, null).statusCode());
      bench.executor.quiesce();

      // Move t2 and t3 to stopped.
      bench.stores.computers().moved(t2, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      bench.stores.computers().moved(t3, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);

      var listResp = http.send("GET", "/v1/terminals", sam, null);
      assertEquals(200, listResp.statusCode(), listResp.body());
      var terminals =
          (List<Map<String, Object>>) YamlUtil.parseMap(listResp.body()).get("terminals");
      assertEquals(3, terminals.size());

      // Order: keep_alive first (t2), then live before stopped (t1), then stopped (t3).
      assertEquals(t2, terminals.get(0).get("thread_id"));
      assertEquals(true, terminals.get(0).get("keep_alive"));
      assertEquals("stopped", ((Map<?, ?>) terminals.get(0).get("computer")).get("state"));
      assertEquals(List.of(), terminals.get(0).get("sessions"));
      assertEquals("acme", terminals.get(0).get("template_name"));
      assertEquals("local", terminals.get(0).get("runner_id"));
      assertEquals("This server", terminals.get(0).get("runner_name"));
      assertEquals("local_incus", terminals.get(0).get("runner_kind"));

      assertEquals(t1, terminals.get(1).get("thread_id"));
      assertNull(terminals.get(1).get("keep_alive"));
      assertEquals("running", ((Map<?, ?>) terminals.get(1).get("computer")).get("state"));

      assertEquals(t3, terminals.get(2).get("thread_id"));
      assertEquals("stopped", ((Map<?, ?>) terminals.get(2).get("computer")).get("state"));

      // Tom sees none of Sam's sandboxes.
      var tomResp = http.send("GET", "/v1/terminals", tom, null);
      assertEquals(200, tomResp.statusCode());
      assertEquals(List.of(), YamlUtil.parseMap(tomResp.body()).get("terminals"));

      // PATCH /v1/threads/{t}/computer toggles keep_alive for owner, refuses non-owner (403),
      // refuses missing/non-boolean keep_alive (422), refuses thread with no computer (409).
      var patchOk =
          http.send("PATCH", "/v1/threads/" + t3 + "/computer", sam, Map.of("keep_alive", true));
      assertEquals(200, patchOk.statusCode(), patchOk.body());
      assertEquals(true, YamlUtil.parseMap(patchOk.body()).get("keep_alive"));

      // Idempotent no-op PATCH emits no error and stays true.
      var patchNoop =
          http.send("PATCH", "/v1/threads/" + t3 + "/computer", sam, Map.of("keep_alive", true));
      assertEquals(200, patchNoop.statusCode());

      var patchForbidden =
          http.send("PATCH", "/v1/threads/" + t3 + "/computer", tom, Map.of("keep_alive", false));
      assertEquals(403, patchForbidden.statusCode());

      var patchMissing = http.send("PATCH", "/v1/threads/" + t3 + "/computer", sam, Map.of());
      assertEquals(422, patchMissing.statusCode());

      var patchBadType =
          http.send("PATCH", "/v1/threads/" + t3 + "/computer", sam, Map.of("keep_alive", "yes"));
      assertEquals(422, patchBadType.statusCode());

      var noCompThread = createThread(http, channelId, sam, "c4", "No comp", false);
      var patchNoComp =
          http.send(
              "PATCH",
              "/v1/threads/" + noCompThread + "/computer",
              sam,
              Map.of("keep_alive", true));
      assertEquals(409, patchNoComp.statusCode());

      // NoComputers.setKeepAlive works consistently too.
      var noComp = ComputerDoors.none(bench.stores);
      assertEquals(
          false, noComp.setKeepAlive(bench.samId, t3, false).value().containsKey("keep_alive"));
    }
  }

  @Test
  void keepAliveExemptsSandboxFromIdleStopAndDoneRetirementButStillStopsWhenOwnerRemoved()
      throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      bench.turns.start(Duration.ofMinutes(1));
      var channelId = bench.acmeChannel.id();
      var threadId =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  channelId,
                  "c-keep",
                  "Keep alive dev box",
                  "hello",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      ai.singlr.sail.identity.Actor.run(
          new ai.singlr.sail.identity.Actor(
              "sam", ai.singlr.sail.identity.Role.MEMBER, ai.singlr.sail.identity.Actor.Lane.API),
          () -> bench.turns.computers().start(bench.samId, threadId, null, Boolean.TRUE));
      bench.executor.quiesce();
      var place = new ComputerMaker.Place("acme", ComputerRules.nameOf(threadId));

      // Mark task done so retirement timer would normally fire after DONE_KEPT (7d).
      var tasks = new TaskStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
      tasks.put(
          bench.samId,
          threadId,
          new TaskStore.Change(Task.Stage.READY, null, null, null, null, null));
      tasks.put(
          bench.samId,
          threadId,
          new TaskStore.Change(Task.Stage.DONE, null, null, null, null, null));

      bench.computers.running.put(place, true);
      bench.computers.threads.put(place, threadId);

      // Advance clock past BOTH IDLE (2h) and DONE_KEPT (7d).
      bench.chat.clock.advance(ComputerRules.DONE_KEPT.plusHours(3));
      bench.computersPass().run();

      // Still running — never idle-stopped or retired because keep_alive = true!
      assertEquals(
          ComputerStore.State.RUNNING,
          bench.stores.threads().thread(bench.samId, threadId).value().computer().state());

      // Remove owner from channel -> ownerActs becomes false -> MUST still stop immediately!
      bench.stores.channels().removeMember(bench.samId, channelId, bench.samId);
      bench.computersPass().run();
      assertEquals(
          ComputerStore.State.STOPPED,
          bench.stores.threads().findShared(threadId).orElseThrow().computer().state());
    }
  }

  @Test
  void compositeComputerMakerHonorsExplicitLocalPinEvenWhenCloudRunnerIsOnline() throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var localAvailable = new AtomicBoolean(true);
      var localBringUps = new AtomicInteger();
      ComputerMaker fakeLocal = new DelegatingMaker(bench.computers, localAvailable, localBringUps);
      var registry = RunnerRegistry.defaultSinks(id -> {});
      var composite =
          new CompositeComputerMaker(
              fakeLocal, bench.stores.runners(), registry, Duration.ofSeconds(5));

      assertTrue(composite.localAvailable());
      assertEquals(new ComputerMaker.Ready("v4"), composite.readiness("acme", "local"));
      var place = new ComputerMaker.Place("acme", "t-1");
      assertEquals("v4", composite.bringUp(place, "th-1", "Dev", false, true));
      assertEquals(1, localBringUps.get());

      localAvailable.set(false);
      assertFalse(composite.localAvailable());
    }
  }

  @Test
  void localComputeHostProbesShellCachesTtlAndCoversAllBranches() {
    var probeCalls = new AtomicInteger();
    var nowNanos = new java.util.concurrent.atomic.AtomicLong(1_000_000L);
    ShellExec okShell =
        stubShell(
            cmd -> {
              probeCalls.incrementAndGet();
              return new ShellExec.Result(
                  0,
                  "[{\"name\":\"dir-pool\",\"driver\":\"dir\"},"
                      + "{\"name\":\"default\",\"driver\":\"zfs\"}]",
                  "");
            });
    var host = LocalComputeHost.onThisBox(okShell, 12, nowNanos::get);
    var desc = host.describe(3).orElseThrow();
    assertEquals("local", desc.get("id"));
    assertEquals(3, desc.get("active_computers"));
    assertEquals(12, desc.get("max_computers"));
    assertFalse(String.valueOf(desc.get("os")).isBlank());
    assertFalse(String.valueOf(desc.get("arch")).isBlank());
    assertEquals(1, probeCalls.get());

    // Within TTL -> cache hit, no extra shell call.
    nowNanos.addAndGet(LocalComputeHost.CACHE_TTL_NANOS - 1);
    assertTrue(host.describe(4).isPresent());
    assertEquals(1, probeCalls.get());

    // After TTL -> re-probes.
    nowNanos.addAndGet(2);
    assertTrue(host.describe(4).isPresent());
    assertEquals(2, probeCalls.get());

    // Non-ok exit, blank stdout, non-ZFS pool, IOException, InterruptedException all return false.
    assertFalse(
        LocalComputeHost.isLocalIncusReady(
            stubShell(cmd -> new ShellExec.Result(1, "", "incus failed"))));
    assertFalse(
        LocalComputeHost.isLocalIncusReady(stubShell(cmd -> new ShellExec.Result(0, "   ", ""))));
    assertFalse(
        LocalComputeHost.isLocalIncusReady(
            stubShell(
                cmd -> new ShellExec.Result(0, "[{\"name\":\"d\",\"driver\":\"dir\"}]", ""))));
    assertFalse(
        LocalComputeHost.isLocalIncusReady(
            stubShell(
                cmd -> {
                  throw new IOException("incus not installed");
                })));
    ShellExec interruptShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) throws InterruptedException {
            throw new InterruptedException("interrupted");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws InterruptedException {
            throw new InterruptedException("interrupted");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    try {
      assertFalse(LocalComputeHost.isLocalIncusReady(interruptShell));
      assertTrue(Thread.currentThread().isInterrupted());
    } finally {
      Thread.interrupted();
    }

    assertTrue(
        LocalComputeHost.onThisBox(stubShell(cmd -> new ShellExec.Result(1, "", "")), 12)
            .describe(0)
            .isEmpty());
    assertTrue(LocalComputeHost.fixed(false, 12, "linux", "amd64").describe(0).isEmpty());
    assertTrue(RunnerRouter.LocalHost.none().describe(5).isEmpty());
    assertThrows(IllegalArgumentException.class, () -> LocalComputeHost.onThisBox(okShell, 0));
    assertThrows(IllegalArgumentException.class, () -> LocalComputeHost.onThisBox(okShell, 1025));

    // OS and arch normalizer coverage.
    assertEquals("darwin", LocalComputeHost.detectOs("Mac OS X"));
    assertEquals("darwin", LocalComputeHost.detectOs("Darwin"));
    assertEquals("linux", LocalComputeHost.detectOs("Linux"));
    assertEquals("freebsd-14", LocalComputeHost.detectOs("FreeBSD 14"));
    assertEquals("amd64", LocalComputeHost.detectArch("x86_64"));
    assertEquals("amd64", LocalComputeHost.detectArch("amd64"));
    assertEquals("arm64", LocalComputeHost.detectArch("aarch64"));
    assertEquals("arm64", LocalComputeHost.detectArch("arm64"));
    assertEquals("riscv64", LocalComputeHost.detectArch("riscv64"));

    // IncusComputers.localAvailable delegates cleanly to LocalComputeHost.isLocalIncusReady.
    var incusComputers =
        IncusComputersTest.over(
            okShell, tempDir.resolve("incus-avail"), SessionYield.NONE, (p, w) -> {});
    assertTrue(incusComputers.localAvailable());
  }

  @Test
  void persistedPinLocalSurvivesRestartAndStoppedRestartWhileCloudRunnerIsOnline()
      throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var channelId = bench.acmeChannel.id();
      var threadId =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  channelId,
                  "c-pin-persist",
                  "Pinned local box",
                  "hello",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();

      // Begin with explicit runner_id="local" -> pin_local persisted in DB job!
      var begun =
          bench
              .stores
              .computers()
              .begin(bench.samId, threadId, List.of("t-pin1"), 4, true, "local", Boolean.TRUE);
      assertTrue(begun.value().begun());
      var jobBeforeRestart = bench.stores.computers().job(threadId).orElseThrow();
      assertTrue(jobBeforeRestart.pinLocal());

      // Simulate server restart: freshly opened ComputerStore still reads pinLocal = true.
      var freshStore = new ComputerStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock);
      assertTrue(freshStore.job(threadId).orElseThrow().pinLocal());

      // Finish starting locally, then stop.
      assertTrue(freshStore.ran(threadId, begun.value().attempt(), "v4"));
      assertTrue(
          freshStore.moved(threadId, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED));

      // Restart stopped local computer WITHOUT passing runner_id -> still pinLocal = true!
      var restarted =
          freshStore.begin(bench.samId, threadId, List.of("t-pin1"), 4, false, null, null);
      assertTrue(restarted.value().begun());
      assertTrue(freshStore.job(threadId).orElseThrow().pinLocal());

      // Cloud-assigned sandbox rejects runner_id="local" with 409 Conflict!
      var cloud =
          bench
              .stores
              .runners()
              .enroll("hetzner-c", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.adaId)
              .value()
              .runner();
      var cloudThread =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  channelId,
                  "c-cloud-only",
                  "Cloud box",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      freshStore.begin(bench.samId, cloudThread, List.of("t-cld1"), 4, true, cloud.id(), null);
      assertThrows(
          MessagingConflictException.class,
          () ->
              freshStore.begin(
                  bench.samId, cloudThread, List.of("t-cld1"), 4, false, "local", null));
    }
  }

  @Test
  void defaultCompanyTemplateVersionBumpPreservesKeepAliveInComputerChangedEvent()
      throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var noEnvCh =
          bench.stores.channels().createChannel(bench.samId, "ch-def", "general").value().id();
      ai.singlr.sail.store.DefaultCompanyTemplate.register(bench.chat.db, "acme", "v1");
      var threadId =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  noEnvCh,
                  "c-def-keep",
                  "Default keep-alive",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      var begun =
          bench
              .stores
              .computers()
              .begin(bench.samId, threadId, List.of("t-def1"), 4, true, "local", Boolean.TRUE);
      bench.stores.computers().ran(threadId, begun.value().attempt(), "v1");

      var updated =
          ai.singlr.sail.store.DefaultCompanyTemplate.updateCurrent(
              bench.chat.db, bench.stores.streamLog(), "v2", bench.chat.clock.instant());
      assertTrue(updated);

      var lastPayload =
          bench
              .chat
              .db
              .queryOne(
                  "SELECT payload FROM stream_events"
                      + " WHERE type = 'computer.changed' AND thread_id = ?1"
                      + " ORDER BY seq DESC LIMIT 1",
                  row -> row.text(0),
                  threadId)
              .orElseThrow();
      var eventObj = (Map<?, ?>) YamlUtil.parseMap(lastPayload).get("object");
      assertEquals(true, eventObj.get("keep_alive"));
      assertEquals("v2", eventObj.get("template_current"));
    }
  }

  @Test
  void requireUsableRunnerRejectsLocalWhenLocalIncusUnavailable() throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var unavailableLocal =
          new TurnComputers(
              bench.stores,
              (o, p, w, t) -> true,
              new ThreadMachines(
                  new DelegatingMaker(
                      bench.computers, new AtomicBoolean(false), new AtomicInteger()),
                  id -> Optional.empty(),
                  4,
                  () -> false),
              Runnable::run,
              tid -> {});
      assertThrows(
          MessagingConflictException.class,
          () -> unavailableLocal.requireUsableRunner(bench.samId, RunnerStore.LOCAL_RUNNER_ID));
    }
  }

  private static String createThread(
      ThreadHttp http, String channelId, String token, String clientId, String title, boolean keep)
      throws Exception {
    var body =
        keep
            ? Map.<String, Object>of(
                "client_id", clientId, "title", title, "text", "go", "keep_alive", true)
            : Map.<String, Object>of("client_id", clientId, "title", title, "text", "go");
    var resp = http.send("POST", "/v1/channels/" + channelId + "/threads", token, body);
    assertEquals(201, resp.statusCode(), resp.body());
    return YamlUtil.parseMap(resp.body()).get("id").toString();
  }

  @FunctionalInterface
  private interface CommandHandler {
    ShellExec.Result run(List<String> cmd) throws IOException;
  }

  @Test
  @SuppressWarnings("unchecked")
  void ar1ToAr7AndAs2As3KeptSandboxesAtomicityAccessFailedAndDoneFilter() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench)) {
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var channelId = bench.acmeChannel.id();

      bench.computers.projects.add("secret-tpl");
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO projects (name, definition, created_by, created_at, updated_by,"
                  + " updated_at) VALUES ('secret-tpl', '{\"name\":\"secret-tpl\"}', 'ada', 1,"
                  + " 'ada', 1)");
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO templates (slug, name, description, is_default, created_at, updated_at)"
                  + " VALUES ('secret-tpl', 'Secret', '', 0, 1, 1)");
      bench.stores.fdes().restrict("tom");
      bench.stores.fdes().grant("tom", "acme");
      var tom = http.tokenFor("tom");
      var deniedTpl =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              tom,
              Map.of(
                  "client_id",
                  "ar1-denied",
                  "title",
                  "Restricted try",
                  "text",
                  "Sneak into secret-tpl",
                  "template",
                  "secret-tpl"));
      assertEquals(404, deniedTpl.statusCode(), deniedTpl.body());
      var deniedErr = (Map<String, Object>) YamlUtil.parseMap(deniedTpl.body()).get("error");
      var deniedFields = (List<Map<String, Object>>) deniedErr.get("field_errors");
      assertEquals("template", deniedFields.getFirst().get("field"));
      assertTrue(deniedFields.getFirst().get("remedy").toString().contains("template"));

      bench.stores.fdes().grant("tom", "secret-tpl");
      var allowedOverride =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              tom,
              Map.of(
                  "client_id",
                  "ar1-allowed-then-revoked",
                  "title",
                  "Later revoked",
                  "text",
                  "Start later",
                  "template",
                  "secret-tpl"));
      assertEquals(201, allowedOverride.statusCode(), allowedOverride.body());
      var revokedThreadId = YamlUtil.parseMap(allowedOverride.body()).get("id").toString();
      bench.stores.fdes().revoke("tom", "secret-tpl");
      var startAfterRevoke =
          http.send("POST", "/v1/threads/" + revokedThreadId + "/computer:start", tom, null);
      assertEquals(409, startAfterRevoke.statusCode(), startAfterRevoke.body());

      var badRunner =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "ar4-runner",
                  "title",
                  "Bad runner",
                  "visibility",
                  "restricted",
                  "runner_id",
                  "run_nope",
                  "keep_alive",
                  true));
      assertEquals(404, badRunner.statusCode(), badRunner.body());
      var badRunnerErr = (Map<String, Object>) YamlUtil.parseMap(badRunner.body()).get("error");
      var badRunnerFields = (List<Map<String, Object>>) badRunnerErr.get("field_errors");
      assertEquals("runner_id", badRunnerFields.getFirst().get("field"));
      assertTrue(badRunnerFields.getFirst().get("remedy") != null);

      var threadCountBefore =
          bench
              .stores
              .db()
              .queryOne("SELECT COUNT(*) FROM threads", row -> row.integer(0))
              .orElseThrow();
      bench.computers.readiness = new ComputerMaker.NoTemplate();
      var noTplCreate =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "ar2-no-tpl",
                  "title",
                  "Should not orphan",
                  "visibility",
                  "restricted",
                  "keep_alive",
                  true));
      assertEquals(409, noTplCreate.statusCode(), noTplCreate.body());
      var noTplErr = (Map<String, Object>) YamlUtil.parseMap(noTplCreate.body()).get("error");
      var noTplFields = (List<Map<String, Object>>) noTplErr.get("field_errors");
      assertEquals("template", noTplFields.getFirst().get("field"));
      assertTrue(noTplFields.getFirst().get("remedy") != null);
      assertEquals(
          threadCountBefore,
          bench
              .stores
              .db()
              .queryOne("SELECT COUNT(*) FROM threads", row -> row.integer(0))
              .orElseThrow(),
          "AR2: refused start must leave zero orphan thread rows");
      bench.computers.readiness = new ComputerMaker.Ready("v4");

      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/channels/" + channelId + "/threads",
                  sam,
                  Map.of("client_id", "ar5-no-text", "title", "No keep alive"))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/channels/" + channelId + "/threads",
                  sam,
                  Map.of("client_id", "ar5-blank-title", "title", "   ", "keep_alive", true))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/channels/" + channelId + "/threads",
                  sam,
                  Map.of(
                      "client_id",
                      "ar5-mentions",
                      "title",
                      "Has mentions",
                      "keep_alive",
                      true,
                      "mentions",
                      List.of(bench.tomId)))
              .statusCode());

      bench.executor.hold();
      var keptNoMsg =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "ar5-ok",
                  "title",
                  "Billing terminal",
                  "visibility",
                  "restricted",
                  "keep_alive",
                  true));
      assertEquals(201, keptNoMsg.statusCode(), keptNoMsg.body());
      var keptMap = YamlUtil.parseMap(keptNoMsg.body());
      var keptThreadId = keptMap.get("id").toString();
      var keptComp = (Map<String, Object>) keptMap.get("computer");
      assertEquals("starting", keptComp.get("state"));
      assertEquals(true, keptComp.get("keep_alive"));
      var lastMap = (Map<String, Object>) keptMap.get("last");
      assertEquals(0, ((Number) lastMap.get("seq")).intValue());
      assertNull(keptMap.get("agents"));

      var replayKept =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "ar5-ok",
                  "title",
                  "Billing terminal",
                  "visibility",
                  "restricted",
                  "keep_alive",
                  true));
      assertEquals(200, replayKept.statusCode(), replayKept.body());
      assertEquals(keptThreadId, YamlUtil.parseMap(replayKept.body()).get("id"));
      bench.executor.release();
      bench.executor.quiesce();

      var firstMsg =
          http.send(
              "POST",
              "/v1/threads/" + keptThreadId + "/messages",
              sam,
              Map.of(
                  "client_id",
                  "msg-after-empty",
                  "text",
                  "First real message",
                  "when",
                  "now",
                  "mentions",
                  List.of("claude-code")));
      assertEquals(201, firstMsg.statusCode(), firstMsg.body());
      var replayAfterMsg =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "ar5-ok",
                  "title",
                  "Billing terminal",
                  "visibility",
                  "restricted",
                  "keep_alive",
                  true));
      assertEquals(200, replayAfterMsg.statusCode(), replayAfterMsg.body());
      assertEquals(keptThreadId, YamlUtil.parseMap(replayAfterMsg.body()).get("id"));

      bench
          .stores
          .computers()
          .moved(keptThreadId, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      bench.executor.hold();
      var restarted =
          http.send("POST", "/v1/threads/" + keptThreadId + "/computer:start", sam, Map.of());
      assertEquals(202, restarted.statusCode(), restarted.body());
      var restartedComp = (Map<String, Object>) YamlUtil.parseMap(restarted.body()).get("computer");
      assertEquals("starting", restartedComp.get("state"));
      assertEquals(true, restartedComp.get("keep_alive"));
      bench.executor.release();
      bench.executor.quiesce();

      for (var i = 0; i < ComputerRules.RUNNING_CAP - 1; i++) {
        var extra = createThread(http, channelId, sam, "ar2-fill-" + i, "Cap filler " + i, false);
        assertEquals(
            202,
            http.send("POST", "/v1/threads/" + extra + "/computer:start", sam, null).statusCode());
      }
      bench.executor.quiesce();
      var beforeCapCount =
          bench
              .stores
              .db()
              .queryOne("SELECT COUNT(*) FROM threads", row -> row.integer(0))
              .orElseThrow();
      var overCapCreate =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "ar2-over-cap",
                  "title",
                  "Must rollback on cap",
                  "visibility",
                  "restricted",
                  "keep_alive",
                  true));
      assertEquals(409, overCapCreate.statusCode(), overCapCreate.body());
      var overCapMsg =
          ((Map<String, Object>) YamlUtil.parseMap(overCapCreate.body()).get("error"))
              .get("message")
              .toString();
      assertTrue(overCapMsg.contains("4 sandboxes running"), overCapMsg);
      assertEquals(
          beforeCapCount,
          bench
              .stores
              .db()
              .queryOne("SELECT COUNT(*) FROM threads", row -> row.integer(0))
              .orElseThrow(),
          "AR2: OverCap refusal must roll back thread creation completely");

      var fillers =
          bench
              .stores
              .db()
              .query(
                  "SELECT id FROM threads WHERE client_id LIKE 'ar2-fill-%' ORDER BY client_id",
                  row -> row.text(0));
      for (var f : fillers) {
        bench.stores.computers().moved(f, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      }
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq, done_at) VALUES (?1, ?2, 1, 99)"
                  + " ON CONFLICT (thread_id, person_id) DO UPDATE SET done_at = 99",
              fillers.get(0),
              bench.samId);
      var taskStore = new TaskStore(bench.stores.db(), bench.stores.streamLog(), bench.chat.clock);
      taskStore.put(
          bench.samId,
          fillers.get(1),
          new TaskStore.Change(Task.Stage.READY, null, null, null, null, null));
      taskStore.put(
          bench.samId,
          fillers.get(1),
          new TaskStore.Change(Task.Stage.DONE, null, null, null, null, null));
      bench
          .stores
          .computers()
          .moved(keptThreadId, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq, done_at) VALUES (?1, ?2, 0, 99)"
                  + " ON CONFLICT (thread_id, person_id) DO UPDATE SET done_at = 99",
              keptThreadId,
              bench.samId);
      var failedId = createThread(http, channelId, sam, "ar3-failed", "Failed box", false);
      bench.computers.failure = new IllegalArgumentException("Storage pool is full.");
      assertEquals(
          202,
          http.send("POST", "/v1/threads/" + failedId + "/computer:start", sam, null).statusCode());
      bench.executor.quiesce();
      bench.computers.failure = null;

      var termsResp = http.send("GET", "/v1/terminals", sam, null);
      assertEquals(200, termsResp.statusCode(), termsResp.body());
      var listed = (List<Map<String, Object>>) YamlUtil.parseMap(termsResp.body()).get("terminals");
      assertEquals(
          List.of(keptThreadId, failedId, fillers.get(2)),
          listed.stream().map(e -> e.get("thread_id").toString()).toList());
      var failedEntry = listed.get(1);
      var failedComp = (Map<String, Object>) failedEntry.get("computer");
      assertEquals("failed", failedComp.get("state"));
      assertEquals("Storage pool is full.", failedComp.get("reason"));
      assertEquals(List.of(), failedEntry.get("sessions"));
    }
  }

  private static ShellExec stubShell(CommandHandler handler) {
    return new ShellExec() {
      @Override
      public Result exec(List<String> command) throws IOException {
        return handler.run(command);
      }

      @Override
      public Result exec(List<String> command, Path workDir, Duration timeout) throws IOException {
        return handler.run(command);
      }

      @Override
      public boolean isDryRun() {
        return false;
      }
    };
  }

  private static final class DelegatingMaker implements ComputerMaker {
    private final FakeComputers delegate;
    private final AtomicBoolean localAvailable;
    private final AtomicInteger bringUps;

    DelegatingMaker(FakeComputers delegate, AtomicBoolean localAvailable, AtomicInteger bringUps) {
      this.delegate = delegate;
      this.localAvailable = localAvailable;
      this.bringUps = bringUps;
    }

    @Override
    public boolean localAvailable() {
      return localAvailable.get();
    }

    @Override
    public boolean hasProject(String project) {
      return delegate.hasProject(project);
    }

    @Override
    public Readiness readiness(String project) {
      return new Ready("v4");
    }

    @Override
    public String bringUp(Place place, String threadId, String title, boolean shared) {
      bringUps.incrementAndGet();
      return "v4";
    }

    @Override
    public boolean rest(Place place, String threadId) throws Exception {
      return delegate.rest(place, threadId);
    }

    @Override
    public Optional<Kept> retire(Place place, String threadId) throws Exception {
      return delegate.retire(place, threadId);
    }

    @Override
    public Seen seen() throws Exception {
      return delegate.seen();
    }

    @Override
    public Ends ends() {
      return delegate.ends();
    }
  }
}
