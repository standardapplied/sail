/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.DatabaseCatalog;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.InstantSource;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class ShellGapsApiTest {

  private MessagingServerFixture fixture;
  private MessagingServerFixture.Caller ada;
  private MessagingServerFixture.Caller bob;
  private MessagingServerFixture.Caller admin;

  @BeforeEach
  void setUp() throws Exception {
    fixture = MessagingServerFixture.start();
    ada = fixture.addPerson("ada", "Ada Lovelace", "member");
    bob = fixture.addPerson("bob", "Bob Builder", "member");
    admin = fixture.addPerson("boss", "Boss Admin", "admin");
  }

  @AfterEach
  void tearDown() {
    fixture.close();
  }

  @Test
  void companyNameIsAdminManagedAppearsInMeAndStreamHelloAndOmitsWhenUnset() throws Exception {
    var wait = Duration.ofSeconds(10);
    var beforeMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    @SuppressWarnings("unchecked")
    var beforeServer = (Map<String, Object>) beforeMe.get("server");
    assertFalse(beforeServer.containsKey("name"));

    try (var stream = fixture.openStream("/v1/stream", ada.token())) {
      var hello = stream.live(wait).json();
      assertFalse(hello.containsKey("server_name"));
    }

    var forbidden =
        fixture.send("PATCH", "/v1/server", ada.token(), Map.of("name", "Standard Applied"));
    assertEquals(403, forbidden.statusCode());
    var viewer = fixture.addPerson("vic", "Vic Viewer", "viewer");
    assertEquals(
        403,
        fixture
            .send("PATCH", "/v1/server", viewer.token(), Map.of("name", "Standard Applied"))
            .statusCode());

    assertEquals(
        422,
        fixture
            .send("PATCH", "/v1/server?extra=1", admin.token(), Map.of("name", "X"))
            .statusCode());
    assertEquals(422, fixture.send("PATCH", "/v1/server", admin.token(), Map.of()).statusCode());
    assertEquals(
        422, fixture.send("PATCH", "/v1/server", admin.token(), Map.of("other", "x")).statusCode());
    assertEquals(
        422, fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", 123)).statusCode());
    assertEquals(
        422,
        fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "   ")).statusCode());
    assertEquals(
        422,
        fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "\u3000")).statusCode());
    assertEquals(
        422,
        fixture
            .send("PATCH", "/v1/server", admin.token(), Map.of("name", "\u0000Acme"))
            .statusCode());
    assertEquals(
        422,
        fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "Acme\n")).statusCode());

    var patched =
        fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "  Standard Applied  "));
    assertEquals(200, patched.statusCode());
    assertEquals(
        Map.of("id", beforeServer.get("id"), "name", "Standard Applied", "schema_version", 1),
        body(patched));

    var afterMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    @SuppressWarnings("unchecked")
    var afterServer = (Map<String, Object>) afterMe.get("server");
    assertEquals("Standard Applied", afterServer.get("name"));

    try (var stream = fixture.openStream("/v1/stream", ada.token())) {
      var hello = stream.live(wait).json();
      assertEquals("Standard Applied", hello.get("server_name"));
    }

    var clearedBody = new LinkedHashMap<String, Object>();
    clearedBody.put("name", null);
    var cleared = fixture.send("PATCH", "/v1/server", admin.token(), clearedBody);
    assertEquals(200, cleared.statusCode());
    assertFalse(body(cleared).containsKey("name"));

    // Company privacy/RL toggles: fail-closed defaults omitted in /v1/me, admin-gated on PATCH
    assertFalse(beforeServer.containsKey("cloak_default"));
    assertFalse(beforeServer.containsKey("rl_opt_in"));
    assertEquals(
        403,
        fixture
            .send("PATCH", "/v1/server", ada.token(), Map.of("cloak_default", true))
            .statusCode());
    assertEquals(
        403,
        fixture
            .send("PATCH", "/v1/server", viewer.token(), Map.of("rl_opt_in", true))
            .statusCode());
    assertEquals(
        422,
        fixture
            .send("PATCH", "/v1/server", admin.token(), Map.of("cloak_default", "yes"))
            .statusCode());
    var nullRl = new LinkedHashMap<String, Object>();
    nullRl.put("rl_opt_in", null);
    assertEquals(422, fixture.send("PATCH", "/v1/server", admin.token(), nullRl).statusCode());

    var enabled =
        fixture.send(
            "PATCH",
            "/v1/server",
            admin.token(),
            Map.of("name", "Stead", "cloak_default", true, "rl_opt_in", true));
    assertEquals(200, enabled.statusCode());
    assertEquals(
        Map.of(
            "id",
            beforeServer.get("id"),
            "name",
            "Stead",
            "cloak_default",
            true,
            "rl_opt_in",
            true,
            "schema_version",
            1),
        body(enabled));

    var privacyMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    @SuppressWarnings("unchecked")
    var privacyServer = (Map<String, Object>) privacyMe.get("server");
    assertEquals(Boolean.TRUE, privacyServer.get("cloak_default"));
    assertEquals(Boolean.TRUE, privacyServer.get("rl_opt_in"));

    var disabled =
        fixture.send(
            "PATCH",
            "/v1/server",
            admin.token(),
            Map.of("cloak_default", false, "rl_opt_in", false));
    assertEquals(200, disabled.statusCode());
    assertFalse(body(disabled).containsKey("cloak_default"));
    assertFalse(body(disabled).containsKey("rl_opt_in"));
    assertEquals("Stead", body(disabled).get("name"));
  }

  @Test
  void membersCarryHandleAndAsksFirstAndThreadsAlwaysExposeTopLevelDirect() throws Exception {
    fixture.addProject("studio", List.of("claude-code", "codex", "antigravity"));
    var chId = createChannel(ada, "c1", "studio");
    fixture.link(chId, "studio");
    var addedRes =
        fixture.send(
            "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()));
    assertEquals(201, addedRes.statusCode());
    assertEquals("bob", body(addedRes).get("handle"));
    assertFalse(body(addedRes).containsKey("asks_first"));

    @SuppressWarnings("unchecked")
    var members =
        (List<Map<String, Object>>)
            body(fixture.send("GET", "/v1/channels/" + chId + "/members", ada.token(), null))
                .get("members");
    var byId = new HashMap<String, Map<String, Object>>();
    for (var m : members) {
      byId.put(m.get("id").toString(), m);
    }
    assertEquals("ada", byId.get(ada.id()).get("handle"));
    assertFalse(byId.get(ada.id()).containsKey("asks_first"));
    assertEquals("bob", byId.get(bob.id()).get("handle"));
    assertEquals("claude-code", byId.get("claude-code").get("handle"));
    assertEquals(true, byId.get("claude-code").get("asks_first"));
    assertEquals("codex", byId.get("codex").get("handle"));
    assertEquals(false, byId.get("codex").get("asks_first"));
    assertEquals("antigravity", byId.get("antigravity").get("handle"));
    assertEquals(true, byId.get("antigravity").get("asks_first"));

    var threadRes =
        fixture.send(
            "POST",
            "/v1/channels/" + chId + "/threads",
            ada.token(),
            Map.of(
                "client_id",
                "t1",
                "title",
                "No agent yet",
                "text",
                "Hello",
                "visibility",
                "channel"));
    assertEquals(201, threadRes.statusCode());
    var thread = body(threadRes);
    assertNull(thread.get("agent"));
    assertEquals("owner", thread.get("direct"));
    var threadId = thread.get("id").toString();

    var updated =
        fixture.send(
            "PUT",
            "/v1/threads/" + threadId + "/direct",
            ada.token(),
            Map.of("direct", "participants"));
    assertEquals(200, updated.statusCode());
    assertEquals("participants", body(updated).get("direct"));
    assertNull(body(updated).get("agent"));

    var badMention =
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "m-bad",
                "text",
                "Hi?",
                "when",
                "now",
                "mentions",
                List.of("fde_unknown")));
    assertEquals(422, badMention.statusCode());
    @SuppressWarnings("unchecked")
    var error = (Map<String, Object>) body(badMention).get("error");
    assertEquals("That person or agent is not available here.", error.get("message"));
    assertEquals(
        List.of(Map.of("field", "mentions", "message", "unknown")), error.get("field_errors"));
  }

  @Test
  void crossChannelTasksPaginateFilterMineRespectVisibilityAndMatchMeTasksOpen() throws Exception {
    var alpha = createChannel(ada, "c-alpha", "alpha");
    var beta = createChannel(ada, "c-beta", "beta");
    var gamma = createChannel(bob, "c-gamma", "gamma");
    fixture.send("POST", "/v1/channels/" + alpha + "/members", ada.token(), Map.of("id", bob.id()));
    fixture.send("POST", "/v1/channels/" + beta + "/members", ada.token(), Map.of("id", bob.id()));

    var tAlpha = createThread(ada, alpha, "t1", "Alpha ready", "channel");
    var tBeta = createThread(bob, beta, "t2", "Beta claimed by ada", "channel");
    var tDone = createThread(ada, alpha, "t3", "Done task", "channel");
    var tDropped = createThread(ada, alpha, "t4", "Dropped task", "channel");
    var tSecret = createThread(bob, beta, "t5", "Restricted to bob", "restricted");
    var tOutside = createThread(bob, gamma, "t6", "Outside channel", "channel");

    putTask(ada, tAlpha, Map.of("stage", "ready", "accountable", ada.id()));
    putTask(bob, tBeta, Map.of("stage", "ready", "accountable", bob.id()));
    claimTask(ada, tBeta, "claim-1");
    putTask(ada, tDone, Map.of("stage", "ready", "accountable", ada.id()));
    claimTask(ada, tDone, "claim-done");
    putTask(ada, tDone, Map.of("stage", "in_review"));
    putTask(ada, tDone, Map.of("stage", "done"));
    putTask(ada, tDropped, Map.of("stage", "ready", "accountable", ada.id()));
    putTask(ada, tDropped, Map.of("stage", "dropped"));
    putTask(bob, tSecret, Map.of("stage", "ready", "accountable", bob.id()));
    putTask(bob, tOutside, Map.of("stage", "ready", "accountable", bob.id()));

    var adaMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    assertEquals(2, adaMe.get("tasks_open"));
    var bobMe = body(fixture.send("GET", "/v1/me", bob.token(), null));
    assertEquals(3, bobMe.get("tasks_open"));

    var allAda = body(fixture.send("GET", "/v1/tasks", ada.token(), null));
    assertEquals(List.of(tAlpha, tBeta, tDone), cardThreadIds(allAda));

    var falseMine = body(fixture.send("GET", "/v1/tasks?mine=false", ada.token(), null));
    assertEquals(List.of(tAlpha, tBeta, tDone), cardThreadIds(falseMine));

    var mineBob = body(fixture.send("GET", "/v1/tasks?mine=true", bob.token(), null));
    assertEquals(List.of(tOutside, tSecret, tBeta), cardThreadIds(mineBob));

    var page1 = body(fixture.send("GET", "/v1/tasks?limit=1", ada.token(), null));
    assertEquals(List.of(tAlpha), cardThreadIds(page1));
    var next1 = page1.get("next").toString();
    var page2 = body(fixture.send("GET", "/v1/tasks?limit=2&before=" + next1, ada.token(), null));
    assertEquals(List.of(tBeta, tDone), cardThreadIds(page2));
    assertNull(page2.get("next"));

    var minePage1 = body(fixture.send("GET", "/v1/tasks?mine=true&limit=1", bob.token(), null));
    var minePage2 =
        body(
            fixture.send(
                "GET",
                "/v1/tasks?mine=true&limit=2&before=" + minePage1.get("next"),
                bob.token(),
                null));
    assertEquals(2, cardThreadIds(minePage2).size());

    assertEquals(422, fixture.send("GET", "/v1/tasks?mine=maybe", ada.token(), null).statusCode());
    assertEquals(422, fixture.send("GET", "/v1/tasks?bogus=1", ada.token(), null).statusCode());
  }

  @Test
  void runningListsOwnStartingOrRunningComputersAndVisibleOpenTurnsWithoutDuplicates()
      throws Exception {
    var alpha = createChannel(ada, "c-alpha", "alpha");
    var beta = createChannel(ada, "c-beta", "beta");
    fixture.send("POST", "/v1/channels/" + alpha + "/members", ada.token(), Map.of("id", bob.id()));
    fixture.send("POST", "/v1/channels/" + beta + "/members", ada.token(), Map.of("id", bob.id()));

    var tRunning = createThread(ada, alpha, "t-run", "Ada running", "channel");
    var tStarting = createThread(ada, beta, "t-start", "Ada starting", "channel");
    var tStopped = createThread(ada, alpha, "t-stop", "Ada stopped", "channel");
    var tBoth = createThread(ada, alpha, "t-both", "Ada computer and turn", "channel");
    var tBobComp = createThread(bob, alpha, "t-bob-c", "Bob running computer", "channel");
    var tBobTurn = createThread(bob, beta, "t-bob-t", "Bob open turn", "channel");
    var tSecretTurn = createThread(bob, beta, "t-bob-sec", "Bob secret turn", "restricted");

    seedComputer(tRunning, "app", "ws-run", "running", 100);
    seedComputer(tStarting, "app", "ws-start", "starting", 200);
    seedComputer(tStopped, "app", "ws-stop", "stopped", 300);
    seedComputer(tBoth, "app", "ws-both", "running", 400);
    seedComputer(tBobComp, "app", "ws-bob", "running", 500);
    seedOpenTurn(tBoth, 1, "claude-code", "sess-both", 400);
    seedOpenTurn(tBobTurn, 1, "claude-code", "sess-bobt", 600);
    seedOpenTurn(tSecretTurn, 1, "claude-code", "sess-sec", 700);

    var adaRunning = body(fixture.send("GET", "/v1/running", ada.token(), null));
    var adaIds = threadIds(adaRunning);
    assertEquals(4, adaIds.size());
    assertTrue(adaIds.containsAll(List.of(tRunning, tStarting, tBoth, tBobTurn)));
    assertFalse(adaIds.contains(tStopped));
    assertFalse(adaIds.contains(tBobComp));
    assertFalse(adaIds.contains(tSecretTurn));

    var adaMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    assertEquals(4, adaMe.get("running"));

    var bobRunning = body(fixture.send("GET", "/v1/running", bob.token(), null));
    var bobIds = threadIds(bobRunning);
    assertEquals(4, bobIds.size());
    assertTrue(bobIds.containsAll(List.of(tBoth, tBobComp, tBobTurn, tSecretTurn)));
    assertFalse(bobIds.contains(tRunning));
    assertFalse(bobIds.contains(tStarting));
    assertEquals(4, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("running"));

    assertEquals(422, fixture.send("GET", "/v1/running?extra=1", ada.token(), null).statusCode());
  }

  @Test
  void terminalsListsOwnRunningComputersAndLiveShellSessions() throws Exception {
    var empty = body(fixture.send("GET", "/v1/terminals", ada.token(), null));
    assertEquals(List.of(), empty.get("terminals"));
    assertEquals(422, fixture.send("GET", "/v1/terminals?bad=1", ada.token(), null).statusCode());

    var calls = new AtomicInteger();
    TerminalTickets.Host fakeHost =
        new TerminalTickets.Host() {
          @Override
          public PtyMessage ticket(
              String credential, PtyMessage.TicketAction action, String target, String workspace) {
            return new PtyMessage.Ticket("tok");
          }

          @Override
          public PtyMessage sessions(String credential) {
            calls.incrementAndGet();
            return new PtyMessage.Sessions(
                List.of(
                    new PtyMessage.SessionInfo(
                        "shell-old",
                        "i1",
                        true,
                        0,
                        "",
                        "",
                        List.of("bash"),
                        "app",
                        "ws-1",
                        "ada",
                        1000L,
                        "",
                        PtyMessage.Agent.NONE),
                    new PtyMessage.SessionInfo(
                        "shell-new",
                        "i1",
                        true,
                        2,
                        "ada",
                        "",
                        List.of("bash"),
                        "app",
                        "ws-1",
                        "ada",
                        2000L,
                        "",
                        PtyMessage.Agent.NONE),
                    new PtyMessage.SessionInfo(
                        "shell-ended",
                        "i1",
                        false,
                        0,
                        "",
                        "",
                        List.of("bash"),
                        "app",
                        "ws-1",
                        "ada",
                        3000L,
                        "exited",
                        PtyMessage.Agent.NONE),
                    new PtyMessage.SessionInfo(
                        "agent-1",
                        "i1",
                        true,
                        0,
                        "",
                        "",
                        List.of("claude"),
                        "app",
                        "ws-1",
                        "ada",
                        4000L,
                        "",
                        new PtyMessage.Agent("claude-code", "default", true, false)),
                    new PtyMessage.SessionInfo(
                        "agent-signin",
                        "i1",
                        true,
                        0,
                        "",
                        "",
                        List.of("claude"),
                        "app",
                        "ws-1",
                        "ada",
                        4500L,
                        "",
                        new PtyMessage.Agent("claude-code", "default", true, true)),
                    new PtyMessage.SessionInfo(
                        "bobs-shell",
                        "i1",
                        true,
                        1,
                        "bob",
                        "",
                        List.of("bash"),
                        "app",
                        "ws-1",
                        "bob",
                        5000L,
                        "",
                        PtyMessage.Agent.NONE),
                    new PtyMessage.SessionInfo(
                        "other-ws",
                        "i1",
                        true,
                        1,
                        "ada",
                        "",
                        List.of("bash"),
                        "app",
                        "ws-stopped",
                        "ada",
                        6000L,
                        "",
                        PtyMessage.Agent.NONE)),
                "");
          }
        };
    var door = new TerminalTickets(fakeHost, new InetSocketAddress("127.0.0.1", 7000));
    try (var withDoor =
        MessagingServerFixture.start(
            InstantSource.system(),
            new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door)),
            Environments::withoutEngine)) {
      var a = withDoor.addPerson("ada", "Ada", "member");
      var b = withDoor.addPerson("bob", "Bob", "member");
      var boss = withDoor.addPerson("boss", "Boss", "admin");
      var chId =
          body(withDoor.send(
                  "POST", "/v1/channels", a.token(), Map.of("client_id", "c1", "name", "app")))
              .get("id")
              .toString();
      withDoor.send("POST", "/v1/channels/" + chId + "/members", a.token(), Map.of("id", b.id()));
      withDoor.send(
          "POST", "/v1/channels/" + chId + "/members", a.token(), Map.of("id", boss.id()));
      var t1 =
          body(withDoor.send(
                  "POST",
                  "/v1/channels/" + chId + "/threads",
                  a.token(),
                  Map.of(
                      "client_id",
                      "t1",
                      "title",
                      "Build box",
                      "text",
                      "Go",
                      "visibility",
                      "channel")))
              .get("id")
              .toString();
      var t2 =
          body(withDoor.send(
                  "POST",
                  "/v1/channels/" + chId + "/threads",
                  a.token(),
                  Map.of(
                      "client_id",
                      "t2",
                      "title",
                      "Starting box",
                      "text",
                      "Go",
                      "visibility",
                      "channel")))
              .get("id")
              .toString();
      var tStopped =
          body(withDoor.send(
                  "POST",
                  "/v1/channels/" + chId + "/threads",
                  a.token(),
                  Map.of(
                      "client_id",
                      "t-stop",
                      "title",
                      "Stopped box",
                      "text",
                      "Go",
                      "visibility",
                      "channel")))
              .get("id")
              .toString();
      var tGone =
          body(withDoor.send(
                  "POST",
                  "/v1/channels/" + chId + "/threads",
                  a.token(),
                  Map.of(
                      "client_id",
                      "t-gone",
                      "title",
                      "Gone box",
                      "text",
                      "Go",
                      "visibility",
                      "channel")))
              .get("id")
              .toString();
      var t3 =
          body(withDoor.send(
                  "POST",
                  "/v1/channels/" + chId + "/threads",
                  b.token(),
                  Map.of(
                      "client_id",
                      "t3",
                      "title",
                      "Bobs box",
                      "text",
                      "Go",
                      "visibility",
                      "channel")))
              .get("id")
              .toString();

      assertEquals(
          List.of(), body(withDoor.send("GET", "/v1/terminals", a.token(), null)).get("terminals"));
      assertEquals(0, calls.get(), "empty running list does not hit terminal host");

      withDoor
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                  + " VALUES (?1, 'app', 'ws-1', 'running', 0, 100)",
              t1);
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                  + " VALUES (?1, 'app', 'ws-2', 'starting', 0, 200)",
              t2);
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                  + " VALUES (?1, 'app', 'ws-stopped', 'stopped', 0, 210)",
              tStopped);
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                  + " VALUES (?1, 'app', 'ws-gone', 'gone', 0, 220)",
              tGone);
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                  + " VALUES (?1, 'app', 'ws-3', 'running', 0, 300)",
              t3);

      var listed = body(withDoor.send("GET", "/v1/terminals", a.token(), null));
      assertEquals(1, calls.get());
      @SuppressWarnings("unchecked")
      var terminals = (List<Map<String, Object>>) listed.get("terminals");
      assertEquals(3, terminals.size());
      var first = terminals.get(0);
      assertEquals(t1, first.get("thread_id"));
      assertEquals(chId, first.get("channel_id"));
      assertEquals("Build box", first.get("title"));
      assertEquals("quiet", first.get("thread_state"));
      assertEquals(Map.of("state", "running"), first.get("computer"));
      @SuppressWarnings("unchecked")
      var sessions = (List<Map<String, Object>>) first.get("sessions");
      assertEquals(3, sessions.size());
      assertEquals("agent-1", sessions.get(0).get("name"));
      assertEquals("ada", sessions.get(0).get("opener"));
      assertEquals(0, sessions.get(0).get("attached"));
      assertEquals(List.of("claude"), sessions.get(0).get("command"));
      assertEquals(
          Map.of(
              "harness",
              "claude-code",
              "display",
              "Claude Code",
              "mode",
              "default",
              "login",
              "inside",
              "sign_in",
              false),
          sessions.get(0).get("agent"));
      assertEquals("shell-new", sessions.get(1).get("name"));
      assertEquals(2, sessions.get(1).get("attached"));
      assertEquals(null, sessions.get(1).get("agent"));
      assertEquals("shell-old", sessions.get(2).get("name"));
      assertEquals(0, sessions.get(2).get("attached"));
      assertEquals(null, sessions.get(2).get("agent"));
      assertEquals(
          List.of(),
          body(withDoor.send("GET", "/v1/terminals", boss.token(), null)).get("terminals"),
          "an admin never sees another person's running computers or terminal sessions");

      withDoor
          .db()
          .execute("UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", t2);
      var ordered = body(withDoor.send("GET", "/v1/terminals", a.token(), null));
      assertEquals(
          List.of(t2, t1, tStopped),
          ((List<Map<String, Object>>) ordered.get("terminals"))
              .stream().map(entry -> entry.get("thread_id")).toList());
    }

    var failingDoor =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("tok");
              }

              @Override
              public PtyMessage sessions(String credential) throws IOException {
                throw new IOException("host down");
              }
            },
            new InetSocketAddress("127.0.0.1", 7000));
    try (var failing =
        MessagingServerFixture.start(
            InstantSource.system(),
            new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(failingDoor)),
            Environments::withoutEngine)) {
      var a = failing.addPerson("ada", "Ada", "member");
      var chId =
          body(failing.send(
                  "POST", "/v1/channels", a.token(), Map.of("client_id", "c1", "name", "app")))
              .get("id")
              .toString();
      var t1 =
          body(failing.send(
                  "POST",
                  "/v1/channels/" + chId + "/threads",
                  a.token(),
                  Map.of(
                      "client_id", "t1", "title", "Down", "text", "Go", "visibility", "channel")))
              .get("id")
              .toString();
      failing
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                  + " VALUES (?1, 'app', 'ws-1', 'running', 0, 100)",
              t1);
      var down = failing.send("GET", "/v1/terminals", a.token(), null);
      assertEquals(503, down.statusCode());
      assertNotNull(body(down).get("error"));
    }
  }

  @Test
  void leavingChannelOrRestrictedThreadDropsItemsFromTasksRunningTerminalsAndMe() throws Exception {
    var ch = createChannel(ada, "c-leave", "leave");
    fixture.send("POST", "/v1/channels/" + ch + "/members", ada.token(), Map.of("id", bob.id()));

    var secret = createThread(ada, ch, "t-sec", "Restricted work", "restricted");
    fixture.send(
        "POST", "/v1/threads/" + secret + "/participants", ada.token(), Map.of("id", bob.id()));
    putTask(ada, secret, Map.of("stage", "ready", "accountable", bob.id()));
    seedOpenTurn(secret, 1, "claude-code", "sess-sec-drop", 100);

    var bobsOwn = createThread(bob, ch, "t-bob-own", "Bobs box", "channel");
    putTask(bob, bobsOwn, Map.of("stage", "ready", "accountable", bob.id()));
    seedComputer(bobsOwn, "app", "ws-bob-drop", "running", 200);

    assertEquals(
        2, cardThreadIds(body(fixture.send("GET", "/v1/tasks", bob.token(), null))).size());
    assertEquals(2, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("tasks_open"));
    assertEquals(2, threadIds(body(fixture.send("GET", "/v1/running", bob.token(), null))).size());
    assertEquals(2, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("running"));
    assertEquals(
        1,
        ((List<?>) body(fixture.send("GET", "/v1/terminals", bob.token(), null)).get("terminals"))
            .size());

    assertEquals(
        200,
        fixture
            .send(
                "DELETE", "/v1/threads/" + secret + "/participants/" + bob.id(), ada.token(), null)
            .statusCode());
    assertEquals(
        List.of(bobsOwn), cardThreadIds(body(fixture.send("GET", "/v1/tasks", bob.token(), null))));
    assertEquals(1, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("tasks_open"));
    assertEquals(
        List.of(bobsOwn), threadIds(body(fixture.send("GET", "/v1/running", bob.token(), null))));
    assertEquals(1, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("running"));

    assertEquals(
        204,
        fixture
            .send("DELETE", "/v1/channels/" + ch + "/members/" + bob.id(), bob.token(), null)
            .statusCode());
    assertEquals(
        List.of(), cardThreadIds(body(fixture.send("GET", "/v1/tasks", bob.token(), null))));
    assertEquals(0, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("tasks_open"));
    assertEquals(List.of(), threadIds(body(fixture.send("GET", "/v1/running", bob.token(), null))));
    assertEquals(0, body(fixture.send("GET", "/v1/me", bob.token(), null)).get("running"));
    assertEquals(
        List.of(), body(fixture.send("GET", "/v1/terminals", bob.token(), null)).get("terminals"));
  }

  private String createChannel(MessagingServerFixture.Caller caller, String clientId, String name)
      throws Exception {
    return body(fixture.send(
            "POST", "/v1/channels", caller.token(), Map.of("client_id", clientId, "name", name)))
        .get("id")
        .toString();
  }

  private String createThread(
      MessagingServerFixture.Caller caller,
      String channelId,
      String clientId,
      String title,
      String visibility)
      throws Exception {
    return body(fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/threads",
            caller.token(),
            Map.of(
                "client_id", clientId, "title", title, "text", "hello", "visibility", visibility)))
        .get("id")
        .toString();
  }

  private void putTask(
      MessagingServerFixture.Caller caller, String threadId, Map<String, Object> change)
      throws Exception {
    var res = fixture.send("PUT", "/v1/threads/" + threadId + "/task", caller.token(), change);
    assertTrue(res.statusCode() == 200 || res.statusCode() == 201, res.body());
  }

  private void claimTask(MessagingServerFixture.Caller caller, String threadId, String clientId)
      throws Exception {
    var res =
        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/task:claim",
            caller.token(),
            Map.of("client_id", clientId));
    assertEquals(201, res.statusCode(), res.body());
  }

  private void seedComputer(
      String threadId, String project, String workspace, String state, long since) {
    fixture
        .db()
        .execute(
            "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                + " VALUES (?1, ?2, ?3, ?4, 0, ?5)",
            threadId,
            project,
            workspace,
            state,
            since);
  }

  private void seedOpenTurn(String threadId, long turn, String agent, String session, long since) {
    fixture
        .db()
        .execute(
            "INSERT INTO thread_turns"
                + " (thread_id, turn, agent, session, handed_from, handed_to, since)"
                + " VALUES (?1, ?2, ?3, ?4, 0, 1, ?5)",
            threadId,
            turn,
            agent,
            session,
            since);
  }

  @SuppressWarnings("unchecked")
  private static List<String> cardThreadIds(Map<String, Object> response) {
    var cards = (List<Map<String, Object>>) response.get("cards");
    return cards.stream()
        .map(card -> ((Map<String, Object>) card.get("thread")).get("id").toString())
        .toList();
  }

  @SuppressWarnings("unchecked")
  private static List<String> threadIds(Map<String, Object> response) {
    var threads = (List<Map<String, Object>>) response.get("threads");
    return threads.stream().map(thread -> thread.get("id").toString()).toList();
  }

  @Test
  void companyLogoIsAdminManagedPngOnlyCachedWithEtagAndExposedInMe() throws Exception {
    var beforeMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    @SuppressWarnings("unchecked")
    var beforeServer = (Map<String, Object>) beforeMe.get("server");
    assertFalse(beforeServer.containsKey("logo"));

    var missing = fixture.sendBytes("GET", "/v1/server/logo", ada.token(), null, null, Map.of());
    assertEquals(404, missing.statusCode());

    var viewer = fixture.addPerson("vic", "Vic Viewer", "viewer");
    var png = minimalPng(64, 64);
    assertEquals(
        403,
        fixture
            .sendBytes("PUT", "/v1/server/logo", ada.token(), "image/png", png, Map.of())
            .statusCode());
    assertEquals(
        403,
        fixture
            .sendBytes("PUT", "/v1/server/logo", viewer.token(), "image/png", png, Map.of())
            .statusCode());
    assertEquals(403, fixture.send("DELETE", "/v1/server/logo", ada.token(), null).statusCode());
    assertEquals(403, fixture.send("DELETE", "/v1/server/logo", viewer.token(), null).statusCode());

    // Query parameter rejection
    assertEquals(
        422,
        fixture
            .sendBytes("GET", "/v1/server/logo?x=1", ada.token(), null, null, Map.of())
            .statusCode());
    assertEquals(
        422,
        fixture
            .sendBytes("PUT", "/v1/server/logo?x=1", admin.token(), "image/png", png, Map.of())
            .statusCode());
    assertEquals(
        422, fixture.send("DELETE", "/v1/server/logo?x=1", admin.token(), null).statusCode());

    // Content-Type rejection (missing, SVG, JSON)
    assertEquals(
        415,
        fixture
            .sendBytes("PUT", "/v1/server/logo", admin.token(), null, png, Map.of())
            .statusCode());
    var svg = "<svg xmlns='http://www.w3.org/2000/svg'/>".getBytes(StandardCharsets.UTF_8);
    assertEquals(
        415,
        fixture
            .sendBytes("PUT", "/v1/server/logo", admin.token(), "image/svg+xml", svg, Map.of())
            .statusCode());
    assertEquals(
        415,
        fixture
            .sendBytes("PUT", "/v1/server/logo", admin.token(), "application/json", png, Map.of())
            .statusCode());

    // Payload > 256 KiB rejected with 413
    var oversized = new byte[DatabaseCatalog.LOGO_MAX_BYTES + 1];
    assertEquals(
        413,
        fixture
            .sendBytes("PUT", "/v1/server/logo", admin.token(), "image/png", oversized, Map.of())
            .statusCode());

    // SVG / non-square / out-of-range / truncated bytes sent as image/png rejected with 422
    var disguisedSvg =
        fixture.sendBytes("PUT", "/v1/server/logo", admin.token(), "image/png", svg, Map.of());
    assertEquals(422, disguisedSvg.statusCode());
    assertEquals(
        DatabaseCatalog.INVALID_LOGO,
        ((Map<?, ?>)
                YamlUtil.parseMap(new String(disguisedSvg.body(), StandardCharsets.UTF_8))
                    .get("error"))
            .get("message"));
    assertEquals(
        422,
        fixture
            .sendBytes(
                "PUT", "/v1/server/logo", admin.token(), "image/png", minimalPng(64, 32), Map.of())
            .statusCode());
    assertEquals(
        422,
        fixture
            .sendBytes(
                "PUT", "/v1/server/logo", admin.token(), "image/png", minimalPng(16, 16), Map.of())
            .statusCode());

    // Upload valid PNG (with content-type parameter too)
    var expectedEtag = Secrets.hash(png).substring(0, 16);
    var put =
        fixture.sendBytes(
            "PUT", "/v1/server/logo", admin.token(), "image/png; charset=binary", png, Map.of());
    assertEquals(200, put.statusCode());
    assertTrue(put.headers().firstValue("Seq").isPresent());
    var putBody = YamlUtil.parseMap(new String(put.body(), StandardCharsets.UTF_8));
    assertEquals(
        Map.of(
            "id",
            beforeServer.get("id"),
            "logo",
            Map.of("url", "/v1/server/logo", "etag", expectedEtag),
            "schema_version",
            1),
        putBody);

    // PATCH /v1/server preserves logo in response
    var named = fixture.send("PATCH", "/v1/server", admin.token(), Map.of("name", "Acme"));
    assertEquals(200, named.statusCode());
    assertEquals(Map.of("url", "/v1/server/logo", "etag", expectedEtag), body(named).get("logo"));

    // GET /v1/me includes server.logo
    var afterMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    @SuppressWarnings("unchecked")
    var afterServer = (Map<String, Object>) afterMe.get("server");
    assertEquals(Map.of("url", "/v1/server/logo", "etag", expectedEtag), afterServer.get("logo"));

    // Any authenticated member (including viewer) fetches the raw PNG with cache + security headers
    var fetched = fixture.sendBytes("GET", "/v1/server/logo", viewer.token(), null, null, Map.of());
    assertEquals(200, fetched.statusCode());
    assertArrayEquals(png, fetched.body());
    assertEquals(Optional.of("image/png"), fetched.headers().firstValue("Content-Type"));
    assertEquals(Optional.of("\"" + expectedEtag + "\""), fetched.headers().firstValue("ETag"));
    assertEquals(
        Optional.of("private, max-age=300"), fetched.headers().firstValue("Cache-Control"));
    assertEquals(Optional.of("nosniff"), fetched.headers().firstValue("X-Content-Type-Options"));

    // Conditional GET (exact, weak, multi-tag, wildcard -> 304 without Content-Type; mismatch ->
    // 200)
    for (var inm :
        List.of(
            "\"" + expectedEtag + "\"",
            "W/\"" + expectedEtag + "\"",
            "\"other\", \"" + expectedEtag + "\"",
            "*")) {
      var notModified =
          fixture.sendBytes(
              "GET", "/v1/server/logo", ada.token(), null, null, Map.of("If-None-Match", inm));
      assertEquals(304, notModified.statusCode(), inm);
      assertEquals(0, notModified.body().length, inm);
      assertTrue(
          notModified.headers().firstValue("Content-Type").isEmpty(),
          "304 must not emit Content-Type: " + inm);
      assertEquals(
          Optional.of("\"" + expectedEtag + "\""), notModified.headers().firstValue("ETag"));
    }
    try (var http = HttpClient.newHttpClient()) {
      var multiLine =
          http.send(
              HttpRequest.newBuilder(
                      URI.create("http://127.0.0.1:" + fixture.port() + "/v1/server/logo"))
                  .GET()
                  .header("Authorization", "Bearer " + ada.token())
                  .header("If-None-Match", "\"other\"")
                  .header("If-None-Match", "\"" + expectedEtag + "\"")
                  .build(),
              HttpResponse.BodyHandlers.ofByteArray());
      assertEquals(304, multiLine.statusCode());
      assertTrue(multiLine.headers().firstValue("Content-Type").isEmpty());
      assertEquals(Optional.of("\"" + expectedEtag + "\""), multiLine.headers().firstValue("ETag"));
    }
    var stale =
        fixture.sendBytes(
            "GET",
            "/v1/server/logo",
            ada.token(),
            null,
            null,
            Map.of("If-None-Match", "\"0000000000000000\""));
    assertEquals(200, stale.statusCode());
    assertArrayEquals(png, stale.body());

    // DELETE clears logo, preserves server name, and returns 404 on subsequent GET
    var deleted = fixture.send("DELETE", "/v1/server/logo", admin.token(), null);
    assertEquals(200, deleted.statusCode());
    assertTrue(deleted.headers().firstValue("Seq").isPresent());
    assertEquals(
        Map.of("id", beforeServer.get("id"), "name", "Acme", "schema_version", 1), body(deleted));
    var clearedMe = body(fixture.send("GET", "/v1/me", ada.token(), null));
    assertFalse(((Map<?, ?>) clearedMe.get("server")).containsKey("logo"));
    assertEquals(
        404,
        fixture
            .sendBytes("GET", "/v1/server/logo", ada.token(), null, null, Map.of())
            .statusCode());
  }

  @Test
  void terminalsReportsEveryThreadStateInOneBatchedRead() throws Exception {
    var calls = new AtomicInteger();
    TerminalTickets.Host fakeHost =
        new TerminalTickets.Host() {
          @Override
          public PtyMessage ticket(
              String credential, PtyMessage.TicketAction action, String target, String workspace) {
            return new PtyMessage.Ticket("tok");
          }

          @Override
          public PtyMessage sessions(String credential) {
            calls.incrementAndGet();
            return new PtyMessage.Sessions(List.of(), null);
          }
        };
    var door = new TerminalTickets(fakeHost, new InetSocketAddress("127.0.0.1", 7000));
    try (var withDoor =
        MessagingServerFixture.start(
            InstantSource.system(),
            new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door)),
            Environments::withoutEngine)) {
      var ada = withDoor.addPerson("ada", "Ada", "member");
      var bob = withDoor.addPerson("bob", "Bob", "member");
      var normalCh =
          body(withDoor.send(
                  "POST",
                  "/v1/channels",
                  ada.token(),
                  Map.of("client_id", "ch-states", "name", "states")))
              .get("id")
              .toString();
      withDoor.send(
          "POST", "/v1/channels/" + normalCh + "/members", ada.token(), Map.of("id", bob.id()));
      var pausedCh =
          body(withDoor.send(
                  "POST",
                  "/v1/channels",
                  ada.token(),
                  Map.of("client_id", "ch-paused", "name", "paused")))
              .get("id")
              .toString();
      withDoor.send(
          "PATCH", "/v1/channels/" + pausedCh, ada.token(), Map.of("agents_paused", true));

      var states = new java.util.LinkedHashMap<String, String>();
      // 1. quiet
      var tQuiet = createThread(withDoor, normalCh, ada.token(), "s-quiet", "Quiet");
      states.put(tQuiet, "quiet");
      // 2. done (board task in done stage)
      var tDone = createThread(withDoor, normalCh, ada.token(), "s-done", "Done");
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_tasks (thread_id, channel_id, stage, stage_at, accountable)"
                  + " VALUES (?1, ?2, 'done', 100, ?3)",
              tDone,
              normalCh,
              ada.id());
      states.put(tDone, "done");
      // 3. working (open turn, even with done task)
      var tWorking = createThread(withDoor, normalCh, ada.token(), "s-working", "Working");
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_tasks (thread_id, channel_id, stage, stage_at, accountable)"
                  + " VALUES (?1, ?2, 'done', 100, ?3)",
              tWorking,
              normalCh,
              ada.id());
      openTurn(withDoor, tWorking);
      states.put(tWorking, "working");
      // 4. paused (paused channel + thread agent, beats open turn)
      var tPaused = createThread(withDoor, pausedCh, ada.token(), "s-paused", "Paused");
      openTurn(withDoor, tPaused);
      states.put(tPaused, "paused");
      // 5. paused channel with NO thread agent -> quiet
      var tPausedNoAgent =
          createThread(withDoor, pausedCh, ada.token(), "s-paused-none", "Paused no agent");
      states.put(tPausedNoAgent, "quiet");
      // 6. needs_you via task.needs
      var tNeedsYouTask =
          createThread(withDoor, normalCh, ada.token(), "s-needs-task", "Needs you task");
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_tasks"
                  + " (thread_id, channel_id, stage, stage_at, accountable, needs)"
                  + " VALUES (?1, ?2, 'in_review', 100, ?3, ?3)",
              tNeedsYouTask,
              normalCh,
              ada.id());
      states.put(tNeedsYouTask, "needs_you");
      // 7. waiting via task.needs someone else
      var tWaitingTask =
          createThread(withDoor, normalCh, ada.token(), "s-wait-task", "Waiting task");
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_tasks"
                  + " (thread_id, channel_id, stage, stage_at, accountable, needs)"
                  + " VALUES (?1, ?2, 'in_review', 100, ?3, ?4)",
              tWaitingTask,
              normalCh,
              ada.id(),
              bob.id());
      states.put(tWaitingTask, "waiting");
      // 8. needs_you via open ask (beats task.needs bob and paused channel)
      var tNeedsYouAsk =
          createThread(withDoor, pausedCh, ada.token(), "s-needs-ask", "Needs you ask");
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_tasks"
                  + " (thread_id, channel_id, stage, stage_at, accountable, needs)"
                  + " VALUES (?1, ?2, 'in_review', 100, ?3, ?4)",
              tNeedsYouAsk,
              pausedCh,
              ada.id(),
              bob.id());
      openTurn(withDoor, tNeedsYouAsk);
      withDoor
          .db()
          .execute(
              "INSERT INTO messages (thread_id, seq, author_id, kind, detail, turn, at, event)"
                  + " VALUES (?1, 2, 'claude-code', 'ask', ?2, 1, 100, 10)",
              tNeedsYouAsk,
              "{\"ask\":{\"to\":\"" + ada.id() + "\"}}");
      states.put(tNeedsYouAsk, "needs_you");
      // 9. waiting via open ask to someone else (beats task.needs caller)
      var tWaitingAsk = createThread(withDoor, normalCh, ada.token(), "s-wait-ask", "Waiting ask");
      withDoor
          .db()
          .execute(
              "INSERT INTO thread_tasks"
                  + " (thread_id, channel_id, stage, stage_at, accountable, needs)"
                  + " VALUES (?1, ?2, 'in_review', 100, ?3, ?3)",
              tWaitingAsk,
              normalCh,
              ada.id());
      openTurn(withDoor, tWaitingAsk);
      withDoor
          .db()
          .execute(
              "INSERT INTO messages (thread_id, seq, author_id, kind, detail, turn, at, event)"
                  + " VALUES (?1, 2, 'claude-code', 'ask', ?2, 1, 100, 10)",
              tWaitingAsk,
              "{\"ask\":{\"to\":\"" + bob.id() + "\"}}");
      states.put(tWaitingAsk, "waiting");

      var index = 0;
      for (var threadId : states.keySet()) {
        // Share a `since` timestamp across the first two computers to exercise the id tie-break.
        var since = index < 2 ? 100L : 100L + index * 10L;
        withDoor
            .db()
            .execute(
                "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                    + " VALUES (?1, 'app', ?2, 'running', 0, ?3)",
                threadId,
                "ws-" + index,
                since);
        index++;
      }

      var response = withDoor.send("GET", "/v1/terminals", ada.token(), null);
      assertEquals(200, response.statusCode(), response.body());
      assertEquals(1, calls.get(), "batched across all 9 running computers in one host call");
      @SuppressWarnings("unchecked")
      var entries = (List<Map<String, Object>>) body(response).get("terminals");
      assertEquals(states.size(), entries.size());
      var actual = new java.util.LinkedHashMap<String, String>();
      for (var entry : entries) {
        actual.put(entry.get("thread_id").toString(), entry.get("thread_state").toString());
      }
      assertEquals(states, actual);
    }
  }

  private static void openTurn(MessagingServerFixture fixture, String threadId) {
    fixture.db().execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", threadId);
    fixture
        .db()
        .execute(
            "INSERT INTO thread_turns"
                + " (thread_id, turn, agent, session, handed_from, handed_to, since)"
                + " VALUES (?1, 1, 'claude-code', 'sess-1', 1, 1, 100)",
            threadId);
  }

  private static String createThread(
      MessagingServerFixture fixture, String channelId, String token, String clientId, String title)
      throws Exception {
    return body(fixture.send(
            "POST",
            "/v1/channels/" + channelId + "/threads",
            token,
            Map.of("client_id", clientId, "title", title, "text", "Go", "visibility", "channel")))
        .get("id")
        .toString();
  }

  static byte[] minimalPng(int width, int height) {
    var out = new ByteArrayOutputStream();
    out.writeBytes(new byte[] {(byte) 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A});
    var ihdr =
        ByteBuffer.allocate(13).putInt(width).putInt(height).put((byte) 8).put((byte) 6).array();
    writePngChunk(out, "IHDR", ihdr);
    writePngChunk(out, "IEND", new byte[0]);
    return out.toByteArray();
  }

  private static void writePngChunk(ByteArrayOutputStream out, String type, byte[] data) {
    out.writeBytes(ByteBuffer.allocate(4).putInt(data.length).array());
    out.writeBytes(type.getBytes(StandardCharsets.US_ASCII));
    out.writeBytes(data);
    out.writeBytes(new byte[4]);
  }

  private static Map<String, Object> body(HttpResponse<String> response) {
    return YamlUtil.parseMap(response.body());
  }
}
