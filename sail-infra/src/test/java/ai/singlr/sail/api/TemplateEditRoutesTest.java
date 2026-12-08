/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.Executors;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The three template-edit routes through the real HTTP router and production operations:
 * authorization on main and on a node, the save body's note parser, and {@link TemplateResponse}
 * with and without the edit and saved fields, and the edit route's {@code already_open}.
 */
class TemplateEditRoutesTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();
  private static final Instant AT = Instant.parse("2026-11-17T09:00:00Z");
  private static final Instant SAVED_AT = Instant.parse("2026-11-17T09:15:00Z");

  private static final ProjectDefinition ACME =
      new ProjectDefinition(
          "acme",
          "",
          new ProjectDefinition.Resources(2, "4GB", "20GB"),
          null,
          null,
          null,
          List.of(),
          null,
          null,
          null,
          null);

  @TempDir Path tempDir;

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  private record Answer(int status, Map<String, Object> body) {
    String code() {
      return body.get("error") instanceof Map<?, ?> error ? (String) error.get("code") : null;
    }

    String message() {
      return body.get("error") instanceof Map<?, ?> error ? (String) error.get("message") : null;
    }
  }

  private static Answer ask(HttpServer server, String token, String path, String json)
      throws Exception {
    var request =
        HttpRequest.newBuilder(
                URI.create("http://127.0.0.1:" + server.getAddress().getPort() + path))
            .header("Authorization", "Bearer " + token)
            .header("Content-Type", "application/json")
            .POST(
                json == null
                    ? HttpRequest.BodyPublishers.noBody()
                    : HttpRequest.BodyPublishers.ofString(json));
    var response = CLIENT.send(request.build(), HttpResponse.BodyHandlers.ofString());
    return new Answer(response.statusCode(), YamlUtil.parseMap(response.body()));
  }

  private static ScriptedShellExecutor editingIncus() {
    var template =
        """
        {"name": "acme--tmpl", "status": "Running", "type": "container",
         "config": {"user.sail.template.of": "acme", "user.sail.template.current": "v1",
                    "user.sail.template.inputs": "in",
                    "user.sail.template.editing.by": "uday",
                    "user.sail.template.editing.since": "2026-11-17T09:00:00Z"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}""";
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus storage list --format json", TestWorkspaces.POOL)
        .onOk("incus snapshot list acme--tmpl --format json", TestWorkspaces.V1)
        .onOk("incus list --format json", "[" + template + "]");
  }

  private static ScriptedShellExecutor readyIncus() {
    var template = TestWorkspaces.currentTemplate(project -> Optional.of(ACME), "acme");
    return new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
        .onOk("incus storage list --format json", TestWorkspaces.POOL)
        .onOk("incus snapshot list acme--tmpl --format json", TestWorkspaces.V1)
        .onOk("incus list --format json", "[" + template + "]");
  }

  @Test
  void onMainOnlyAnAdminOpensSavesOrDiscardsAndBadNoteBodiesAreRefused() throws Exception {
    try (var db = Sqlite.open(tempDir.resolve("main.db"))) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");
      var fdes = new FdeStore(db);
      var tokens = new TokenStore(db);
      var ada =
          Acting.system(
              () -> {
                new ProjectStore(db).upsert(ACME);
                var adminId = fdes.add("ada", "Ada", "ada@x", "admin").id();
                fdes.logins().storeGit(adminId, "github.com", "ghp_ada_token_000001");
                var openerId = fdes.add("uday", "Uday", "uday@x", "admin").id();
                fdes.logins().storeGit(openerId, "github.com", "ghp_uday_token_00002");
                return tokens.create("ada", "admin", adminId, null).token();
              });
      var sam =
          Acting.system(
              () ->
                  tokens
                      .create("sam", "member", fdes.add("sam", "Sam", "sam@x", "member").id(), null)
                      .token());
      var obs =
          Acting.system(
              () ->
                  tokens
                      .create("obs", "viewer", fdes.add("obs", "Obs", "obs@x", "viewer").id(), null)
                      .token());

      var incus = readyIncus();
      var server = serve(db, incus, new SyncConfig(SyncConfig.ROLE_MAIN, null, "ada", "main"));
      try {
        for (var route :
            List.of(
                Map.entry("/v1/projects/acme/template:edit", ""),
                Map.entry("/v1/projects/acme/template:save", "{\"note\": \"added jq\"}"),
                Map.entry("/v1/projects/acme/template:discard", ""))) {
          var member = ask(server, sam, route.getKey(), route.getValue());
          assertEquals(403, member.status(), route.getKey());
          assertEquals("forbidden_admin_only", member.code(), route.getKey());
          assertEquals("Only an admin builds acme's template.", member.message(), route.getKey());

          var viewer = ask(server, obs, route.getKey(), route.getValue());
          assertEquals(403, viewer.status(), route.getKey());
          assertEquals("read_only_credential", viewer.code(), route.getKey());
        }

        var opened = ask(server, ada, "/v1/projects/acme/template:edit", "");
        assertEquals(200, opened.status(), opened.toString());
        assertEquals("ready", opened.body().get("state"));
        assertEquals(false, opened.body().get("already_open"));
        assertTrue(
            incus.invocations().stream()
                .anyMatch(c -> c.contains("user.sail.template.editing.by=ada")));

        var missingNote = ask(server, ada, "/v1/projects/acme/template:save", "{}");
        assertEquals("invalid_request", missingNote.code());
        assertEquals("The body describes what changed as {\"note\": ...}.", missingNote.message());

        var nonStringNote = ask(server, ada, "/v1/projects/acme/template:save", "{\"note\": 5}");
        assertEquals("invalid_request", nonStringNote.code());
        assertEquals(
            "The body describes what changed as {\"note\": ...}.", nonStringNote.message());

        var blankNote = ask(server, ada, "/v1/projects/acme/template:save", "{\"note\": \"   \"}");
        assertEquals("invalid_request", blankNote.code());
      } finally {
        server.stop(0);
      }

      var saveIncus = editingIncus();
      var saveServer =
          serve(db, saveIncus, new SyncConfig(SyncConfig.ROLE_MAIN, null, "ada", "main"));
      try {
        var entered = ask(saveServer, ada, "/v1/projects/acme/template:edit", "");
        assertEquals(200, entered.status(), entered.toString());
        assertEquals(true, entered.body().get("already_open"));
        assertEquals("ready", entered.body().get("state"));
        assertEquals(
            Map.of("by", "uday", "since", "2026-11-17T09:00:00Z"), entered.body().get("editing"));
        assertEquals(
            List.of(),
            saveIncus.arguments().stream()
                .filter(a -> a.getFirst().equals("incus"))
                .filter(a -> List.of("start", "stop", "exec", "config").contains(a.get(1)))
                .toList(),
            "ada is put back in uday's edit: nothing started, marked or run in the template");
        assertEquals(
            "forbidden_admin_only",
            ask(saveServer, sam, "/v1/projects/acme/template:edit", "").code(),
            "an open edit is entered through the gate that opens one");

        var saved =
            ask(saveServer, ada, "/v1/projects/acme/template:save", "{\"note\": \"added jq\"}");
        assertEquals(200, saved.status(), saved.toString());
        assertTrue(
            saveIncus.inputs().contains("ghp_ada_token_000001\nghp_uday_token_00002\n"),
            "save searches both saver and opener tokens: " + saveIncus.inputs());

        var discarded = ask(saveServer, ada, "/v1/projects/acme/template:discard", "");
        assertEquals(200, discarded.status(), discarded.toString());
        assertTrue(saveIncus.invocations().contains("incus snapshot restore acme--tmpl v1"));
      } finally {
        saveServer.stop(0);
      }
    }
  }

  @Test
  void onANodeCappedPersonsAndMembersAreRefusedAsTemplateBuildRefusesThem() throws Exception {
    try (var db = Sqlite.open(tempDir.resolve("node.db"))) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");
      var fdes = new FdeStore(db);
      var tokens = new TokenStore(db);
      var keeper =
          Acting.system(
              () -> {
                new ProjectStore(db).upsert(ACME);
                return tokens
                    .create(
                        "client", "admin", fdes.add("client", "Client", "c@x", "admin").id(), null)
                    .token();
              });
      var otherAdmin =
          Acting.system(
              () ->
                  tokens
                      .create("eng", "admin", fdes.add("eng", "Eng", "e@x", "admin").id(), null)
                      .token());

      var incus = readyIncus();
      var server =
          serve(
              db, incus, new SyncConfig(SyncConfig.ROLE_NODE, "sail@main", "client", "client-box"));
      try {
        for (var route :
            List.of(
                Map.entry("/v1/projects/acme/template:edit", ""),
                Map.entry("/v1/projects/acme/template:save", "{\"note\": \"added jq\"}"),
                Map.entry("/v1/projects/acme/template:discard", ""))) {
          var capped = ask(server, otherAdmin, route.getKey(), route.getValue());
          assertEquals(403, capped.status(), route.getKey());
          assertEquals("read_only_credential", capped.code(), route.getKey());
          assertEquals(
              "This box is client's node, where only client builds a template; acme's template for"
                  + " your workspaces is built on main.",
              capped.message(),
              route.getKey());
        }

        var allowed = ask(server, keeper, "/v1/projects/acme/template:edit", "");
        assertEquals(200, allowed.status(), allowed.toString());
      } finally {
        server.stop(0);
      }
    }
  }

  @Test
  void templateResponseIncludesSavedAndEditingOnlyWhenPresent() {
    var version = new WorkspaceTemplate.Template("acme", "acme--tmpl", "v2", "in", "tank", false);
    var plain =
        new TemplateResponse(
                new TemplateBuildService.Status(
                    "acme",
                    TemplateBuildService.State.READY,
                    Optional.of(version),
                    false,
                    Optional.empty(),
                    Optional.empty(),
                    Optional.empty(),
                    false,
                    false))
            .toMap();
    assertEquals(
        Map.of(
            "project",
            "acme",
            "state",
            "ready",
            "version",
            "v2",
            "stale",
            false,
            "steps",
            TemplateBuild.STEPS,
            "step_names",
            TemplateBuild.STEP_NAMES),
        plain);
    assertFalse(plain.containsKey("saved_by"));
    assertFalse(plain.containsKey("editing"));

    var enriched =
        new TemplateResponse(
                new TemplateBuildService.Status(
                    "acme",
                    TemplateBuildService.State.READY,
                    Optional.of(version),
                    false,
                    Optional.empty(),
                    Optional.of(new TemplateEdit.Editing("dana", AT)),
                    Optional.of(new TemplateEdit.Saved("uday", SAVED_AT, "installed jq")),
                    false,
                    false))
            .toMap();
    assertEquals("uday", enriched.get("saved_by"));
    assertEquals("2026-11-17T09:15:00Z", enriched.get("saved_at"));
    assertEquals("installed jq", enriched.get("note"));
    assertEquals(Map.of("by", "dana", "since", "2026-11-17T09:00:00Z"), enriched.get("editing"));
  }

  private HttpServer serve(Sqlite db, ShellExec incus, SyncConfig sync) throws Exception {
    var operations =
        TestControlPlane.on(
            OperationsFactory.create(db, incus, null, SyncScheduler.disabled(), SessionYield.NONE),
            db,
            tempDir,
            sync);
    var auth = TestAuth.sessions(db, sync);
    var server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext(
        "/",
        new ApiRouter(
            operations, auth, new RateLimitGate(), new AgentLogStreamer(auth), Optional.empty()));
    server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    server.start();
    return server;
  }
}
