/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.api.ApiException;
import ai.singlr.sail.api.ErrorCode;
import ai.singlr.sail.engine.Child;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.lang.management.ManagementFactory;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import picocli.CommandLine;

class MainTest {

  @Test
  void aServerInAProcessMainSetsUpKeepsAnIdleConnectionTenMinutes() throws Exception {
    var command = new ArrayList<String>();
    command.add(Path.of(System.getProperty("java.home"), "bin", "java").toString());
    ManagementFactory.getRuntimeMXBean().getInputArguments().stream()
        .filter(argument -> argument.startsWith("-javaagent:"))
        .forEach(command::add);
    command.addAll(
        List.of("-cp", System.getProperty("java.class.path"), IdleProbe.class.getName()));

    var probed = Child.run(new ProcessBuilder(command));

    assertEquals(
        List.of(0, "timeout=600\n"), List.of(probed.exit(), probed.stdout()), probed.stderr());
  }

  private static CommandLine withCapturedErr(StringWriter err) {
    var cmd = new CommandLine(new Sail());
    cmd.setErr(new PrintWriter(err));
    cmd.setColorScheme(CommandLine.Help.defaultColorScheme(CommandLine.Help.Ansi.OFF));
    return cmd;
  }

  @Test
  void reportPrintsTheMessageAndReturnsNonZero() {
    var err = new StringWriter();
    var code =
        Main.report(new IllegalStateException("boom: run sail host init"), withCapturedErr(err));
    assertEquals(1, code);
    assertTrue(err.toString().contains("boom: run sail host init"), err.toString());
  }

  @Test
  void reportFollowsARefusalWithItsFix() {
    var err = new StringWriter();
    var code =
        Main.report(
            new ApiException(ErrorCode.CONFLICT, "The project changed.", "Reload and try again."),
            withCapturedErr(err));
    assertEquals(1, code);
    assertTrue(err.toString().contains("The project changed."), err.toString());
    assertTrue(err.toString().contains("Reload and try again."), err.toString());
  }

  @Test
  void reportFollowsAnAccessRefusalWithItsFix() {
    var err = new StringWriter();
    var code =
        Main.report(
            new AccessRefused(
                new Refusal(Refusal.Kind.ADMIN_ONLY, "Renaming is an admin's.", "Ask an admin.")),
            withCapturedErr(err));
    assertEquals(1, code);
    assertTrue(err.toString().contains("Renaming is an admin's."), err.toString());
    assertTrue(err.toString().contains("Ask an admin."), err.toString());
  }

  @Test
  void reportFallsBackToTheTypeWhenTheMessageIsBlank() {
    var err = new StringWriter();
    var code = Main.report(new IllegalStateException(), withCapturedErr(err));
    assertEquals(1, code);
    assertFalse(err.toString().isBlank());
    assertTrue(err.toString().contains("IllegalStateException"), err.toString());
  }

  @Test
  void anAccountThatDoesNotOwnTheBoxIsToldItsCommandWithSudo() {
    assertEquals(
        "sail-api on this box runs as root, so dev's sail would see none of its specs, projects or"
            + " FDEs. Run it with sudo: sudo sail project create a --description 'b c'",
        Main.refusal("dev", new String[] {"project", "create", "a", "--description", "b c"}));
    assertEquals(
        "sail-api on this box runs as root, so dev's sail would see none of its specs, projects or"
            + " FDEs. Run it with sudo: sudo sail",
        Main.refusal("dev", new String[0]));
  }

  @Test
  void onlyHelpAndTheVersionAreExemptFromTheRefusal() {
    for (var flag : List.of("--version", "-V", "--help", "-h")) {
      assertTrue(Main.exempt(new String[] {flag}), flag);
    }
    assertTrue(Main.exempt(new String[] {"project", "list", "--help"}));
    assertFalse(Main.exempt(new String[] {"project", "list"}));
    assertFalse(Main.exempt(new String[] {"migrate"}));
    assertFalse(Main.exempt(new String[0]));
  }

  @Test
  void aHelpFlagPicocliPassesOnAsAnArgumentIsNoExemption() {
    assertFalse(
        Main.exempt(
            new String[] {"session", "new", "acme", "--", "sh", "-c", "touch /tmp/x", "--help"}));
    assertFalse(Main.exempt(new String[] {"project", "list", "--no-such-flag"}));
  }

  /** What only this machine runs is never refused for whose box it is. */
  @Test
  void anAccountThatDoesNotOwnTheBoxStillRunsItsOwnTerminalHostAndItsVerbs() {
    assertFalse(Main.refuses(new String[] {"_pty-host", "--local"}));
    assertFalse(Main.refuses(new String[] {"_pty-child", "--exit", "/tmp/x", "--", "sh"}));
    assertFalse(Main.refuses(new String[] {"_pty-selftest"}));
    assertFalse(Main.refuses(new String[] {"_helios-selftest"}));
    assertFalse(Main.refuses(new String[] {"company", "channels"}));
    assertFalse(Main.refuses(new String[] {"session", "handover", "/opt/sail"}));
    assertTrue(Main.refuses(new String[] {"session", "ls"}), "the box's sessions are its owner's");
    assertFalse(Main.refuses(new String[] {"--version"}));
    assertTrue(Main.refuses(new String[] {"_pty-host"}), "the box's own host is root's");
    assertTrue(Main.refuses(new String[] {"project", "list"}));
  }
}
