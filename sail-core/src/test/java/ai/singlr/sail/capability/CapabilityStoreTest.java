/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class CapabilityStoreTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private SkillRegistryStore skills;
  private IntegrationSecrets secrets;
  private String adminId;
  private String memberId;
  private String channelId;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fixed = Instant.parse("2026-06-08T10:00:00Z");
    var fdes = new FdeStore(db);
    var channels = new ChannelStore(db, new StreamLog(db, StreamLog.Listener.NONE));
    adminId = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    memberId = fdes.add("member", "Member", "member@example.com", "member").id();
    channelId = channels.createChannel(adminId, "c-cap", "eng").value().id();
    channels.addMember(adminId, channelId, memberId);
    secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    skills = new SkillRegistryStore(db, () -> fixed);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  private static InetAddress[] resolveHost(String host) throws UnknownHostException {
    return switch (host) {
      case "api.example.com" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {93, (byte) 184, (byte) 216, 34})};
      case "private.test" -> new InetAddress[] {InetAddress.getByAddress(new byte[] {10, 1, 2, 3})};
      case "linklocal.test" ->
          new InetAddress[] {
            InetAddress.getByAddress(new byte[] {(byte) 169, (byte) 254, (byte) 169, (byte) 254})
          };
      case "cgnat.test" -> new InetAddress[] {InetAddress.getByAddress(new byte[] {100, 64, 0, 1})};
      case "rfc1918.test" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {(byte) 172, 16, 0, 1})};
      case "home.test" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {(byte) 192, (byte) 168, 1, 1})};
      case "bench.test" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {(byte) 198, 18, 0, 1})};
      case "reserved.test" ->
          new InetAddress[] {InetAddress.getByAddress(new byte[] {(byte) 240, 0, 0, 1})};
      case "nat64.test" ->
          new InetAddress[] {
            InetAddress.getByAddress(
                new byte[] {0, 0x64, (byte) 0xFF, (byte) 0x9B, 0, 0, 0, 0, 0, 0, 0, 0, 10, 0, 0, 1})
          };
      case "sixtofour.test" ->
          new InetAddress[] {
            InetAddress.getByAddress(
                new byte[] {0x20, 0x02, 10, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1})
          };
      case "v4compat.test" ->
          new InetAddress[] {
            InetAddress.getByAddress(new byte[] {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10, 0, 0, 1})
          };
      default -> throw new UnknownHostException(host);
    };
  }

  @Test
  void secretsEncryptDecryptAndDetectTampering() {
    var blob = secrets.encrypt(Map.of("TOKEN", "abc123"));
    assertNotNull(blob);
    assertEquals(Map.of("TOKEN", "abc123"), secrets.decrypt(blob));
    assertEquals(List.of("TOKEN"), secrets.secretKeys(blob));
    assertNull(secrets.encrypt(Map.of()));
    assertEquals(Map.of(), secrets.decrypt(null));
    assertEquals(List.of(), secrets.secretKeys(null));

    var corrupt = new byte[] {2, 0, 0};
    assertThrows(IllegalStateException.class, () -> secrets.decrypt(corrupt));
  }

  @Test
  void transportValidatorGuardsAgainstSsrfAndControlChars() {
    var strict = TransportValidator.strict(CapabilityStoreTest::resolveHost);
    strict.validateHttpUrl("https://api.example.com/mcp");
    assertEquals(1, strict.resolveAndValidateHttpUrl("https://api.example.com/mcp").length);
    assertThrows(IllegalArgumentException.class, () -> strict.validateHttpUrl(null));

    for (var url :
        List.of(
            "http://localhost/mcp",
            "http://localhost./mcp",
            "https://foo.local./mcp",
            "https://service.internal./mcp",
            "https://private.test/mcp",
            "https://linklocal.test/mcp",
            "https://cgnat.test/mcp",
            "https://rfc1918.test/mcp",
            "https://home.test/mcp",
            "https://bench.test/mcp",
            "https://reserved.test/mcp",
            "https://nat64.test/mcp",
            "https://sixtofour.test/mcp",
            "https://v4compat.test/mcp",
            "https://unknown.test/mcp",
            "ftp://api.example.com/mcp",
            "https://api.example.com/mcp\r\nX-Injected: 1")) {
      assertThrows(IllegalArgumentException.class, () -> strict.validateHttpUrl(url), url);
    }

    var local = TransportValidator.forLocalTest(CapabilityStoreTest::resolveHost);
    local.validateHttpUrl("http://127.0.0.1:8080/mcp");
  }

  @Test
  void policyEvaluatorIsFailClosedAndDetectsLooseningIncludingDroppedKeys() {
    var policies =
        McpPolicyEvaluator.parsePolicyMap(
            Map.of("read_file", "auto", "write_*", "ask_inbox", "write_secret_*", "deny"));
    assertEquals(ToolPolicy.AUTO, McpPolicyEvaluator.evaluate(policies, "read_file"));
    assertEquals(ToolPolicy.ASK_INBOX, McpPolicyEvaluator.evaluate(policies, "write_doc"));
    assertEquals(ToolPolicy.DENY, McpPolicyEvaluator.evaluate(policies, "write_secret_key"));
    assertEquals(ToolPolicy.ASK_INBOX, McpPolicyEvaluator.evaluate(policies, "other_tool"));
    assertTrue(McpPolicyEvaluator.loosens(policies, Map.of("write_doc", ToolPolicy.AUTO)));
    assertFalse(McpPolicyEvaluator.loosens(policies, Map.of("read_file", ToolPolicy.DENY)));

    var tightened = McpPolicyEvaluator.merge(policies, Map.of("read_file", ToolPolicy.DENY));
    assertTrue(
        McpPolicyEvaluator.loosensEffective(tightened, policies),
        "dropping a tightened key back to base AUTO is loosening");
    assertEquals("gh", McpPolicyEvaluator.parseMcpTool("gh:list").orElseThrow().integrationSlug());
    assertEquals("gh", McpPolicyEvaluator.parseMcpTool("gh/list").orElseThrow().integrationSlug());
    assertTrue(McpPolicyEvaluator.parseMcpTool("plain").isEmpty());
  }

  @Test
  void skillFrontmatterEscapesNewlinesRejectsMalformedAndManagesChannelAttachments() {
    var escaped =
        skills.create(
            adminId,
            new CreateSkill(
                "escaped-skill",
                "Escaped",
                "Line 1\nname: evil\nLine 2",
                "Follow these instructions.",
                true));
    var rendered =
        SkillRegistryStore.renderSkillMd(
            escaped.slug(), escaped.name(), escaped.description(), escaped.contentMd());
    assertTrue(rendered.contains("\\n"));

    assertThrows(
        IllegalArgumentException.class,
        () ->
            skills.create(
                adminId,
                new CreateSkill("bad-frontmatter", "Bad", "Desc", "---\nnot-closed\nbody", false)));

    var optSkill =
        skills.create(
            adminId, new CreateSkill("opt-skill", "Opt", "Desc", "Opt instructions", false));
    assertThrows(
        MessagingConflictException.class,
        () -> skills.create(adminId, new CreateSkill("opt-skill", "Dup", "", "x", false)));

    var updatedSkill =
        skills.update(adminId, optSkill.id(), new UpdateSkill("Opt v2", null, "New body", null));
    assertEquals(2, updatedSkill.version());
    assertEquals(2, skills.list().size());

    skills.attachToChannel(memberId, channelId, optSkill.id());
    assertEquals(1, skills.channelSkillsPositioned(memberId, channelId).value().size());
    assertEquals(2, skills.effectiveForChannel(channelId).size());
    skills.detachFromChannel(memberId, channelId, optSkill.id());
    assertEquals(1, skills.effectiveForChannel(channelId).size());
    skills.delete(escaped.id());
  }
}
