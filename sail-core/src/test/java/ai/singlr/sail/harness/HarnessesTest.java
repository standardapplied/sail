/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import org.junit.jupiter.api.Test;

class HarnessesTest {

  private static final Harness CLAUDE_CODE = Harnesses.of("claude-code");
  private static final Harness CODEX = Harnesses.of("codex");

  @Test
  void anAgentIsCalledWhatItsHarnessGoesByAndAnUnknownOneItsOwnName() {
    assertEquals(
        List.of("Claude Code", "Codex CLI", "aider"),
        List.of(
            Harnesses.displayName("claude-code"),
            Harnesses.displayName("codex"),
            Harnesses.displayName("aider")));
  }

  @Test
  void ofResolvesClaudeCode() {
    assertEquals("claude-code", CLAUDE_CODE.yamlName());
    assertEquals("claude", CLAUDE_CODE.binaryName());
    assertTrue(CLAUDE_CODE.installCommand().contains("claude.ai/install.sh"));
  }

  @Test
  void ofResolvesCodex() {
    assertEquals("codex", CODEX.yamlName());
    assertEquals("codex", CODEX.binaryName());
    assertTrue(
        CODEX.installCommand().contains("chatgpt.com/codex/install.sh"),
        "Codex installs via the native script, not npm");
    assertTrue(CODEX.installCommand().contains("CODEX_NON_INTERACTIVE=1"));
  }

  @Test
  void ofThrowsOnUnknown() {
    var ex = assertThrows(IllegalArgumentException.class, () -> Harnesses.of("unknown-agent"));

    assertTrue(ex.getMessage().contains("Unknown agent CLI"));
    assertTrue(ex.getMessage().contains("unknown-agent"));
    assertTrue(ex.getMessage().contains("claude-code, codex, antigravity"));
  }

  @Test
  void theDefaultIsClaudeCodeAndListsItFirst() {
    assertSame(CLAUDE_CODE, Harnesses.DEFAULT);
    assertEquals(List.of(CLAUDE_CODE, CODEX, Harnesses.of("antigravity")), Harnesses.all());
    assertEquals(List.of("claude-code", "codex", "antigravity"), Harnesses.names());
  }

  @Test
  void bothAgentsInstallViaNativeScript() {
    assertTrue(CLAUDE_CODE.installCommand().startsWith("curl "));
    assertTrue(CODEX.installCommand().startsWith("curl "));
    assertFalse(CODEX.installCommand().contains("npm"));
  }

  @Test
  void displayNames() {
    assertEquals("Claude Code", CLAUDE_CODE.displayName());
    assertEquals("Codex CLI", CODEX.displayName());
  }

  @Test
  void capabilitiesAreAnswersNotNames() {
    assertEquals(3000, CLAUDE_CODE.loginTunnelPort().orElseThrow());
    assertTrue(CODEX.loginTunnelPort().isEmpty());
    assertEquals(
        "Type /rc inside Claude Code to connect from your phone via Remote Control.",
        CLAUDE_CODE.interactiveTip().orElseThrow());
    assertTrue(CODEX.interactiveTip().isEmpty());
    assertEquals(".claude/skills/", CLAUDE_CODE.skillsDir());
    assertEquals(".agents/skills/", CODEX.skillsDir());
  }
}
