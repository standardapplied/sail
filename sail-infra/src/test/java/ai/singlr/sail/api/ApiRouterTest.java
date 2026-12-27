/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertAll;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.FileLimits;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.FileMaterializer;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.SharedProjectFiles;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.WorkspaceFiles;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.BufferedReader;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.UncheckedIOException;
import java.net.Socket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Consumer;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.NullSource;
import org.junit.jupiter.params.provider.ValueSource;

class ApiRouterTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  @Test
  void fileListingsUseMetadataAndConditionalDownloadsNeverOpenTheBlob() throws Exception {
    var operations = new SeamOperations();
    Acting.system(() -> operations.files.put("data", new byte[] {1, 2, 3}));
    try (var server = serverWith(operations, true)) {
      var listed = get(server, "/v1/projects/acme/files", "token");
      assertTrue(listed.body().contains("content_hash"));
      assertTrue(listed.body().contains("mode"));
      assertTrue(listed.body().contains("kind"));
      assertEquals(0, operations.openedFiles);
      var download = get(server, "/v1/projects/acme/files/data", "token");
      assertEquals("3", download.headers().firstValue("content-length").orElseThrow());
      var etag = download.headers().firstValue("etag").orElseThrow();
      assertEquals("\"" + BlobStore.hash(new byte[] {1, 2, 3}) + "\"", etag);
      var request =
          HttpRequest.newBuilder(
                  URI.create("http://127.0.0.1:" + server.port() + "/v1/projects/acme/files/data"))
              .header("Authorization", "Bearer token")
              .header("If-None-Match", etag)
              .GET()
              .build();
      try (var client = HttpClient.newHttpClient()) {
        var cached = client.send(request, HttpResponse.BodyHandlers.ofString());
        assertEquals(304, cached.statusCode());
        assertEquals("", cached.body());
      }
      assertEquals(1, operations.openedFiles);
    }
  }

  @Test
  void fileRoutesCarryRawBytesAndEnforceTheHostCap() throws Exception {
    var operations = new SeamOperations();
    try (var server = serverWith(operations, true)) {
      assertEquals(200, get(server, "/v1/projects/acme/files", "token").statusCode());
      assertEquals(404, get(server, "/v1/projects/acme/files/config", "token").statusCode());
      var content = "raw\u0000file\n";
      assertEquals(
          200, put(server, "/v1/projects/acme/files/dir/config", "token", content).statusCode());
      var file = get(server, "/v1/projects/acme/files/dir/config", "token");
      assertEquals(200, file.statusCode());
      assertEquals(content, file.body());
      assertEquals(
          "application/octet-stream", file.headers().firstValue("content-type").orElseThrow());
      assertEquals(200, put(server, "/v1/projects/acme/files/empty", "token", "").statusCode());
      assertEquals("", get(server, "/v1/projects/acme/files/empty", "token").body());
      assertEquals(
          200, put(server, "/v1/projects/acme/files/cap", "token", "x".repeat(1024)).statusCode());
      var large = put(server, "/v1/projects/acme/files/large", "token", "x".repeat(1024 + 1));
      assertEquals(413, large.statusCode());
      assertTrue(large.body().contains("raise limits.file_max in host.yaml"), large.body());
      assertEquals(4, operations.capConsulted, "one cap read per PUT");
      assertTrue(get(server, "/v1/projects/acme/files", "token").body().contains("dir/config"));
      assertEquals(
          200,
          put(server, "/v1/projects/acme/files/dir/%20/config", "token", content).statusCode());
      assertTrue(operations.files.containsKey("dir/ /config"));
      assertEquals(content, get(server, "/v1/projects/acme/files/dir/%20/config", "token").body());
      assertEquals(422, get(server, "/v1//projects/acme/files/config", "token").statusCode());
      assertEquals(422, get(server, "/v1//projects/acme/files", "token").statusCode());
      assertEquals(422, get(server, "/v1/projects/acme/files//", "token").statusCode());
      assertFalse(operations.files.containsKey("large"));
      assertEquals(200, delete(server, "/v1/projects/acme/files/dir/config", "token").statusCode());
      assertEquals(404, delete(server, "/v1/projects/acme/files/dir/config", "token").statusCode());
      assertEquals(405, put(server, "/v1/projects/acme/files", "token", content).statusCode());
      assertEquals(405, post(server, "/v1/projects/acme/files/config", "token", "{}").statusCode());
      assertEquals(
          422, put(server, "/v1/projects/acme/files/../outside", "token", content).statusCode());
    }
  }

  @ParameterizedTest
  @NullSource
  @ValueSource(ints = {0600, 0750})
  void filePutsPreserveExistingPermissionsAndDefaultNewFiles(
      Integer existingMode, @TempDir Path directory) throws Exception {
    try (var db = Sqlite.open(directory.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
      var files =
          new SharedProjectFiles(
              new FileStore(db), directory.resolve("projects"), "acme", FileLimits.defaults());
      var path = "dir/config";
      if (existingMode != null) {
        var original = "original\n".getBytes(StandardCharsets.UTF_8);
        Acting.system(
            () ->
                files.put(path, new ByteArrayInputStream(original), original.length, existingMode));
        files.materialize();
      }
      var operations =
          new TestOperations() {
            @Override
            public ProjectFiles projectFiles(String project) {
              return files;
            }
          };
      var updated = "updated\u0000bytes\n";
      try (var server = serverWith(operations, true)) {
        var response = put(server, "/v1/projects/acme/files/" + path, "token", updated);
        assertEquals(200, response.statusCode(), response.body());
      }
      files.materialize();

      var expectedMode = existingMode == null ? 0644 : existingMode;
      var updatedHash = BlobStore.hash(updated.getBytes(StandardCharsets.UTF_8));
      var row = files.find(path).orElseThrow();
      var materialized =
          Acting.system(() -> files.projectsDir().resolve("acme/files").resolve(path));
      assertAll(
          () -> assertEquals(expectedMode, row.mode()),
          () -> assertEquals(updatedHash, row.contentHash()),
          () -> assertEquals(expectedMode, WorkspaceFiles.mode(materialized)),
          () -> assertEquals(updated, Files.readString(materialized)));
    }
  }

  @Test
  void aSharedFileNeedsADeclaredLengthAndAnOversizedHeaderIsRejectedWithoutABody()
      throws Exception {
    var operations = new SeamOperations();
    try (var server = serverWith(operations, true)) {
      var request =
          HttpRequest.newBuilder(uri(server, "/v1/projects/acme/files/data"))
              .header("Authorization", "Bearer token")
              .PUT(
                  HttpRequest.BodyPublishers.ofInputStream(
                      () -> new ByteArrayInputStream(new byte[] {1})))
              .build();
      var response = CLIENT.send(request, HttpResponse.BodyHandlers.ofString());
      assertEquals(422, response.statusCode());
      assertTrue(response.body().contains("Content-Length is required"));
      try (var socket = new Socket("127.0.0.1", server.port())) {
        socket.setSoTimeout(5000);
        socket
            .getOutputStream()
            .write(
                ("PUT /v1/projects/acme/files/large HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer token\r\nContent-Length: 1025\r\nConnection: close\r\n\r\n")
                    .getBytes(StandardCharsets.US_ASCII));
        socket.getOutputStream().flush();
        var line =
            new BufferedReader(
                    new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII))
                .readLine();
        assertTrue(line.contains("413"), line);
      }
      assertTrue(operations.files.isEmpty());
    }
  }

  private static final class SeamOperations extends TestOperations {
    private int openedFiles;
    private int capConsulted;
    private final Map<String, byte[]> files = new LinkedHashMap<>();

    @Override
    public ProjectFiles projectFiles(String project) {
      return new ProjectFiles() {
        @Override
        public List<FileStore.FileRow> list() {
          return files.entrySet().stream()
              .map(
                  entry ->
                      new FileStore.FileRow(
                          project,
                          entry.getKey(),
                          BlobStore.hash(entry.getValue()),
                          entry.getValue().length,
                          0644,
                          "binary"))
              .toList();
        }

        @Override
        public FileLimits limits() {
          capConsulted++;
          return new FileLimits(1024);
        }

        @Override
        public Optional<FileStore.FileRow> find(String path) {
          return list().stream().filter(row -> row.path().equals(path)).findFirst();
        }

        @Override
        public InputStream open(FileStore.FileRow row) {
          openedFiles++;
          return new ByteArrayInputStream(files.get(row.path()));
        }

        @Override
        public String put(String path, InputStream bytes, long size, int mode) {
          try {
            Acting.system(() -> files.put(path, bytes.readAllBytes()));
          } catch (IOException e) {
            throw new UncheckedIOException(e);
          }
          return path;
        }

        @Override
        public boolean remove(String path) {
          return files.remove(path) != null;
        }

        @Override
        public FileMaterializer.Report materialize() {
          return new FileMaterializer.Report(0, 0, List.of());
        }
      };
    }
  }

  @Test
  void healthDoesNotRequireAuth() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/health", null);

      assertEquals(200, response.statusCode());
      assertTrue(response.body().contains("\"status\": \"ok\""));
      assertTrue(response.body().contains("\"schema_version\": 1"));
    }
  }

  @Test
  void fdesListsTheRosterToAnAuthenticatedCaller() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/fdes", "token");

      assertEquals(200, response.statusCode());
      assertTrue(response.body().contains("\"handle\": \"ada\""));
      assertTrue(response.body().contains("\"display_name\": \"Ada Lovelace\""));
      assertTrue(response.body().contains("\"email\": \"ada@x.dev\""));
      assertTrue(response.body().contains("\"role\": \"admin\""));
      assertTrue(response.body().contains("\"handle\": \"bob\""));
      assertTrue(response.body().contains("\"schema_version\": 1"));
      assertTrue(
          response.body().indexOf("\"ada\"") < response.body().indexOf("\"bob\""),
          "the roster is served in the handle order the store returns");
    }
  }

  @Test
  void fdesRequiresABearerToken() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/fdes", null);

      assertEquals(401, response.statusCode());
      assertTrue(response.body().contains("missing_bearer_token"));
    }
  }

  @Test
  void protectedRoutesRequireBearerToken() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/projects/acme", null);

      assertEquals(401, response.statusCode());
      assertTrue(response.body().contains("missing_bearer_token"));
    }
  }

  @Test
  void malformedBearerHeaderIsRejected() throws Exception {
    try (var server = server()) {
      var request =
          HttpRequest.newBuilder(uri(server, "/v1/projects/acme"))
              .header("Authorization", "Token token")
              .GET()
              .build();

      var response = CLIENT.send(request, HttpResponse.BodyHandlers.ofString());

      assertEquals(401, response.statusCode());
      assertTrue(response.body().contains("missing_bearer_token"));
    }
  }

  @Test
  void duplicateBearerHeadersAreRejected() throws Exception {
    try (var server = server()) {
      var request =
          HttpRequest.newBuilder(uri(server, "/v1/projects/acme"))
              .header("Authorization", "Bearer token")
              .header("Authorization", "Bearer token")
              .GET()
              .build();

      var response = CLIENT.send(request, HttpResponse.BodyHandlers.ofString());

      assertEquals(403, response.statusCode());
      assertTrue(response.body().contains("invalid_bearer_token"));
    }
  }

  @Test
  void protectedRoutesRejectWrongBearerToken() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/projects/acme", "wrong");

      assertEquals(403, response.statusCode());
      assertTrue(response.body().contains("invalid_bearer_token"));
    }
  }

  @Test
  void methodMismatchReturnsMethodNotAllowed() throws Exception {
    try (var server = server()) {
      var response = put(server, "/v1/projects", "token", "{}");

      assertEquals(405, response.statusCode());
      assertTrue(response.body().contains("method_not_allowed"));
    }
  }

  @Test
  void aPathIsMatchedWithoutItsBlankSegmentsAndItsNamesAreCheckedFirst() throws Exception {
    try (var server = serverWith(new FakeOperations(), true)) {
      assertEquals(200, get(server, "/v1/%20/projects//", "token").statusCode());
      assertEquals(422, get(server, "/v1/projects/Bad_Name/workspaces", "token").statusCode());
    }
  }

  @Test
  void aNameThePathAddressesIsCheckedBeforeItsMethodOrWhatLiesBelowIt() throws Exception {
    var project =
        "Invalid project name: 'Bad_Name'. Must match [a-z0-9][a-z0-9-]*, max 63 characters.";
    try (var server = serverWith(new FakeOperations(), true)) {
      for (var asked :
          Map.ofEntries(
                  Map.entry("PATCH /v1/projects/Bad_Name", project),
                  Map.entry("DELETE /v1/projects/Bad_Name/zz", project),
                  Map.entry("GET /v1/projects/Bad_Name/definition/a/b", project))
              .entrySet()) {
        var response = send(server, asked.getKey(), "token");

        assertEquals(422, response.statusCode(), asked.getKey());
        assertEquals("invalid_request", errorOf(response).get("code"), asked.getKey());
        assertEquals(asked.getValue(), errorOf(response).get("message"), asked.getKey());
      }
    }
  }

  @Test
  void aMethodTheWholeOfAPathIsNotServedByIsNotFound() throws Exception {
    try (var server = serverWith(new FakeOperations(), true)) {
      for (var path : List.of("/v1/health", "/v1/whoami", "/v1/fdes", "/v1/agents")) {
        for (var method : List.of("POST", "PUT", "DELETE")) {
          var response = send(server, method + " " + path, "token");

          assertEquals(404, response.statusCode(), method + " " + path);
          assertEquals(
              Map.of("code", "not_found", "message", "API endpoint was not found."),
              Map.of(
                  "code",
                  errorOf(response).get("code"),
                  "message",
                  errorOf(response).get("message")),
              method + " " + path);
        }
      }
      assertEquals(401, send(server, "POST /v1/health", null).statusCode());
      assertEquals(200, get(server, "/v1/health", null).statusCode());
    }
  }

  @Test
  void aSharedFileMethodNoRouteServesIsRefusedOnlyOnceTheProjectAndThePathAreRead()
      throws Exception {
    var asked = new ArrayList<String>();
    var operations =
        new FakeOperations() {
          @Override
          public ProjectFiles projectFiles(String project) {
            asked.add(project);
            if (project.equals("beta")) {
              throw ProjectReader.absent(project);
            }
            return null;
          }
        };
    try (var server = serverWith(operations, true)) {
      var hidden = send(server, "POST /v1/projects/beta/files", "token");
      var unsafe = send(server, "PATCH /v1/projects/acme/files//etc", "token");
      var listed = send(server, "POST /v1/projects/acme/files", "token");

      assertEquals(404, hidden.statusCode());
      assertEquals("project_not_in_catalog", errorOf(hidden).get("code"));
      assertEquals(422, unsafe.statusCode());
      assertEquals("Unsafe share path: '/etc'.", errorOf(unsafe).get("message"));
      assertEquals(405, listed.statusCode());
      assertEquals(List.of("beta", "acme", "acme"), asked);
    }
  }

  @Test
  void aMethodIsMatchedAsSentSoALowercaseOneIsAnUnknownMethod() throws Exception {
    try (var server = serverWith(new FakeOperations(), true)) {
      var lowercase = send(server, "get /v1/whoami", "token");

      assertEquals(404, lowercase.statusCode());
      assertEquals("API endpoint was not found.", errorOf(lowercase).get("message"));
    }
  }

  @Test
  void aPathNoRouteServesIsRefusedOnlyOnceItsCallerIsAuthenticated() throws Exception {
    try (var server = serverWith(new FakeOperations(), true)) {
      assertEquals(401, get(server, "/v1/nothing", null).statusCode());
      var known = get(server, "/v1/nothing", "token");
      assertEquals(404, known.statusCode());
      assertEquals("API endpoint was not found.", errorOf(known).get("message"));
    }
  }

  @Test
  void aDoorThatStampsNoPrincipalIsAnInternalFailureNeverAnAnonymousCaller() throws Exception {
    try (var server = serverWith(new FakeOperations(), true, exchange -> {})) {
      var response = get(server, "/v1/projects", "token");

      assertEquals(500, response.statusCode());
      assertEquals("sail API request failed.", errorOf(response).get("message"));
      assertEquals(ApiExchange.INTERNAL_REMEDY, errorOf(response).get("action"));
    }
  }

  @Test
  void unknownRouteReturnsNotFound() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/projects/acme/unknown", "token");

      assertEquals(404, response.statusCode());
      assertTrue(response.body().contains("not_found"));
    }
  }

  @Test
  void invalidProjectNameReturnsUnprocessableEntity() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/projects/Bad_Name", "token");

      assertEquals(422, response.statusCode());
      assertTrue(response.body().contains("invalid_request"));
    }
  }

  @Test
  void invalidJsonReturnsBadRequest() throws Exception {
    try (var server = server()) {
      var response = post(server, "/v1/projects", "token", "{");

      assertEquals(400, response.statusCode());
      assertTrue(response.body().contains("invalid_json"));
    }
  }

  @Test
  void unsupportedContentTypeReturnsUnsupportedMediaType() throws Exception {
    try (var server = server()) {
      var request =
          HttpRequest.newBuilder(uri(server, "/v1/projects"))
              .header("Authorization", "Bearer token")
              .header("Content-Type", "text/plain")
              .POST(HttpRequest.BodyPublishers.ofString("{}"))
              .build();

      var response = CLIENT.send(request, HttpResponse.BodyHandlers.ofString());

      assertEquals(415, response.statusCode());
      assertTrue(response.body().contains("unsupported_media_type"));
    }
  }

  @Test
  void oversizedBodyReturnsPayloadTooLarge() throws Exception {
    try (var server = server()) {
      var body = "{\"value\":\"" + "x".repeat(70_000) + "\"}";
      var response = post(server, "/v1/projects", "token", body);

      assertEquals(413, response.statusCode());
      assertTrue(response.body().contains("request_too_large"));
    }
  }

  @Test
  void projectsCollectionListsProjects() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/projects", "token");

      assertEquals(200, response.statusCode());
      assertTrue(response.body().contains("\"name\": \"acme\""));
      assertTrue(response.body().contains("\"container_status\": \"not_created\""));
      assertTrue(response.body().contains("\"total\": 2"));
    }
  }

  @Test
  void projectsCollectionRequiresAuth() throws Exception {
    try (var server = server()) {
      assertEquals(401, get(server, "/v1/projects", null).statusCode());
    }
  }

  @Test
  void theProjectsCollectionCreatesADefinitionAndTakesNoOtherWrite() throws Exception {
    try (var server = server()) {
      var created = post(server, "/v1/projects", "token", "{\"name\": \"acme\"}");
      var replaced = put(server, "/v1/projects", "token", "{}");

      assertEquals(201, created.statusCode());
      assertEquals("acme", YamlUtil.parseMap(created.body()).get("name"));
      assertEquals(405, replaced.statusCode());
      assertEquals("method_not_allowed", errorOf(replaced).get("code"));
    }
  }

  @Test
  void aDefinitionIsReadWholeAndWrittenASectionAtATimeOverTheTagItWasReadAt() throws Exception {
    var written = new ArrayList<List<Object>>();
    var operations =
        new TestOperations() {
          @Override
          public Result<ProjectDefinitionResponse> writeProjectSection(
              String project, String section, Object value, String ifMatch) {
            written.add(Arrays.asList(project, section, value, ifMatch));
            return projectDefinition(project);
          }
        };
    try (var server = serverWith(operations, true)) {
      var read = get(server, "/v1/projects/acme/definition", "token");
      var request =
          HttpRequest.newBuilder(uri(server, "/v1/projects/acme/definition/image"))
              .header("Content-Type", "application/json")
              .header("Authorization", "Bearer token")
              .header("If-Match", "\"3f2a\"")
              .PUT(HttpRequest.BodyPublishers.ofString("{\"value\": \"ubuntu/24.04\"}"))
              .build();
      var section = CLIENT.send(request, HttpResponse.BodyHandlers.ofString());
      var unset =
          put(server, "/v1/projects/acme/definition/description", "token", "{\"value\": null}");
      var valueless = put(server, "/v1/projects/acme/definition/image", "token", "{}");
      var posted = post(server, "/v1/projects/acme/definition/image", "token", "{}");
      var deeper = get(server, "/v1/projects/acme/definition/image/x", "token");

      assertEquals(200, read.statusCode());
      assertEquals(Map.of("name", "acme"), YamlUtil.parseMap(read.body()).get("definition"));
      assertEquals(200, section.statusCode());
      assertEquals(200, unset.statusCode());
      assertEquals(
          List.of(
              Arrays.asList("acme", "image", "ubuntu/24.04", "\"3f2a\""),
              Arrays.asList("acme", "description", null, null)),
          written);
      assertEquals(422, valueless.statusCode(), valueless.body());
      assertEquals(
          "The body names the section's new value as {\"value\": ...}; null unsets it.",
          errorOf(valueless).get("message"));
      assertEquals(405, posted.statusCode());
      assertEquals(404, deeper.statusCode());
    }
  }

  private static Map<?, ?> errorOf(HttpResponse<String> response) {
    return (Map<?, ?>) YamlUtil.parseMap(response.body()).get("error");
  }

  @Test
  void aViewerReadsTheWorkspacesOfAProject() throws Exception {
    ApiAuth viewer =
        exchange ->
            exchange.setAttribute(ApiAuth.ACTOR, new Actor(null, Role.VIEWER, Actor.Lane.API));
    var operations =
        new TestOperations() {
          @Override
          public Result<WorkspaceListResponse> workspaces(String project) {
            return Result.success(
                new WorkspaceListResponse(
                    project,
                    List.of(
                        new Workspaces.Row(
                            "main", project, "running", null, null, "10.0.0.2", null, null, null),
                        new Workspaces.Row(
                            "fix-login",
                            project + "-fix-login",
                            "frozen",
                            "v1",
                            "2026-11-12T10:00:00.000Z",
                            null,
                            null,
                            null,
                            null))));
          }
        };
    try (var server = serverWith(operations, true, viewer)) {
      var listed = get(server, "/v1/projects/acme/workspaces", "token");

      assertEquals(200, listed.statusCode(), listed.body());
      assertEquals(
          List.of("main", "fix-login"),
          ((List<?>) YamlUtil.parseMap(listed.body()).get("workspaces"))
              .stream().map(row -> ((Map<?, ?>) row).get("name")).toList());
      assertEquals(405, put(server, "/v1/projects/acme/workspaces", "token", "").statusCode());
    }
  }

  @Test
  void aPersonSharesAFolderOfTheContainerAndAViewerIsRefusedBeforeItIsAsked(@TempDir Path dir)
      throws Exception {
    var skillsPath = "/v1/projects/acme/skills";
    var javaMd = "---\nname: java\ndescription: Java standards.\n---\nApply them.\n";
    try (var db = Sqlite.open(dir.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
      var files = new FileStore(db);
      var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
      var acme = TestDefinitions.yaml("name: acme\nagent:\n  type: claude-code\n");
      var catalog = new ProjectStore(db);
      Acting.system(() -> catalog.upsert(acme));
      var skills =
          new SkillOperations(
              new ProjectSkills(
                  project ->
                      new SharedProjectFiles(
                          files, dir.resolve("projects"), project, FileLimits.defaults())),
              shell,
              new ProjectLoader(shell, project -> Optional.of(acme)),
              catalog);
      var operations =
          new TestOperations() {
            @Override
            public SkillOperations skills() {
              return skills;
            }
          };
      Consumer<String> holds =
          skillMd ->
              shell
                  .onOk("incus list", "[{\"name\": \"acme\", \"status\": \"Running\"}]")
                  .onOk("-printf", "f " + skillMd.length() + " 644 SKILL.md\0")
                  .onOk(
                      "base64",
                      Base64.getEncoder().encodeToString(skillMd.getBytes(StandardCharsets.UTF_8)));
      ApiAuth viewer =
          exchange ->
              exchange.setAttribute(ApiAuth.ACTOR, new Actor("vic", Role.VIEWER, Actor.Lane.API));
      ApiAuth member =
          exchange ->
              exchange.setAttribute(ApiAuth.ACTOR, new Actor("uday", Role.MEMBER, Actor.Lane.API));
      ApiAuth client =
          exchange ->
              exchange.setAttribute(
                  ApiAuth.ACTOR, new Actor("client", Role.MEMBER, Actor.Lane.API));
      try (var asViewer = serverWith(operations, true, viewer);
          var asMember = serverWith(operations, true, member);
          var asClient = serverWith(operations, true, client)) {
        var folder = "{\"folder\": \"/home/dev/drafts/standards\", \"name\": \"java\"}";
        for (var refused :
            List.of(
                post(asViewer, skillsPath, null, folder),
                post(asClient, skillsPath, null, folder))) {
          assertEquals(403, refused.statusCode(), refused.body());
          assertEquals(
              Map.of(
                  "code",
                  "forbidden_not_assignee",
                  "message",
                  "Box 'uday' belongs to 'uday', not you.",
                  "action",
                  "Ask uday to operate it, or have an admin do it.",
                  "field_errors",
                  List.of()),
              errorOf(refused));
        }
        var removedByAViewer = delete(asViewer, skillsPath + "/java", null);
        assertEquals(403, removedByAViewer.statusCode(), removedByAViewer.body());
        assertEquals(
            Map.of(
                "code",
                "read_only_credential",
                "message",
                "Your credential is read-only and cannot share files and skills in projects.",
                "action",
                "Ask an admin for a member or admin credential.",
                "field_errors",
                List.of()),
            errorOf(removedByAViewer));
        assertEquals(List.of(), shell.invocations(), "a refusal asks nothing of the container");

        holds.accept("---\nname: java\n---\nApply them.\n");

        var noSkill = post(asMember, skillsPath, null, folder);
        assertEquals(422, noSkill.statusCode(), noSkill.body());
        assertEquals(
            "Skill 'java' has no description in its front matter: the Agent Skills standard"
                + " requires one.",
            errorOf(noSkill).get("message"));
        assertEquals(List.of(), files.list("acme"));

        holds.accept(javaMd);
        var shared = post(asMember, skillsPath, null, folder);
        assertEquals(200, shared.statusCode(), shared.body());
        assertEquals("java", YamlUtil.parseMap(shared.body()).get("name"));
        assertEquals(
            List.of(".sail/skills/java/SKILL.md"),
            files.list("acme").stream().map(FileStore.FileRow::path).toList());

        var removed = delete(asClient, skillsPath + "/java", null);
        assertEquals(200, removed.statusCode(), removed.body());
        assertEquals(1, YamlUtil.parseMap(removed.body()).get("files"));
        assertEquals(List.of(), files.list("acme"));
        var again = delete(asMember, skillsPath + "/java", null);
        assertEquals(404, again.statusCode(), again.body());
        assertEquals("No skill 'java' is shared on acme.", errorOf(again).get("message"));
      }
    }
  }

  @Test
  void operationExceptionsBecomeStructuredErrors() throws Exception {
    var failing =
        new TestOperations() {
          @Override
          public Result<ProjectResponse> project(String project) {
            throw new ApiException(ErrorCode.CONFLICT, "conflict");
          }
        };
    try (var server = serverWith(failing, true)) {
      var response = get(server, "/v1/projects/acme", "token");

      assertEquals(409, response.statusCode());
      assertTrue(response.body().contains("conflict"));
    }
  }

  @Test
  void aFailureBelowTheDoorThatNamesARemedyReachesTheClientAsData() throws Exception {
    var pending =
        new TestOperations() {
          @Override
          public Result<ProjectResponse> project(String project) {
            throw Remedied.state(
                "Project acme needs migration.", Remedy.of("Run '", Remedy.sail("migrate"), "'."));
          }
        };
    try (var server = serverWith(pending, true)) {
      var response = get(server, "/v1/projects/acme", "token");

      assertEquals(500, response.statusCode());
      assertEquals(
          Map.of(
              "code",
              "internal",
              "message",
              "Project acme needs migration.",
              "action",
              "Run 'migrate'.",
              "remedy",
              List.of(
                  Map.of("text", "Run '"),
                  Map.of("run", "sail", "verb", "migrate", "args", List.of()),
                  Map.of("text", "'.")),
              "field_errors",
              List.of()),
          YamlUtil.parseMap(response.body()).get("error"));
    }
  }

  @Test
  void unexpectedOperationExceptionsBecomeInternalErrors() throws Exception {
    var exploding =
        new TestOperations() {
          @Override
          public Result<ProjectResponse> project(String project) {
            throw new IllegalStateException("boom");
          }
        };
    try (var server = serverWith(exploding, true)) {
      var response = get(server, "/v1/projects/acme", "token");

      assertEquals(500, response.statusCode());
      assertTrue(response.body().contains("internal"));
    }
  }

  @Test
  void responseHelpersAddSchema() {
    assertEquals(201, ApiResponse.created(Map.of("created", true)).status());
    assertFalse(
        ApiJson.withSchema(new ApiError("code", "message", "")).toString().contains("action"));
    assertTrue(
        ApiJson.withSchema(new ApiError("code", "message", "fix")).toString().contains("action"));
    assertThrows(NullPointerException.class, () -> new TokenAuth(null, null));
  }

  @Test
  void agentsListsKnownAgentsToAnAuthenticatedCaller() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/agents", "token");

      assertEquals(200, response.statusCode());
      assertTrue(response.body().contains("\"name\": \"claude-code\""));
      assertTrue(response.body().contains("\"display_name\": \"Claude Code\""));
      assertTrue(response.body().contains("\"schema_version\": 1"));
    }
  }

  @Test
  void agentsRequiresABearerToken() throws Exception {
    try (var server = server()) {
      var response = get(server, "/v1/agents", null);

      assertEquals(401, response.statusCode());
    }
  }

  private static SailApiServer server() throws IOException {
    return serverWith(new FakeOperations(), true);
  }

  private static SailApiServer serverWith(Operations ops, boolean autoStart) throws IOException {
    return serverWith(ops, autoStart, new FixedTokenTestAuth("token"));
  }

  private static SailApiServer serverWith(Operations ops, boolean autoStart, ApiAuth auth)
      throws IOException {
    var server = new SailApiServer("127.0.0.1", 0, ops, auth, null, null);
    if (autoStart) {
      server.start();
    }
    return server;
  }

  private static HttpResponse<String> get(SailApiServer server, String path, String token)
      throws Exception {
    var builder = HttpRequest.newBuilder(uri(server, path)).GET();
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> post(
      SailApiServer server, String path, String token, String body) throws Exception {
    var builder =
        HttpRequest.newBuilder(uri(server, path))
            .header("Content-Type", "application/json")
            .POST(HttpRequest.BodyPublishers.ofString(body));
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> put(
      SailApiServer server, String path, String token, String body) throws Exception {
    var builder =
        HttpRequest.newBuilder(uri(server, path))
            .header("Content-Type", "application/json")
            .PUT(HttpRequest.BodyPublishers.ofString(body));
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> delete(SailApiServer server, String path, String token)
      throws Exception {
    var builder =
        HttpRequest.newBuilder(uri(server, path))
            .method("DELETE", HttpRequest.BodyPublishers.noBody());
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  @Test
  void startCreatesMissingRunDirectoryForListeningPath(@TempDir Path dir) throws Exception {
    var missingRun = dir.resolve("fresh/run");
    var socketPath = missingRun.resolve("api.sock");
    assertFalse(Files.exists(missingRun));

    try (var server =
        new SailApiServer(
            "127.0.0.1",
            0,
            new FakeOperations(),
            new FixedTokenTestAuth("token"),
            socketPath,
            null)) {
      server.start();
      assertTrue(Files.isDirectory(missingRun), "SailApiServer.start creates missing run dir");
    }
  }

  @Test
  void nonStringRequestFieldReturnsInvalidRequestAndAccessRefusedReturnsForbidden()
      throws Exception {
    var refusingOps =
        new FakeOperations() {
          @Override
          public ChatHost chats() {
            return null;
          }

          @Override
          public Result<ProjectListResponse> projects() {
            throw new AccessRefused(
                new Refusal(Refusal.Kind.ADMIN_ONLY, "Only an admin.", "Ask an admin."));
          }
        };
    try (var server = serverWith(refusingOps, true)) {
      var badField = post(server, "/v1/sessions/s1/chat/messages", "token", "{\"text\": 123}");
      assertEquals(422, badField.statusCode());
      assertTrue(badField.body().contains("text must be a string"), badField.body());

      var refused = get(server, "/v1/projects", "token");
      assertEquals(403, refused.statusCode());
      assertTrue(refused.body().contains("Only an admin."), refused.body());
    }
  }

  @Test
  void buildingTemplateReturnsAcceptedAndBadChatParamsReturnInvalidRequest() throws Exception {
    var ops =
        new FakeOperations() {
          @Override
          public Result<TemplateResponse> buildTemplate(String project) {
            return Result.success(
                new TemplateResponse(
                    new TemplateBuildService.Status(
                        project,
                        TemplateBuildService.State.BUILDING,
                        Optional.empty(),
                        false,
                        Optional.empty(),
                        Optional.empty(),
                        Optional.empty(),
                        false,
                        false,
                        true,
                        false)));
          }
        };
    try (var server = serverWith(ops, true)) {
      var accepted = post(server, "/v1/projects/harbor/template:build", "token", "");
      assertEquals(202, accepted.statusCode(), accepted.body());

      var badInside =
          post(
              server,
              "/v1/projects/harbor/workspaces/dock/chats",
              "token",
              "{\"harness\":\"claude-code\",\"mode\":\"default\",\"inside\":\"yes\"}");
      assertEquals(422, badInside.statusCode(), badInside.body());
      assertTrue(badInside.body().contains("inside must be true or false"), badInside.body());

      var badAfter = get(server, "/v1/sessions/s1/chat?after=last", "token");
      assertEquals(422, badAfter.statusCode(), badAfter.body());
    }
  }

  private static HttpResponse<String> send(SailApiServer server, String asked, String token)
      throws Exception {
    var parts = asked.split(" ", 2);
    var builder =
        HttpRequest.newBuilder(uri(server, parts[1]))
            .method(parts[0], HttpRequest.BodyPublishers.ofString("{}"));
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static URI uri(SailApiServer server, String path) {
    return URI.create("http://127.0.0.1:" + server.port() + path);
  }

  private static class FakeOperations extends TestOperations {
    @Override
    public Result<HealthResponse> health() {
      return Result.success(new HealthResponse("ok"));
    }

    @Override
    public Result<ProjectListResponse> projects() {
      return Result.success(
          new ProjectListResponse(
              List.of(
                  new ProjectListItemView("acme", "running", null),
                  new ProjectListItemView("beta", "not_created", null))));
    }

    @Override
    public Result<FdesResponse> fdes() {
      return Result.success(
          new FdesResponse(
              List.of(
                  new FdeSummaryView("ada", "Ada Lovelace", "ada@x.dev", "admin"),
                  new FdeSummaryView("bob", "Bob", "bob@x.dev", "member"))));
    }

    @Override
    public Result<AgentsResponse> agents() {
      return Result.success(AgentsResponse.known());
    }
  }
}
