/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorHealthChecker;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.UpsertOAuthApp;
import ai.singlr.sail.connector.CustomMcpConnectorProvider;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.engine.ProjectSkillInstaller;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.runner.PersonalMacComputerExecutor;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Executors;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end API tests for Slice 1: personal skills ({@code /v1/me/skills*}), skill version history
 * and rollback, connector health checks ({@code :test}), curated {@code GET /v1/plugins/catalog},
 * and {@link PersonalMacComputerExecutor#prepareTurn} harness skill directory materialization.
 */
class SkillsAndPluginsLibraryApiTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private HttpServer server;
  private HttpClient http;
  private String baseUrl;
  private String adminToken;
  private String memberToken;
  private OAuthAppStore oauthApps;
  private ConnectorStore connectors;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    InstantSource clock = () -> Instant.parse("2026-12-21T06:00:00Z");
    var fdes = new FdeStore(db);
    var tokens = new TokenStore(db);
    var admin = fdes.add("admin", "Admin", "admin@example.com", "admin");
    var bob = fdes.add("bob", "Bob", "bob@example.com", "member");
    adminToken = tokens.create("admin-tok", "admin", admin.id(), null).token();
    memberToken = tokens.create("bob-tok", "member", bob.id(), null).token();

    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var skills = new SkillRegistryStore(db, clock);
    var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), clock);
    oauthApps = new OAuthAppStore(db, secrets, clock);
    connectors = new ConnectorStore(db, secrets, clock);
    var oauthClient = new OAuthTokenClient(clock);
    var roles = new RoleRule(() -> "admin", fdes);
    var auth = new SessionAwareAuth(new AuthSessionStore(db), roles, new TokenAuth(tokens, roles));
    var limits = new RateLimitGate();

    var capabilities = new CapabilitiesRouter(fdes, skills, integrations, auth, limits);
    var healthChecker =
        new ConnectorHealthChecker(
            connectors, oauthApps, oauthClient, new CustomMcpConnectorProvider(), clock);
    var connectorsRouter =
        new ConnectorsRouter(
            fdes,
            oauthApps,
            connectors,
            oauthClient,
            new PendingOAuthStore(clock),
            "https://sail.example.com",
            healthChecker,
            auth,
            limits);

    server = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
    server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    server.createContext("/v1/skills", capabilities);
    server.createContext("/v1/me/skills", capabilities);
    server.createContext("/v1/connectors", connectorsRouter);
    server.createContext("/v1/me/connectors", connectorsRouter);
    server.createContext("/v1/plugins", connectorsRouter);
    server.start();
    baseUrl = "http://127.0.0.1:" + server.getAddress().getPort();
    http = HttpClient.newHttpClient();
  }

  @AfterEach
  void tearDown() {
    if (http != null) {
      http.close();
    }
    if (server != null) {
      server.stop(0);
    }
    if (db != null) {
      db.close();
    }
  }

  @Test
  void companySkillVersionsRollbackAndPersonalSkillsIsolation() throws Exception {
    var created =
        request(
            "POST",
            "/v1/skills",
            adminToken,
            Map.of(
                "slug",
                "triage-runbook",
                "name",
                "Triage",
                "description",
                "Initial",
                "content_md",
                "v1 instructions",
                "auto_attach",
                false));
    assertEquals(201, created.statusCode(), created.body());
    var id = (String) YamlUtil.parseMap(created.body()).get("id");

    var updated =
        request(
            "PUT",
            "/v1/skills/" + id,
            adminToken,
            Map.of("content_md", "v2 instructions", "description", "Updated"));
    assertEquals(200, updated.statusCode());
    assertEquals(2, ((Number) YamlUtil.parseMap(updated.body()).get("version")).intValue());

    var versions = request("GET", "/v1/skills/" + id + "/versions", memberToken, null);
    assertEquals(200, versions.statusCode());
    var verList = (List<?>) YamlUtil.parseMap(versions.body()).get("versions");
    assertEquals(2, verList.size());

    var badVer = request("POST", "/v1/skills/" + id + "/versions/0:rollback", adminToken, Map.of());
    assertEquals(422, badVer.statusCode());
    var nonNum =
        request("POST", "/v1/skills/" + id + "/versions/abc:rollback", adminToken, Map.of());
    assertEquals(422, nonNum.statusCode());

    var rolled = request("POST", "/v1/skills/" + id + "/versions/1:rollback", adminToken, Map.of());
    assertEquals(200, rolled.statusCode(), rolled.body());
    var rolledMap = YamlUtil.parseMap(rolled.body());
    assertEquals(3, ((Number) rolledMap.get("version")).intValue());
    assertEquals("v1 instructions", rolledMap.get("content_md"));

    // Personal skills CRUD, versions, rollback & strict owner-only isolation (even from admin!)
    var pCreated =
        request(
            "POST",
            "/v1/me/skills",
            memberToken,
            Map.of(
                "slug",
                "bob-notes",
                "name",
                "Bob Notes",
                "content_md",
                "bob v1",
                "auto_attach",
                false));
    assertEquals(201, pCreated.statusCode(), pCreated.body());
    var pMap = YamlUtil.parseMap(pCreated.body());
    var pId = (String) pMap.get("id");
    assertEquals("person", pMap.get("scope"));

    assertEquals(200, request("GET", "/v1/me/skills", memberToken, null).statusCode());
    assertEquals(200, request("GET", "/v1/me/skills/" + pId, memberToken, null).statusCode());
    assertEquals(404, request("GET", "/v1/me/skills/" + pId, adminToken, null).statusCode());

    var pUpdated =
        request("PUT", "/v1/me/skills/" + pId, memberToken, Map.of("content_md", "bob v2"));
    assertEquals(200, pUpdated.statusCode());
    assertEquals(
        200, request("GET", "/v1/me/skills/" + pId + "/versions", memberToken, null).statusCode());
    var pRolled =
        request("POST", "/v1/me/skills/" + pId + "/versions/1:rollback", memberToken, Map.of());
    assertEquals(200, pRolled.statusCode());
    assertEquals("bob v1", YamlUtil.parseMap(pRolled.body()).get("content_md"));
    assertEquals(204, request("DELETE", "/v1/me/skills/" + pId, memberToken, null).statusCode());
  }

  @Test
  @SuppressWarnings("unchecked")
  void connectorHealthCheckAndPluginCatalogOverlayInstalledConnectors() throws Exception {
    oauthApps.upsertPositioned(
        "admin",
        ConnectorProviderKind.GOOGLE_WORKSPACE,
        new UpsertOAuthApp("gid", "gsecret", false, null, "https://sail.example.com"));
    connectors.createPositioned(
        "admin",
        new ai.singlr.sail.connector.ConnectorTypes.CreateConnector(
            "google-workspace",
            "Org Google Workspace",
            ai.singlr.sail.connector.ConnectorTypes.ConnectorScope.COMPANY,
            null,
            null,
            ConnectorProviderKind.GOOGLE_WORKSPACE,
            "ops@example.com",
            ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus.CONNECTED,
            Map.of(),
            Map.of("access_token", "ya29.test_token"),
            List.of("https://www.googleapis.com/auth/drive.readonly"),
            Map.of()));

    var orgConn =
        request(
            "POST",
            "/v1/connectors",
            adminToken,
            Map.of(
                "slug",
                "github",
                "name",
                "Org GitHub",
                "provider",
                "http_api",
                "config",
                Map.of("allowed_hosts", List.of("*.github.com")),
                "credentials",
                Map.of("token", "ghp_valid_token_12345")));
    assertEquals(201, orgConn.statusCode(), orgConn.body());
    var orgId = (String) YamlUtil.parseMap(orgConn.body()).get("id");

    var personalConn =
        request(
            "POST",
            "/v1/me/connectors",
            memberToken,
            Map.of(
                "slug",
                "linear-bob",
                "name",
                "Bob Linear",
                "provider",
                "http_api",
                "config",
                Map.of("allowed_hosts", List.of("*.linear.app")),
                "credentials",
                Map.of("token", "lin_api_secret_12345")));
    assertEquals(201, personalConn.statusCode(), personalConn.body());
    var personalId = (String) YamlUtil.parseMap(personalConn.body()).get("id");

    // Disable personal connector to cover error health check branch + last_error serialization
    request("PUT", "/v1/me/connectors/" + personalId, memberToken, Map.of("status", "disabled"));
    var failedTest =
        request("POST", "/v1/me/connectors/" + personalId + ":test", memberToken, Map.of());
    assertEquals(200, failedTest.statusCode(), failedTest.body());
    var failedBody = YamlUtil.parseMap(failedTest.body());
    assertEquals(false, failedBody.get("ok"));
    assertEquals("Connector is disabled.", failedBody.get("error"));

    // Successful health check on org wildcard connector + Seq header + recordUsed for last_used_at
    var okTest = request("POST", "/v1/connectors/" + orgId + ":test", adminToken, Map.of());
    assertEquals(200, okTest.statusCode(), okTest.body());
    assertTrue(okTest.headers().firstValue("Seq").isPresent(), "Seq header must be present");
    assertEquals(true, YamlUtil.parseMap(okTest.body()).get("ok"));
    connectors.recordUsed(orgId, Instant.parse("2026-12-21T06:01:00Z"), null);

    var catalog = request("GET", "/v1/plugins/catalog", memberToken, null);
    assertEquals(200, catalog.statusCode(), catalog.body());
    var catMap = YamlUtil.parseMap(catalog.body());
    var plugins = (List<Map<String, Object>>) catMap.get("plugins");
    var google =
        plugins.stream()
            .filter(p -> "google-workspace".equals(p.get("id")))
            .findFirst()
            .orElseThrow();
    assertEquals(true, google.get("oauth_configured"));
    var gh = plugins.stream().filter(p -> "github".equals(p.get("id"))).findFirst().orElseThrow();
    var ghInstalled = (List<Map<String, Object>>) gh.get("installed_connectors");
    assertEquals(1, ghInstalled.size());
    assertTrue(ghInstalled.getFirst().containsKey("last_used_at"));
    assertTrue(ghInstalled.getFirst().containsKey("last_checked_at"));
    var lin = plugins.stream().filter(p -> "linear".equals(p.get("id"))).findFirst().orElseThrow();
    var linInstalled = (List<Map<String, Object>>) lin.get("installed_connectors");
    assertEquals(1, linInstalled.size());
    assertTrue(linInstalled.getFirst().containsKey("last_error"));
  }

  @Test
  void personalMacPrepareTurnInstallsToHarnessSkillsDirAndPrunesOnlyManagedSkills()
      throws Exception {
    var workRoot = tempDir.resolve("mac-root");
    var exec = new PersonalMacComputerExecutor(workRoot);
    var tid = "01950000-0000-7000-8000-000000000123";
    exec.bringUp("acme", "ws-1", tid, "Mac Skills", false, Map.of());
    var ws = exec.workspaceDirectory("acme", "ws-1").orElseThrow();

    // Pre-existing user skill (no .sail-company-skill stamp) must survive both slug collision and
    // pruning without being overwritten or stamped
    var userSkillDir = ws.resolve(".claude/skills/user-custom");
    Files.createDirectories(userSkillDir);
    Files.writeString(userSkillDir.resolve("SKILL.md"), "user owned");

    exec.prepareTurn(
        "acme",
        "ws-1",
        tid,
        "claude-code",
        Map.of("company-one", "# One", "company-two", "# Two", "user-custom", "# Colliding"),
        "{\"mcpServers\":{}}");
    assertTrue(Files.isRegularFile(ws.resolve(".claude/skills/company-one/SKILL.md")));
    assertTrue(
        Files.isRegularFile(
            ws.resolve(".claude/skills/company-one/" + ProjectSkillInstaller.COMPANY_STAMP)));
    assertEquals("user owned", Files.readString(ws.resolve(".claude/skills/user-custom/SKILL.md")));
    assertFalse(
        Files.exists(
            ws.resolve(".claude/skills/user-custom/" + ProjectSkillInstaller.COMPANY_STAMP)));

    // Remove company-two on next prepare -> pruned while user-custom remains untouched
    exec.prepareTurn("acme", "ws-1", tid, "claude-code", Map.of("company-one", "# One"), null);
    assertTrue(Files.isRegularFile(ws.resolve(".claude/skills/company-one/SKILL.md")));
    assertFalse(Files.exists(ws.resolve(".claude/skills/company-two")));
    assertTrue(Files.isRegularFile(ws.resolve(".claude/skills/user-custom/SKILL.md")));

    // Codex harness installs into .agents/skills/
    exec.prepareTurn("acme", "ws-1", tid, "codex", Map.of("codex-skill", "# Codex"), null);
    assertTrue(Files.isRegularFile(ws.resolve(".agents/skills/codex-skill/SKILL.md")));
  }

  private HttpResponse<String> request(
      String method, String path, String token, Map<String, Object> body)
      throws IOException, InterruptedException {
    var builder =
        HttpRequest.newBuilder(URI.create(baseUrl + path))
            .header("Authorization", "Bearer " + token);
    if (body == null) {
      builder.method(method, HttpRequest.BodyPublishers.noBody());
    } else {
      builder.header("Content-Type", "application/json");
      builder.method(
          method,
          HttpRequest.BodyPublishers.ofString(YamlUtil.dumpJson(body), StandardCharsets.UTF_8));
    }
    return http.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }
}
