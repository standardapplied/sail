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

import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.McpPolicyEvaluator;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ProjectSkillInstaller;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.mainloop.CompanySkill;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class SkillAndIntegrationTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private MessagingRouter.Stores stores;
  private SkillRegistryStore skillStore;
  private SailApiServer server;
  private HttpClient client;
  private String adminId;
  private String adminToken;
  private String memberId;
  private String memberToken;
  private String viewerToken;
  private String channelId;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fixed = Instant.parse("2026-06-08T09:00:00Z");
    var hub = new StreamHub(StreamHub.Limits.DEFAULT);
    stores = MessagingRouter.Stores.open(db, hub, () -> fixed);
    skillStore = new SkillRegistryStore(db, () -> fixed);
    var automation =
        new SailApiServer.Automation(
            new RoutineStore(db, () -> fixed),
            new RoutineTriggerStore(db, () -> fixed),
            skillStore,
            RateLimiter.perMinute(30, 10),
            null,
            null);
    server =
        new SailApiServer(
            "127.0.0.1",
            0,
            new TestOperations(),
            TestAuth.sessions(db),
            null,
            null,
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(
                SailApiServer.Messaging.of(
                    stores,
                    MessagingRouter.Turns.none(stores),
                    Environments.withoutEngine(stores),
                    automation)));
    server.start();
    client = HttpClient.newHttpClient();

    var tokens = new TokenStore(db);
    var admin = stores.fdes().add("boss", "Boss", "boss@example.com", "admin");
    adminId = admin.id();
    adminToken = tokens.create("tok-boss", "admin", adminId, null).token();
    var member = stores.fdes().add("ada", "Ada", "ada@example.com", "member");
    memberId = member.id();
    memberToken = tokens.create("tok-ada", "member", memberId, null).token();
    var viewer = stores.fdes().add("view", "View", "view@example.com", "viewer");
    viewerToken = tokens.create("tok-view", "viewer", viewer.id(), null).token();
    channelId = stores.channels().createChannel(adminId, "c-eng", "eng").value().id();
    stores.channels().addMember(adminId, channelId, memberId);
  }

  @AfterEach
  void tearDown() {
    client.close();
    server.close();
    db.close();
  }

  @Test
  void secretsRoundTripAndKeyFilePermissionsAre0600() throws Exception {
    var keyFile = tempDir.resolve("custom.key");
    var store = IntegrationSecrets.at(keyFile);
    var blob = store.encrypt(Map.of("GITHUB_TOKEN", "ghp_super_secret", "ORG", "acme"));
    assertNotNull(blob);
    assertTrue(Files.exists(keyFile));
    assertEquals(32, Files.readAllBytes(keyFile).length);
    if (keyFile.getFileSystem().supportedFileAttributeViews().contains("posix")) {
      assertEquals(
          "rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(keyFile)));
    }
    var reloaded = IntegrationSecrets.at(keyFile);
    assertEquals(Map.of("GITHUB_TOKEN", "ghp_super_secret", "ORG", "acme"), reloaded.decrypt(blob));
    assertEquals(List.of("GITHUB_TOKEN", "ORG"), reloaded.secretKeys(blob));
    assertNull(store.encrypt(Map.of()));
    assertEquals(Map.of(), store.decrypt(null));

    var tampered = blob.clone();
    tampered[tampered.length - 1] ^= 0x01;
    assertThrows(IllegalStateException.class, () -> reloaded.decrypt(tampered));
  }

  @Test
  void failClosedMcpPolicyEvaluatorFollowsExactLongestPrefixDefaultThenAskInbox() {
    var policies =
        Map.of(
            "list_issues", ToolPolicy.AUTO,
            "list_*", ToolPolicy.ASK_INBOX,
            "list_private_*", ToolPolicy.DENY,
            "default", ToolPolicy.DENY);
    assertEquals(ToolPolicy.AUTO, McpPolicyEvaluator.evaluate(policies, "list_issues"));
    assertEquals(ToolPolicy.DENY, McpPolicyEvaluator.evaluate(policies, "list_private_repos"));
    assertEquals(ToolPolicy.ASK_INBOX, McpPolicyEvaluator.evaluate(policies, "list_prs"));
    assertEquals(ToolPolicy.DENY, McpPolicyEvaluator.evaluate(policies, "delete_repo"));
    assertEquals(ToolPolicy.ASK_INBOX, McpPolicyEvaluator.evaluate(Map.of(), "anything"));
    assertEquals(ToolPolicy.ASK_INBOX, McpPolicyEvaluator.evaluate(null, "anything"));

    assertTrue(
        McpPolicyEvaluator.loosens(
            Map.of("default", ToolPolicy.ASK_INBOX), Map.of("send_email", ToolPolicy.AUTO)));
    assertTrue(
        McpPolicyEvaluator.loosens(
            Map.of("delete_*", ToolPolicy.DENY), Map.of("delete_repo", ToolPolicy.ASK_INBOX)));
    assertFalse(
        McpPolicyEvaluator.loosens(
            Map.of("list_*", ToolPolicy.AUTO), Map.of("list_secret", ToolPolicy.DENY)));
    assertFalse(
        McpPolicyEvaluator.loosens(
            Map.of("list_*", ToolPolicy.ASK_INBOX), Map.of("list_*", ToolPolicy.ASK_INBOX)));

    var parsed = McpPolicyEvaluator.parseMcpTool("mcp__github__list_issues").orElseThrow();
    assertEquals("github", parsed.integrationSlug());
    assertEquals("list_issues", parsed.toolName());
  }

  @Test
  void skillCrudChannelAttachmentsAndValidationWorkOverHttp() throws Exception {
    assertEquals(401, send("GET", "/v1/skills", null, null).statusCode());
    assertEquals(404, send("GET", "/v1/skills/missing/extra", memberToken, null).statusCode());
    assertEquals(404, send("GET", "/v1/skills/missing", memberToken, null).statusCode());
    assertEquals(405, send("PATCH", "/v1/skills", memberToken, Map.of()).statusCode());
    assertEquals(403, send("POST", "/v1/skills", viewerToken, Map.of()).statusCode());
    assertEquals(
        403,
        send(
                "POST",
                "/v1/skills",
                memberToken,
                Map.of("slug", "member-skill", "name", "No", "content_md", "hi"))
            .statusCode(),
        "company-wide skill mutations are admin-only");
    assertEquals(
        422,
        send(
                "POST",
                "/v1/skills",
                adminToken,
                Map.of("slug", "ok", "name", "Ok", "content_md", "hi", "auto_attach", "yes"))
            .statusCode());
    assertEquals(
        422,
        send(
                "POST",
                "/v1/skills",
                adminToken,
                Map.of("slug", "bad-fm", "name", "Bad", "content_md", "---\nunclosed\nbody"))
            .statusCode(),
        "malformed SKILL.md frontmatter is rejected at write time");

    var created =
        send(
            "POST",
            "/v1/skills",
            adminToken,
            Map.of(
                "slug", "code-review",
                "name", "Code Review",
                "description", "Review checklist",
                "content_md", "# Checklist\nCheck tests.",
                "auto_attach", false));
    assertEquals(201, created.statusCode());
    var body = YamlUtil.parseMap(created.body());
    var id = body.get("id").toString();
    assertEquals(1, body.get("version"));

    var dup =
        send(
            "POST",
            "/v1/skills",
            adminToken,
            Map.of("slug", "code-review", "name", "Dup", "content_md", "dup"));
    assertEquals(409, dup.statusCode());

    var fetched = send("GET", "/v1/skills/" + id, memberToken, null);
    assertEquals(200, fetched.statusCode());
    assertTrue(fetched.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertEquals("code-review", YamlUtil.parseMap(fetched.body()).get("slug"));

    var listed = send("GET", "/v1/skills", memberToken, null);
    assertEquals(200, listed.statusCode());
    assertTrue(listed.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertEquals(1, listOfMaps(YamlUtil.parseMap(listed.body()).get("skills")).size());

    assertEquals(
        403,
        send("PUT", "/v1/skills/" + id, memberToken, Map.of("name", "Hijack")).statusCode(),
        "non-admin cannot update company skill");
    assertEquals(
        403,
        send("DELETE", "/v1/skills/" + id, memberToken, null).statusCode(),
        "non-admin cannot delete company skill");

    var updated =
        send(
            "PUT",
            "/v1/skills/" + id,
            adminToken,
            Map.of("content_md", "# Checklist v2\nCheck tests and security.", "auto_attach", true));
    assertEquals(200, updated.statusCode());
    assertEquals(2, YamlUtil.parseMap(updated.body()).get("version"));

    var attached = send("PUT", "/v1/channels/" + channelId + "/skills/" + id, memberToken, null);
    assertEquals(200, attached.statusCode());
    var chSkills = send("GET", "/v1/channels/" + channelId + "/skills", memberToken, null);
    assertEquals(200, chSkills.statusCode());
    assertEquals(1, listOfMaps(YamlUtil.parseMap(chSkills.body()).get("skills")).size());

    assertEquals(
        204,
        send("DELETE", "/v1/channels/" + channelId + "/skills/" + id, memberToken, null)
            .statusCode());
    assertEquals(204, send("DELETE", "/v1/skills/" + id, adminToken, null).statusCode());
    assertEquals(404, send("GET", "/v1/skills/" + id, memberToken, null).statusCode());
  }

  @Test
  void legacyIntegrationsRouteReturnsEmptyCompatibilityListAndRejectsWrites() throws Exception {
    var listed = send("GET", "/v1/integrations", memberToken, null);
    assertEquals(200, listed.statusCode());
    assertTrue(listed.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertEquals(List.of(), listOfMaps(YamlUtil.parseMap(listed.body()).get("integrations")));
    assertEquals(405, send("POST", "/v1/integrations", adminToken, Map.of()).statusCode());
    assertEquals(
        404,
        send("GET", "/v1/channels/" + channelId + "/integrations", memberToken, null).statusCode());
  }

  @Test
  void capabilityMaterializerPushesSkillsAndCleansLegacyMcpJson() throws Exception {
    skillStore.create(
        adminId,
        new CreateSkill(
            "company-style", "Company Style", "Style guide", "Always write tests.", true));
    var attachedSkill =
        skillStore.create(
            adminId,
            new CreateSkill(
                "deploy-guide", "Deploy Guide", "Deploy steps", "Run checks first.", false));
    skillStore.attachToChannel(adminId, channelId, attachedSkill.id());

    var commands = new ArrayList<List<String>>();
    ShellExec fakeShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return exec(command, null, Duration.ofSeconds(5));
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            commands.add(command);
            return new Result(0, "", "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };

    var materializer = new CapabilityMaterializer(skillStore);
    var claude = Harnesses.of("claude-code");
    var first = materializer.materializeContainer(fakeShell, "acme-try", claude, channelId, false);
    assertTrue(first.changed());
    assertTrue(
        commands.stream()
            .anyMatch(
                cmd -> cmd.contains("rm") && cmd.contains(CapabilityMaterializer.MCP_JSON_PATH)),
        "materialization cleans any stale legacy mcp.json");

    var second = materializer.materializeContainer(fakeShell, "acme-try", claude, channelId, false);
    assertFalse(second.changed(), "unchanged capability fingerprint skips rewrite");

    materializer.invalidateContainer("acme-try");
    var afterInvalidate =
        materializer.materializeContainer(fakeShell, "acme-try", claude, channelId, false);
    assertTrue(afterInvalidate.changed());
  }

  @Test
  void capabilityMaterializerHandlesCrossChannelSwitchAndIsolatesCompanySkillStamps()
      throws Exception {
    var channelB = stores.channels().createChannel(adminId, "c-other", "other").value().id();
    var skillA =
        skillStore.create(
            adminId, new CreateSkill("company-a", "Company A", "Desc A", "Body A.", false));
    skillStore.attachToChannel(adminId, channelId, skillA.id());

    var stampedQueries = new ArrayList<String>();
    var removedPaths = new ArrayList<String>();
    var installedCompanySkills = new ArrayList<String>();
    ShellExec fakeShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return exec(command, null, Duration.ofSeconds(5));
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            var joined = String.join(" ", command);
            if (joined.contains(ProjectSkillInstaller.COMPANY_STAMP)
                && command.contains("sh")
                && command.getLast().equals(ProjectSkillInstaller.COMPANY_STAMP)) {
              stampedQueries.add(command.getLast());
              return new Result(0, String.join("\n", installedCompanySkills), "");
            }
            if (joined.contains("flock") && joined.contains(ProjectSkillInstaller.COMPANY_STAMP)) {
              var folder = command.get(command.indexOf("sh") + 4);
              var name = folder.substring(folder.lastIndexOf('/') + 1);
              if (!installedCompanySkills.contains(name)) {
                installedCompanySkills.add(name);
              }
            }
            if (command.contains("rm") && command.contains("-rf")) {
              var target = command.getLast();
              removedPaths.add(target);
              installedCompanySkills.remove(target.substring(target.lastIndexOf('/') + 1));
            }
            return new Result(0, "", "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };

    var materializer = new CapabilityMaterializer(skillStore);
    var claude = Harnesses.of("claude-code");

    var stepB1 =
        materializer.materializeContainer(fakeShell, "shared-box", claude, channelB, false);
    assertTrue(stepB1.changed());

    var stepA =
        materializer.materializeContainer(fakeShell, "shared-box", claude, channelId, false);
    assertTrue(stepA.changed());
    assertTrue(installedCompanySkills.contains("company-a"));

    var stepB2 =
        materializer.materializeContainer(fakeShell, "shared-box", claude, channelB, false);
    assertTrue(stepB2.changed(), "switching back B -> A -> B must not hit stale channel B cache");
    assertTrue(
        removedPaths.stream().anyMatch(p -> p.endsWith("/company-a")),
        "switching to channel with zero company skills prunes .sail-company-skill folder");
    assertTrue(
        stampedQueries.stream().allMatch(ProjectSkillInstaller.COMPANY_STAMP::equals),
        "company skill pruning only inspects .sail-company-skill and never touches .sail-skill");

    var withBuiltIn =
        new CapabilityMaterializer(skillStore, Map.of("sail-company", CompanySkill.SKILL_MD));
    var builtInOutcome =
        withBuiltIn.materializeContainer(fakeShell, "built-in-box", claude, channelB, false);
    assertTrue(builtInOutcome.changed());
    assertTrue(installedCompanySkills.contains("sail-company"));
    assertFalse(
        withBuiltIn
            .materializeContainer(fakeShell, "built-in-box", claude, channelB, false)
            .changed());
  }

  private HttpResponse<String> send(
      String method, String path, String token, Map<String, Object> body) throws Exception {
    var json = body == null ? null : YamlUtil.dumpJson(body);
    var publisher =
        json == null
            ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.ofString(json);
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .method(method, publisher);
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    if (json != null) {
      builder.header("Content-Type", "application/json");
    }
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  @SuppressWarnings("unchecked")
  private static List<Map<String, Object>> listOfMaps(Object raw) {
    return (List<Map<String, Object>>) raw;
  }
}
