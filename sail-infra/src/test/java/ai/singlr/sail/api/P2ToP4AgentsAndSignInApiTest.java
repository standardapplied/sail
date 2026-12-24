/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.routine.RoutineSeeder;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TurnStore;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end verification for Section P2 (paused/enabled Company Agent channel default), P3
 * (reattaching to live/just-ended sign-in terminals across local and remote {@code cloud_incus}
 * runners + {@code 409}/{@code 404} refusals), and P4 (harness-run Company Agent auth fields on
 * {@code /v1/company/agents} and {@code /v1/channels/{c}/members} + {@link TurnStore} signed-out
 * harness resolution).
 */
class P2ToP4AgentsAndSignInApiTest {

  private static final Instant START = Instant.parse("2026-12-24T12:00:00Z");

  private Clock savedClock;

  @TempDir Path tempDir;

  @BeforeEach
  void pinClock() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
  }

  @AfterEach
  void restoreClock() {
    DateTimeUtils.clock = savedClock;
  }

  @Test
  @SuppressWarnings("unchecked")
  void p2CompanyAgentDefaultAttachesWhenEnabledAndCreatesAgentlessThreadWhenPausedOrPrivate()
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      var opsId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-p2-ops", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      var privId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-p2-priv", "name", "secret"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST", "/v1/channels/" + opsId + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());

      var routineId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/routines",
                          ada.token(),
                          Map.of(
                              "slug",
                              "ops-bot",
                              "name",
                              "Ops Bot",
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              opsId,
                              "agent",
                              "claude-code",
                              "prompt",
                              "Help ops."))
                      .body())
              .get("id")
              .toString();
      var secretRoutineId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/routines",
                          ada.token(),
                          Map.of(
                              "slug",
                              "secret-bot",
                              "name",
                              "Secret Bot",
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              privId,
                              "agent",
                              "claude-code",
                              "prompt",
                              "Private."))
                      .body())
              .get("id")
              .toString();

      // Setting default_agent to an enabled visible Company Agent by slug canonicalizes to its id.
      var patched =
          fixture.send(
              "PATCH", "/v1/channels/" + opsId, ada.token(), Map.of("default_agent", "ops-bot"));
      assertEquals(200, patched.statusCode(), patched.body());
      assertEquals(routineId, YamlUtil.parseMap(patched.body()).get("default_agent"));

      // While enabled, a thread started with no explicit agent attaches the Company Agent.
      var enabledThread =
          fixture.send(
              "POST",
              "/v1/channels/" + opsId + "/threads",
              bob.token(),
              Map.of(
                  "client_id",
                  "th-p2-enabled",
                  "title",
                  "Enabled default",
                  "text",
                  "Hello.",
                  "visibility",
                  "channel"));
      assertEquals(201, enabledThread.statusCode(), enabledThread.body());
      var enabledBody = YamlUtil.parseMap(enabledThread.body());
      assertEquals(routineId, ((Map<?, ?>) enabledBody.get("agent")).get("id"));

      // Pause the Company Agent -> channel thread start without explicit agent creates an
      // agentless thread (201) without refusing, while explicit agent/mention still refuses 422.
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/routines/" + routineId, ada.token(), Map.of("enabled", false))
              .statusCode());
      var pausedThread =
          fixture.send(
              "POST",
              "/v1/channels/" + opsId + "/threads",
              bob.token(),
              Map.of(
                  "client_id",
                  "th-p2-paused",
                  "title",
                  "Paused default",
                  "text",
                  "No agent should attach.",
                  "visibility",
                  "channel"));
      assertEquals(201, pausedThread.statusCode(), pausedThread.body());
      var pausedBody = YamlUtil.parseMap(pausedThread.body());
      assertNull(pausedBody.get("agent"));
      assertNull(pausedBody.get("agents"));

      // Explicit agent or mention of the paused Company Agent is still refused 422.
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + opsId + "/threads",
                  bob.token(),
                  Map.of(
                      "client_id",
                      "th-p2-explicit-paused",
                      "title",
                      "Explicit",
                      "text",
                      "Please run.",
                      "agent",
                      "ops-bot"))
              .statusCode());

      // Setting default_agent directly to a paused Company Agent is refused 422.
      var setPaused =
          fixture.send(
              "PATCH", "/v1/channels/" + opsId, ada.token(), Map.of("default_agent", "ops-bot"));
      assertEquals(422, setPaused.statusCode(), setPaused.body());

      // Cross-channel confinement: Ada sets ops's default_agent to secret-bot (from privId),
      // Bob (not a member of privId) starts a thread in ops -> no agent attached, no leak.
      assertEquals(
          200,
          fixture
              .send(
                  "PATCH",
                  "/v1/channels/" + opsId,
                  ada.token(),
                  Map.of("default_agent", secretRoutineId))
              .statusCode());
      var bobInOps =
          fixture.send(
              "POST",
              "/v1/channels/" + opsId + "/threads",
              bob.token(),
              Map.of(
                  "client_id",
                  "th-p2-confined",
                  "title",
                  "Confined",
                  "text",
                  "Hi.",
                  "visibility",
                  "channel"));
      assertEquals(201, bobInOps.statusCode(), bobInOps.body());
      assertNull(YamlUtil.parseMap(bobInOps.body()).get("agent"));

      // RoutineSeeder must never store a Company Agent UUID as Chief of Staff's harness.
      fixture.stores().db().execute("DELETE FROM company_seeds");
      assertTrue(
          RoutineSeeder.seedIfAbsent(fixture.stores().db(), opsId, ada.id(), routineId, START));
      var seededAgent =
          fixture
              .stores()
              .db()
              .queryOne(
                  "SELECT agent FROM routines WHERE slug = ?1",
                  row -> row.text(0),
                  RoutineSeeder.SLUG)
              .orElseThrow();
      assertEquals("claude-code", seededAgent);

      // NoComputers refuses explicit { session } and { thread_id, session } with 409 (not 404).
      var noCompSession =
          fixture.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              ada.token(),
              Map.of("session", "signin-12345678"));
      assertEquals(409, noCompSession.statusCode(), noCompSession.body());
      var noCompThreadId = YamlUtil.parseMap(bobInOps.body()).get("id").toString();
      var noCompThreadSession =
          fixture.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              bob.token(),
              Map.of("thread_id", noCompThreadId, "session", "signin-12345678"));
      assertEquals(409, noCompThreadSession.statusCode(), noCompThreadSession.body());
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void p3SignInTicketReattachesLiveAndJustEndedSessionsOnLocalAndRemoteHosts() throws Exception {
    var dir = Files.createDirectories(tempDir.resolve("p3-local"));
    var sessions = new AtomicReference<List<PtyMessage.SessionInfo>>(List.of());
    var issuedActions = new ArrayList<String>();
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                issuedActions.add(action.wire() + ":" + target);
                return new PtyMessage.Ticket("tkt-" + action.wire() + "-" + target);
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(sessions.get(), "");
              }
            },
            new InetSocketAddress("127.0.0.1", 7070),
            null);

    try (var bench = new ThreadBench(dir);
        var http =
            new ThreadHttp(
                bench, new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door)))) {
      var sam = http.tokenFor("sam");
      var ws = TurnComputers.signInWorkspaceName(bench.samId);

      // Invalid session name -> 422.
      assertEquals(
          422,
          http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  sam,
                  Map.of("session", "bad session name!"))
              .statusCode());

      // Live sign-in session owned by sam for claude-code (plus tom's session and a codex session
      // that must be ignored).
      var samLive =
          new PtyMessage.SessionInfo(
              "signin-11111111",
              "inst-1",
              true,
              0,
              "",
              "",
              List.of("claude", "auth", "login"),
              "acme",
              ws,
              "sam",
              START.toEpochMilli(),
              "",
              PtyMessage.Agent.signIn("claude-code"));
      var tomLive =
          new PtyMessage.SessionInfo(
              "signin-22222222",
              "inst-2",
              true,
              0,
              "",
              "",
              List.of("claude", "auth", "login"),
              "acme",
              ws,
              "tom",
              START.plusSeconds(10).toEpochMilli(),
              "",
              PtyMessage.Agent.signIn("claude-code"));
      var samCodex =
          new PtyMessage.SessionInfo(
              "signin-33333333",
              "inst-3",
              true,
              0,
              "",
              "",
              List.of("codex", "login"),
              "acme",
              ws,
              "sam",
              START.plusSeconds(20).toEpochMilli(),
              "",
              PtyMessage.Agent.signIn("codex"));
      sessions.set(List.of(samLive, tomLive, samCodex));

      // Calling without session auto-reattaches to sam's live claude-code sign-in session.
      var autoReattach = http.send("POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of());
      assertEquals(201, autoReattach.statusCode(), autoReattach.body());
      var autoBody = YamlUtil.parseMap(autoReattach.body());
      assertEquals("attach", autoBody.get("start"));
      assertEquals("signin-11111111", autoBody.get("session"));
      assertEquals("claude-code", autoBody.get("harness"));

      // Explicit session matches sam's session, refuses tom's session and codex session with 404.
      var explicitReattach =
          http.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of("session", "signin-11111111"));
      assertEquals(201, explicitReattach.statusCode(), explicitReattach.body());
      assertEquals("attach", YamlUtil.parseMap(explicitReattach.body()).get("start"));

      assertEquals(
          404,
          http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  sam,
                  Map.of("session", "signin-22222222"))
              .statusCode());
      assertEquals(
          404,
          http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  sam,
                  Map.of("session", "signin-33333333"))
              .statusCode());

      // Freshly ended (justEnded, live=false) sign-in session: explicit session still attaches so
      // replayEnded delivers buffered output + SessionEnded; bare {} opens a fresh session.
      var samJustEnded =
          new PtyMessage.SessionInfo(
              "signin-11111111",
              "inst-1",
              false,
              0,
              "",
              "",
              List.of("claude", "auth", "login"),
              "acme",
              ws,
              "sam",
              START.toEpochMilli(),
              "exited(0)",
              PtyMessage.Agent.signIn("claude-code"));
      sessions.set(List.of(samJustEnded));
      var attachEnded =
          http.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of("session", "signin-11111111"));
      assertEquals(201, attachEnded.statusCode(), attachEnded.body());
      assertEquals("attach", YamlUtil.parseMap(attachEnded.body()).get("start"));

      var openFresh = http.send("POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of());
      assertEquals(201, openFresh.statusCode(), openFresh.body());
      assertEquals("open", YamlUtil.parseMap(openFresh.body()).get("start"));

      // Thread-scoped local sign-in reattach + gone session 404.
      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-p3-local",
                              "title",
                              "Thread sign-in",
                              "text",
                              "Hi.",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      bench.share(threadId, "try");
      var threadLive =
          new PtyMessage.SessionInfo(
              "signin-44444444",
              "inst-4",
              true,
              0,
              "",
              "",
              List.of("claude", "auth", "login"),
              "acme",
              "try",
              "sam",
              START.toEpochMilli(),
              "",
              PtyMessage.Agent.signIn("claude-code"));
      sessions.set(List.of(threadLive));
      var threadAutoReattach =
          http.send(
              "POST", "/v1/agents/claude-code:sign-in-ticket", sam, Map.of("thread_id", threadId));
      assertEquals(201, threadAutoReattach.statusCode(), threadAutoReattach.body());
      assertEquals("attach", YamlUtil.parseMap(threadAutoReattach.body()).get("start"));
      var threadReattach =
          http.send(
              "POST",
              "/v1/agents/claude-code:sign-in-ticket",
              sam,
              Map.of("thread_id", threadId, "session", "signin-44444444"));
      assertEquals(201, threadReattach.statusCode(), threadReattach.body());
      assertEquals("attach", YamlUtil.parseMap(threadReattach.body()).get("start"));
      // Stopped local thread with explicit { thread_id, session } returns 404 without cold-starting
      // the stopped container.
      var stoppedThreadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-p3-stopped-local",
                              "title",
                              "Stopped local",
                              "text",
                              "Hi.",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, since, shared)"
                  + " VALUES (?, 'acme', 'ws-stopped', 'stopped', ?, 0)",
              stoppedThreadId,
              START);
      sessions.set(List.of());
      assertEquals(
          404,
          http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  sam,
                  Map.of("thread_id", stoppedThreadId, "session", "signin-gone0001"))
              .statusCode());
      var stoppedState =
          bench
              .stores
              .db()
              .queryOne(
                  "SELECT state FROM thread_computers WHERE thread_id = ?1",
                  row -> row.text(0),
                  stoppedThreadId)
              .orElseThrow();
      assertEquals("stopped", stoppedState, "404 reconnect must not cold-start stopped container");
    }

    // Remote cloud_incus runner sign-in reattach + gone session 404 via RemoteTerminalRelay.
    var remoteDir = Files.createDirectories(tempDir.resolve("p3-remote"));
    try (var bench = new ThreadBench(remoteDir)) {
      var stores = bench.stores;
      var enrolled =
          stores
              .runners()
              .enroll("cloud-p3", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.samId)
              .value();
      var runnerId = enrolled.runner().id();
      var threadId =
          stores
              .threads()
              .createThread(
                  bench.samId,
                  bench.acmeChannel.id(),
                  "th-p3-remote",
                  "Remote sign-in",
                  "Hi.",
                  ai.singlr.sail.store.ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "none")
              .value()
              .id();
      stores
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, since, shared, runner_id)"
                  + " VALUES (?, 'acme', 'ws-r1', 'running', ?, 0, ?)",
              threadId,
              START,
              runnerId);

      var remoteSessions =
          new AtomicReference<List<Map<String, Object>>>(
              List.of(
                  Map.ofEntries(
                      Map.entry("name", "signin-99999999"),
                      Map.entry("instance", "inst-r1"),
                      Map.entry("live", true),
                      Map.entry("attached", 0),
                      Map.entry("writer", ""),
                      Map.entry("room", ""),
                      Map.entry("command", List.of("claude", "auth", "login")),
                      Map.entry("project", "acme"),
                      Map.entry("workspace", "ws-r1"),
                      Map.entry("opener", "sam"),
                      Map.entry("created_at_ms", START.toEpochMilli()),
                      Map.entry("ended_reason", ""),
                      Map.entry(
                          "agent",
                          Map.of(
                              "harness",
                              "claude-code",
                              "mode",
                              "",
                              "inside",
                              true,
                              "sign_in",
                              true)))));
      var macRunner =
          stores
              .runners()
              .enroll("sam-mac-p3", RunnerStore.Kind.PERSONAL_MAC, bench.samId, 2, bench.samId)
              .value()
              .runner();
      var offlineCloud =
          stores
              .runners()
              .enroll("cloud-offline-p3", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.samId)
              .value()
              .runner();
      var registry = new RunnerRegistry((id, ev) -> {}, (id, fr) -> {}, id -> {});
      var doorServer =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              stores.runners(),
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(60),
              Duration.ofSeconds(10),
              8,
              stores.clock());
      doorServer.start();
      var relay =
          new RemoteTerminalRelay(registry, new InetSocketAddress("127.0.0.1", doorServer.port()));
      var emptyLocalDoor =
          new TerminalTickets(
              new TerminalTickets.Host() {
                @Override
                public PtyMessage ticket(
                    String credential,
                    PtyMessage.TicketAction action,
                    String target,
                    String workspace) {
                  return new PtyMessage.Ticket("tkt-local");
                }

                @Override
                public PtyMessage sessions(String credential) {
                  return new PtyMessage.Sessions(List.of(), "");
                }
              },
              new InetSocketAddress("127.0.0.1", 7070),
              null);
      var config =
          new RunnerClient.Config(
              URI.create("ws://127.0.0.1:" + doorServer.port() + "/v1/runner/connect"),
              enrolled.token(),
              "cloud_incus",
              "linux",
              "amd64",
              Map.of(),
              Duration.ofSeconds(30),
              Duration.ofSeconds(30));
      try (var client =
          new RunnerClient(
              config,
              (method, params) ->
                  "pty.sessions".equals(method)
                      ? Map.of("sessions", remoteSessions.get())
                      : Map.of("ok", true),
              frame -> {},
              () -> 0)) {
        client.startAsync();
        var deadline = System.nanoTime() + Duration.ofSeconds(5).toNanos();
        while (!registry.isOnline(runnerId) && System.nanoTime() < deadline) {
          Thread.sleep(10);
        }
        assertTrue(registry.isOnline(runnerId), "remote runner must be online");
        // Hybrid mode (local door + remote relay): covers standalone remote reattach without
        // thread_id, thread-scoped remote reattach, stopped remote 404 without cold-start,
        // personal_mac 409 on { thread_id, session }, and revoked runner 409 on { thread_id,
        // session }.
        try (var http =
            new ThreadHttp(
                bench,
                new SailApiServer.PrivateNetwork(
                    Optional.empty(), Optional.of(emptyLocalDoor), Optional.of(relay)))) {
          var samTok = http.tokenFor("sam");
          // Standalone { session } without thread_id finds remote cloud_incus sign-in session.
          var hybridExplicit =
              http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  samTok,
                  Map.of("session", "signin-99999999"));
          assertEquals(201, hybridExplicit.statusCode(), hybridExplicit.body());
          assertEquals("attach", YamlUtil.parseMap(hybridExplicit.body()).get("start"));
          assertEquals("signin-99999999", YamlUtil.parseMap(hybridExplicit.body()).get("session"));

          // Standalone {} without thread_id also auto-reattaches to live remote sign-in session.
          var hybridAuto =
              http.send("POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of());
          assertEquals(201, hybridAuto.statusCode(), hybridAuto.body());
          assertEquals("attach", YamlUtil.parseMap(hybridAuto.body()).get("start"));

          // Standalone { session } missing on both local and remote returns 404.
          assertEquals(
              404,
              http.send(
                      "POST",
                      "/v1/agents/claude-code:sign-in-ticket",
                      samTok,
                      Map.of("session", "signin-absent00"))
                  .statusCode());

          // Thread-scoped remote reattach (auto + explicit session) & 404.
          var reattach =
              http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  samTok,
                  Map.of("thread_id", threadId));
          assertEquals(201, reattach.statusCode(), reattach.body());
          var body = YamlUtil.parseMap(reattach.body());
          assertEquals("attach", body.get("start"));
          assertEquals("signin-99999999", body.get("session"));

          var reattachExplicit =
              http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  samTok,
                  Map.of("thread_id", threadId, "session", "signin-99999999"));
          assertEquals(201, reattachExplicit.statusCode(), reattachExplicit.body());
          assertEquals("attach", YamlUtil.parseMap(reattachExplicit.body()).get("start"));

          assertEquals(
              404,
              http.send(
                      "POST",
                      "/v1/agents/claude-code:sign-in-ticket",
                      samTok,
                      Map.of("thread_id", threadId, "session", "signin-absent00"))
                  .statusCode());

          // Stopped remote cloud_incus thread with { thread_id, session } returns 404 without
          // cold-starting the remote container.
          stores
              .db()
              .execute(
                  "UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", threadId);
          assertEquals(
              404,
              http.send(
                      "POST",
                      "/v1/agents/claude-code:sign-in-ticket",
                      samTok,
                      Map.of("thread_id", threadId, "session", "signin-99999999"))
                  .statusCode());
          assertEquals(
              "stopped",
              stores
                  .db()
                  .queryOne(
                      "SELECT state FROM thread_computers WHERE thread_id = ?1",
                      row -> row.text(0),
                      threadId)
                  .orElseThrow());

          // personal_mac with { thread_id, session } returns 409 (never 404).
          stores
              .db()
              .execute(
                  "UPDATE thread_computers SET runner_id = ?1, state = 'running'"
                      + " WHERE thread_id = ?2",
                  macRunner.id(),
                  threadId);
          var macSessionRefused =
              http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  samTok,
                  Map.of("thread_id", threadId, "session", "signin-99999999"));
          assertEquals(409, macSessionRefused.statusCode(), macSessionRefused.body());
          assertTrue(macSessionRefused.body().contains("locally on your Mac"));

          // Revoked runner with { thread_id, session } returns 409.
          stores.runners().revoke(offlineCloud.id());
          stores
              .db()
              .execute(
                  "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
                  offlineCloud.id(),
                  threadId);
          var revokedSessionRefused =
              http.send(
                  "POST",
                  "/v1/agents/claude-code:sign-in-ticket",
                  samTok,
                  Map.of("thread_id", threadId, "session", "signin-99999999"));
          assertEquals(409, revokedSessionRefused.statusCode(), revokedSessionRefused.body());
          assertTrue(revokedSessionRefused.body().contains("revoked"));
        }
      } finally {
        doorServer.close();
      }
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void p4ExposesHarnessAuthAndRecordsHarnessNameWhenCompanyAgentSignsOut() throws Exception {
    var dir = Files.createDirectories(tempDir.resolve("p4-auth"));
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var db = bench.stores.db();
      var personAuth = PersonAuthStore.beside(db.path());

      // Sam removes ThreadBench's default API key and signs into claude-code via subscription; Tom
      // remains signed out.
      for (var existing : bench.stores.fdes().logins().list(bench.samId)) {
        if ("claude-code".equals(existing.harness())) {
          bench
              .stores
              .fdes()
              .logins()
              .remove(bench.samId, Harnesses.of("claude-code"), existing.name());
        }
      }
      var samCreds = personAuth.personDir(bench.samId).resolve(".claude/.credentials.json");
      Files.createDirectories(samCreds.getParent());
      Files.writeString(samCreds, "{\"claudeAiOauth\":{\"accessToken\":\"tok\"}}\n");

      // Create a harness routine owned by Tom and a Helios routine owned by Tom.
      var tomRoutineId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/routines",
                          tom,
                          Map.of(
                              "slug",
                              "tom-harness",
                              "name",
                              "Tom Harness",
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              bench.acmeChannel.id(),
                              "agent",
                              "claude-code",
                              "prompt",
                              "Run."))
                      .body())
              .get("id")
              .toString();
      var heliosRoutineId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/routines",
                          tom,
                          Map.of(
                              "slug",
                              "tom-helios",
                              "name",
                              "Tom Helios",
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              bench.acmeChannel.id(),
                              "agent",
                              "claude-code",
                              "runtime_kind",
                              "helios",
                              "model",
                              "anthropic:claude-sonnet-4-6",
                              "prompt",
                              "Run."))
                      .body())
              .get("id")
              .toString();

      // Sam reads GET /v1/company/agents -> Sam is signed_in=true (subscription), but routine
      // owner Tom is signed out so needs_sign_in_by == tomId; Helios routine omits all 3.
      var samAgents =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(http.send("GET", "/v1/company/agents", sam, null).body())
                  .get("company_agents");
      var samHarnessView =
          samAgents.stream()
              .filter(a -> tomRoutineId.equals(a.get("id")))
              .findFirst()
              .orElseThrow();
      assertEquals(Boolean.TRUE, samHarnessView.get("signed_in"));
      assertEquals("subscription", samHarnessView.get("auth_source"));
      assertEquals(bench.tomId, samHarnessView.get("needs_sign_in_by"));

      var samHeliosView =
          samAgents.stream()
              .filter(a -> heliosRoutineId.equals(a.get("id")))
              .findFirst()
              .orElseThrow();
      assertFalse(samHeliosView.containsKey("signed_in"));
      assertFalse(samHeliosView.containsKey("auth_source"));
      assertFalse(samHeliosView.containsKey("needs_sign_in_by"));

      // Tom reads GET /v1/channels/{c}/members -> Tom sees signed_in=false, no auth_source, and
      // needs_sign_in_by == tomId.
      var tomMembers =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send(
                              "GET",
                              "/v1/channels/" + bench.acmeChannel.id() + "/members",
                              tom,
                              null)
                          .body())
                  .get("members");
      var tomMemberView =
          tomMembers.stream()
              .filter(m -> tomRoutineId.equals(m.get("id")))
              .findFirst()
              .orElseThrow();
      assertEquals(Boolean.FALSE, tomMemberView.get("signed_in"));
      assertFalse(tomMemberView.containsKey("auth_source"));
      assertEquals(bench.tomId, tomMemberView.get("needs_sign_in_by"));

      // Once Tom stores a default API key for claude-code, needs_sign_in_by clears for everyone.
      bench
          .stores
          .fdes()
          .logins()
          .store(bench.tomId, Harnesses.of("claude-code"), "default", "api-key", "sk-tom");
      var afterAgents =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(http.send("GET", "/v1/company/agents", sam, null).body())
                  .get("company_agents");
      var afterHarnessView =
          afterAgents.stream()
              .filter(a -> tomRoutineId.equals(a.get("id")))
              .findFirst()
              .orElseThrow();
      assertEquals(Boolean.TRUE, afterHarnessView.get("signed_in"));
      assertFalse(afterHarnessView.containsKey("needs_sign_in_by"));

      // TurnStore signed-out fix: when a mention turn of a harness Company Agent (u.agent =
      // routine.id(), chat_sessions.harness = "claude-code") closes on ChatItem.SignedOut, it
      // records signed_out under "claude-code" (NOT the routine UUID) and writes the note with
      // agent = "claude-code".
      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-p4-signout",
                              "title",
                              "Mention signout",
                              "text",
                              "Please check.",
                              "agent",
                              tomRoutineId))
                      .body())
              .get("id")
              .toString();
      var chats = new ChatStore(db);
      var sessionId = "sess-p4-signout";
      chats.open(
          new ChatStore.Chat(
              sessionId,
              bench.samId,
              "acme",
              "ws-1",
              "claude-code",
              "",
              true,
              "host",
              false,
              false,
              0L,
              START,
              null,
              threadId,
              tomRoutineId));
      var turns = new TurnStore(db, bench.stores.streamLog());
      var claimed = turns.claim(threadId, tomRoutineId, sessionId, 0L, 1L);
      assertTrue(claimed.isPresent());
      var signedOutSeq =
          chats.append(
              sessionId,
              ChatWire.kind(ChatItem.SignedOut.class),
              YamlUtil.dumpJson(ChatWire.fields(new ChatItem.SignedOut())),
              START);
      turns.closed(sessionId, signedOutSeq, new TurnStore.Usage(0L, 0L, 0.0, 10L), START, null);

      // Verify person_agent_auth recorded under "claude-code", NOT tomRoutineId.
      var signedOutHarnesses =
          db.query(
              "SELECT harness FROM person_agent_auth WHERE person_id = ?1 AND signed_out_at IS NOT NULL",
              row -> row.text(0),
              bench.samId);
      assertTrue(
          signedOutHarnesses.contains("claude-code"),
          "signed_out_at must be recorded under the CLI harness name");
      assertFalse(
          signedOutHarnesses.contains(tomRoutineId),
          "signed_out_at must never be recorded under a routine UUID");

      // Verify the note message carries agent = "claude-code" and readable harness name.
      var msgs =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/threads/" + threadId + "/messages", sam, null).body())
                  .get("messages");
      var note =
          msgs.stream()
              .filter(m -> "agent_signed_out".equals(m.get("reason")))
              .findFirst()
              .orElseThrow();
      assertEquals("claude-code", note.get("agent"));
      assertTrue(note.get("text").toString().contains("Claude Code"), note.get("text").toString());
    }
  }
}
