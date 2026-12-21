/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import ai.singlr.sail.pty.SdNotify;
import ai.singlr.sail.pty.SessionFiles;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** End-to-end API, stream, PTY ordering, lifecycle, and coverage tests for Section K2 (AUTH-1). */
class AgentSignInApiTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @TempDir Path tempDir;

  @Test
  void companyAgentsSignInTicketRefusalsAndWarmReuse() throws Exception {
    var dir = Files.createDirectories(tempDir.resolve("bench"));
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code, codex, antigravity]\n")));
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var viewer = bench.chat.fdes.add("view", "Viewer", "view@example.com", "viewer");
      var viewerToken =
          new ai.singlr.sail.store.TokenStore(bench.chat.db)
              .create("tok-view", "viewer", viewer.id(), null)
              .token();

      // Remove pre-populated claude-code login so subscription vs api_key vs signed_out are all
      // shown.
      var logins = bench.stores.fdes().logins();
      for (var row : logins.list(bench.samId)) {
        if ("claude-code".equals(row.harness())) {
          logins.remove(bench.samId, Harnesses.of("claude-code"), row.name());
        }
      }
      var personAuth = PersonAuthStore.beside(bench.stores.db().path());
      var claudeCreds =
          personAuth.personDir(bench.samId).resolve(".claude").resolve(".credentials.json");
      Files.createDirectories(claudeCreds.getParent());
      Files.writeString(claudeCreds, "{\"ok\":true}\n");
      logins.store(bench.samId, Harnesses.of("codex"), "default", "api-key", "sk-test-codex");

      var agentsResp = http.send("GET", "/v1/company/agents", sam, null);
      assertEquals(200, agentsResp.statusCode(), agentsResp.body());
      @SuppressWarnings("unchecked")
      var agents = (List<Map<String, Object>>) YamlUtil.parseMap(agentsResp.body()).get("agents");
      var byId = new java.util.HashMap<String, Map<String, Object>>();
      agents.forEach(a -> byId.put(a.get("id").toString(), a));
      assertEquals(Boolean.FALSE, byId.get("antigravity").get("signed_in"));
      assertFalse(byId.get("antigravity").containsKey("auth_source"));
      assertEquals(Boolean.TRUE, byId.get("claude-code").get("signed_in"));
      assertEquals("subscription", byId.get("claude-code").get("auth_source"));
      assertEquals(Boolean.TRUE, byId.get("codex").get("signed_in"));
      assertEquals("api_key", byId.get("codex").get("auth_source"));

      // Viewer cannot request a sign-in ticket (403 read_only_credential).
      var viewerResp =
          http.send("POST", "/v1/agents/claude-code:sign-in-ticket", viewerToken, Map.of());
      assertEquals(403, viewerResp.statusCode(), viewerResp.body());

      // Unknown harness -> 404; unknown body field / invalid thread_id / unknown query -> 422.
      assertEquals(
          404, http.send("POST", "/v1/agents/unknown:sign-in-ticket", sam, Map.of()).statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of("extra", true))
              .statusCode());
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  sam,
                  Map.of("thread_id", "not-a-uuid"))
              .statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/agents/claude-code:sign-in-ticket?foo=1", sam, Map.of())
              .statusCode());

      // Standalone sign-in with no running thread computer brings up reusable signin-<8hex>
      // workspace.
      var standalone = http.send("POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of());
      assertEquals(201, standalone.statusCode(), standalone.body());
      var standaloneBody = YamlUtil.parseMap(standalone.body());
      assertEquals("claude-code", standaloneBody.get("harness"));
      assertEquals("open", standaloneBody.get("start"));
      assertTrue(standaloneBody.get("session").toString().startsWith("signin-"));
      @SuppressWarnings("unchecked")
      var standalonePlace = (Map<String, Object>) standaloneBody.get("place");
      assertEquals("acme", standalonePlace.get("project"));
      assertEquals(
          TurnComputers.signInWorkspaceName(bench.samId), standalonePlace.get("workspace"));

      // Create a thread with no computer yet, then sign in with thread_id -> starts thread's
      // computer!
      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-signin-new",
                              "title",
                              "Need sign in",
                              "text",
                              "Hello",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      // Non-owner refused with 403.
      assertEquals(
          403,
          http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  tom,
                  Map.of("thread_id", threadId))
              .statusCode());

      // Owner with thread_id starts thread's computer and gets ticket in it.
      var threadTicket =
          http.send(
              "POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of("thread_id", threadId));
      assertEquals(201, threadTicket.statusCode(), threadTicket.body());
      @SuppressWarnings("unchecked")
      var threadPlace = (Map<String, Object>) YamlUtil.parseMap(threadTicket.body()).get("place");
      assertEquals("acme", threadPlace.get("project"));
      assertEquals(ComputerRules.nameOf(threadId), threadPlace.get("workspace"));

      // Now standalone sign-in reuses that warm running thread computer instead of cold booting.
      var reused = http.send("POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of());
      assertEquals(201, reused.statusCode(), reused.body());
      @SuppressWarnings("unchecked")
      var reusedPlace = (Map<String, Object>) YamlUtil.parseMap(reused.body()).get("place");
      assertEquals(ComputerRules.nameOf(threadId), reusedPlace.get("workspace"));

      // Second thread with no computer yet also reuses sam's already-warm computer!
      var secondThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-signin-second",
                              "title",
                              "Second",
                              "text",
                              "Hi",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var reusedByThread =
          http.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of("thread_id", secondThread));
      assertEquals(201, reusedByThread.statusCode(), reusedByThread.body());

      // Remote-runner threads (personal_mac and cloud_incus) refuse with honest 409 message.
      var macRunner =
          bench
              .stores
              .runners()
              .enroll("sam-mac", RunnerStore.Kind.PERSONAL_MAC, bench.samId, 2, bench.samId)
              .value()
              .runner();
      var cloudRunner =
          bench
              .stores
              .runners()
              .enroll("cloud-1", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.samId)
              .value()
              .runner();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, since, shared, runner_id)"
                  + " VALUES (?, 'acme', 'ws-mac', 'running', ?, 0, ?)",
              secondThread,
              DateTimeUtils.now(),
              macRunner.id());
      var macRefused =
          http.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of("thread_id", secondThread));
      assertEquals(409, macRefused.statusCode(), macRefused.body());
      assertTrue(macRefused.body().contains("locally on your Mac"), macRefused.body());

      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_computers SET runner_id = ? WHERE thread_id = ?",
              cloudRunner.id(),
              secondThread);
      var cloudRefused =
          http.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of("thread_id", secondThread));
      assertEquals(404, cloudRefused.statusCode(), cloudRefused.body());
      assertTrue(cloudRefused.body().contains("terminal_not_offered"), cloudRefused.body());
    }
  }

  @Test
  void loginOperationsAndExternalRelayEmitPersonalAgentAuthChanged() throws Exception {
    var dir = Files.createDirectories(tempDir.resolve("logins-relay"));
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

      try (var samStream = http.openStream("/v1/stream", sam);
          var tomStream = http.openStream("/v1/stream", tom)) {
        samStream.live(WAIT);
        tomStream.live(WAIT);

        // Store API key via LoginOperations -> personal agent_auth.changed for sam only.
        var loginOps = new LoginOperations(bench.stores.fdes(), handle -> List.of());
        var samActor = new Actor("sam", Role.ADMIN, Actor.Lane.CLI);
        Actor.run(
            samActor,
            () -> {
              loginOps.store("codex", "default", "api-key", "sk-live-1", null);
              loginOps.store("codex", "backup", "api-key", "sk-live-2", null);
              loginOps.use("codex", "backup");
              loginOps.remove("codex", "backup", null);
            });

        var first = samStream.nextFrame(WAIT);
        assertEquals("agent_auth.changed", first.json().get("type"));
        @SuppressWarnings("unchecked")
        var firstObj = (Map<String, Object>) first.json().get("object");
        assertEquals("codex", firstObj.get("harness"));
        assertEquals(Boolean.TRUE, firstObj.get("signed_in"));
        assertEquals("api_key", firstObj.get("auth_source"));

        // Drain the other 3 transitions; final remove of default flips signed_in to false.
        samStream.nextFrame(WAIT);
        samStream.nextFrame(WAIT);
        var removedFrame = samStream.nextFrame(WAIT);
        assertEquals("agent_auth.changed", removedFrame.json().get("type"));
        @SuppressWarnings("unchecked")
        var removedObj = (Map<String, Object>) removedFrame.json().get("object");
        assertEquals(Boolean.FALSE, removedObj.get("signed_in"));
        assertFalse(removedObj.containsKey("auth_source"));

        // Simulate out-of-process sail-pty-host appending agent_auth.changed directly to SQLite.
        var personAuth = PersonAuthStore.beside(bench.stores.db().path());
        var claudeCreds =
            personAuth.personDir(bench.samId).resolve(".claude").resolve(".credentials.json");
        Files.createDirectories(claudeCreds.getParent());
        Files.writeString(claudeCreds, "{\"ok\":true}\n");
        var logins = bench.stores.fdes().logins();
        for (var row : logins.list(bench.samId)) {
          if ("claude-code".equals(row.harness())) {
            logins.remove(bench.samId, Harnesses.of("claude-code"), row.name());
          }
        }
        var externalLog = new StreamLog(bench.stores.db(), (ev, aud) -> {});
        AgentAuthStore.recordCaptured(
            bench.stores.db(),
            externalLog,
            bench.samId,
            "claude-code",
            logins,
            personAuth,
            DateTimeUtils.now());
        var relayed = bench.hub.relayExternalTerminalSessions(bench.stores.streamLog(), 50);
        assertEquals(1, relayed);
        var externalFrame = samStream.nextFrame(WAIT);
        assertEquals("agent_auth.changed", externalFrame.json().get("type"));
        @SuppressWarnings("unchecked")
        var extObj = (Map<String, Object>) externalFrame.json().get("object");
        assertEquals("claude-code", extObj.get("harness"));
        assertEquals("subscription", extObj.get("auth_source"));

        // Tom never received any of sam's personal agent_auth.changed events.
        var ch =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/channels",
                            tom,
                            Map.of("client_id", "ch-tom-check", "name", "tom-only"))
                        .body())
                .get("id")
                .toString();
        var tomFirst = tomStream.nextFrame(WAIT);
        assertEquals("channel.added", tomFirst.json().get("type"));
        assertEquals(ch, tomFirst.json().get("channel_id"));
      }
    }
  }

  @Test
  void ptySessionRunsBeforeSessionEndedStrictlyBeforeDeliveringSessionEnded() throws Exception {
    var order = new CopyOnWriteArrayList<String>();
    var endedLatch = new CountDownLatch(1);
    var endedReason = new AtomicReference<String>();
    var origin =
        new PtySession.Origin(
            "signin-order",
            "inst-order",
            "ada",
            "acme",
            "",
            List.of("sh", "-c", "exit 0"),
            "try",
            PtyMessage.Agent.signIn("claude-code"));
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin o) {}

          @Override
          public void sessionAttached(PtySession.Origin o, String fde) {}

          @Override
          public void beforeSessionEnded(PtySession.Origin o, String reason) {
            order.add("before:" + reason);
          }

          @Override
          public void sessionEnded(PtySession.Origin o, String reason) {
            order.add("after:" + reason);
          }
        };

    var session =
        PtySession.start(
            origin,
            events,
            List.of("sh", "-c", "exit 0"),
            Map.of(),
            tempDir,
            SessionFiles.in(Files.createDirectories(tempDir.resolve("pty-order")), "signin-order"),
            64 * 1024,
            80,
            24,
            "test",
            SdNotify.NONE);
    try {
      session.attach(
          frame -> {
            if (frame instanceof PtyMessage.SessionEnded(var reason)) {
              order.add("frame:" + reason);
              endedReason.set(reason);
              endedLatch.countDown();
            }
          },
          false,
          "ada");
      assertTrue(endedLatch.await(10, TimeUnit.SECONDS), "SessionEnded delivered");
      assertEquals("exited(0)", endedReason.get());
      assertTrue(
          order.indexOf("before:exited(0)") >= 0
              && order.indexOf("frame:exited(0)") > order.indexOf("before:exited(0)"),
          "beforeSessionEnded must complete before SessionEnded frame is delivered: " + order);
    } finally {
      session.close();
    }
  }

  @Test
  void routinesAndTracesExposeBillingSourceAndOmitCostCentsForSubscription() throws Exception {
    var tracesDir = tempDir.resolve("traces-api");
    var clock = new ManualClock(Instant.parse("2026-12-19T12:00:00Z"), Duration.ofDays(7));
    try (var traces = new ColdTraceStore(tracesDir, clock);
        var fixture =
            MessagingServerFixture.start(
                new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-r", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          ada.token(),
                          Map.of("client_id", "th-r", "title", "Run", "text", "Go"))
                      .body())
              .get("id")
              .toString();

      var routines = new RoutineStore(fixture.db(), clock);
      var routine =
          routines
              .create(
                  ada.id(),
                  new RoutineTypes.CreateSpec(
                      "bill-check",
                      "Bill Check",
                      "",
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      chId,
                      ada.id(),
                      "claude-code",
                      "go",
                      RoutineTypes.ThreadMode.NEW_THREAD,
                      100L,
                      RoutineTypes.ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();

      var subClaim =
          routines.claimTriggered(routine.id(), "manual", false, clock.instant()).orElseThrow();
      routines.attachThread(subClaim.run().id(), routine.id(), threadId, false);
      routines.finishTurnForThread(
          threadId, 42L, "subscription", true, clock.instant().plusSeconds(1));

      var keyClaim =
          routines
              .claimTriggered(routine.id(), "manual", false, clock.instant().plusSeconds(2))
              .orElseThrow();
      routines.attachThread(keyClaim.run().id(), routine.id(), threadId, false);
      routines.finishTurnForThread(threadId, 42L, "api_key", true, clock.instant().plusSeconds(3));

      var runsResp =
          fixture.send("GET", "/v1/routines/" + routine.id() + "/runs", ada.token(), null);
      assertEquals(200, runsResp.statusCode(), runsResp.body());
      @SuppressWarnings("unchecked")
      var runs = (List<Map<String, Object>>) YamlUtil.parseMap(runsResp.body()).get("runs");
      assertEquals(2, runs.size());
      assertEquals("api_key", runs.get(0).get("billing_source"));
      assertEquals(42, runs.get(0).get("cost_cents"));
      assertEquals("subscription", runs.get(1).get("billing_source"));
      assertFalse(runs.get(1).containsKey("cost_cents"));

      traces.openRun(
          new ColdTraceStore.OpenRun(
              "tr-key",
              "r-key",
              "co",
              threadId,
              "claude-code",
              "helios",
              "claude",
              false,
              false,
              false,
              "api_key"));
      traces.finishRun("tr-key", "done", 100L, 50L, 410_000L);
      traces.openRun(
          new ColdTraceStore.OpenRun(
              "tr-sub",
              "r-sub",
              "co",
              threadId,
              "claude-code",
              "harness",
              "claude-code",
              false,
              false,
              false,
              "subscription"));
      traces.finishRun("tr-sub", "done", 100L, 50L, 990_000L);

      var keyTrace = TracesRouter.traceMap(traces.find("tr-key").orElseThrow());
      var subTrace = TracesRouter.traceMap(traces.find("tr-sub").orElseThrow());
      assertEquals("api_key", keyTrace.get("billing_source"));
      assertEquals(41L, keyTrace.get("cost_cents"));
      assertEquals("subscription", subTrace.get("billing_source"));
      assertFalse(subTrace.containsKey("cost_cents"));
    }
  }

  @Test
  void noComputersAndStandAloneSignInErrorBranchesAndLifecycleIdleStop() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-19T14:00:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-nc", "name", "nc"))
                      .body())
              .get("id")
              .toString();
      var thId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          ada.token(),
                          Map.of("client_id", "th-nc", "title", "T", "text", "Hi"))
                      .body())
              .get("id")
              .toString();

      // NoComputers.prepareSignIn refuses with and without thread_id.
      var none = ComputerDoors.none(fixture.stores());
      assertThrows(
          ai.singlr.sail.store.MessagingConflictException.class,
          () -> none.prepareSignIn(ada.id(), "claude-code", null));
      assertThrows(
          ai.singlr.sail.store.MessagingConflictException.class,
          () -> none.prepareSignIn(ada.id(), "claude-code", thId));

      // CompanyEndpoints with null personAuth returns signed_in: null (unknown).
      fixture.addProject("p-unk", List.of("claude-code"));
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
              chId,
              "p-unk");
      var endpoints =
          new CompanyEndpoints(
              fixture.db(),
              fixture.fdes(),
              fixture.stores().channels(),
              fixture.stores().streamLog(),
              fixture.stores().runners(),
              true,
              null);
      var statusMap =
          AgentAuthStore.resolveAll(
              fixture.db(), ada.id(), List.of("claude-code"), fixture.fdes().logins(), null);
      assertNull(statusMap.get("claude-code").signedIn());
      assertNotNull(endpoints);

      // Remote-only control plane (NoComputers + enrolled remote runner) returns signed_in: null.
      fixture.addProject("p-rem", List.of("claude-code", "codex"));
      fixture
          .db()
          .execute("UPDATE channel_environments SET project = 'p-rem' WHERE channel_id = ?", chId);
      fixture
          .stores()
          .runners()
          .enroll("cloud-only", RunnerStore.Kind.CLOUD_INCUS, null, 4, ada.id());
      var remoteAgentsResp = fixture.send("GET", "/v1/company/agents", ada.token(), null);
      assertEquals(200, remoteAgentsResp.statusCode(), remoteAgentsResp.body());
      @SuppressWarnings("unchecked")
      var remoteAgents =
          (List<Map<String, Object>>) YamlUtil.parseMap(remoteAgentsResp.body()).get("agents");
      var remoteById = new java.util.HashMap<String, Map<String, Object>>();
      remoteAgents.forEach(a -> remoteById.put(a.get("id").toString(), a));
      assertNull(remoteById.get("claude-code").get("signed_in"));
      assertFalse(remoteById.get("claude-code").containsKey("auth_source"));
      assertNull(remoteById.get("codex").get("signed_in"));
      fixture
          .db()
          .execute("UPDATE channel_environments SET project = 'p-unk' WHERE channel_id = ?", chId);

      // ComputerLifecycle stops idle signin:* container after 15 minutes unattended.
      var rested = new ArrayList<ComputerMaker.Place>();
      var signInPlace =
          new ComputerMaker.Place("p-unk", TurnComputers.signInWorkspaceName(ada.id()));
      var normalPlace = new ComputerMaker.Place("p-unk", "ws-normal");
      var signInTag = TurnComputers.SIGN_IN_TAG_PREFIX + ada.id();
      var attended = new java.util.HashSet<ComputerMaker.Place>();
      attended.add(signInPlace);
      var restMode = new String[] {"ok"};
      var unattendedErr = new AtomicReference<Optional<String>>(Optional.empty());
      ComputerMaker fakeMaker =
          new ComputerMaker() {
            @Override
            public boolean hasProject(String project) {
              return "p-unk".equals(project);
            }

            @Override
            public Readiness readiness(String project) {
              return new Ready("v1");
            }

            @Override
            public String bringUp(Place place, String threadId, String title, boolean shared) {
              return "v1";
            }

            @Override
            public Seen seen() {
              return new Seen(
                  Map.of(signInPlace, true, normalPlace, true),
                  attended,
                  java.util.Set.of(),
                  Map.of(signInPlace, signInTag, normalPlace, "normal-thread"),
                  unattendedErr.get());
            }

            @Override
            public Ends ends() {
              throw new UnsupportedOperationException();
            }

            @Override
            public boolean rest(Place place, String threadId) throws Exception {
              if ("fail".equals(restMode[0])) {
                throw new IOException("incus busy");
              }
              if ("interrupt".equals(restMode[0])) {
                throw new InterruptedException("stop");
              }
              if ("false".equals(restMode[0])) {
                return false;
              }
              rested.add(place);
              return true;
            }

            @Override
            public Optional<Kept> retire(Place place, String threadId) {
              return Optional.empty();
            }
          };
      var starts =
          new ComputerStarts(
              fixture.stores().computers(),
              fakeMaker,
              id -> Optional.of(new Actor("ada", Role.ADMIN, Actor.Lane.CLI)),
              4,
              Runnable::run,
              id -> {},
              () -> false);
      var lifecycle = new ComputerLifecycle(fixture.stores().computers(), fakeMaker, starts, clock);

      // Attended -> not stopped.
      lifecycle.sweep();
      assertTrue(rested.isEmpty());

      // Unattended error -> skipped.
      attended.clear();
      unattendedErr.set(Optional.of("pty host unreachable"));
      lifecycle.sweep();
      assertTrue(rested.isEmpty());

      // Now unattended and readable -> starts idle timer, does not stop yet.
      unattendedErr.set(Optional.empty());
      lifecycle.sweep();
      assertTrue(rested.isEmpty());

      // Advance 15m with rest failure -> logs and survives.
      clock.advance(Duration.ofMinutes(15));
      restMode[0] = "fail";
      lifecycle.sweep();
      assertTrue(rested.isEmpty());

      // InterruptedException restores interrupt flag.
      restMode[0] = "interrupt";
      lifecycle.sweep();
      assertTrue(Thread.interrupted());

      // Rest returning false leaves idle entry tracked until it succeeds.
      restMode[0] = "false";
      lifecycle.sweep();
      assertTrue(rested.isEmpty());

      // Next sweep succeeds and stops the idle sign-in container.
      restMode[0] = "ok";
      lifecycle.sweep();
      assertEquals(List.of(signInPlace), rested);
    }
  }

  @Test
  void turnComputersSignInErrorAndFallbackBranches() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-19T15:00:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var adaActor = new Actor("ada", Role.ADMIN, Actor.Lane.CLI);
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-tc", "name", "tc"))
                      .body())
              .get("id")
              .toString();
      var thId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          ada.token(),
                          Map.of("client_id", "th-tc", "title", "T", "text", "Hi"))
                      .body())
              .get("id")
              .toString();

      var hasProject = new boolean[] {true};
      var readiness = new AtomicReference<ComputerMaker.Readiness>(new ComputerMaker.Ready("v1"));
      var bringUpBehavior = new AtomicReference<String>("ok");
      var holds = new boolean[] {false};

      ComputerMaker fakeMaker =
          new ComputerMaker() {
            @Override
            public boolean hasProject(String project) {
              return hasProject[0];
            }

            @Override
            public Readiness readiness(String project) {
              return readiness.get();
            }

            @Override
            public String bringUp(Place place, String threadId, String title, boolean shared)
                throws Exception {
              return switch (bringUpBehavior.get()) {
                case "interrupt" -> throw new InterruptedException("interrupted");
                case "io" -> throw new IOException("disk full");
                case "gone" -> throw new Gone(place);
                default -> "v1";
              };
            }

            @Override
            public Seen seen() {
              return new Seen(
                  Map.of(), java.util.Set.of(), java.util.Set.of(), Map.of(), Optional.empty());
            }

            @Override
            public Ends ends() {
              throw new UnsupportedOperationException();
            }

            @Override
            public boolean rest(Place place, String threadId) {
              return true;
            }

            @Override
            public Optional<Kept> retire(Place place, String threadId) {
              return Optional.empty();
            }
          };

      var machines =
          new ThreadMachines(
              fakeMaker,
              id -> Optional.of(adaActor),
              4,
              () -> false,
              TurnComputers.PreTurnHook.NONE);
      var turnComputers =
          new TurnComputers(
              fixture.stores(),
              (owner, project, ws, tId) -> holds[0],
              machines,
              Runnable::run,
              id -> {});

      Actor.call(
          adaActor,
          () -> {
            // 1. No channel environment offers claude-code yet.
            assertThrows(
                ai.singlr.sail.store.MessagingConflictException.class,
                () -> turnComputers.prepareSignIn(ada.id(), "claude-code", null));

            // Attach project offering claude-code, plus a non-held running computer to exercise
            // findWarmSignInPlace miss path.
            fixture.addProject("p-tc", List.of("claude-code"));
            fixture
                .db()
                .execute(
                    "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
                    chId,
                    "p-tc");
            fixture
                .db()
                .execute(
                    "INSERT INTO thread_computers (thread_id, project, workspace, state, since, shared)"
                        + " VALUES (?, 'p-tc', 'ws-stale', 'running', ?, 0)",
                    thId,
                    clock.instant());
            // 2. maker.hasProject == false
            hasProject[0] = false;
            assertThrows(
                ai.singlr.sail.store.MessagingConflictException.class,
                () -> turnComputers.prepareSignIn(ada.id(), "claude-code", null));
            hasProject[0] = true;

            // 3. NoTemplate
            readiness.set(new ComputerMaker.NoTemplate());
            assertThrows(
                ai.singlr.sail.store.MessagingConflictException.class,
                () -> turnComputers.prepareSignIn(ada.id(), "claude-code", null));

            // 4. Unavailable
            readiness.set(new ComputerMaker.Unavailable("box busy"));
            var unavail =
                assertThrows(
                    ai.singlr.sail.store.MessagingConflictException.class,
                    () -> turnComputers.prepareSignIn(ada.id(), "claude-code", null));
            assertEquals("box busy", unavail.getMessage());
            readiness.set(new ComputerMaker.Ready("v1"));

            // 5. bringUp throws InterruptedException
            bringUpBehavior.set("interrupt");
            assertThrows(
                ai.singlr.sail.store.MessagingConflictException.class,
                () -> turnComputers.prepareSignIn(ada.id(), "claude-code", null));
            assertTrue(Thread.interrupted());

            // 6. bringUp throws IOException
            bringUpBehavior.set("io");
            assertThrows(
                ai.singlr.sail.store.MessagingConflictException.class,
                () -> turnComputers.prepareSignIn(ada.id(), "claude-code", null));

            // 7. Thread whose project doesn't offer harness falls back cleanly to standalone
            // project offering it (and multi-project pick skips NoTemplate for a Ready sibling).
            fixture.addProject("p-codex-only", List.of("codex"));
            fixture.addProject("p-ready-2", List.of("claude-code"));
            var ch2Id =
                YamlUtil.parseMap(
                        fixture
                            .send(
                                "POST",
                                "/v1/channels",
                                ada.token(),
                                Map.of("client_id", "ch-tc-2", "name", "tc2"))
                            .body())
                    .get("id")
                    .toString();
            fixture
                .db()
                .execute(
                    "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
                    ch2Id,
                    "p-ready-2");
            var ch3Id =
                YamlUtil.parseMap(
                        fixture
                            .send(
                                "POST",
                                "/v1/channels",
                                ada.token(),
                                Map.of("client_id", "ch-tc-3", "name", "tc3"))
                            .body())
                    .get("id")
                    .toString();
            fixture
                .db()
                .execute(
                    "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
                    ch3Id,
                    "p-codex-only");
            var codexThread =
                YamlUtil.parseMap(
                        fixture
                            .send(
                                "POST",
                                "/v1/channels/" + ch3Id + "/threads",
                                ada.token(),
                                Map.of("client_id", "th-codex", "title", "C", "text", "Hi"))
                            .body())
                    .get("id")
                    .toString();
            bringUpBehavior.set("ok");
            var fallbackPlace = turnComputers.prepareSignIn(ada.id(), "claude-code", codexThread);
            assertEquals(TurnComputers.signInWorkspaceName(ada.id()), fallbackPlace.workspace());

            // 8. Thread sign-in when runNow ends in FAILED (reason != null) and GONE (reason ==
            // null).
            fixture.db().execute("DELETE FROM thread_computers WHERE thread_id = ?", thId);
            bringUpBehavior.set("io");
            assertThrows(
                ai.singlr.sail.store.MessagingConflictException.class,
                () -> turnComputers.prepareSignIn(ada.id(), "claude-code", thId));

            fixture
                .db()
                .execute(
                    "UPDATE thread_computers SET state = 'stopped', shared = 1 WHERE thread_id = ?",
                    thId);
            bringUpBehavior.set("gone");
            var goneEx =
                assertThrows(
                    ai.singlr.sail.store.MessagingConflictException.class,
                    () -> turnComputers.prepareSignIn(ada.id(), "claude-code", thId));
            assertEquals(ThreadComputers.COULD_NOT_START, goneEx.getMessage());
            return null;
          });
    }
  }

  @Test
  void workspaceDoorsAllowStoppedSignInRestartForOwnerAndRefuseNonOwner() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-19T15:30:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var sam = fixture.addPerson("sam", "Sam", "member");
      var tom = fixture.addPerson("tom", "Tom", "member");
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          sam.token(),
                          Map.of("client_id", "ch-wd", "name", "wd"))
                      .body())
              .get("id")
              .toString();
      fixture.addProject("p-wd", List.of("claude-code"));
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)", chId, "p-wd");

      var ws = ai.singlr.sail.store.ChannelComputers.signInWorkspaceName(sam.id());
      var tag = ai.singlr.sail.store.ChannelComputers.SIGN_IN_TAG_PREFIX + sam.id();
      var stopped =
          new ai.singlr.sail.engine.BoxInstances.Instance(
              new ai.singlr.sail.engine.ContainerManager.ContainerInfo(
                  "p-wd-" + ws, new ai.singlr.sail.engine.ContainerState.Stopped(), null),
              "container",
              "default",
              Map.of(
                  ai.singlr.sail.engine.BoxInstances.OWNER_KEY,
                  "sam",
                  ai.singlr.sail.engine.BoxInstances.THREAD_KEY,
                  tag),
              "",
              "");
      var members =
          WorkspaceDoors.Members.of(new ai.singlr.sail.store.ChannelComputers(fixture.db()));

      // Owner restarts their own stopped standalone signin-<8hex> container cleanly (B1 + B2).
      WorkspaceDoors.requireStartedByItsThread(
          members, "sam", "p-wd", ws, stopped, "it is not started");

      // Another person is refused.
      var refused =
          assertThrows(
              ApiException.class,
              () ->
                  WorkspaceDoors.requireStartedByItsThread(
                      members, "tom", "p-wd", ws, stopped, "it is not started"));
      assertEquals("conflict", refused.code());
    }
  }

  @Test
  void hostPtyCaptureSignInAuthAndChannelTurnPolicyBillingSource() throws Exception {
    // HostLanes.Pty.captureSignInAuth covers blank/unknown guards and real durable capture event.
    var dir = Files.createDirectories(tempDir.resolve("host-pty-lane"));
    var clock = new ManualClock(Instant.parse("2026-12-19T16:00:00Z"), Duration.ofDays(7));
    try (var db = ai.singlr.sail.store.Sqlite.open(dir.resolve("sail.db"))) {
      new ai.singlr.sail.store.SchemaManager(db).migrate();
      var fdes = new ai.singlr.sail.store.FdeStore(db);
      var ada = fdes.add("ada", "Ada", "ada@example.com", "admin");
      var dryShell = new ai.singlr.sail.engine.ShellExecutor(true);
      var lane = new HostLanes.Pty(db, null, null, null, null, null, dryShell);

      // Guard branches: non-zero exit, null/blank ownerHandle, null/blank harness, failed capture,
      // unknown handle.
      lane.captureSignInAuth("inst-1", "ada", "claude-code", "exited(130)");
      lane.captureSignInAuth("inst-1", null, "claude-code", "exited(0)");
      lane.captureSignInAuth("inst-1", "  ", "claude-code", "exited(0)");
      lane.captureSignInAuth("inst-1", "ada", null, "exited(0)");
      lane.captureSignInAuth("inst-1", "ada", " ", "exited(0)");
      lane.captureSignInAuth("inst-1", "nobody", "claude-code", "exited(0)");

      var failingShell =
          new ai.singlr.sail.engine.ShellExec() {
            @Override
            public Result exec(List<String> command) throws IOException {
              throw new IOException("container stopped");
            }

            @Override
            public Result exec(List<String> command, Path workingDir, Duration timeout)
                throws IOException {
              throw new IOException("container stopped");
            }

            @Override
            public boolean isDryRun() {
              return false;
            }
          };
      var failingLane = new HostLanes.Pty(db, null, null, null, null, null, failingShell);
      failingLane.captureSignInAuth("inst-1", "ada", "claude-code", "exited(0)");

      // Valid owner + persisted credential emits agent_auth.changed.
      var personAuth = PersonAuthStore.beside(db.path());
      var creds = personAuth.personDir(ada.id()).resolve(".claude").resolve(".credentials.json");
      Files.createDirectories(creds.getParent());
      Files.writeString(creds, "{\"token\":\"live\"}\n");
      lane.captureSignInAuth("inst-1", "ada", "claude-code", "exited(0)");
      var events =
          db.query(
              "SELECT type, payload FROM stream_events WHERE type = 'agent_auth.changed'",
              row -> row.text(1));
      assertEquals(1, events.size());
      assertTrue(events.getFirst().contains("\"subscription\""), events.getFirst());

      // ChannelTurnPolicy.onTurnClosed resolves subscription vs api_key vs null session.
      var streamLog = new StreamLog(db, (ev, aud) -> {});
      var channels = new ai.singlr.sail.store.ChannelStore(db, streamLog);
      var threads = new ai.singlr.sail.store.ThreadStore(db, streamLog);
      var messages = new ai.singlr.sail.store.ThreadMessages(db, streamLog);
      var routines = new RoutineStore(db, clock);
      var ch = channels.createChannel(ada.id(), "c-pol", "pol").value();
      var th =
          threads
              .createThread(
                  ada.id(),
                  ch.id(),
                  "t-pol",
                  "Pol",
                  "Go",
                  ai.singlr.sail.store.ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var integrations =
          new ai.singlr.sail.capability.IntegrationStore(
              db,
              ai.singlr.sail.capability.IntegrationSecrets.at(dir.resolve("s.key")),
              ai.singlr.sail.capability.TransportValidator.strict(),
              clock);
      var policy = new ChannelTurnPolicy(db, routines, integrations, messages, clock);

      // Null session branch.
      policy.onTurnClosed(th.id(), null, 0L, null, true);

      // Inside chat session -> billing_source = "subscription".
      var chats = new ai.singlr.sail.store.ChatStore(db);
      chats.open(
          new ai.singlr.sail.store.ChatStore.Chat(
              "sess-inside",
              ada.id(),
              "acme",
              "ws",
              "claude-code",
              "",
              true,
              "host",
              false,
              false,
              0L,
              clock.instant(),
              null,
              th.id()));
      var routine =
          routines
              .create(
                  ada.id(),
                  new RoutineTypes.CreateSpec(
                      "pol-r",
                      "Pol R",
                      "",
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      ch.id(),
                      ada.id(),
                      "claude-code",
                      "go",
                      RoutineTypes.ThreadMode.NEW_THREAD,
                      100L,
                      RoutineTypes.ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();
      var claim =
          routines.claimTriggered(routine.id(), "manual", false, clock.instant()).orElseThrow();
      routines.attachThread(claim.run().id(), routine.id(), th.id(), false);
      policy.onTurnClosed(
          th.id(),
          "sess-inside",
          1L,
          new ai.singlr.sail.store.TurnStore.Usage(10L, 5L, 0.50, 100L),
          true);
      var finished = routines.findRunById(claim.run().id()).orElseThrow();
      assertEquals("subscription", finished.billingSource());
      assertEquals(0L, finished.costCents());
    }
  }
}
