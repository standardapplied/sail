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
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * Whether a workspace holds a harness's own sign-in: as the harness's own status command says by
 * its exit, nothing it prints read; run as the dev user in one command for every harness, and
 * nothing said when the workspace does not answer.
 */
class WorkspaceSignInsTest {

  private static final List<Harness> HARNESSES =
      List.of(Harnesses.of("claude-code"), Harnesses.of("codex"));

  @TempDir Path home;

  @TempDir Path bin;

  /**
   * {@link WorkspaceSignIns#HELD} run here by {@code sh} for {@link #HARNESSES}, {@code home} its
   * {@code $HOME} and {@code bin} the harnesses' binaries on its {@code PATH}.
   */
  private String heldHere() throws Exception {
    var command = new ArrayList<>(List.of("sh", "-c", WorkspaceSignIns.HELD, "sail-sign-ins"));
    for (var harness : HARNESSES) {
      command.add(harness.yamlName());
      command.add(harness.signIn().status());
    }
    var process = new ProcessBuilder(command).redirectErrorStream(true);
    process.environment().put("HOME", home.toString());
    process.environment().put("PATH", bin + ":/usr/bin:/bin");
    var started = process.start();
    if (!started.waitFor(30, TimeUnit.SECONDS)) {
      started.destroyForcibly();
      throw new AssertionError("the read did not end");
    }
    var said = new String(started.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    assertEquals(0, started.exitValue(), said);
    return said;
  }

  /** A binary {@code name} in {@code bin} that runs {@code script}. */
  private void binary(String name, String script) throws IOException {
    var path = bin.resolve(name);
    Files.writeString(path, "#!/bin/sh\n" + script);
    Files.setPosixFilePermissions(path, PosixFilePermissions.fromString("rwxr-xr-x"));
  }

  /**
   * A harness is signed in when its own status exits 0 and not when it exits otherwise; what it
   * prints, an account's address among it, never reaches the answer, and its input is empty, so a
   * status that reads it does not hold the read up.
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

    assertEquals("claude-code\n", heldHere());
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

    assertEquals("", heldHere());
  }

  /** A harness the workspace does not hold is not signed in, and the read still answers. */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aHarnessTheWorkspaceDoesNotHoldIsNotSignedIn() throws Exception {
    binary("codex", "exit 0\n");

    assertEquals("codex\n", heldHere());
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

    assertEquals(Optional.of(Set.of()), new WorkspaceSignIns(shell).held("acme-try", List.of()));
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
            .onOk("incus exec acme-try ", "codex\nsomeone@example.com\n")
            .onFail("incus exec acme-off ", "Error: Instance is not running")
            .onThrow("incus exec acme-gone ", new IOException("incus did not answer"));
    var signIns = new WorkspaceSignIns(shell);

    assertEquals(Optional.of(Set.of("codex")), signIns.held("acme-try", HARNESSES));
    assertEquals(
        List.of(
            ContainerExec.asDevUser(
                "acme-try",
                List.of(
                    "sh",
                    "-c",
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
