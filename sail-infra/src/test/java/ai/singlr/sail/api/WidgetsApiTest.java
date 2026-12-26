/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.commands.CompanyCommand;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.mainloop.ApprovalPolicy;
import ai.singlr.sail.mainloop.CompanyActionScope;
import ai.singlr.sail.mainloop.CompanyStores;
import ai.singlr.sail.mainloop.SailCompanyActions;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WidgetStateStore;
import java.io.ByteArrayInputStream;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

/**
 * End-to-end API, CSP security, optimistic state concurrency, thread action callback, SSE
 * broadcast, and Company Agent CLI/socket coverage for R1 Sandboxed Interactive HTML Widgets.
 */
class WidgetsApiTest {

  private static final Duration WAIT = Duration.ofSeconds(5);

  @TempDir Path tempDir;

  @Test
  void widgetLifecycleStateConcurrencyActionsCspAndSecurity() throws Exception {
    var files = new ConcurrentHashMap<String, byte[]>();
    files.put(
        "widgets/calc.html",
        "<!doctype html><html><body><h1>Calc v1</h1></body></html>"
            .getBytes(StandardCharsets.UTF_8));
    files.put(
        "widgets/calc-v2.html",
        "<!doctype html><html><body><h1>Calc v2</h1></body></html>"
            .getBytes(StandardCharsets.UTF_8));
    files.put(
        "widgets/init.json", "{\"seats\":5,\"tier\":\"pro\"}".getBytes(StandardCharsets.UTF_8));
    files.put("docs/page.html", "<p>plain html</p>".getBytes(StandardCharsets.UTF_8));
    files.put("docs/note.txt", "hello".getBytes(StandardCharsets.UTF_8));

    var fakeBackend = new InMemoryDocumentBackend(files);
    try (var bench = new ThreadBench(Files.createDirectories(tempDir.resolve("widgets-api")))) {
      var portalsAndDocs =
          PortalsAndDocs.of(
              bench.stores,
              bench.turns,
              fakeBackend,
              (c, p) -> {
                throw new java.io.IOException("unused");
              },
              new ai.singlr.sail.engine.SnapshotManager(
                  new ai.singlr.sail.engine.ScriptedShellExecutor()),
              new ai.singlr.sail.identity.RoleRule(() -> "ada", bench.stores.fdes()),
              PortalTokens.random(bench.stores.clock()),
              null);
      var messaging =
          SailApiServer.Messaging.of(
              bench.stores, bench.turns, Environments.withoutEngine(bench.stores), portalsAndDocs);
      try (var fixture = new WidgetHttp(bench, messaging);
          var rawHttp = HttpClient.newHttpClient()) {
        var sam = fixture.tokenFor("sam");
        var tom = fixture.tokenFor("tom");
        var ada = fixture.tokenFor("ada"); // outsider not in acmeChannel
        var samReadOnly = fixture.tokenForWithRole("sam", ai.singlr.sail.identity.Role.VIEWER);

        var ch = bench.acmeChannel.id();
        fixture.send("POST", "/v1/channels/" + ch + "/members", sam, Map.of("id", bench.tomId));
        var threadId =
            bench
                .createSharedThread(
                    bench.samId,
                    ch,
                    "t-widget-1",
                    "Widget Thread",
                    "Build a pricing calculator",
                    List.of("claude-code"),
                    "try")
                .id();
        bench.executor.quiesce();

        // Publish widget from workspace with initial_state.
        var pubRes =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of(
                    "workspace_path",
                    "widgets/calc.html",
                    "title",
                    "Pricing Calculator",
                    "kind",
                    "widget",
                    "initial_state",
                    Map.of("seats", 10, "currency", "USD")));
        assertEquals(201, pubRes.statusCode());
        var pubArt = mapOf(YamlUtil.parseMap(pubRes.body()), "artifact");
        var widgetId = pubArt.get("id").toString();
        assertEquals("widget", pubArt.get("kind"));
        assertEquals("text/html; charset=utf-8", pubArt.get("mime_type"));

        // Publish plain HTML artifact to confirm plain HTML stays attachment + sandbox.
        var htmlRes =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of("workspace_path", "docs/page.html", "kind", "html"));
        assertEquals(201, htmlRes.statusCode());
        var plainHtmlId = mapOf(YamlUtil.parseMap(htmlRes.body()), "artifact").get("id").toString();

        // Publish non-widget doc for negative tests.
        var docRes =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of("workspace_path", "docs/note.txt"));
        assertEquals(201, docRes.statusCode());
        var docId = mapOf(YamlUtil.parseMap(docRes.body()), "artifact").get("id").toString();

        // Widget /content inline carries strict zero-network CSP; ?download=1 forces attachment.
        var base = "http://127.0.0.1:" + fixture.port();
        var contentRes =
            rawHttp.send(
                HttpRequest.newBuilder(URI.create(base + "/v1/artifacts/" + widgetId + "/content"))
                    .header("Authorization", "Bearer " + sam)
                    .GET()
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(200, contentRes.statusCode());
        assertEquals(
            ArtifactsContent.WIDGET_CSP,
            contentRes.headers().firstValue("Content-Security-Policy").orElseThrow());
        assertTrue(ArtifactsContent.WIDGET_CSP.startsWith("sandbox allow-scripts;"));
        assertTrue(ArtifactsContent.WIDGET_CSP.contains("base-uri 'none'"));
        assertEquals(
            "no-referrer", contentRes.headers().firstValue("Referrer-Policy").orElseThrow());
        assertEquals(
            "same-origin",
            contentRes.headers().firstValue("Cross-Origin-Resource-Policy").orElseThrow());
        assertEquals(
            "private, no-cache", contentRes.headers().firstValue("Cache-Control").orElseThrow());
        assertTrue(
            contentRes
                .headers()
                .firstValue("Content-Disposition")
                .orElseThrow()
                .startsWith("inline;"));

        var etag304 =
            rawHttp.send(
                HttpRequest.newBuilder(URI.create(base + "/v1/artifacts/" + widgetId + "/content"))
                    .header("Authorization", "Bearer " + sam)
                    .header("If-None-Match", contentRes.headers().firstValue("ETag").orElseThrow())
                    .GET()
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(304, etag304.statusCode());
        assertEquals(
            "private, no-cache", etag304.headers().firstValue("Cache-Control").orElseThrow());

        var rangeRes =
            rawHttp.send(
                HttpRequest.newBuilder(URI.create(base + "/v1/artifacts/" + widgetId + "/content"))
                    .header("Authorization", "Bearer " + sam)
                    .header("Range", "bytes=0-14")
                    .GET()
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(206, rangeRes.statusCode());
        assertEquals(
            ArtifactsContent.WIDGET_CSP,
            rangeRes.headers().firstValue("Content-Security-Policy").orElseThrow());

        var dlRes =
            rawHttp.send(
                HttpRequest.newBuilder(
                        URI.create(base + "/v1/artifacts/" + widgetId + "/content?download=1"))
                    .header("Authorization", "Bearer " + sam)
                    .GET()
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(200, dlRes.statusCode());
        assertEquals(
            "sandbox", dlRes.headers().firstValue("Content-Security-Policy").orElseThrow());
        assertTrue(
            dlRes
                .headers()
                .firstValue("Content-Disposition")
                .orElseThrow()
                .startsWith("attachment;"));

        var plainHtmlContent =
            rawHttp.send(
                HttpRequest.newBuilder(
                        URI.create(base + "/v1/artifacts/" + plainHtmlId + "/content"))
                    .header("Authorization", "Bearer " + sam)
                    .GET()
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(200, plainHtmlContent.statusCode());
        assertEquals(
            "sandbox",
            plainHtmlContent.headers().firstValue("Content-Security-Policy").orElseThrow());
        assertTrue(
            plainHtmlContent
                .headers()
                .firstValue("Content-Disposition")
                .orElseThrow()
                .startsWith("attachment;"));

        // Raw widget upload > 2 MiB rejected with 413 (both upfront Content-Length and streamed).
        try (var rawSock = new java.net.Socket("127.0.0.1", fixture.port())) {
          var reqHead =
              "POST /v1/threads/"
                  + threadId
                  + "/artifacts?filename=big.html&kind=widget HTTP/1.1\r\n"
                  + "Host: 127.0.0.1\r\n"
                  + "Authorization: Bearer "
                  + sam
                  + "\r\n"
                  + "Content-Type: text/html\r\n"
                  + "Content-Length: "
                  + (ArtifactStore.MAX_WIDGET_BYTES + 1L)
                  + "\r\n"
                  + "Connection: close\r\n\r\n";
          rawSock.getOutputStream().write(reqHead.getBytes(StandardCharsets.US_ASCII));
          rawSock.getOutputStream().flush();
          var firstLine =
              new java.io.BufferedReader(
                      new java.io.InputStreamReader(
                          rawSock.getInputStream(), StandardCharsets.US_ASCII))
                  .readLine();
          assertTrue(
              firstLine != null && firstLine.contains("413"), "Expected 413, got: " + firstLine);
        }
        var oversizedStream =
            rawHttp.send(
                HttpRequest.newBuilder(
                        URI.create(
                            base
                                + "/v1/threads/"
                                + threadId
                                + "/artifacts?filename=big2.html&kind=widget"))
                    .header("Authorization", "Bearer " + sam)
                    .header("Content-Type", "text/html")
                    .POST(
                        HttpRequest.BodyPublishers.ofInputStream(
                            () ->
                                new ByteArrayInputStream(
                                    new byte[(int) ArtifactStore.MAX_WIDGET_BYTES + 1])))
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(413, oversizedStream.statusCode());

        // Workspace widget > 2 MiB rejected with 413.
        files.put("widgets/huge.html", new byte[(int) ArtifactStore.MAX_WIDGET_BYTES + 1]);
        var hugeWs =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of("workspace_path", "widgets/huge.html", "kind", "widget"));
        assertEquals(413, hugeWs.statusCode());

        // Workspace widget with > 1 MiB initial_state rejected with 413 by validateState before
        // publishing; sneaky growing workspace file stream also rejected with 413.
        var hugeInitState =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of(
                    "workspace_path",
                    "widgets/calc.html",
                    "kind",
                    "widget",
                    "initial_state",
                    Map.of("big", "a".repeat(WidgetStateStore.MAX_STATE_BYTES + 5))));
        assertEquals(413, hugeInitState.statusCode());
        files.put(
            "widgets/grew-during-read.html", new byte[(int) ArtifactStore.MAX_WIDGET_BYTES + 1]);
        assertEquals(
            413,
            fixture
                .send(
                    "POST",
                    "/v1/threads/" + threadId + "/artifacts",
                    sam,
                    Map.of("workspace_path", "widgets/grew-during-read.html", "kind", "widget"))
                .statusCode());
        // PUT /state > 1 MiB (within JSON envelope headroom) rejected with 413 by WidgetStateStore.
        assertEquals(
            413,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of(
                        "state", Map.of("blob", "z".repeat(WidgetStateStore.MAX_STATE_BYTES + 5))))
                .statusCode());

        // GET /v1/artifacts/{id}/state returns initialized version 1.
        var getState = fixture.send("GET", "/v1/artifacts/" + widgetId + "/state", tom, null);
        assertEquals(200, getState.statusCode());
        var stateBody = YamlUtil.parseMap(getState.body());
        assertEquals(1, ((Number) stateBody.get("version")).intValue());
        assertEquals(10, mapOf(stateBody, "state").get("seats"));

        // Read-only viewer can GET state, refused (403) on PUT state and :action.
        assertEquals(
            200,
            fixture
                .send("GET", "/v1/artifacts/" + widgetId + "/state", samReadOnly, null)
                .statusCode());
        assertEquals(
            403,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    samReadOnly,
                    Map.of("state", Map.of("x", 1)))
                .statusCode());
        assertEquals(
            403,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    samReadOnly,
                    Map.of("client_id", "ro-act", "action", "ping"))
                .statusCode());

        // Outsider gets 404 on GET/PUT/action.
        assertEquals(
            404,
            fixture.send("GET", "/v1/artifacts/" + widgetId + "/state", ada, null).statusCode());
        assertEquals(
            404,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    ada,
                    Map.of("state", Map.of("x", 1)))
                .statusCode());
        assertEquals(
            404,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    ada,
                    Map.of("client_id", "out-1", "action", "hack"))
                .statusCode());

        // PUT state with patch emits widget.state.changed on SSE stream.
        try (var stream = fixture.openStream("/v1/stream", tom)) {
          stream.live(WAIT);
          var putPatch =
              fixture.send(
                  "PUT",
                  "/v1/artifacts/" + widgetId + "/state",
                  sam,
                  Map.of("expected_version", 1L, "patch", Map.of("seats", 25)));
          assertEquals(200, putPatch.statusCode());
          var patched = YamlUtil.parseMap(putPatch.body());
          assertEquals(2, ((Number) patched.get("version")).intValue());
          assertEquals(25, mapOf(patched, "state").get("seats"));
          assertEquals("USD", mapOf(patched, "state").get("currency"));

          var frame = stream.nextFrame(WAIT);
          assertEquals("widget.state.changed", frame.json().get("type"));
        }

        // PUT with stale expected_version -> 409 carrying current version and state.
        var conflict =
            fixture.send(
                "PUT",
                "/v1/artifacts/" + widgetId + "/state",
                tom,
                Map.of("expected_version", 1, "state", Map.of("seats", 99)));
        assertEquals(409, conflict.statusCode());
        var conflictBody = YamlUtil.parseMap(conflict.body());
        assertEquals(2, ((Number) conflictBody.get("version")).intValue());
        assertEquals(25, mapOf(conflictBody, "state").get("seats"));

        // Validation errors on PUT state.
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of("bogus", 1, "state", Map.of()))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of("expected_version", -1, "state", Map.of()))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of("expected_version", -1L, "state", Map.of()))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of("expected_version", "two", "state", Map.of()))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of("state", "not-a-map"))
                .statusCode());
        assertEquals(
            413,
            fixture
                .send(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    Map.of(
                        "state", Map.of("blob", "z".repeat(WidgetStateStore.MAX_STATE_BYTES + 1))))
                .statusCode());
        // Non-widget artifact refused with 422.
        assertEquals(
            422, fixture.send("GET", "/v1/artifacts/" + docId + "/state", sam, null).statusCode());

        // In-place widget update preserves state when reset_state=false, resets when true.
        var updatePreserve =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of(
                    "workspace_path",
                    "widgets/calc-v2.html",
                    "artifact_id",
                    widgetId,
                    "title",
                    "Pricing Calculator v2"));
        assertEquals(200, updatePreserve.statusCode());
        assertEquals(
            2,
            ((Number)
                    YamlUtil.parseMap(
                            fixture
                                .send("GET", "/v1/artifacts/" + widgetId + "/state", sam, null)
                                .body())
                        .get("version"))
                .intValue());

        var updateReset =
            fixture.send(
                "POST",
                "/v1/threads/" + threadId + "/artifacts",
                sam,
                Map.of(
                    "workspace_path",
                    "widgets/calc-v2.html",
                    "artifact_id",
                    widgetId,
                    "reset_state",
                    true,
                    "initial_state",
                    Map.of("seats", 1)));
        assertEquals(200, updateReset.statusCode());
        var afterReset =
            YamlUtil.parseMap(
                fixture.send("GET", "/v1/artifacts/" + widgetId + "/state", sam, null).body());
        assertEquals(3, ((Number) afterReset.get("version")).intValue());
        assertEquals(1, mapOf(afterReset, "state").get("seats"));

        // POST /v1/artifacts/{id}:action posts structured widget_action message, respects
        // direct_effective / replay / conflict.
        var actRes =
            fixture.send(
                "POST",
                "/v1/artifacts/" + widgetId + ":action",
                sam,
                Map.of(
                    "client_id",
                    "act-1",
                    "action",
                    "approve_quote",
                    "payload",
                    Map.of("seats", 1),
                    "when",
                    "now",
                    "mentions",
                    List.of(bench.tomId)));
        assertEquals(201, actRes.statusCode());
        var actMsg = YamlUtil.parseMap(actRes.body());
        assertEquals("widget_action", actMsg.get("reason"));
        assertEquals(widgetId, actMsg.get("artifact_id"));
        assertEquals("approve_quote", actMsg.get("action"));
        assertEquals("Widget action: approve_quote", actMsg.get("text"));
        org.junit.jupiter.api.Assertions.assertNull(actMsg.get("directed"));

        // Idempotent replay with same client_id -> 200; different body -> 409.
        var actReplay =
            fixture.send(
                "POST",
                "/v1/artifacts/" + widgetId + ":action",
                sam,
                Map.of(
                    "client_id",
                    "act-1",
                    "action",
                    "approve_quote",
                    "payload",
                    Map.of("seats", 1),
                    "when",
                    "now",
                    "mentions",
                    List.of(bench.tomId)));
        assertEquals(200, actReplay.statusCode());
        var actConflict =
            fixture.send(
                "POST",
                "/v1/artifacts/" + widgetId + ":action",
                sam,
                Map.of("client_id", "act-1", "action", "different_action"));
        assertEquals(409, actConflict.statusCode());

        // Non-owner member (tom) clicking widget action on owner-only thread -> directed=false.
        var tomAct =
            fixture.send(
                "POST",
                "/v1/artifacts/" + widgetId + ":action",
                tom,
                Map.of("client_id", "act-tom", "action", "comment_only", "text", "Looks great"));
        assertEquals(201, tomAct.statusCode());
        assertEquals(Boolean.FALSE, YamlUtil.parseMap(tomAct.body()).get("directed"));

        // Action validation errors: non-widget, company-scoped widget without thread, huge payload,
        // bad action/when/mentions.
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + docId + ":action",
                    sam,
                    Map.of("client_id", "a-doc", "action", "go"))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    sam,
                    Map.of(
                        "client_id",
                        "a-big",
                        "action",
                        "go",
                        "payload",
                        Map.of("x", "y".repeat(20_000))))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    sam,
                    Map.of("client_id", "a-empty", "action", "   "))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    sam,
                    Map.of("client_id", "a-when", "action", "go", "when", "later"))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    sam,
                    Map.of("client_id", "a-ment", "action", "go", "mentions", List.of(123)))
                .statusCode());

        // Company-scoped widget with no thread_id refuses :action cleanly (422).
        var directStore =
            new ArtifactStore(
                bench.stores.db(),
                new BlobStore(bench.stores.db()),
                bench.stores.streamLog(),
                bench.stores.clock());
        var companyWidget =
            directStore
                .publish(
                    new ArtifactStore.PublishRequest(
                        "Company Calc",
                        ArtifactKinds.Kind.WIDGET,
                        "text/html",
                        "co.html",
                        ArtifactKinds.Scope.COMPANY,
                        null,
                        null,
                        bench.samId,
                        bench.samId,
                        null,
                        null,
                        Map.of()),
                    new ByteArrayInputStream("<p>co</p>".getBytes(StandardCharsets.UTF_8)))
                .value();
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + companyWidget.id() + ":action",
                    sam,
                    Map.of("client_id", "a-co", "action", "go"))
                .statusCode());

        // Company agent actions: artifact_publish with state_file + artifact_id update +
        // widget_state read + cross-channel confinement.
        var companyStores =
            new CompanyStores(
                bench.stores.channels(),
                bench.stores.threads(),
                bench.stores.messages(),
                bench.stores.tasks(),
                bench.stores.board(),
                bench.stores.inbox(),
                new ai.singlr.sail.store.AskStore(bench.stores.db(), bench.stores.streamLog()),
                bench.stores.clock(),
                null,
                null,
                directStore,
                fakeBackend);
        var chatSessionId =
            bench
                .stores
                .db()
                .queryOne("SELECT id FROM chat_sessions LIMIT 1", r -> r.text(0))
                .orElseThrow();
        var scope =
            new CompanyActionScope(
                threadId, ch, bench.samId, chatSessionId, ApprovalPolicy.ASK_OUTBOUND, 0);
        var companyActions =
            new SailCompanyActions(companyStores, scope).withWorkspaceContainer("acme-try");
        var cliPub =
            companyActions.execute(
                "artifact_publish",
                Map.of(
                    "file_path",
                    "widgets/calc.html",
                    "title",
                    "Agent Calc",
                    "kind",
                    "widget",
                    "state_file",
                    "widgets/init.json"));
        assertEquals(Boolean.TRUE, cliPub.get("ok"));
        var cliArt = mapOf(mapOf(cliPub, "data"), "artifact");
        var cliWidgetId = cliArt.get("id").toString();

        var cliState = companyActions.execute("widget_state", Map.of("artifact_id", cliWidgetId));
        assertEquals(Boolean.TRUE, cliState.get("ok"));
        assertEquals(5, mapOf(mapOf(cliState, "data"), "state").get("seats"));

        // Update widget via artifact_id + reset_state=true.
        var cliUpd =
            companyActions.execute(
                "artifact_publish",
                Map.of(
                    "file_path",
                    "widgets/calc-v2.html",
                    "artifact_id",
                    cliWidgetId,
                    "reset_state",
                    true));
        assertEquals(Boolean.TRUE, cliUpd.get("ok"));
        var afterCliReset =
            companyActions.execute("widget_state", Map.of("artifact_id", cliWidgetId));
        assertEquals(Map.of(), mapOf(mapOf(afterCliReset, "data"), "state"));

        // Validation errors on publish & state & action: non-boolean reset_state, reset_state
        // without artifact_id, conflicting kind on update, initial_state on non-widget,
        // explicit state:null / patch:null, control chars in action name.
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/threads/" + threadId + "/artifacts",
                    sam,
                    Map.of(
                        "workspace_path",
                        "widgets/calc.html",
                        "kind",
                        "widget",
                        "reset_state",
                        "true"))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/threads/" + threadId + "/artifacts",
                    sam,
                    Map.of(
                        "workspace_path",
                        "widgets/calc.html",
                        "kind",
                        "widget",
                        "reset_state",
                        true))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/threads/" + threadId + "/artifacts",
                    sam,
                    Map.of(
                        "workspace_path",
                        "widgets/calc.html",
                        "artifact_id",
                        widgetId,
                        "kind",
                        "doc"))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/threads/" + threadId + "/artifacts",
                    sam,
                    Map.of(
                        "workspace_path",
                        "docs/note.txt",
                        "kind",
                        "doc",
                        "initial_state",
                        Map.of("a", 1)))
                .statusCode());
        assertEquals(
            422,
            fixture
                .sendRaw(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    "application/json",
                    "{\"state\":null,\"patch\":{\"a\":1}}")
                .statusCode());
        assertEquals(
            422,
            fixture
                .sendRaw(
                    "PUT",
                    "/v1/artifacts/" + widgetId + "/state",
                    sam,
                    "application/json",
                    "{\"state\":{\"a\":1},\"patch\":null}")
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "POST",
                    "/v1/artifacts/" + widgetId + ":action",
                    sam,
                    Map.of("client_id", "a-ctrl", "action", "bad\naction", "text", "clean text"))
                .statusCode());

        // Updating a channel-scoped widget with omitted scope MUST still gate on Inbox approval
        // and carry artifact_id/state_file/reset_state in the approval payload (BLOCKER #3 / #8).
        var channelWidget =
            directStore
                .publish(
                    new ArtifactStore.PublishRequest(
                        "Channel Calc",
                        ArtifactKinds.Kind.WIDGET,
                        "text/html",
                        "ch-calc.html",
                        ArtifactKinds.Scope.CHANNEL,
                        ch,
                        threadId,
                        bench.samId,
                        bench.samId,
                        "widgets/calc.html",
                        null,
                        Map.of()),
                    new ByteArrayInputStream("<p>ch</p>".getBytes(StandardCharsets.UTF_8)))
                .value();
        var gatedUpd =
            companyActions.execute(
                "artifact_publish",
                Map.of(
                    "file_path",
                    "widgets/calc-v2.html",
                    "artifact_id",
                    channelWidget.id(),
                    "state_file",
                    "widgets/init.json",
                    "reset_state",
                    true));
        assertEquals(Boolean.FALSE, gatedUpd.get("ok"));
        assertNotNull(companyActions.pendingApproval());
        assertTrue(companyActions.pendingApproval().summary().contains("resetting state"));
        assertEquals(
            channelWidget.id(), companyActions.pendingApproval().args().get("artifact_id"));
        assertEquals(
            "widgets/init.json", companyActions.pendingApproval().args().get("state_file"));
        assertEquals(Boolean.TRUE, companyActions.pendingApproval().args().get("reset_state"));

        // Agent in another thread in the SAME channel cannot overwrite threadId's THREAD widget.
        var siblingThread =
            bench
                .stores
                .threads()
                .createThread(
                    bench.samId,
                    ch,
                    "t-sibling",
                    "Sibling",
                    "hi",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value()
                .id();
        var siblingScope =
            new CompanyActionScope(
                siblingThread, ch, bench.samId, "sess-sib", ApprovalPolicy.ASK_OUTBOUND, 0);
        var siblingDenied =
            new SailCompanyActions(companyStores, siblingScope)
                .withWorkspaceContainer("acme-try")
                .execute(
                    "artifact_publish",
                    Map.of("file_path", "widgets/calc-v2.html", "artifact_id", cliWidgetId));
        assertEquals(Boolean.FALSE, siblingDenied.get("ok"));

        // Invalid JSON array state_file rejected cleanly.
        files.put("widgets/array.json", "[1,2,3]".getBytes(StandardCharsets.UTF_8));
        var badStateFile =
            companyActions.execute(
                "artifact_publish",
                Map.of(
                    "file_path",
                    "widgets/calc.html",
                    "kind",
                    "widget",
                    "state_file",
                    "widgets/array.json"));
        assertEquals(Boolean.FALSE, badStateFile.get("ok"));

        // Cross-channel confinement: agent scoped to another channel cannot read cliWidgetId.
        var otherCh =
            bench.stores.channels().createChannel(bench.samId, "c-other", "other").value().id();
        var otherThread =
            bench
                .stores
                .threads()
                .createThread(
                    bench.samId,
                    otherCh,
                    "t-other",
                    "Other",
                    "hi",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value()
                .id();
        var otherScope =
            new CompanyActionScope(
                otherThread, otherCh, bench.samId, "sess-2", ApprovalPolicy.ASK_OUTBOUND, 0);
        var confined =
            new SailCompanyActions(companyStores, otherScope)
                .withWorkspaceContainer("acme-try")
                .execute("widget_state", Map.of("artifact_id", cliWidgetId));
        assertEquals(Boolean.FALSE, confined.get("ok"));

        // Verify picocli CompanyCommand parses new widget flags & subcommand cleanly.
        var parsedPub =
            new CommandLine(new CompanyCommand())
                .parseArgs(
                    "artifact",
                    "publish",
                    "widgets/calc.html",
                    "--kind",
                    "widget",
                    "--artifact-id",
                    cliWidgetId,
                    "--state-file",
                    "widgets/init.json",
                    "--reset-state");
        assertNotNull(parsedPub.subcommand());
        var parsedState =
            new CommandLine(new CompanyCommand()).parseArgs("widget", "state", cliWidgetId);
        assertNotNull(parsedState.subcommand());
      }
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> mapOf(Map<String, Object> map, String key) {
    return (Map<String, Object>) map.get(key);
  }

  private static final class InMemoryDocumentBackend implements DocumentBackend {
    private final Map<String, byte[]> files;

    private InMemoryDocumentBackend(Map<String, byte[]> files) {
      this.files = files;
    }

    @Override
    public List<ListeningPort> listListeningPorts(String container) {
      return List.of();
    }

    @Override
    public List<WorkspaceFile> listWorkspaceFiles(String container, int maxDepth, int maxFiles) {
      return List.of();
    }

    @Override
    public FileRead readCurrentFile(String container, String relativePath, int maxBytes) {
      var data = files.get(relativePath);
      if (data == null) {
        return new FileRead.Missing();
      }
      if (data.length > maxBytes) {
        return new FileRead.TooLarge(data.length);
      }
      return new FileRead.Present(data);
    }

    @Override
    public FileStream openCurrentFile(String container, String relativePath, long maxBytes) {
      var data = files.get(relativePath);
      if (data == null) {
        return new FileStream.Missing();
      }
      if ("widgets/grew-during-read.html".equals(relativePath)) {
        return new FileStream.Present(new ByteArrayInputStream(data), 100L);
      }
      if (data.length > maxBytes) {
        return new FileStream.TooLarge(data.length);
      }
      return new FileStream.Present(new ByteArrayInputStream(data), data.length);
    }

    @Override
    public FileRead readGitHeadFile(String container, String relativePath, int maxBytes) {
      return new FileRead.Missing();
    }

    @Override
    public FileRead readSnapshotFile(
        String container, String snapshot, String relativePath, int maxBytes) {
      return new FileRead.Missing();
    }

    @Override
    public java.util.Optional<String> gitHead(String container) {
      return java.util.Optional.empty();
    }
  }

  private static final class WidgetHttp implements AutoCloseable {
    private final SailApiServer server;
    private final HttpClient client;
    private final ai.singlr.sail.store.TokenStore tokens;
    private final ThreadBench bench;

    private WidgetHttp(ThreadBench bench, SailApiServer.Messaging messaging) throws Exception {
      this.bench = bench;
      this.tokens = new ai.singlr.sail.store.TokenStore(bench.chat.db);
      this.server =
          new SailApiServer(
              "127.0.0.1",
              0,
              new TestOperations(),
              TestAuth.sessions(bench.chat.db, "ada"),
              null,
              null,
              new RateLimitGate(),
              SailApiServer.PrivateNetwork.NONE,
              java.util.Optional.of(messaging));
      this.server.start();
      this.client = HttpClient.newHttpClient();
    }

    int port() {
      return server.port();
    }

    String tokenFor(String handle) {
      return switch (handle) {
        case "sam" -> tokens.create("tok-sam", "member", bench.samId, null).token();
        case "tom" -> tokens.create("tok-tom", "member", bench.tomId, null).token();
        case "ada" -> tokens.create("tok-ada", "admin", bench.adaId, null).token();
        default -> throw new IllegalArgumentException("Unknown handle: " + handle);
      };
    }

    String tokenForWithRole(String handle, ai.singlr.sail.identity.Role role) {
      var fdeId =
          switch (handle) {
            case "sam" -> bench.samId;
            case "tom" -> bench.tomId;
            case "ada" -> bench.adaId;
            default -> throw new IllegalArgumentException("Unknown handle: " + handle);
          };
      var roleName = role.name().toLowerCase(java.util.Locale.ROOT);
      return tokens.create("tok-" + handle + "-" + roleName, roleName, fdeId, null).token();
    }

    HttpResponse<String> send(String method, String path, String token, Map<String, Object> body)
        throws Exception {
      var json = body == null ? null : YamlUtil.dumpJson(body);
      return sendRaw(method, path, token, json == null ? null : "application/json", json);
    }

    HttpResponse<String> sendRaw(
        String method, String path, String token, String contentType, String rawBody)
        throws Exception {
      var publisher =
          rawBody == null
              ? HttpRequest.BodyPublishers.noBody()
              : HttpRequest.BodyPublishers.ofString(rawBody);
      var builder =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
              .method(method, publisher);
      if (token != null) {
        builder.header("Authorization", "Bearer " + token);
      }
      if (contentType != null) {
        builder.header("Content-Type", contentType);
      }
      return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
    }

    MessagingServerFixture.SseStream openStream(String path, String token) throws Exception {
      var builder =
          HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path)).GET();
      if (token != null) {
        builder.header("Authorization", "Bearer " + token);
      }
      var response = client.send(builder.build(), HttpResponse.BodyHandlers.ofInputStream());
      return MessagingServerFixture.SseStream.of(response);
    }

    @Override
    public void close() {
      client.close();
      server.close();
    }
  }
}
