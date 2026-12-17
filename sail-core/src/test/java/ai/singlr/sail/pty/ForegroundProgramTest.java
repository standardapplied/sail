/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import org.junit.jupiter.api.Test;

class ForegroundProgramTest {

  private static byte[] cmdline(String... args) {
    var sb = new StringBuilder();
    for (var arg : args) {
      sb.append(arg).append('\0');
    }
    return sb.toString().getBytes(StandardCharsets.UTF_8);
  }

  @Test
  void extractsBasenamesForBinariesAndRuntimeScripts() {
    assertEquals(
        new PtyMessage.Program("claude", ""),
        ForegroundProgram.fromCmdline(cmdline("/usr/local/bin/claude", "--resume", "secret")));
    assertEquals(
        new PtyMessage.Program("node", "codex.js"),
        ForegroundProgram.fromCmdline(
            cmdline(
                "/usr/bin/node",
                "/usr/local/lib/node_modules/@openai/codex/bin/codex.js",
                "--model",
                "o3")));
    assertEquals(
        new PtyMessage.Program("python3", "agent.py"),
        ForegroundProgram.fromCmdline(cmdline("/usr/bin/python3", "/opt/agents/agent.py")));
    assertEquals(
        new PtyMessage.Program("bun", "claude"),
        ForegroundProgram.fromCmdline(cmdline("bun", "/home/dev/.bun/bin/claude")));
    assertEquals(
        new PtyMessage.Program("sh", "tool.sh"),
        ForegroundProgram.fromCmdline(cmdline("/bin/sh", "/usr/local/bin/tool.sh")));
  }

  @Test
  void mapsPlainInteractiveShellsIncludingLoginDashToNone() {
    assertEquals(PtyMessage.Program.NONE, ForegroundProgram.fromCmdline(cmdline("-bash")));
    assertEquals(
        PtyMessage.Program.NONE, ForegroundProgram.fromCmdline(cmdline("/bin/bash", "-l")));
    assertEquals(PtyMessage.Program.NONE, ForegroundProgram.fromCmdline(cmdline("-zsh")));
    assertEquals(PtyMessage.Program.NONE, ForegroundProgram.fromCmdline(cmdline("/usr/bin/fish")));
    assertEquals(PtyMessage.Program.NONE, ForegroundProgram.fromCmdline(cmdline("dash")));
    assertEquals(PtyMessage.Program.NONE, ForegroundProgram.fromCmdline(cmdline("ash", "-i")));
    assertTrue(PtyMessage.Program.NONE.isEmpty());
  }

  @Test
  void dropsSecretBearingAndFlagArgv1Values() {
    assertEquals(
        new PtyMessage.Program("curl", ""),
        ForegroundProgram.fromCmdline(cmdline("curl", "--header=Authorization: Bearer sk-123")));
    assertEquals(
        new PtyMessage.Program("curl", ""),
        ForegroundProgram.fromCmdline(
            cmdline("curl", "https://user:secret@api.example.com/v1/items")));
    assertEquals(
        new PtyMessage.Program("env", ""),
        ForegroundProgram.fromCmdline(cmdline("env", "ANTHROPIC_API_KEY=sk-ant-123", "claude")));
    assertEquals(
        new PtyMessage.Program("psql", ""),
        ForegroundProgram.fromCmdline(cmdline("psql", "host=db password=supersecret")));
    assertEquals(
        new PtyMessage.Program("python3", ""),
        ForegroundProgram.fromCmdline(cmdline("python3", "-c", "print('secret')")));
  }

  @Test
  void handlesEmptyNullTrailingSlashesControlCharsAndLengthCap() {
    assertNull(ForegroundProgram.fromCmdline(null));
    assertNull(ForegroundProgram.fromCmdline(new byte[0]));
    assertNull(ForegroundProgram.fromCmdline(new byte[] {0, 0}));
    assertNull(ForegroundProgram.of("", "ignored"));
    assertNull(ForegroundProgram.of("///", ""));
    assertNull(ForegroundProgram.of("-", ""));
    assertEquals(
        new PtyMessage.Program("claude", "run.js"),
        ForegroundProgram.of("/usr/bin/claude///", "/opt/app/run.js/"));
    assertEquals(
        new PtyMessage.Program("claude", ""),
        ForegroundProgram.of("cl\u0007aude\n", "bad\u0001arg"));
    var longName = "a".repeat(200);
    assertEquals(
        ForegroundProgram.MAX_TOKEN_LENGTH, ForegroundProgram.of(longName, "").argv0().length());

    // Surrogate pair straddling MAX_TOKEN_LENGTH must not leave an unpaired high surrogate.
    var withSurrogate = "a".repeat(ForegroundProgram.MAX_TOKEN_LENGTH - 1) + "\uD83D\uDE80";
    var truncated = ForegroundProgram.of(withSurrogate, "").argv0();
    assertEquals(ForegroundProgram.MAX_TOKEN_LENGTH - 1, truncated.length());

    // setproctitle-style argv0 carrying spaces/secrets truncates at whitespace and drops '='
    // tokens.
    assertEquals(
        new PtyMessage.Program("worker", ""), ForegroundProgram.of("worker token=secret", ""));
    assertNull(ForegroundProgram.of("worker=secret", ""));
    assertNull(ForegroundProgram.of("https://user:pass@host", ""));
  }
}
