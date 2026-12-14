/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Sail;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.nio.charset.StandardCharsets;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.parallel.Execution;
import org.junit.jupiter.api.parallel.ExecutionMode;
import picocli.CommandLine;

/**
 * CLI wiring tests for active commands: project, host, agent, fde, server. Tests verify picocli
 * registration, help output, and argument validation.
 */
@Execution(ExecutionMode.SAME_THREAD)
class LifecycleCommandTest {

  private PrintStream originalOut;
  private PrintStream originalErr;
  private ByteArrayOutputStream capturedOut;
  private ByteArrayOutputStream capturedErr;

  @BeforeEach
  void captureStreams() {
    originalOut = System.out;
    originalErr = System.err;
    capturedOut = new ByteArrayOutputStream();
    capturedErr = new ByteArrayOutputStream();
    System.setOut(new PrintStream(capturedOut));
    System.setErr(new PrintStream(capturedErr));
  }

  @AfterEach
  void restoreStreams() {
    System.setOut(originalOut);
    System.setErr(originalErr);
  }

  @Test
  void projectListHelpShowsOptions() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("project", "list", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("--json"));
    assertTrue(output.contains("List the projects in the catalog"));
  }

  @Test
  void projectDestroyHelpShowsOptions() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("project", "destroy", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("--dry-run"));
    assertTrue(output.contains("--yes"));
    assertTrue(output.contains("--json"));
    assertTrue(output.contains("Destroy a project"));
  }

  @Test
  void projectDestroyWithNoNameShowsError() {
    var cmd = new CommandLine(new Sail());
    cmd.setOut(new PrintWriter(new StringWriter()));
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exitCode = cmd.execute("project", "destroy");

    assertNotEquals(0, exitCode);
  }

  @Test
  void projectDestroyNonDryRunWithoutRootFails() {
    var cmd = new CommandLine(new Sail());
    cmd.setExecutionExceptionHandler((ex, cl, pr) -> 1);

    var exitCode = cmd.execute("project", "destroy", "test-proj", "--yes");

    assertNotEquals(0, exitCode);
    var errOutput = capturedErr.toString(StandardCharsets.UTF_8);
    assertTrue(errOutput.contains("Root privileges required"), "Should require root");
  }

  @Test
  void agentHelpShowsLoginSubcommand() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("agent", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("login"), "Should list 'login' subcommand");
    assertFalse(output.contains("launch"), "launch was retired");
  }

  @Test
  void sailHelpListsCoreCommands() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("host"), "Should list 'host' command");
    assertTrue(output.contains("project"), "Should list 'project' command");
    assertTrue(output.contains("agent"), "Should list 'agent' command");
    assertTrue(output.contains("fde"), "Should list 'fde' command");
    assertTrue(output.contains("server"), "Should list 'server' command");
    assertFalse(output.lines().anyMatch(line -> line.strip().startsWith("spec ")));
    assertFalse(output.lines().anyMatch(line -> line.strip().startsWith("events ")));
  }

  @Test
  void projectHelpListsActiveSubcommands() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("project", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("create"), "Should list 'create' subcommand");
    assertTrue(output.contains("list"), "Should list 'list' subcommand");
    assertTrue(output.contains("destroy"), "Should list 'destroy' subcommand");
    assertTrue(output.contains("config"), "Should list 'config' subcommand");
    assertTrue(output.contains("template"), "Should list 'template' subcommand");
    assertTrue(output.contains("workspace"), "Should list 'workspace' subcommand");
  }

  @Test
  void projectConfigHelpShowsOptions() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("project", "config", "show", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("--json"));
    assertFalse(output.contains("--file"));
    assertTrue(output.contains("Show a project's definition"));
  }

  @Test
  void projectConfigWithNoNameShowsError() {
    var cmd = new CommandLine(new Sail());
    cmd.setOut(new PrintWriter(new StringWriter()));
    cmd.setErr(new PrintWriter(new StringWriter()));

    var exitCode = cmd.execute("project", "config", "show");

    assertNotEquals(0, exitCode);
  }

  @Test
  void hostStatusHelpShowsOptions() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("host", "status", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("--json"));
    assertTrue(output.contains("Show server health"));
  }

  @Test
  void hostHelpListsAllSubcommands() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("host", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("init"), "Should list 'init' subcommand");
    assertTrue(output.contains("status"), "Should list 'status' subcommand");
    assertFalse(
        output.lines().anyMatch(line -> line.strip().startsWith("update ")),
        "host packages are the operator's: " + output);
  }

  @Test
  void hostInitHelpShowsJsonOption() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("host", "init", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertTrue(output.contains("--json"));
    assertTrue(output.contains("--dry-run"));
  }

  @Test
  void projectConfigHelpDoesNotShowRegenContext() {
    var cmd = new CommandLine(new Sail());
    var sw = new StringWriter();
    cmd.setOut(new PrintWriter(sw));

    var exitCode = cmd.execute("project", "config", "--help");

    assertEquals(0, exitCode);
    var output = sw.toString();
    assertFalse(output.contains("--regen-context"), "Should not show removed --regen-context flag");
  }
}
