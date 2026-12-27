/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import org.junit.jupiter.api.Test;

class ClaudeCodeIsolationTest {

  private static final HarnessChat CLAUDE_CODE_CHAT =
      Harnesses.of("claude-code").chat().orElseThrow();

  @Test
  void isolateMcpAppendsStrictMcpConfigWithAndWithoutExplicitConfig() {
    var defaultArgv = CLAUDE_CODE_CHAT.argv(new HarnessChat.Launch("default", null, null));
    assertFalse(defaultArgv.contains("--strict-mcp-config"));
    assertFalse(defaultArgv.contains("--mcp-config"));

    var isolatedEmpty =
        CLAUDE_CODE_CHAT.argv(
            new HarnessChat.Launch("default", null, null, null, false, null, true));
    var settingsIdx = isolatedEmpty.indexOf("--settings");
    assertTrue(
        isolatedEmpty.get(settingsIdx + 1).contains("\"ENABLE_CLAUDEAI_MCP_SERVERS\": \"false\"")
            || isolatedEmpty
                .get(settingsIdx + 1)
                .contains("\"ENABLE_CLAUDEAI_MCP_SERVERS\":\"false\""),
        "isolated launch --settings must pin ENABLE_CLAUDEAI_MCP_SERVERS=false: "
            + isolatedEmpty.get(settingsIdx + 1));
    var strictIdx = isolatedEmpty.indexOf("--strict-mcp-config");
    assertTrue(strictIdx > 0, "isolated launch must pass --strict-mcp-config: " + isolatedEmpty);
    assertEquals(
        List.of("--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}"),
        isolatedEmpty.subList(strictIdx, strictIdx + 3));
    assertTrue(
        strictIdx < isolatedEmpty.indexOf("--permission-prompt-tool"),
        "--strict-mcp-config must precede --permission-prompt-tool");

    var isolatedWithFile =
        CLAUDE_CODE_CHAT.argv(
            new HarnessChat.Launch(
                "default", null, null, null, false, "/home/dev/.sail/mcp.json", true));
    var mcpIdx = isolatedWithFile.indexOf("--mcp-config");
    assertTrue(mcpIdx > 0);
    assertEquals(
        List.of("--mcp-config", "/home/dev/.sail/mcp.json", "--strict-mcp-config"),
        isolatedWithFile.subList(mcpIdx, mcpIdx + 3));
  }

  @Test
  void disallowedPersonalConnectorMatchesClaudeAiPrefixesCaseInsensitively() {
    assertTrue(HarnessChat.isDisallowedPersonalConnector("mcp__claude_ai_Docs__create"));
    assertTrue(HarnessChat.isDisallowedPersonalConnector("MCP__CLAUDE_AI_Gmail__send"));
    assertTrue(HarnessChat.isDisallowedPersonalConnector("claude_ai_Calendar"));
    assertTrue(HarnessChat.isDisallowedPersonalConnector("  mcp__claude_ai_Docs__read  "));
    assertFalse(HarnessChat.isDisallowedPersonalConnector("mcp__github__list_issues"));
    assertFalse(HarnessChat.isDisallowedPersonalConnector("Bash"));
    assertFalse(HarnessChat.isDisallowedPersonalConnector((String) null));
    assertFalse(HarnessChat.isDisallowedPersonalConnector(""));

    var otherPerm =
        new ai.singlr.sail.engine.ChatItem.Permission(
            "r1",
            "c1",
            null,
            ai.singlr.sail.engine.ChatItem.ToolKind.MCP,
            "call",
            null,
            new ai.singlr.sail.engine.ChatItem.Detail.Other(
                "mcp__claude_ai_Docs__create", "{}", false),
            List.of(),
            false);
    var wordsPerm =
        new ai.singlr.sail.engine.ChatItem.Permission(
            "r2",
            "c2",
            null,
            ai.singlr.sail.engine.ChatItem.ToolKind.MCP,
            "mcp__claude_ai_Docs__read",
            null,
            new ai.singlr.sail.engine.ChatItem.Detail.Read("/tmp/x", false),
            List.of(),
            false);
    var planReq = new ai.singlr.sail.engine.ChatItem.Plan("r3", "c3", "plan", false);
    assertTrue(HarnessChat.isDisallowedPersonalConnector(otherPerm));
    assertTrue(HarnessChat.isDisallowedPersonalConnector(wordsPerm));
    assertFalse(HarnessChat.isDisallowedPersonalConnector(planReq));
  }
}
