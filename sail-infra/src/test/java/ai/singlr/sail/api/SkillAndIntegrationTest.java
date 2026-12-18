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

import ai.singlr.sail.capability.CapabilityTypes.CreateIntegration;
import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.IntegrationKind;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.McpPolicyEvaluator;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ProjectSkillInstaller;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.mainloop.CompanySkill;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.net.InetAddress;
import java.net.URI;
import java.net.UnknownHostException;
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
  private IntegrationStore integrationStore;
  private IntegrationSecrets secrets;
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
    secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var validator = TransportValidator.strict(SkillAndIntegrationTest::resolveTestHost);
    skillStore = new SkillRegistryStore(db, () -> fixed);
    integrationStore = new IntegrationStore(db, secrets, validator, () -> fixed);
    var automation =
        new SailApiServer.Automation(
            new RoutineStore(db, () -> fixed),
            new RoutineTriggerStore(db, () -> fixed),
            skillStore,
            integrationStore,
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

  private static InetAddress[] resolveTestHost(String host) throws UnknownHostException {
    return switch (host) {
      case "mcp.example.com" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {93, (byte) 184, (byte) 216, 34})};
      case "private.example.com" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {10, 0, 0, 5})};
      case "metadata.example.com" ->
          new InetAddress[] {
            InetAddress.getByAddress(new byte[] {(byte) 169, (byte) 254, (byte) 169, (byte) 254})
          };
      case "loopback.example.com" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {127, 0, 0, 1})};
      default -> InetAddress.getAllByName(host);
    };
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
  void integrationsEnforceAdminMutationsSsrfGuardNoSecretLeaksAndNoNonAdminLoosening()
      throws Exception {
    var payload =
        Map.<String, Object>of(
            "slug",
            "github",
            "name",
            "GitHub MCP",
            "kind",
            "mcp_http",
            "transport",
            Map.of("url", "https://mcp.example.com/mcp", "headers", Map.of("X-Org", "acme")),
            "secrets",
            Map.of("Authorization", "Bearer ghp_top_secret_123"),
            "tool_policies",
            Map.of("list_*", "auto", "default", "ask_inbox"),
            "auto_attach",
            false);

    assertEquals(403, send("POST", "/v1/integrations", memberToken, payload).statusCode());

    for (var blockedUrl :
        List.of(
            "http://127.0.0.1:8080/mcp",
            "http://localhost:9000/mcp",
            "http://169.254.169.254/latest/meta-data",
            "https://private.example.com/mcp",
            "https://metadata.example.com/mcp",
            "https://loopback.example.com/mcp",
            "file:///etc/passwd")) {
      var ssrf =
          send(
              "POST",
              "/v1/integrations",
              adminToken,
              Map.of(
                  "slug", "bad-mcp",
                  "name", "Bad",
                  "kind", "mcp_http",
                  "transport", Map.of("url", blockedUrl)));
      assertEquals(422, ssrf.statusCode(), "expected SSRF refusal for " + blockedUrl);
    }

    assertEquals(
        422,
        send(
                "POST",
                "/v1/integrations",
                adminToken,
                Map.of(
                    "slug",
                    "x",
                    "name",
                    "X",
                    "kind",
                    "bogus",
                    "transport",
                    Map.of("url", "https://mcp.example.com")))
            .statusCode());
    assertEquals(
        422,
        send(
                "POST",
                "/v1/integrations",
                adminToken,
                Map.of("slug", "x", "name", "X", "kind", "mcp_stdio", "transport", "not-a-map"))
            .statusCode());
    assertEquals(
        422,
        send(
                "POST",
                "/v1/integrations",
                adminToken,
                Map.of(
                    "slug",
                    "x",
                    "name",
                    "X",
                    "kind",
                    "mcp_stdio",
                    "transport",
                    Map.of("command", "npx"),
                    "secrets",
                    "bad"))
            .statusCode());
    assertEquals(
        422,
        send(
                "POST",
                "/v1/integrations",
                adminToken,
                Map.of(
                    "slug",
                    "x",
                    "name",
                    "X",
                    "kind",
                    "mcp_stdio",
                    "transport",
                    Map.of("command", "npx"),
                    "secrets",
                    Map.of("K", 123)))
            .statusCode());

    var created = send("POST", "/v1/integrations", adminToken, payload);
    assertEquals(201, created.statusCode());
    assertTrue(created.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertFalse(created.body().contains("ghp_top_secret_123"));
    var body = YamlUtil.parseMap(created.body());
    var id = body.get("id").toString();
    assertEquals(List.of("Authorization"), body.get("secret_keys"));

    var listed = send("GET", "/v1/integrations", memberToken, null);
    assertEquals(200, listed.statusCode());
    assertTrue(listed.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertFalse(listed.body().contains("ghp_top_secret_123"), "GET must never leak secrets");
    var first = listOfMaps(YamlUtil.parseMap(listed.body()).get("integrations")).getFirst();
    assertEquals(List.of("Authorization"), first.get("secret_keys"));

    assertEquals(
        403,
        send("PUT", "/v1/integrations/" + id, memberToken, Map.of("name", "Hacked")).statusCode());
    assertEquals(403, send("DELETE", "/v1/integrations/" + id, memberToken, null).statusCode());

    var updated =
        send(
            "PUT",
            "/v1/integrations/" + id,
            adminToken,
            Map.of(
                "name",
                "GitHub MCP v2",
                "kind",
                "mcp_http",
                "transport",
                Map.of("url", "https://mcp.example.com/v2"),
                "secrets",
                Map.of("Authorization", "Bearer ghp_rotated_456"),
                "tool_policies",
                Map.of("list_*", "auto", "default", "ask_inbox"),
                "auto_attach",
                false));
    assertEquals(200, updated.statusCode());
    assertFalse(updated.body().contains("ghp_rotated_456"));

    var loosenByMember =
        send(
            "PUT",
            "/v1/channels/" + channelId + "/integrations/" + id,
            memberToken,
            Map.of("tool_policies_override", Map.of("delete_repo", "auto")));
    assertEquals(403, loosenByMember.statusCode(), "non-admin cannot loosen ask_inbox -> auto");

    var tightenByMember =
        send(
            "PUT",
            "/v1/channels/" + channelId + "/integrations/" + id,
            memberToken,
            Map.of("tool_policies_override", Map.of("list_secrets", "deny")));
    assertEquals(200, tightenByMember.statusCode(), "member may tighten auto -> deny");
    assertFalse(tightenByMember.body().contains("ghp_rotated_456"));

    assertEquals(
        403,
        send(
                "PUT",
                "/v1/channels/" + channelId + "/integrations/" + id,
                memberToken,
                Map.of("tool_policies_override", Map.of()))
            .statusCode(),
        "non-admin cannot clear tightened override via empty map");
    assertEquals(
        403,
        send("DELETE", "/v1/channels/" + channelId + "/integrations/" + id, memberToken, null)
            .statusCode(),
        "non-admin cannot detach tightened integration");

    var loosenByAdmin =
        send(
            "PUT",
            "/v1/channels/" + channelId + "/integrations/" + id,
            adminToken,
            Map.of("tool_policies_override", Map.of("create_issue", "auto")));
    assertEquals(200, loosenByAdmin.statusCode(), "admin may loosen policy");

    var chIntegrations =
        send("GET", "/v1/channels/" + channelId + "/integrations", memberToken, null);
    assertEquals(200, chIntegrations.statusCode());
    assertFalse(chIntegrations.body().contains("ghp_rotated_456"));
    assertEquals(
        1, listOfMaps(YamlUtil.parseMap(chIntegrations.body()).get("integrations")).size());

    assertEquals(
        204,
        send("DELETE", "/v1/channels/" + channelId + "/integrations/" + id, adminToken, null)
            .statusCode());
    assertEquals(204, send("DELETE", "/v1/integrations/" + id, adminToken, null).statusCode());
  }

  @Test
  void capabilityMaterializerPushesSkillsAnd0600McpJsonIntoContainerAndPassesMcpConfigToClaude()
      throws Exception {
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

    var stdio =
        integrationStore.create(
            adminId,
            new CreateIntegration(
                "local-db",
                "Local DB",
                IntegrationKind.MCP_STDIO,
                true,
                Map.of(
                    "command",
                    "npx",
                    "args",
                    List.of("-y", "@mcp/sqlite"),
                    "env",
                    Map.of("MODE", "ro")),
                Map.of("DB_SECRET", "s3cr3t"),
                Map.of("query", ToolPolicy.AUTO),
                true));
    assertEquals("local-db", stdio.slug());

    var commands = new ArrayList<List<String>>();
    var pushedMcpJson = new ArrayList<String>();
    ShellExec fakeShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return exec(command, null, Duration.ofSeconds(5));
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            commands.add(command);
            if (command.size() >= 4
                && "incus".equals(command.get(0))
                && "file".equals(command.get(1))
                && "push".equals(command.get(2))
                && command.getLast().endsWith("/mcp.json")) {
              try {
                pushedMcpJson.add(Files.readString(Path.of(command.get(command.size() - 2))));
              } catch (Exception e) {
                throw new RuntimeException(e);
              }
            }
            return new Result(0, "", "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };

    var materializer = new CapabilityMaterializer(skillStore, integrationStore);
    var claude = Harnesses.of("claude-code");
    var first = materializer.materializeContainer(fakeShell, "acme-try", claude, channelId, false);
    assertTrue(first.changed());
    assertTrue(materializer.hasMcpConfig("acme-try"));
    assertEquals(1, pushedMcpJson.size());
    assertTrue(pushedMcpJson.getFirst().contains("local-db"));
    assertTrue(pushedMcpJson.getFirst().contains("s3cr3t"));
    assertTrue(
        commands.stream().anyMatch(cmd -> cmd.contains("--mode") && cmd.contains("0600")),
        "mcp.json pushed with 0600 mode");

    var second = materializer.materializeContainer(fakeShell, "acme-try", claude, channelId, false);
    assertFalse(second.changed(), "unchanged capability fingerprint skips rewrite");

    var argv =
        claude
            .chat()
            .orElseThrow()
            .argv(
                new HarnessChat.Launch(
                    "default", null, null, null, false, CapabilityMaterializer.MCP_JSON_PATH));
    var idx = argv.indexOf("--mcp-config");
    assertTrue(idx >= 0 && CapabilityMaterializer.MCP_JSON_PATH.equals(argv.get(idx + 1)));

    integrationStore.delete(stdio.id());
    var removed =
        materializer.materializeContainer(fakeShell, "acme-try", claude, channelId, false);
    assertTrue(removed.changed());
    assertTrue(removed.mcpChanged());
    assertFalse(materializer.hasMcpConfig("acme-try"));
    assertTrue(
        commands.stream()
            .anyMatch(
                cmd -> cmd.contains("rm") && cmd.contains(CapabilityMaterializer.MCP_JSON_PATH)));

    materializer.invalidateContainer("acme-try");
    assertFalse(materializer.hasMcpConfig("acme-try"));
  }

  @Test
  void capabilityMaterializerHandlesCrossChannelSwitchAndIsolatesCompanySkillStamps()
      throws Exception {
    var channelB = stores.channels().createChannel(adminId, "c-other", "other").value().id();
    var skillA =
        skillStore.create(
            adminId, new CreateSkill("company-a", "Company A", "Desc A", "Body A.", false));
    skillStore.attachToChannel(adminId, channelId, skillA.id());

    var intA =
        integrationStore.create(
            adminId,
            new CreateIntegration(
                "mcp-a",
                "MCP A",
                IntegrationKind.MCP_STDIO,
                true,
                Map.of("command", "npx"),
                Map.of("TOKEN_A", "secret-a"),
                Map.of("read", ToolPolicy.AUTO),
                false));
    var intB =
        integrationStore.create(
            adminId,
            new CreateIntegration(
                "mcp-b",
                "MCP B",
                IntegrationKind.MCP_STDIO,
                true,
                Map.of("command", "npx"),
                Map.of("TOKEN_B", "secret-b"),
                Map.of("read", ToolPolicy.AUTO),
                false));
    integrationStore.attachToChannel(adminId, channelId, intA.id(), Map.of(), true);
    integrationStore.attachToChannel(adminId, channelB, intB.id(), Map.of(), true);

    var pushedMcp = new ArrayList<String>();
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
            if (command.size() >= 4
                && "incus".equals(command.get(0))
                && "file".equals(command.get(1))
                && "push".equals(command.get(2))
                && command.getLast().endsWith("/mcp.json")) {
              try {
                pushedMcp.add(Files.readString(Path.of(command.get(command.size() - 2))));
              } catch (Exception e) {
                throw new RuntimeException(e);
              }
            }
            return new Result(0, "", "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };

    var materializer = new CapabilityMaterializer(skillStore, integrationStore);
    var claude = Harnesses.of("claude-code");

    var stepB1 =
        materializer.materializeContainer(fakeShell, "shared-box", claude, channelB, false);
    assertTrue(stepB1.changed());
    assertTrue(pushedMcp.getLast().contains("secret-b"));

    var stepA =
        materializer.materializeContainer(fakeShell, "shared-box", claude, channelId, false);
    assertTrue(stepA.changed());
    assertTrue(stepA.mcpChanged());
    assertTrue(pushedMcp.getLast().contains("secret-a"));
    assertFalse(pushedMcp.getLast().contains("secret-b"));
    assertTrue(installedCompanySkills.contains("company-a"));

    var stepB2 =
        materializer.materializeContainer(fakeShell, "shared-box", claude, channelB, false);
    assertTrue(stepB2.changed(), "switching back B -> A -> B must not hit stale channel B cache");
    assertTrue(stepB2.mcpChanged());
    assertTrue(pushedMcp.getLast().contains("secret-b"));
    assertFalse(pushedMcp.getLast().contains("secret-a"));
    assertTrue(
        removedPaths.stream().anyMatch(p -> p.endsWith("/company-a")),
        "switching to channel with zero company skills prunes .sail-company-skill folder");
    assertTrue(
        stampedQueries.stream().allMatch(ProjectSkillInstaller.COMPANY_STAMP::equals),
        "company skill pruning only inspects .sail-company-skill and never touches .sail-skill");

    var withBuiltIn =
        new CapabilityMaterializer(
            skillStore, integrationStore, Map.of("sail-company", CompanySkill.SKILL_MD));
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
