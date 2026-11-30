/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * Whether a workspace holds a harness's own sign-in: as the harness's own status command says by
 * its exit, 0 yes, 1 no and anything else no answer, nothing it prints read; run as the dev user in
 * one login shell for every harness, side by side, each bounded, and nothing said when the
 * workspace does not answer.
 */
class WorkspaceSignInsTest {

  private static final List<Harness> HARNESSES =
      List.of(Harnesses.of("claude-code"), Harnesses.of("codex"));

  @TempDir Path home;

  @TempDir Path bin;

  /**
   * {@link WorkspaceSignIns#command} run here for {@link #HARNESSES}, {@code home} its {@code
   * $HOME}, whose profile alone puts {@code bin}, the harnesses' binaries, on its {@code PATH}, as
   * a harness's installer leaves a workspace: what it says of each harness.
   */
  private Map<String, Boolean> heldHere() throws Exception {
    Files.writeString(home.resolve(".profile"), "PATH=\"" + bin + ":$PATH\"\n");
    var process = new ProcessBuilder(WorkspaceSignIns.command(HARNESSES)).redirectErrorStream(true);
    process.environment().put("HOME", home.toString());
    process.environment().put("PATH", "/usr/bin:/bin");
    var started = process.start();
    try (var printed = started.getInputStream();
        var input = started.getOutputStream();
        var errors = started.getErrorStream()) {
      if (!started.waitFor(30, TimeUnit.SECONDS)) {
        started.destroyForcibly();
        throw new AssertionError("the read did not end");
      }
      var said = new String(printed.readAllBytes(), StandardCharsets.UTF_8);
      assertEquals(0, started.exitValue(), said);
      return WorkspaceSignIns.answers(said, WorkspaceSignIns.signedOutExits(HARNESSES));
    }
  }

  /** A binary {@code name} in {@code bin} that runs {@code script}. */
  private void binary(String name, String script) throws IOException {
    var path = bin.resolve(name);
    Files.writeString(path, "#!/bin/sh\n" + script);
    Files.setPosixFilePermissions(path, PosixFilePermissions.fromString("rwxr-xr-x"));
  }

  /**
   * A harness is signed in when its own status exits 0 and not when it exits 1; what it prints, an
   * account's address among it, never reaches the answer, and its input is empty, so a status that
   * reads it does not hold the read up.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aHarnessIsSignedInWhenItsOwnStatusSaysSoAndNothingItPrintsIsRead() throws Exception {
    binary(
        "claude",
        """
        [ "$1 $2" = "auth status" ] || exit 2
        cat
        echo '{"loggedIn": true, "email": "someone@example.com"}'
        echo 'warning' >&2
        exit 0
        """);
    binary("codex", "[ \"$1 $2\" = \"login status\" ] || exit 2\necho 'Not logged in'\nexit 1\n");

    assertEquals(Map.of("claude-code", true, "codex", false), heldHere());
  }

  /**
   * A store the harness keeps is no sign-in while the harness itself says it holds none: Claude
   * Code's {@code .credentials.json} holding {@code {}} is "Not logged in" to {@code claude auth
   * status} (2.1.327, measured), so the read asks the harness and never looks at the file.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aStoreTheHarnessSaysHoldsNoSignInIsNone() throws Exception {
    Files.createDirectories(home.resolve(".claude"));
    Files.writeString(home.resolve(".claude/.credentials.json"), "{}");
    binary("claude", "echo 'Not logged in. Run claude auth login to authenticate.'\nexit 1\n");
    binary("codex", "exit 0\n");

    assertEquals(Map.of("claude-code", false, "codex", true), heldHere());
  }

  /** Both signed in, both are said. */
  @Test
  @EnabledOnOs(OS.LINUX)
  void everyHarnessSignedInIsSaid() throws Exception {
    binary("claude", "exit 0\n");
    binary("codex", "exit 0\n");

    assertEquals(Map.of("claude-code", true, "codex", true), heldHere());
  }

  /**
   * A status that hangs is no answer, never "signed out", and costs only its own harness, within
   * its bound: Claude Code's waits on a pipe no one writes, and Codex is still said.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aStatusThatHangsIsNoAnswerAndCostsOnlyItsOwnHarness() throws Exception {
    pipes("never");
    binary("claude", "read x < \"$HOME/never\"\nexit 1\n");
    binary("codex", "exit 0\n");

    assertEquals(Map.of("codex", true), heldHere());
  }

  /**
   * A status that ends any other way than 0 or 1 is no answer: one its harness does not know, as
   * Codex's own parser exits 2 for (0.163.0, measured), or one that crashed.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aStatusThatEndsAnyOtherWayIsNoAnswer() throws Exception {
    binary("claude", "kill -9 $$\n");
    binary("codex", "echo \"error: unrecognized subcommand 'status'\" >&2\nexit 2\n");

    assertEquals(Map.of(), heldHere());
  }

  /**
   * The statuses run side by side: each waits on the other through a pipe, so both are said only
   * when both run at once; one after the other, the first waits out its bound and neither is.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void theStatusesRunSideBySide() throws Exception {
    pipes("a", "b");
    binary("claude", "printf x > \"$HOME/a\"\nread x < \"$HOME/b\"\nexit 0\n");
    binary("codex", "read x < \"$HOME/a\"\nprintf x > \"$HOME/b\"\nexit 0\n");

    assertEquals(Map.of("claude-code", true, "codex", true), heldHere());
  }

  /** Named pipes {@code names} in {@code home}, which open only once both ends are opened. */
  private void pipes(String... names) throws Exception {
    for (var name : names) {
      var made = new ProcessBuilder("mkfifo", home.resolve(name).toString()).inheritIO().start();
      assertEquals(0, made.waitFor(), "mkfifo " + name);
    }
  }

  /**
   * A harness the workspace does not hold, as one whose template was built before the project
   * installed it, gives no answer (127), and the read still answers for the others.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aHarnessTheWorkspaceDoesNotHoldGivesNoAnswer() throws Exception {
    binary("codex", "exit 0\n");

    assertEquals(Map.of("codex", true), heldHere());
  }

  /**
   * Each harness is said by its own last line, so a line the workspace's profile printed before the
   * read is overruled, and a line naming no harness asked, or saying no exit, says nothing.
   */
  @Test
  void eachHarnessIsSaidByItsLastLine() {
    assertEquals(
        Map.of("claude-code", false),
        WorkspaceSignIns.answers(
            "claude-code 0\ncodex 0\nvim 0\ncodex\nclaude-code 1\ncodex 124\ncodex 0 1\n",
            WorkspaceSignIns.signedOutExits(HARNESSES)));
  }

  /**
   * "Signed out" is the exit each harness's adapter declares for it, and no other: a harness that
   * says so with 3 is signed out at 3, and its 1 is no answer; each real harness declares 1.
   */
  @Test
  void signedOutIsTheExitTheAdapterDeclares() {
    assertEquals(
        Map.of("claude-code", "1", "codex", "1"), WorkspaceSignIns.signedOutExits(HARNESSES));
    assertEquals(
        Map.of("claude-code", false, "codex", true),
        WorkspaceSignIns.answers(
            "claude-code 3\ncodex 0\nother 1\n",
            Map.of("claude-code", "3", "codex", "3", "other", "3")));
  }

  /**
   * The read waits on its workspace for {@link WorkspaceSignIns#TIMEOUT}, never Incus's own
   * default, and a workspace that does not answer in it says nothing.
   */
  @Test
  void aWorkspaceThatDoesNotAnswerInTheBoundSaysNothing() throws Exception {
    var bounds = new ArrayList<Duration>();
    var hanging =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            throw new AssertionError("the read is unbounded: " + command);
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws InterruptedException, TimeoutException {
            bounds.add(timeout);
            return ScriptedShellExecutor.hang(command, timeout);
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };

    assertEquals(Optional.empty(), new WorkspaceSignIns(hanging).held("acme-try", HARNESSES));
    assertEquals(List.of(WorkspaceSignIns.TIMEOUT), bounds);
  }

  /** Asked of no harness, as for a project that installs none, nothing runs. */
  @Test
  void askedOfNoHarnessNothingRuns() throws Exception {
    var shell = new ScriptedShellExecutor();

    assertEquals(Optional.of(Map.of()), new WorkspaceSignIns(shell).held("acme-try", List.of()));
    assertEquals(List.of(), shell.invocations());
  }

  /**
   * The read is one command as the dev user in the running workspace, naming each harness with its
   * status; its answer is taken only for the harnesses asked, and a workspace that fails or does
   * not answer says nothing.
   */
  @Test
  void theReadIsOneCommandAsTheDevUserAndAFailedOneSaysNothing() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk("incus exec acme-try ", "codex 0\nsomeone@example.com 0\nclaude-code 1\n")
            .onFail("incus exec acme-off ", "Error: Instance is not running")
            .onThrow("incus exec acme-gone ", new IOException("incus did not answer"));
    var signIns = new WorkspaceSignIns(shell);

    assertEquals(
        Optional.of(Map.of("codex", true, "claude-code", false)),
        signIns.held("acme-try", HARNESSES));
    assertEquals(
        List.of(
            ContainerExec.asDevUser(
                "acme-try",
                List.of(
                    "bash",
                    "-lc",
                    WorkspaceSignIns.HELD,
                    "sail-sign-ins",
                    "claude-code",
                    "claude auth status",
                    "codex",
                    "codex login status"))),
        shell.arguments());
    assertEquals(Optional.empty(), signIns.held("acme-off", HARNESSES));
    assertEquals(Optional.empty(), signIns.held("acme-gone", HARNESSES));
  }
}
