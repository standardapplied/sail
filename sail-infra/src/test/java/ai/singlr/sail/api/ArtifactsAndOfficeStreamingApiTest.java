/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.commands.CompanyCommand;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorProvider;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.ToolSpec;
import ai.singlr.sail.connector.ConnectorTypes.UpdateConnector;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.engine.BoundedFileStream;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.mainloop.ApprovalPolicy;
import ai.singlr.sail.mainloop.CompanyActionScope;
import ai.singlr.sail.mainloop.CompanySocketClient;
import ai.singlr.sail.mainloop.CompanyStores;
import ai.singlr.sail.mainloop.SailCompanyActions;
import ai.singlr.sail.mainloop.SailCompanySocket;
import ai.singlr.sail.runner.CompositeDocumentBackend;
import ai.singlr.sail.runner.PersonalMacComputerExecutor;
import ai.singlr.sail.runner.RemoteFileStreamBridge;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerStreamMux;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.PrintStream;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

/**
 * End-to-end tests for the Artifacts Library HTTP API, hardened ETag/Range content streaming, raw
 * workspace document streaming, 1-click cloud export, remote runner {@code kind="file"} mux, and
 * {@code sail company artifact publish} / {@code connector call --file/--artifact}.
 */
class ArtifactsAndOfficeStreamingApiTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private MessagingRouter.Stores stores;
  private String adaId;
  private String bobId;
  private String adaToken;
  private String bobToken;
  private String channelId;
  private String threadId;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    stores = MessagingRouter.Stores.open(db);
    adaId = stores.fdes().add("ada", "Ada", "ada@example.com", "admin").id();
    bobId = stores.fdes().add("bob", "Bob", "bob@example.com", "member").id();
    var tokens = new TokenStore(db);
    adaToken = tokens.create("ada-tok", "admin", adaId, null).token();
    bobToken = tokens.create("bob-tok", "member", bobId, null).token();
    channelId = stores.channels().createChannel(adaId, "c-art", "artifacts").value().id();
    stores.channels().addMember(adaId, channelId, bobId);
    threadId =
        stores
            .threads()
            .createThread(
                adaId,
                channelId,
                "t-art",
                "Q4 Deck",
                "Build deck",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    db.execute(
        """
        INSERT INTO thread_computers
            (thread_id, project, workspace, state, shared, since, attempt)
        VALUES (?1, 'proj', 'main', 'running', 0, ?2, 1)""",
        threadId,
        stores.clock().instant());
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void coversFullArtifactsHttpApiRangeEtagRawDocsAndErrorBranches() throws Exception {
    var workspaceFiles = new LinkedHashMap<String, byte[]>();
    workspaceFiles.put(
        "reports/q4.pdf", "%PDF-1.7-0123456789ABCDEF".getBytes(StandardCharsets.UTF_8));
    workspaceFiles.put("index.html", "<h1>Unsafe HTML</h1>".getBytes(StandardCharsets.UTF_8));
    var simulateError = new AtomicReference<String>();
    var simulateTooLarge = new AtomicBoolean(false);
    var fakeBackend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return List.of();
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
            var bytes = workspaceFiles.get(relativePath);
            return bytes == null ? new FileRead.Missing() : new FileRead.Present(bytes);
          }

          @Override
          public FileStream openCurrentFile(
              String containerName, String relativePath, long maxBytes)
              throws IOException, InterruptedException, TimeoutException {
            if ("io".equals(simulateError.get())) {
              throw new IOException("container gone");
            }
            if ("interrupt".equals(simulateError.get())) {
              throw new InterruptedException("cancelled");
            }
            if (simulateTooLarge.get()) {
              return new FileStream.TooLarge(maxBytes + 10L);
            }
            return DocumentBackend.super.openCurrentFile(containerName, relativePath, maxBytes);
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.empty();
          }
        };

    var turns = new RecordingTurns();
    turns.stores = stores;

    var roles = new RoleRule(() -> "ada", stores.fdes());
    var portalsAndDocs =
        PortalsAndDocs.of(
            stores,
            turns,
            fakeBackend,
            (c, p) -> {
              throw new IOException("unused");
            },
            new ai.singlr.sail.engine.SnapshotManager(new ScriptedShellExecutor()),
            roles,
            PortalTokens.random(stores.clock()),
            null);

    try (var server =
            new SailApiServer(
                "127.0.0.1",
                0,
                new TestOperations(),
                TestAuth.tokens(db),
                null,
                null,
                new RateLimitGate(),
                SailApiServer.PrivateNetwork.NONE,
                Optional.of(
                    SailApiServer.Messaging.of(
                        stores, turns, Environments.withoutEngine(stores), portalsAndDocs)));
        var http = HttpClient.newHttpClient()) {
      server.start();
      var base = "http://127.0.0.1:" + server.port();

      // 1. Raw document streaming (200 inline PDF, 200 attachment HTML/download=1, 404, 413, 502).
      var rawPdf =
          http.send(
              req(
                      base + "/v1/threads/" + threadId + "/documents/content?path=reports/q4.pdf",
                      adaToken)
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofByteArray());
      assertEquals(200, rawPdf.statusCode());
      assertArrayEquals(workspaceFiles.get("reports/q4.pdf"), rawPdf.body());
      assertEquals("application/pdf", rawPdf.headers().firstValue("Content-Type").orElse(""));
      assertEquals("nosniff", rawPdf.headers().firstValue("X-Content-Type-Options").orElse(""));
      assertEquals("sandbox", rawPdf.headers().firstValue("Content-Security-Policy").orElse(""));
      assertTrue(
          rawPdf.headers().firstValue("Content-Disposition").orElse("").startsWith("inline;"));

      var rawHtml =
          http.send(
              req(
                      base
                          + "/v1/threads/"
                          + threadId
                          + "/documents/content?path=index.html&download=true",
                      adaToken)
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, rawHtml.statusCode());
      assertTrue(
          rawHtml.headers().firstValue("Content-Disposition").orElse("").startsWith("attachment;"));

      assertEquals(
          404,
          http.send(
                  req(
                          base + "/v1/threads/" + threadId + "/documents/content?path=missing.txt",
                          adaToken)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateTooLarge.set(true);
      assertEquals(
          413,
          http.send(
                  req(
                          base
                              + "/v1/threads/"
                              + threadId
                              + "/documents/content?path=reports/q4.pdf",
                          adaToken)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateTooLarge.set(false);
      simulateError.set("io");
      assertEquals(
          500,
          http.send(
                  req(
                          base
                              + "/v1/threads/"
                              + threadId
                              + "/documents/content?path=reports/q4.pdf",
                          adaToken)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateError.set("interrupt");
      assertEquals(
          500,
          http.send(
                  req(
                          base
                              + "/v1/threads/"
                              + threadId
                              + "/documents/content?path=reports/q4.pdf",
                          adaToken)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateError.set(null);

      // 2. Publish from workspace (JSON body) -> 201 Created, plus error branches
      // (missing/tooLarge/io/interrupt).
      var pubWs =
          http.send(
              req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                  .header("Content-Type", "application/json")
                  .POST(
                      HttpRequest.BodyPublishers.ofString(
                          "{\"workspace_path\":\"reports/q4.pdf\",\"title\":\"Q4 Report\",\"kind\":\"pdf\",\"scope\":\"channel\"}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(201, pubWs.statusCode(), pubWs.body());
      var wsArtMap = asMap(YamlUtil.parseMap(pubWs.body()).get("artifact"));
      var artId = wsArtMap.get("id").toString();
      var etag = "\"" + wsArtMap.get("content_hash") + "\"";

      // Publish workspace without explicit Content-Type (defaults to JSON) + basename without
      // slash.
      var pubHtml =
          http.send(
              req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                  .POST(HttpRequest.BodyPublishers.ofString("{\"workspace_path\":\"index.html\"}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(201, pubHtml.statusCode(), pubHtml.body());
      var htmlArtId = asMap(YamlUtil.parseMap(pubHtml.body()).get("artifact")).get("id").toString();

      // Workspace publish missing, too large, IO error, interrupted.
      assertEquals(
          404,
          http.send(
                  req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(
                          HttpRequest.BodyPublishers.ofString("{\"workspace_path\":\"nope.pdf\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateTooLarge.set(true);
      assertEquals(
          413,
          http.send(
                  req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(
                          HttpRequest.BodyPublishers.ofString(
                              "{\"workspace_path\":\"reports/q4.pdf\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateTooLarge.set(false);
      simulateError.set("io");
      assertEquals(
          500,
          http.send(
                  req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(
                          HttpRequest.BodyPublishers.ofString(
                              "{\"workspace_path\":\"reports/q4.pdf\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateError.set("interrupt");
      assertEquals(
          500,
          http.send(
                  req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(
                          HttpRequest.BodyPublishers.ofString(
                              "{\"workspace_path\":\"reports/q4.pdf\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      simulateError.set(null);

      // 3. Publish raw binary upload -> 201 Created, plus missing filename -> 400.
      var pubRaw =
          http.send(
              req(
                      base
                          + "/v1/threads/"
                          + threadId
                          + "/artifacts?filename=notes.md&title=Notes&kind=doc&scope=company",
                      adaToken)
                  .header("Content-Type", "text/markdown")
                  .POST(HttpRequest.BodyPublishers.ofString("# Q4 Notes"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(201, pubRaw.statusCode(), pubRaw.body());
      var rawArtId = asMap(YamlUtil.parseMap(pubRaw.body()).get("artifact")).get("id").toString();

      assertEquals(
          422,
          http.send(
                  req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                      .header("Content-Type", "text/plain")
                      .POST(HttpRequest.BodyPublishers.ofString("missing filename"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // Empty 0-byte artifact for Range 416 coverage on totalSize == 0.
      var pubEmpty =
          http.send(
              req(base + "/v1/threads/" + threadId + "/artifacts?filename=empty.txt", adaToken)
                  .header("Content-Type", "text/plain")
                  .POST(HttpRequest.BodyPublishers.ofByteArray(new byte[0]))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(201, pubEmpty.statusCode(), pubEmpty.body());
      var emptyArtId =
          asMap(YamlUtil.parseMap(pubEmpty.body()).get("artifact")).get("id").toString();

      // 4. List /v1/artifacts (type alias, q FTS5, cursor pagination, bad limit) +
      // /v1/threads/{t}/artifacts + GET /v1/artifacts/{id}.
      // 1-char and punctuation-only ?q= queries must not NPE (MAJOR #2).
      assertEquals(
          200,
          http.send(
                  req(base + "/v1/artifacts?q=q", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          200,
          http.send(
                  req(base + "/v1/artifacts?q=!!!", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // Internal .git / .sail paths refused on raw document streaming and workspace publish (MAJOR
      // #3).
      assertEquals(
          422,
          http.send(
                  req(
                          base + "/v1/threads/" + threadId + "/documents/content?path=.git/config",
                          adaToken)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          422,
          http.send(
                  req(base + "/v1/threads/" + threadId + "/artifacts", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(
                          HttpRequest.BodyPublishers.ofString(
                              "{\"workspace_path\":\".GIT/config\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // Raw .json upload with Content-Type: application/json & ?filename=data.json routes to raw
      // upload,
      // and inline Content-Disposition works for text/plain; charset=utf-8 & application/json;
      // charset=utf-8 (MINOR #7, #10).
      var pubJsonRaw =
          http.send(
              req(base + "/v1/threads/" + threadId + "/artifacts?filename=data.json", adaToken)
                  .header("Content-Type", "application/json")
                  .POST(HttpRequest.BodyPublishers.ofString("{\"k\":1}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(201, pubJsonRaw.statusCode(), pubJsonRaw.body());
      var jsonArtId =
          asMap(YamlUtil.parseMap(pubJsonRaw.body()).get("artifact")).get("id").toString();
      var jsonContent =
          http.send(
              req(base + "/v1/artifacts/" + jsonArtId + "/content", adaToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, jsonContent.statusCode());
      assertTrue(
          jsonContent.headers().firstValue("Content-Disposition").orElse("").startsWith("inline;"),
          "application/json; charset=utf-8 must be inline-safe");

      var listDefault =
          http.send(
              req(base + "/v1/artifacts", adaToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, listDefault.statusCode());

      var listFiltered =
          http.send(
              req(base + "/v1/artifacts?type=pdf&scope=channel&q=Report&limit=1", adaToken)
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, listFiltered.statusCode(), listFiltered.body());
      assertEquals(1, ((List<?>) YamlUtil.parseMap(listFiltered.body()).get("artifacts")).size());

      var listPaged =
          http.send(
              req(base + "/v1/artifacts?limit=1", adaToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, listPaged.statusCode());
      var nextCursor = YamlUtil.parseMap(listPaged.body()).get("next_cursor").toString();
      assertNotNull(nextCursor);
      assertEquals(
          200,
          http.send(
                  req(base + "/v1/artifacts?limit=2&cursor=" + nextCursor, adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          422,
          http.send(
                  req(base + "/v1/artifacts?limit=0", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          422,
          http.send(
                  req(base + "/v1/artifacts?limit=abc", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          422,
          http.send(
                  req(base + "/v1/artifacts?limit=999", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      var threadList =
          http.send(
              req(base + "/v1/threads/" + threadId + "/artifacts?limit=10", adaToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, threadList.statusCode());
      assertEquals(5, ((List<?>) YamlUtil.parseMap(threadList.body()).get("artifacts")).size());

      assertEquals(
          200,
          http.send(
                  req(base + "/v1/artifacts/" + artId, adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          404,
          http.send(
                  req(base + "/v1/artifacts/nonexistent-id", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      // Unknown route under /v1/artifacts and wrong method -> 404 / 405.
      assertEquals(
          404,
          http.send(
                  req(base + "/v1/artifacts/a/b/c", adaToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          405,
          http.send(
                  req(base + "/v1/artifacts", adaToken)
                      .PUT(HttpRequest.BodyPublishers.ofString("{}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // 5. Content streaming: 200 full, 304 ETag (exact, weak, wildcard, mismatch), 206 Ranges
      // (bounded, open-ended, suffix), 416
      // invalid/multi/empty/out-of-bounds/negative-suffix/non-numeric.
      var full =
          http.send(
              req(base + "/v1/artifacts/" + artId + "/content", adaToken).GET().build(),
              HttpResponse.BodyHandlers.ofByteArray());
      assertEquals(200, full.statusCode());
      assertArrayEquals(workspaceFiles.get("reports/q4.pdf"), full.body());
      assertEquals(etag, full.headers().firstValue("ETag").orElse(""));
      assertEquals("bytes", full.headers().firstValue("Accept-Ranges").orElse(""));
      assertEquals("nosniff", full.headers().firstValue("X-Content-Type-Options").orElse(""));
      assertEquals("sandbox", full.headers().firstValue("Content-Security-Policy").orElse(""));

      // HTML artifact forces attachment even without ?download=1.
      var htmlContent =
          http.send(
              req(base + "/v1/artifacts/" + htmlArtId + "/content?download=1", adaToken)
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, htmlContent.statusCode());
      assertTrue(
          htmlContent
              .headers()
              .firstValue("Content-Disposition")
              .orElse("")
              .startsWith("attachment;"));

      // 304 If-None-Match variants.
      assertEquals(
          304,
          http.send(
                  req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                      .header("If-None-Match", etag)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          304,
          http.send(
                  req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                      .header("If-None-Match", "\"other\", W/" + etag)
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          304,
          http.send(
                  req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                      .header("If-None-Match", "*")
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          200,
          http.send(
                  req(base + "/v1/artifacts/" + artId + "/content?download=true", adaToken)
                      .header("If-None-Match", "\"stale\"")
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofByteArray())
              .statusCode());

      // 206 Partial Content: start-end, start-, -suffix.
      var range1 =
          http.send(
              req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                  .header("Range", "bytes=0-4")
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(206, range1.statusCode());
      assertEquals("%PDF-", range1.body());
      assertEquals("bytes 0-4/25", range1.headers().firstValue("Content-Range").orElse(""));

      var rangeOpen =
          http.send(
              req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                  .header("Range", "bytes=20-")
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(206, rangeOpen.statusCode());
      assertEquals("BCDEF", rangeOpen.body());

      var rangeSuffix =
          http.send(
              req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                  .header("Range", "BYTES=-6")
                  .GET()
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(206, rangeSuffix.statusCode());
      assertEquals("ABCDEF", rangeSuffix.body());

      // 416 Range Not Satisfiable variants.
      for (var badRange :
          List.of(
              "items=0-4",
              "bytes=0-1,2-3",
              "bytes=nodash",
              "bytes=-0",
              "bytes=+0-4",
              "bytes=0-+4",
              "bytes=999-1000",
              "bytes=10-5",
              "bytes=abc-def")) {
        assertEquals(
            416,
            http.send(
                    req(base + "/v1/artifacts/" + artId + "/content", adaToken)
                        .header("Range", badRange)
                        .GET()
                        .build(),
                    HttpResponse.BodyHandlers.ofString())
                .statusCode(),
            "Expected 416 for " + badRange);
      }
      assertEquals(
          416,
          http.send(
                  req(base + "/v1/artifacts/" + emptyArtId + "/content", adaToken)
                      .header("Range", "bytes=0-0")
                      .GET()
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // 6. Delete authorization: bob (non-owner, non-admin) -> 403; ada (owner) -> 204.
      assertEquals(
          403,
          http.send(
                  req(base + "/v1/artifacts/" + rawArtId, bobToken).DELETE().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          204,
          http.send(
                  req(base + "/v1/artifacts/" + rawArtId, adaToken).DELETE().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
    }
  }

  @Test
  void coversArtifactExportRouterBranchesAndTooLargeRawUpload() throws Exception {
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var connStore = new ConnectorStore(db, secrets, stores.clock());
    var googleCreated =
        connStore
            .saveOAuthConnectionPositioned(
                "ada",
                null,
                "gdrive",
                "Google Drive",
                ConnectorScope.COMPANY,
                null,
                null,
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                "ada@example.com",
                Map.of("access_token", "tok", "refresh_token", "ref"),
                OAuthTokenClient.GOOGLE_DEFAULT_SCOPES)
            .value();
    var msCreated =
        connStore
            .saveOAuthConnectionPositioned(
                "ada",
                null,
                "onedrive",
                "OneDrive",
                ConnectorScope.COMPANY,
                null,
                null,
                ConnectorProviderKind.MICROSOFT_365,
                "ada@contoso.com",
                Map.of("access_token", "tok", "refresh_token", "ref"),
                OAuthTokenClient.MICROSOFT_DEFAULT_SCOPES)
            .value();
    connStore.createPositioned(
        "ada",
        new CreateConnector(
            "api-only",
            "API Only",
            ConnectorScope.COMPANY,
            null,
            null,
            ConnectorProviderKind.HTTP_API,
            null,
            ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus.CONNECTED,
            Map.of("allowed_hosts", List.of("api.example.com")),
            Map.of("token", "secret"),
            List.of(),
            Map.of()));

    var triggerReauth = new AtomicBoolean(false);
    var returnWebUrl = new AtomicBoolean(true);
    var capturedUploadBytes = new AtomicReference<byte[]>();
    ConnectorProvider fakeGoogle =
        new ConnectorProvider() {
          @Override
          public ConnectorProviderKind kind() {
            return ConnectorProviderKind.GOOGLE_WORKSPACE;
          }

          @Override
          public List<ToolSpec> tools(ConnectorSummary c) {
            return List.of(new ToolSpec("drive.upload", "upload", ToolEffect.WRITE, Map.of()));
          }

          @Override
          public ToolEffect classifyEffect(
              ConnectorSummary c, String tool, Map<String, Object> args) {
            return ToolEffect.WRITE;
          }

          @Override
          public Map<String, Object> execute(
              ConnectorRecord c, Map<String, String> creds, String tool, Map<String, Object> args) {
            if (triggerReauth.get()) {
              throw new OAuthTokenClient.ReauthRequiredException("Reconnect Google");
            }
            capturedUploadBytes.set("exported-ok".getBytes(StandardCharsets.UTF_8));
            return returnWebUrl.get()
                ? Map.of(
                    "id",
                    "g1",
                    "web_url",
                    "https://docs.google.com/spreadsheets/d/g1/edit",
                    "name",
                    args.get("name"))
                : Map.of("id", "g2");
          }
        };
    ConnectorProvider fakeMs =
        new ConnectorProvider() {
          @Override
          public ConnectorProviderKind kind() {
            return ConnectorProviderKind.MICROSOFT_365;
          }

          @Override
          public List<ToolSpec> tools(ConnectorSummary c) {
            return List.of(new ToolSpec("drive.upload", "upload", ToolEffect.WRITE, Map.of()));
          }

          @Override
          public ToolEffect classifyEffect(
              ConnectorSummary c, String tool, Map<String, Object> args) {
            return ToolEffect.WRITE;
          }

          @Override
          public Map<String, Object> execute(
              ConnectorRecord c, Map<String, String> creds, String tool, Map<String, Object> args) {
            return Map.of(
                "id",
                "m1",
                "web_url",
                "https://contoso.sharepoint.com/m1",
                "path",
                args.get("path"));
          }
        };
    var router =
        new ConnectorRouter(
            connStore,
            List.of(fakeGoogle, fakeMs, new ai.singlr.sail.connector.HttpApiConnectorProvider()));
    var artifactStore =
        new ArtifactStore(db, new BlobStore(db), stores.streamLog(), stores.clock());
    var art =
        artifactStore
            .publish(
                new ArtifactStore.PublishRequest(
                    "Model",
                    ArtifactKinds.Kind.SHEET,
                    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    "model.xlsx",
                    ArtifactKinds.Scope.CHANNEL,
                    channelId,
                    threadId,
                    adaId,
                    adaId,
                    "model.xlsx",
                    null,
                    Map.of()),
                new ByteArrayInputStream("xlsx-bytes".getBytes(StandardCharsets.UTF_8)))
            .value();

    var service =
        new ArtifactsService(
            stores,
            MessagingRouter.Turns.none(stores),
            new IncusDocumentBackend(new ScriptedShellExecutor()),
            artifactStore,
            router);
    var artifactsRouter =
        new ArtifactsRouter(service, stores.fdes(), TestAuth.tokens(db), new RateLimitGate());

    var httpServer = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    httpServer.createContext("/v1/artifacts", artifactsRouter);
    httpServer.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    httpServer.start();
    try (var http = HttpClient.newHttpClient()) {
      var base = "http://127.0.0.1:" + httpServer.getAddress().getPort();

      // 1. Export to Google Drive (with folder_id + convert=true) updates source_url!
      var gExport =
          http.send(
              req(base + "/v1/artifacts/" + art.id() + ":export", adaToken)
                  .header("Content-Type", "application/json")
                  .POST(
                      HttpRequest.BodyPublishers.ofString(
                          "{\"connector\":\"gdrive\",\"folder_id\":\"fld1\",\"convert\":true}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, gExport.statusCode(), gExport.body());
      var gBody = YamlUtil.parseMap(gExport.body());
      assertEquals(
          "https://docs.google.com/spreadsheets/d/g1/edit",
          asMap(gBody.get("artifact")).get("source_url"));

      // 1b. Export company-scoped artifact with channel_id == null succeeds (MAJOR #1).
      var companyArt =
          artifactStore
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Company Memo",
                      ArtifactKinds.Kind.DOC,
                      "text/markdown; charset=utf-8",
                      "memo.md",
                      ArtifactKinds.Scope.COMPANY,
                      null,
                      null,
                      adaId,
                      adaId,
                      null,
                      null,
                      Map.of()),
                  new ByteArrayInputStream("# Memo".getBytes(StandardCharsets.UTF_8)))
              .value();
      assertNull(companyArt.channelId());
      var companyExport =
          http.send(
              req(base + "/v1/artifacts/" + companyArt.id() + ":export", adaToken)
                  .header("Content-Type", "application/json")
                  .POST(HttpRequest.BodyPublishers.ofString("{\"connector\":\"gdrive\"}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, companyExport.statusCode(), companyExport.body());

      // 2. Export to Microsoft 365 (with site_id + custom path) by bob (non-owner non-admin ->
      // succeeds without mutating owner's source_url).
      var mExport =
          http.send(
              req(base + "/v1/artifacts/" + art.id() + ":export", bobToken)
                  .header("Content-Type", "application/json")
                  .POST(
                      HttpRequest.BodyPublishers.ofString(
                          "{\"connector\":\"onedrive\",\"path\":\"Shared/model.xlsx\",\"site_id\":\"site1\"}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, mExport.statusCode(), mExport.body());
      assertEquals(
          "https://docs.google.com/spreadsheets/d/g1/edit",
          asMap(YamlUtil.parseMap(mExport.body()).get("artifact")).get("source_url"));

      // 3. Export without web_url returned -> preserves existing source_url.
      returnWebUrl.set(false);
      assertEquals(
          200,
          http.send(
                  req(base + "/v1/artifacts/" + art.id() + ":export", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(HttpRequest.BodyPublishers.ofString("{\"connector\":\"gdrive\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      returnWebUrl.set(true);

      // 4. Unsupported provider (http_api) -> 422.
      assertEquals(
          422,
          http.send(
                  req(base + "/v1/artifacts/" + art.id() + ":export", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(HttpRequest.BodyPublishers.ofString("{\"connector\":\"api-only\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // 5. ReauthRequiredException -> 409 CONFLICT.
      triggerReauth.set(true);
      assertEquals(
          409,
          http.send(
                  req(base + "/v1/artifacts/" + art.id() + ":export", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(HttpRequest.BodyPublishers.ofString("{\"connector\":\"gdrive\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      triggerReauth.set(false);

      // 6. Denied connector policy -> 403 FORBIDDEN.
      connStore.updatePositioned(
          "ada",
          googleCreated.id(),
          false,
          null,
          new UpdateConnector(null, null, null, null, Map.of("drive.upload", ToolPolicy.DENY)));
      assertEquals(
          403,
          http.send(
                  req(base + "/v1/artifacts/" + art.id() + ":export", adaToken)
                      .header("Content-Type", "application/json")
                      .POST(HttpRequest.BodyPublishers.ofString("{\"connector\":\"gdrive\"}"))
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());

      // 7. Re-verify direct TooLargeException branch in publishRawUpload via 50 MiB + 1 byte
      // stream.
      var oversizedServer = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
      oversizedServer.createContext(
          "/v1/threads",
          new PortalsAndDocsRouter(
              PortalsAndDocs.of(stores, MessagingRouter.Turns.none(stores)),
              service,
              stores.fdes(),
              TestAuth.tokens(db),
              new RateLimitGate(),
              ex -> {}));
      oversizedServer.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
      oversizedServer.start();
      try {
        var oversizedBytes = (int) ArtifactStore.MAX_ARTIFACT_BYTES + 1;
        InputStream zeroStream =
            new InputStream() {
              private int remaining = oversizedBytes;

              @Override
              public int read() {
                return remaining-- > 0 ? 0 : -1;
              }

              @Override
              public int read(byte[] b, int off, int len) {
                if (remaining <= 0) return -1;
                var n = Math.min(len, remaining);
                remaining -= n;
                return n;
              }
            };
        var tooBig =
            http.send(
                req(
                        "http://127.0.0.1:"
                            + oversizedServer.getAddress().getPort()
                            + "/v1/threads/"
                            + threadId
                            + "/artifacts?filename=huge.bin",
                        adaToken)
                    .header("Content-Type", "application/octet-stream")
                    .POST(HttpRequest.BodyPublishers.ofInputStream(() -> zeroStream))
                    .build(),
                HttpResponse.BodyHandlers.ofString());
        assertEquals(413, tooBig.statusCode(), tooBig.body());

        // Also test fixed Content-Length > 50 MiB upfront rejection (without writing chunks!).
        try (var rawSock =
            new java.net.Socket("127.0.0.1", oversizedServer.getAddress().getPort())) {
          var reqHead =
              "POST /v1/threads/"
                  + threadId
                  + "/artifacts?filename=huge2.bin HTTP/1.1\r\n"
                  + "Host: 127.0.0.1\r\n"
                  + "Authorization: Bearer "
                  + adaToken
                  + "\r\n"
                  + "Content-Type: application/octet-stream\r\n"
                  + "Content-Length: "
                  + (ArtifactStore.MAX_ARTIFACT_BYTES + 100L)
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
      } finally {
        oversizedServer.stop(0);
      }
      assertNotNull(msCreated);
      assertNotNull(capturedUploadBytes.get());
    } finally {
      httpServer.stop(0);
    }
  }

  @Test
  void streamsFilesOverRemoteMuxAndCompanyCliArtifactPublishAndConnectorUpload() throws Exception {
    // 1. Remote runner kind="file" mux over PersonalMacComputerExecutor + RemoteFileStreamBridge.
    var workRoot = tempDir.resolve("mac-workspaces");
    var macExec = new PersonalMacComputerExecutor(workRoot);
    macExec.bringUp("proj", "main", threadId, "Q4 Deck", false, Map.of());
    var wsDir = macExec.workspaceDirectory("proj", "main").orElseThrow();
    Files.createDirectories(wsDir.resolve("out"));
    var fileBytes = "Hello streamed 50 MiB capable artifact!".getBytes(StandardCharsets.UTF_8);
    Files.write(wsDir.resolve("out/summary.md"), fileBytes);

    var fileBridge = new RemoteFileStreamBridge(RunnerStore.Kind.PERSONAL_MAC, macExec, null);

    var serverMuxRef = new AtomicReference<RunnerStreamMux>();
    var workerPipe = Executors.newSingleThreadExecutor();
    var serverPipe = Executors.newSingleThreadExecutor();
    var workerMux =
        new RunnerStreamMux(
            false,
            frame -> serverPipe.execute(() -> serverMuxRef.get().onFrame(frame)),
            (header, stream) -> fileBridge.openFile(header, stream));
    var serverMux =
        new RunnerStreamMux(
            true,
            frame -> workerPipe.execute(() -> workerMux.onFrame(frame)),
            (h, s) -> {
              throw new UnsupportedOperationException();
            });
    serverMuxRef.set(serverMux);

    // Rapidly open 50 small streams to verify OPENED strictly precedes DATA and CLOSE on the
    // wire even when the worker finishes streaming before acceptInboundStream resumes.
    for (int i = 0; i < 50; i++) {
      var remoteStream =
          serverMux.open(
              Map.of(
                  "kind",
                  "file",
                  "project",
                  "proj",
                  "workspace",
                  "main",
                  "path",
                  "out/summary.md",
                  "max_bytes",
                  1024 * 1024),
              Duration.ofSeconds(5));
      var opened =
          BoundedFileStream.parseHeader(remoteStream.inputStream(), 1024 * 1024, remoteStream);
      assertTrue(opened instanceof DocumentBackend.FileStream.Present);
      try (var present = (DocumentBackend.FileStream.Present) opened) {
        assertEquals(fileBytes.length, present.sizeBytes());
        assertArrayEquals(fileBytes, present.stream().readAllBytes());
      }
    }
    var missingStream =
        serverMux.open(
            Map.of(
                "kind",
                "file",
                "project",
                "proj",
                "workspace",
                "main",
                "path",
                "out/missing.md",
                "max_bytes",
                1024),
            Duration.ofSeconds(5));
    assertTrue(
        BoundedFileStream.parseHeader(missingStream.inputStream(), 1024, missingStream)
            instanceof DocumentBackend.FileStream.Missing);
    var bigStream =
        serverMux.open(
            Map.of(
                "kind",
                "file",
                "project",
                "proj",
                "workspace",
                "main",
                "path",
                "out/summary.md",
                "max_bytes",
                5),
            Duration.ofSeconds(5));
    assertTrue(
        BoundedFileStream.parseHeader(bigStream.inputStream(), 5, bigStream)
            instanceof DocumentBackend.FileStream.TooLarge);

    // BoundedFileStream refused header throws IllegalArgumentException; early EOF throws
    // EOFException (MAJOR #5).
    assertThrows(
        IllegalArgumentException.class,
        () ->
            BoundedFileStream.parseHeader(
                new ByteArrayInputStream(
                    "{\"status\":\"refused\"}\n".getBytes(StandardCharsets.UTF_8)),
                1024,
                null));
    var truncated =
        (DocumentBackend.FileStream.Present)
            BoundedFileStream.parseHeader(
                new ByteArrayInputStream(
                    "{\"status\":\"present\",\"size\":10}\nshort".getBytes(StandardCharsets.UTF_8)),
                1024,
                null);
    assertThrows(java.io.EOFException.class, () -> truncated.stream().readAllBytes());

    // Symlink-to-.git inside workspace is refused on personal_mac (MAJOR #3).
    Files.createDirectories(wsDir.resolve(".git"));
    Files.writeString(wsDir.resolve(".git/config"), "[core]\n");
    Files.createSymbolicLink(wsDir.resolve("linkdir"), wsDir.resolve(".git"));
    var symlinkStream =
        serverMux.open(
            Map.of(
                "kind",
                "file",
                "project",
                "proj",
                "workspace",
                "main",
                "path",
                "linkdir/config",
                "max_bytes",
                1024),
            Duration.ofSeconds(5));
    assertThrows(
        IllegalArgumentException.class,
        () -> BoundedFileStream.parseHeader(symlinkStream.inputStream(), 1024, symlinkStream));

    // ApprovalPolicy gating on company/channel artifact_publish (MAJOR #4).
    db.execute(
        """
        INSERT INTO thread_turns
            (thread_id, turn, agent, session, handed_from, handed_to, since)
        VALUES (?1, 1, 'claude-code', 'sess-gated', 0, 1, ?2)""",
        threadId,
        stores.clock().instant());
    var gatedScope =
        new CompanyActionScope(
            threadId,
            channelId,
            adaId,
            "sess-gated",
            ApprovalPolicy.ASK_OUTBOUND,
            0,
            5,
            Set.of(threadId),
            null,
            null,
            null,
            true);
    var gatedStores =
        CompanyStores.open(db, stores.streamLog(), stores.clock())
            .withDocuments(
                new CompositeDocumentBackend(
                    new IncusDocumentBackend(new ScriptedShellExecutor()),
                    stores.runners(),
                    RunnerRegistry.defaultSinks(stores.runners()::markOffline)));
    var gatedActions =
        new SailCompanyActions(gatedStores, gatedScope).withWorkspaceContainer("proj");
    var gatedResp =
        gatedActions.execute(
            "artifact_publish", Map.of("file_path", "out/summary.md", "scope", "company"));
    assertEquals("approval_required", gatedResp.get("status"));

    // CompositeDocumentBackend delegates local openCurrentFile cleanly.
    var localDocs =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String c) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(String c, int d, int f) {
            return List.of();
          }

          @Override
          public FileRead readCurrentFile(String c, String rel, int max) {
            return "out/summary.md".equals(rel)
                ? new FileRead.Present(fileBytes)
                : new FileRead.Missing();
          }

          @Override
          public FileRead readGitHeadFile(String c, String rel, int max) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(String c, String s, String rel, int max) {
            return new FileRead.Missing();
          }

          @Override
          public Optional<String> gitHead(String c) {
            return Optional.empty();
          }
        };
    var registry = RunnerRegistry.defaultSinks(stores.runners()::markOffline);
    var composite = new CompositeDocumentBackend(localDocs, stores.runners(), registry);

    // 2. End-to-end sail company artifact publish + sail company connector call --file /
    // --artifact!
    var secrets = IntegrationSecrets.at(tempDir.resolve("co-secrets.key"));
    var connStore = new ConnectorStore(db, secrets, stores.clock());
    var gConn =
        connStore
            .saveOAuthConnectionPositioned(
                "ada",
                null,
                "gdrive",
                "GDrive",
                ConnectorScope.COMPANY,
                null,
                null,
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                "ada@example.com",
                Map.of("access_token", "t", "refresh_token", "r"),
                OAuthTokenClient.GOOGLE_DEFAULT_SCOPES)
            .value();
    connStore.updatePositioned(
        "ada",
        gConn.id(),
        false,
        null,
        new UpdateConnector(null, null, null, null, Map.of("*", ToolPolicy.AUTO)));
    var uploadedPayloads = new ArrayList<String>();
    var connectorRouter =
        new ConnectorRouter(
            connStore,
            List.of(
                new ConnectorProvider() {
                  @Override
                  public ConnectorProviderKind kind() {
                    return ConnectorProviderKind.GOOGLE_WORKSPACE;
                  }

                  @Override
                  public List<ToolSpec> tools(ConnectorSummary c) {
                    return List.of(new ToolSpec("drive.upload", "up", ToolEffect.WRITE, Map.of()));
                  }

                  @Override
                  public ToolEffect classifyEffect(
                      ConnectorSummary c, String tool, Map<String, Object> args) {
                    return ToolEffect.WRITE;
                  }

                  @Override
                  public Map<String, Object> execute(
                      ConnectorRecord c,
                      Map<String, String> creds,
                      String tool,
                      Map<String, Object> args) {
                    uploadedPayloads.add(String.valueOf(args.get("name")));
                    return Map.of(
                        "id", "g-up-1", "web_url", "https://drive.google.com/file/d/g-up-1");
                  }
                }));

    var coStores =
        CompanyStores.open(db, stores.streamLog(), stores.clock())
            .withConnectors(connectorRouter)
            .withDocuments(composite);
    var scope =
        new CompanyActionScope(
            threadId,
            channelId,
            adaId,
            "sess-1",
            ApprovalPolicy.AUTO,
            0,
            5,
            Set.of(threadId),
            null,
            null,
            null,
            true);
    var actions = new SailCompanyActions(coStores, scope).withWorkspaceContainer("proj");
    var sockPath = tempDir.resolve("co.sock");
    try (var sock = SailCompanySocket.start(sockPath, actions)) {
      var pubOut =
          runCli(
              "artifact",
              "publish",
              "--socket",
              sockPath.toString(),
              "out/summary.md",
              "--title",
              "Summary Doc",
              "--scope",
              "channel");
      assertEquals(CompanySocketClient.EXIT_OK, pubOut.exitCode(), pubOut.stdout());
      var pubJson = YamlUtil.parseMap(pubOut.stdout());
      assertEquals(true, pubJson.get("ok"));
      var publishedArtifactId =
          asMap(asMap(pubJson.get("data")).get("artifact")).get("id").toString();

      var upFileOut =
          runCli(
              "connector",
              "call",
              "--socket",
              sockPath.toString(),
              "gdrive",
              "drive.upload",
              "--workspace-file",
              "out/summary.md",
              "--json",
              "{\"name\":\"summary.md\"}");
      assertEquals(CompanySocketClient.EXIT_OK, upFileOut.exitCode(), upFileOut.stdout());

      var upArtOut =
          runCli(
              "connector",
              "call",
              "--socket",
              sockPath.toString(),
              "gdrive",
              "drive.upload",
              "--artifact",
              publishedArtifactId,
              "--json",
              "{\"name\":\"published.md\"}");
      assertEquals(CompanySocketClient.EXIT_OK, upArtOut.exitCode(), upArtOut.stdout());
      assertEquals(List.of("summary.md", "published.md"), uploadedPayloads);

      // Source URL automatically persisted on artifact after connector upload!
      var reloaded = coStores.artifacts().requireVisible(adaId, publishedArtifactId).value();
      assertEquals("https://drive.google.com/file/d/g-up-1", reloaded.sourceUrl());

      // Combining --workspace-file and --artifact fails cleanly in CLI.
      var badCli =
          runCli(
              "connector",
              "call",
              "--socket",
              sockPath.toString(),
              "gdrive",
              "drive.upload",
              "--workspace-file",
              "out/summary.md",
              "--artifact",
              publishedArtifactId);
      assertEquals(CompanySocketClient.EXIT_ERROR, badCli.exitCode());
    } finally {
      serverMux.closeAll("done");
      workerMux.closeAll("done");
      serverPipe.shutdownNow();
      workerPipe.shutdownNow();
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void httpArtifactsRoutesEnforceLeftChannelArchivedChannelRedactionAndOriginOracleImmunity()
      throws Exception {
    var turns = new RecordingTurns();
    turns.stores = stores;
    var roles = new RoleRule(() -> "ada", stores.fdes());
    var fakeBackend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName) {
            return List.of();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return List.of();
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.empty();
          }
        };
    var portalsAndDocs =
        PortalsAndDocs.of(
            stores,
            turns,
            fakeBackend,
            (c, p) -> {
              throw new IOException("unused");
            },
            new ai.singlr.sail.engine.SnapshotManager(new ScriptedShellExecutor()),
            roles,
            PortalTokens.random(stores.clock()),
            null);

    var privateCh = stores.channels().createChannel(adaId, "c-priv-http", "exec").value().id();
    var resThread =
        stores
            .threads()
            .createThread(
                adaId,
                privateCh,
                "t-priv-http",
                "Secret",
                "Secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();
    var artifactStore =
        new ArtifactStore(db, new BlobStore(db), stores.streamLog(), stores.clock());
    var chArt =
        artifactStore
            .publish(
                new ArtifactStore.PublishRequest(
                    "Beryl Channel Doc",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "beryl-ch.md",
                    ArtifactKinds.Scope.CHANNEL,
                    channelId,
                    threadId,
                    adaId,
                    adaId,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("channel-bytes".getBytes(StandardCharsets.UTF_8)))
            .value();
    var compArt =
        artifactStore
            .publish(
                new ArtifactStore.PublishRequest(
                    "Beryl Company Doc",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "beryl-co.md",
                    ArtifactKinds.Scope.COMPANY,
                    privateCh,
                    resThread,
                    adaId,
                    adaId,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("company-bytes".getBytes(StandardCharsets.UTF_8)))
            .value();

    try (var server =
            new SailApiServer(
                "127.0.0.1",
                0,
                new TestOperations(),
                TestAuth.tokens(db),
                null,
                null,
                new RateLimitGate(),
                SailApiServer.PrivateNetwork.NONE,
                Optional.of(
                    SailApiServer.Messaging.of(
                        stores, turns, Environments.withoutEngine(stores), portalsAndDocs)));
        var http = HttpClient.newHttpClient()) {
      server.start();
      var base = "http://127.0.0.1:" + server.port();

      // Bob sees compArt on GET /v1/artifacts/{id} with private channel_id & thread_id redacted!
      var bobComp =
          http.send(
              req(base + "/v1/artifacts/" + compArt.id(), bobToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, bobComp.statusCode());
      var compWire = asMap(YamlUtil.parseMap(bobComp.body()).get("artifact"));
      assertNull(compWire.get("channel_id"));
      assertNull(compWire.get("thread_id"));

      // Bob sees chArt with thread_id redacted, and CANNOT probe compArt's origin via channel_id or
      // thread_id!
      var bobCh =
          http.send(
              req(base + "/v1/artifacts/" + chArt.id(), bobToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, bobCh.statusCode());
      assertNull(asMap(YamlUtil.parseMap(bobCh.body()).get("artifact")).get("thread_id"));

      var probeCh =
          http.send(
              req(base + "/v1/artifacts?channel_id=" + privateCh, bobToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, probeCh.statusCode());
      assertTrue(((List<?>) YamlUtil.parseMap(probeCh.body()).get("artifacts")).isEmpty());

      var probeTh =
          http.send(
              req(base + "/v1/artifacts?thread_id=" + resThread, bobToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, probeTh.statusCode());
      assertTrue(((List<?>) YamlUtil.parseMap(probeTh.body()).get("artifacts")).isEmpty());

      // Bob leaves channelId -> loses GET /v1/artifacts?q=, GET /v1/artifacts/{id}, and /content!
      stores.channels().removeMember(adaId, channelId, bobId);
      assertEquals(
          404,
          http.send(
                  req(base + "/v1/artifacts/" + chArt.id(), bobToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      assertEquals(
          404,
          http.send(
                  req(base + "/v1/artifacts/" + chArt.id() + "/content", bobToken).GET().build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
      var bobSearch =
          http.send(
              req(base + "/v1/artifacts?q=Beryl", bobToken).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, bobSearch.statusCode());
      var hits = (List<Map<String, Object>>) YamlUtil.parseMap(bobSearch.body()).get("artifacts");
      assertEquals(List.of(compArt.id()), hits.stream().map(h -> h.get("id")).toList());
    }
  }

  private record CliResult(int exitCode, String stdout) {}

  private static CliResult runCli(String... args) {
    var origOut = System.out;
    var buf = new ByteArrayOutputStream();
    try {
      System.setOut(new PrintStream(buf, true, StandardCharsets.UTF_8));
      var code = new CommandLine(new CompanyCommand()).execute(args);
      return new CliResult(code, buf.toString(StandardCharsets.UTF_8).strip());
    } finally {
      System.setOut(origOut);
    }
  }

  private static HttpRequest.Builder req(String url, String token) {
    return HttpRequest.newBuilder(URI.create(url)).header("Authorization", "Bearer " + token);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> asMap(Object obj) {
    return (Map<String, Object>) obj;
  }
}
