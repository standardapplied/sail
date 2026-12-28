/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.lang.classfile.ClassFile;
import java.lang.classfile.instruction.InvokeInstruction;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;
import java.util.Set;
import java.util.TreeSet;
import java.util.concurrent.Executors;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Every route a web server table declares names one gate. Each table is pinned whole, so a route
 * declared, removed or re-gated is a change to its list; a context is created only through {@code
 * SailApiServer.serve}, which records its table; the pages, which authenticate no one, declare only
 * unauthenticated routes.
 */
class RouteGateSweepTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private TestOperations operations;
  private HttpServer http;
  private ApiRouter router;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    operations = new TestOperations();
    var auth = TestAuth.tokens(db);
    router = new ApiRouter(operations, auth, new RateLimitGate(), Optional.empty());
    http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    PrivateAttributes.context(http, "/", router);
    http.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    http.start();
  }

  @AfterEach
  void tearDown() {
    http.stop(0);
    db.close();
  }

  @Test
  void everyPathTheWebServerServesDeclaresTheOneGateItsTableNames() throws Exception {
    try (var server = everyContext()) {
      assertEquals(
          List.of(
              "GET /v1/health unauthenticated: the liveness probe",
              "* /v1/health serves nothing",
              "GET /v1/whoami reads in scope",
              "* /v1/whoami serves nothing",
              "GET /v1/fdes reads in scope",
              "* /v1/fdes serves nothing",
              "GET /v1/agents reads in scope",
              "* /v1/agents serves nothing",
              "GET /v1/logins decides KEEP_LOGINS",
              "POST /v1/logins/{harness}/{name}:use decides KEEP_LOGINS",
              "PUT /v1/logins/{harness}/{name} decides KEEP_LOGINS",
              "DELETE /v1/logins/{harness}/{name} decides KEEP_LOGINS",
              "* /v1/logins/{rest...} serves nothing",
              "GET /v1/passkeys decides KEEP_PASSKEYS",
              "* /v1/passkeys serves nothing",
              "DELETE /v1/passkeys/{id} decides KEEP_PASSKEYS",
              "* /v1/passkeys/{id} serves nothing",
              "* /v1/passkeys/{rest...} serves nothing",
              "GET /v1/me/preferences decides KEEP_PREFERENCES",
              "PUT /v1/me/preferences decides KEEP_PREFERENCES",
              "* /v1/me/preferences serves nothing",
              "* /v1/me/{rest...} serves nothing",
              "POST /v1/terminal/tickets the terminal host decides",
              "* /v1/terminal/tickets serves nothing",
              "GET /v1/sessions/{session}/chat decides USE_WORKSPACE",
              "POST /v1/sessions/{session}/chat/messages decides USE_WORKSPACE",
              "POST /v1/sessions/{session}:end decides USE_WORKSPACE",
              "POST /v1/sessions/{session}/chat/requests/{request} decides USE_WORKSPACE",
              "POST /v1/sessions/{session}/chat:interrupt decides USE_WORKSPACE",
              "PUT /v1/sessions/{session}/chat/mode decides USE_WORKSPACE",
              "PUT /v1/sessions/{session}/chat/model decides USE_WORKSPACE",
              "* /v1/sessions/{rest...} serves nothing",
              "GET /v1/projects reads in scope",
              "POST /v1/projects the journal decides",
              "GET /v1/projects/{project} reads in scope",
              "GET /v1/projects/{project}/workspaces reads in scope",
              "POST /v1/projects/{project}/workspaces decides ENTER_WORKSPACE",
              "GET /v1/projects/{project}/template reads in scope",
              "POST /v1/projects/{project}/template:build decides BUILD_TEMPLATE",
              "POST /v1/projects/{project}/template:edit decides BUILD_TEMPLATE",
              "POST /v1/projects/{project}/template:save decides BUILD_TEMPLATE",
              "POST /v1/projects/{project}/template:discard decides BUILD_TEMPLATE",
              "POST /v1/projects/{project}/workspaces/{workspace}/start decides ENTER_WORKSPACE",
              "GET /v1/projects/{project}/workspaces/{workspace}/sessions the terminal host decides",
              "POST /v1/projects/{project}/workspaces/{workspace}/chats decides ENTER_WORKSPACE",
              "GET /v1/projects/{project}/workspaces/{workspace}/agents decides ENTER_WORKSPACE",
              "POST /v1/projects/{project}/workspaces/{workspace}/stop decides ENTER_WORKSPACE",
              "DELETE /v1/projects/{project}/workspaces/{workspace} decides ENTER_WORKSPACE",
              "GET /v1/projects/{project}/files reads in scope",
              "GET /v1/projects/{project}/files/{path...} reads in scope",
              "PUT /v1/projects/{project}/files/{path...} the journal decides",
              "DELETE /v1/projects/{project}/files/{path...} the journal decides",
              "* /v1/projects/{project}/files serves nothing",
              "* /v1/projects/{project}/files/{path...} serves nothing",
              "GET /v1/projects/{project}/definition decides READ_DEFINITION",
              "PUT /v1/projects/{project}/definition/{section} the journal decides",
              "GET /v1/projects/{project}/commit-email decides KEEP_PREFERENCES",
              "PUT /v1/projects/{project}/commit-email decides KEEP_PREFERENCES",
              "DELETE /v1/projects/{project}/commit-email decides KEEP_PREFERENCES",
              "* /v1/projects/{project}/{rest...} serves nothing",
              "GET /v1/me the caller's own membership decides",
              "PATCH /v1/server manages people",
              "GET /v1/server/logo the caller's own membership decides",
              "PUT /v1/server/logo manages people",
              "DELETE /v1/server/logo manages people",
              "GET /v1/people the caller's own membership decides",
              "GET /v1/company/agents the caller's own membership decides",
              "GET /v1/company/agents/{id} the caller's own membership decides",
              "POST /v1/agents/{harness}:sign-in-ticket the terminal host decides",
              "POST /v1/agents/{harness}/sign-in membership decides, of a credential that may write",
              "GET /v1/agents/{harness}/sign-in/{id} the caller's own membership decides",
              "POST /v1/agents/{harness}/sign-in/{id}/code membership decides, of a credential that may write",
              "DELETE /v1/agents/{harness}/sign-in/{id} membership decides, of a credential that may write",
              "GET /v1/tasks the caller's own membership decides",
              "GET /v1/threads the caller's own membership decides",
              "GET /v1/running the caller's own membership decides",
              "GET /v1/search the caller's own membership decides",
              "GET /v1/terminals the caller's own membership decides",
              "POST /v1/channels membership decides, of a credential that may write",
              "POST /v1/channels/{channel}:read the caller's own membership decides",
              "POST /v1/channels/{channel}:archive manages people",
              "POST /v1/channels/{channel}:leave membership decides, of a credential that may write",
              "PATCH /v1/channels/{channel} membership decides, of a credential that may write",
              "PUT /v1/channels/{channel}/notifications membership decides, of a credential that may write",
              "PUT /v1/channels/{channel}/pin membership decides, of a credential that may write",
              "GET /v1/channels/{channel}/members the caller's own membership decides",
              "GET /v1/channels/{channel}/candidates membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/members membership decides, of a credential that may write",
              "DELETE /v1/channels/{channel}/members/{id} membership decides, of a credential that may write",
              "GET /v1/channels/{channel}/threads the caller's own membership decides",
              "POST /v1/channels/{channel}/threads membership decides, of a credential that may write",
              "GET /v1/channels/{channel}/board the caller's own membership decides",
              "GET /v1/channels/{channel}/environment the caller's own membership decides",
              "PUT /v1/channels/{channel}/environment membership decides, of a credential that may write",
              "PUT /v1/channels/{channel}/template membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/environment/template:build membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/environment/template:edit membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/environment/template:save membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/environment/template:discard membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/environment/template:take-over membership decides, of a credential that may write",
              "POST /v1/channels/{channel}/environment/template/terminal:ticket the terminal host decides",
              "POST /v1/threads/{thread}/participants membership decides, of a credential that may write",
              "DELETE /v1/threads/{thread}/participants/{id} membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/agents membership decides, of a credential that may write",
              "DELETE /v1/threads/{thread}/agents/{id} membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/queue/{agent}:run-now membership decides, of a credential that may write",
              "DELETE /v1/threads/{thread}/queue/{agent} membership decides, of a credential that may write",
              "PUT /v1/threads/{thread}/direct membership decides, of a credential that may write",
              "PUT /v1/threads/{thread}/scope membership decides, of a credential that may write",
              "PUT /v1/threads/{thread}/cloak membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/children the caller's own membership decides",
              "PUT /v1/threads/{thread}/task membership decides, of a credential that may write",
              "DELETE /v1/threads/{thread}/task membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/task:claim membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/task:renew membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/task:release membership decides, of a credential that may write",
              "POST /v1/threads/{thread}:read the caller's own membership decides",
              "POST /v1/threads/{thread}:done membership decides, of a credential that may write",
              "POST /v1/threads/{thread}:reopen membership decides, of a credential that may write",
              "POST /v1/threads/{thread}:interrupt membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/typing membership decides, of a credential that may write",
              "GET /v1/threads/{thread} the caller's own membership decides",
              "PATCH /v1/threads/{thread} membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/messages the caller's own membership decides",
              "POST /v1/threads/{thread}/messages membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/messages/{message}:answer membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/steps/{message} the caller's own membership decides",
              "GET /v1/threads/{thread}/computer the caller's own membership decides",
              "PATCH /v1/threads/{thread}/computer membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/computer:start membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/computer:stop membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/computer/holdings membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/computer:delete membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/terminal/sessions the caller's own membership decides",
              "PATCH /v1/threads/{thread}/terminal/sessions/{session} membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/terminal:ticket the terminal host decides",
              "POST /v1/threads/{thread}/files:ticket the terminal host decides",
              "GET /v1/inbox the caller's own membership decides",
              "POST /v1/inbox/{item}:snooze membership decides, of a credential that may write",
              "POST /v1/inbox/{item}:done membership decides, of a credential that may write",
              "POST /v1/inbox/{item}:reopen membership decides, of a credential that may write",
              "PUT /v1/me/devices/{device_id} membership decides, of a credential that may write",
              "DELETE /v1/me/devices/{device_id} membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/portals the caller's own membership decides",
              "POST /v1/threads/{thread}/portals/{port}:session membership decides, of a credential that may write",
              "* /v1/threads/{thread}/portals/{port} membership decides, of a credential that may write",
              "* /v1/threads/{thread}/portals/{port}/{path...} membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/computer/checkpoints the caller's own membership decides",
              "POST /v1/threads/{thread}/computer/checkpoints membership decides, of a credential that may write",
              "POST /v1/threads/{thread}/computer/checkpoints/{id}:restore membership decides, of a credential that may write",
              "DELETE /v1/threads/{thread}/computer/checkpoints/{id} membership decides, of a credential that may write",
              "GET /v1/threads/{thread}/documents the caller's own membership decides",
              "GET /v1/threads/{thread}/documents/diff the caller's own membership decides",
              "GET /v1/threads/{thread}/documents/content the caller's own membership decides",
              "GET /v1/threads/{thread}/artifacts the caller's own membership decides",
              "POST /v1/threads/{thread}/artifacts membership decides, of a credential that may write",
              "GET /v1/artifacts the caller's own membership decides",
              "POST /v1/artifacts/{id}:export membership decides, of a credential that may write",
              "POST /v1/artifacts/{id}:action membership decides, of a credential that may write",
              "GET /v1/artifacts/{id}/state the caller's own membership decides",
              "PUT /v1/artifacts/{id}/state membership decides, of a credential that may write",
              "GET /v1/artifacts/{id}/content the caller's own membership decides",
              "GET /v1/artifacts/{id} the caller's own membership decides",
              "DELETE /v1/artifacts/{id} membership decides, of a credential that may write",
              "GET /v1/knowledge the caller's own membership decides",
              "GET /v1/knowledge/counts the caller's own membership decides",
              "GET /v1/knowledge/grep the caller's own membership decides",
              "GET /v1/knowledge/file the caller's own membership decides",
              "PUT /v1/knowledge/file membership decides, of a credential that may write",
              "POST /v1/knowledge/file:append membership decides, of a credential that may write",
              "POST /v1/knowledge/{id}:append membership decides, of a credential that may write",
              "POST /v1/knowledge/{id}:restore membership decides, of a credential that may write",
              "GET /v1/knowledge/{id}/revisions the caller's own membership decides",
              "GET /v1/knowledge/{id}/diff the caller's own membership decides",
              "GET /v1/knowledge/{id} the caller's own membership decides",
              "PATCH /v1/knowledge/{id} membership decides, of a credential that may write",
              "DELETE /v1/knowledge/{id} membership decides, of a credential that may write",
              "GET /v1/templates the caller's own membership decides",
              "POST /v1/templates membership decides, of a credential that may write",
              "POST /v1/templates/{template}:build membership decides, of a credential that may write",
              "POST /v1/templates/{template}:edit membership decides, of a credential that may write",
              "POST /v1/templates/{template}:save membership decides, of a credential that may write",
              "POST /v1/templates/{template}:discard membership decides, of a credential that may write",
              "POST /v1/templates/{template}:take-over membership decides, of a credential that may write",
              "POST /v1/templates/{template}/terminal:ticket the terminal host decides",
              "GET /v1/templates/{template} the caller's own membership decides",
              "PUT /v1/templates/{template} membership decides, of a credential that may write",
              "DELETE /v1/templates/{template} membership decides, of a credential that may write",
              "GET /v1/runners the caller's own membership decides",
              "POST /v1/runners/enroll membership decides, of a credential that may write",
              "DELETE /v1/runners/{id} membership decides, of a credential that may write",
              "GET /v1/routines the caller's own membership decides",
              "POST /v1/routines membership decides, of a credential that may write",
              "POST /v1/routines/{id}:run membership decides, of a credential that may write",
              "POST /v1/routines/{id}:resume membership decides, of a credential that may write",
              "GET /v1/routines/{id}/runs the caller's own membership decides",
              "GET /v1/routines/{id}/grants the caller's own membership decides",
              "POST /v1/routines/{id}/grants membership decides, of a credential that may write",
              "DELETE /v1/routines/{id}/grants/{grantId} membership decides, of a credential that may write",
              "DELETE /v1/routines/{id}/grants membership decides, of a credential that may write",
              "GET /v1/routines/{id}/triggers the caller's own membership decides",
              "POST /v1/routines/{id}/triggers membership decides, of a credential that may write",
              "PUT /v1/routines/{id}/triggers/{triggerId} membership decides, of a credential that may write",
              "DELETE /v1/routines/{id}/triggers/{triggerId} membership decides, of a credential that may write",
              "PUT /v1/routines/{id} membership decides, of a credential that may write",
              "GET /v1/routines/{id} the caller's own membership decides",
              "DELETE /v1/routines/{id} membership decides, of a credential that may write",
              "POST /v1/webhooks/routines/{id} unauthenticated: routine webhook secret",
              "POST /v1/webhooks/triggers/{triggerId} unauthenticated: routine trigger webhook"
                  + " secret",
              "GET /v1/traces the caller's own membership decides",
              "GET /v1/traces/{id} the caller's own membership decides",
              "GET /v1/skills the caller's own membership decides",
              "GET /v1/skills/{id} the caller's own membership decides",
              "POST /v1/skills manages people",
              "PUT /v1/skills/{id} manages people",
              "DELETE /v1/skills/{id} manages people",
              "GET /v1/skills/{id}/versions the caller's own membership decides",
              "POST /v1/skills/{id}/versions/{version}:rollback manages people",
              "GET /v1/me/skills the caller's own membership decides",
              "GET /v1/me/skills/{id} the caller's own membership decides",
              "POST /v1/me/skills membership decides, of a credential that may write",
              "PUT /v1/me/skills/{id} membership decides, of a credential that may write",
              "DELETE /v1/me/skills/{id} membership decides, of a credential that may write",
              "GET /v1/me/skills/{id}/versions the caller's own membership decides",
              "POST /v1/me/skills/{id}/versions/{version}:rollback membership decides, of a credential that may write",
              "GET /v1/integrations the caller's own membership decides",
              "POST /v1/integrations manages people",
              "PUT /v1/integrations/{id} manages people",
              "DELETE /v1/integrations/{id} manages people",
              "GET /v1/channels/{channel}/skills the caller's own membership decides",
              "PUT /v1/channels/{channel}/skills/{skill} membership decides, of a credential that may write",
              "DELETE /v1/channels/{channel}/skills/{skill} membership decides, of a credential that may write",
              "GET /v1/channels/{channel}/integrations the caller's own membership decides",
              "PUT /v1/channels/{channel}/integrations/{integration} membership decides, of a credential that may write",
              "DELETE /v1/channels/{channel}/integrations/{integration} membership decides, of a credential that may write",
              "GET /v1/plugins/catalog the caller's own membership decides",
              "GET /v1/connectors/oauth-apps manages people",
              "PUT /v1/connectors/oauth-apps/{provider} manages people",
              "DELETE /v1/connectors/oauth-apps/{provider} manages people",
              "GET /v1/connectors/oauth/callback unauthenticated: the OAuth connector callback",
              "POST /v1/connectors/oauth:start manages people",
              "POST /v1/connectors/oauth:complete manages people",
              "GET /v1/connectors the caller's own membership decides",
              "POST /v1/connectors manages people",
              "POST /v1/connectors/{id}:test manages people",
              "PUT /v1/connectors/{id} manages people",
              "DELETE /v1/connectors/{id} manages people",
              "GET /v1/channels/{channel}/connectors the caller's own membership decides",
              "POST /v1/me/connectors/oauth:start membership decides, of a credential that may write",
              "POST /v1/me/connectors/oauth:complete membership decides, of a credential that may write",
              "GET /v1/me/connectors the caller's own membership decides",
              "POST /v1/me/connectors membership decides, of a credential that may write",
              "POST /v1/me/connectors/{id}:test membership decides, of a credential that may write",
              "PUT /v1/me/connectors/{id} membership decides, of a credential that may write",
              "DELETE /v1/me/connectors/{id} membership decides, of a credential that may write",
              "GET /v1/stream the caller's own membership decides",
              "PUT /v1/stream/{stream_id}/focus the caller's own membership decides",
              "POST /v1/auth/register/ticket manages people",
              "POST /v1/auth/register/start unauthenticated: an enrollment ticket authorizes it; without one, the people gate does",
              "POST /v1/auth/register/finish unauthenticated: an enrollment ticket authorizes it; without one, the people gate does",
              "POST /v1/auth/login/start unauthenticated: the caller signs in with a passkey: it holds no credential yet",
              "POST /v1/auth/login/finish unauthenticated: the caller signs in with a passkey: it holds no credential yet",
              "GET /login unauthenticated: the enrollment and sign-in pages",
              "GET /enroll unauthenticated: the enrollment and sign-in pages",
              "GET /.well-known/apple-app-site-association unauthenticated: Apple Associated"
                  + " Domains manifest",
              "HEAD /.well-known/apple-app-site-association unauthenticated: Apple Associated"
                  + " Domains manifest"),
          server.tables().stream()
              .flatMap(table -> table.routes().stream())
              .map(RouteGateSweepTest::described)
              .toList());
    }
  }

  @Test
  void aWriteIsNeverMerelyAReadInScope() throws Exception {
    try (var server = everyContext()) {
      var web = server.tables().stream().flatMap(table -> table.routes().stream()).toList();
      for (var route : web) {
        assertTrue(
            "GET".equals(route.method()) || !(route.gate() instanceof Gate.ReadsInScope),
            "a write is decided, not merely read in scope: " + described(route));
      }
    }
  }

  @Test
  void thePagesAskNoCredentialSoEachOfTheirRoutesIsUnauthenticated() throws Exception {
    try (var server = everyContext()) {
      var pages =
          server.tables().stream()
              .filter(WebauthnPageHandler.class::isInstance)
              .flatMap(table -> table.routes().stream())
              .toList();
      assertEquals(2, pages.size());
      for (var route : pages) {
        assertTrue(
            route.gate() instanceof Gate.Unauthenticated,
            "the page handler authenticates no one, so no gate of its could be applied: "
                + described(route));
      }
    }
  }

  @Test
  void noContextIsServedButThroughSailApiServerServe() throws Exception {
    var creates = new TreeSet<String>();
    for (var bytes : OneDecisionSweepTest.everyMainClass()) {
      creates.addAll(contextsCreated(bytes));
    }

    assertEquals(
        Set.of(
            "ai/singlr/sail/api/PrivateAttributes#context",
            "ai/singlr/sail/api/SailApiServer#mount",
            "ai/singlr/sail/commands/LoopbackCallbackServer#<init>"),
        creates,
        "a context is mounted through SailApiServer.mount, which serve calls for a table it records"
            + " and the private listener for each table recorded; the CLI's local login callback is"
            + " no server route");
  }

  @Test
  void theContextGuardSeesAContextMountedBesideServe() throws IOException {
    try (var bytes = Backdoor.class.getResourceAsStream("RouteGateSweepTest$Backdoor.class")) {
      assertEquals(
          Set.of(
              "ai/singlr/sail/api/RouteGateSweepTest$Backdoor#mount",
              "ai/singlr/sail/api/RouteGateSweepTest$Backdoor#mountRaw"),
          contextsCreated(bytes.readAllBytes()));
    }
  }

  private static Set<String> contextsCreated(byte[] bytes) {
    var model = ClassFile.of().parse(bytes);
    var found = new TreeSet<String>();
    for (var method : model.methods()) {
      var creates =
          method.code().stream()
              .flatMap(code -> code.elementStream())
              .anyMatch(
                  element ->
                      element instanceof InvokeInstruction call
                          && (call.owner()
                                      .asInternalName()
                                      .equals("ai/singlr/sail/api/PrivateAttributes")
                                  && call.name().equalsString("context")
                              || call.name().equalsString("createContext")));
      if (creates) {
        found.add(model.thisClass().asInternalName() + "#" + method.methodName().stringValue());
      }
    }
    return found;
  }

  private static final class Backdoor {
    void mount(HttpServer server) {
      PrivateAttributes.context(server, "/v1/backdoor", exchange -> exchange.close());
    }

    void mountRaw(HttpServer server) {
      server.createContext("/v1/raw", exchange -> exchange.close());
    }
  }

  private SailApiServer everyContext() throws IOException {
    var server =
        new SailApiServer(
            "127.0.0.1",
            0,
            operations,
            TestAuth.sessions(db),
            null,
            new WebauthnAuthHandler(null, null, TestAuth.sessions(db), null),
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(SailApiServer.Messaging.of(MessagingRouter.Stores.open(db))));
    server.start();
    return server;
  }

  @Test
  void aRouteCannotBeDeclaredWithoutAGate() {
    assertEquals(
        "gate",
        assertThrows(
                NullPointerException.class,
                () -> new Route<>("GET", "/v1/ungated", null, (Runnable) () -> {}))
            .getMessage());
  }

  @Test
  void everyRouteButTheHealthProbeAsksForACredentialBeforeAnythingElse() throws Exception {
    var answers = new LinkedHashMap<String, Integer>();
    for (var route : router.routes()) {
      var method = route.method().equals("*") ? "PATCH" : route.method();
      answers.put(route.method() + " " + route.pattern(), send(method, sample(route), null, "{}"));
    }

    var expected = new LinkedHashMap<String, Integer>();
    for (var route : router.routes()) {
      expected.put(
          route.method() + " " + route.pattern(),
          route.gate() instanceof Gate.Unauthenticated ? 200 : 401);
    }
    assertEquals(expected, answers);
  }

  private static String sample(Route<?> route) {
    return route
        .pattern()
        .replace("{id...}", "spec/auth")
        .replaceAll("\\{[a-z]+(\\.\\.\\.)?}", "acme");
  }

  private static String described(Route<?> route) {
    return route.method()
        + " "
        + route.pattern()
        + " "
        + switch (route.gate()) {
          case Gate.ReadsInScope reads -> "reads in scope";
          case Gate.Journal journal -> "the journal decides";
          case Gate.Terminal terminal -> "the terminal host decides";
          case Gate.OperatesBox box -> "operates the box";
          case Gate.ManagesPeople people -> "manages people";
          case Gate.Unserved unserved -> "serves nothing";
          case Gate.Wakes wakes -> "wakes the change feed";
          case Gate.RunsOwn own -> "acts on its own run";
          case Gate.Attends attends -> "records the caller's own attention";
          case Gate.Membership membership -> "the caller's own membership decides";
          case Gate.MembershipWrites writes -> "membership decides, of a credential that may write";
          case Gate.Decides(var action) -> "decides " + action.name();
          case Gate.Unauthenticated(var reason) -> "unauthenticated: " + reason;
        };
  }

  private int send(String method, String path, String token, String body) throws Exception {
    return call(method, path, token, body).statusCode();
  }

  private HttpResponse<String> call(String method, String path, String token, String body)
      throws Exception {
    var request =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + http.getAddress().getPort() + path))
            .method(method, HttpRequest.BodyPublishers.ofString(body));
    if (token != null) {
      request.header("Authorization", "Bearer " + token);
    }
    try (var client = HttpClient.newHttpClient()) {
      return client.send(request.build(), HttpResponse.BodyHandlers.ofString());
    }
  }
}
