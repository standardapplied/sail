/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harness;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Which harnesses' own sign-ins a running workspace holds, as each harness's own status command
 * says by its exit ({@link ai.singlr.sail.harness.SignIn#status}), run as its dev user in one login
 * shell for them all, as every lookup of a harness is, since its installer puts it where only the
 * profile's {@code PATH} finds it: nothing a status prints is read, so no account's name or address
 * leaves the workspace, and Sail opens no harness's store. Read afresh on each ask, so a sign-in
 * made in a person's own terminal shows at the next.
 */
final class WorkspaceSignIns {

  /**
   * Run with pairs of arguments, a harness's name and its status command: prints the name of each
   * harness whose status exits 0, its own output and errors thrown away and its input empty; the
   * statuses run side by side, each within 3 seconds, so the read costs about its slowest and one
   * that hangs costs only its own harness.
   */
  static final String HELD =
      "while [ $# -gt 1 ]; do ( timeout 3 sh -c \"$2\" < /dev/null > /dev/null 2>&1"
          + " && echo \"$1\" ) & shift 2; done; wait; exit 0";

  /** How long the read waits on its workspace before the route answers without it. */
  static final Duration TIMEOUT = Duration.ofSeconds(5);

  private final ShellExec shell;

  WorkspaceSignIns(ShellExec shell) {
    this.shell = Objects.requireNonNull(shell, "shell");
  }

  /** The read of {@code harnesses}' statuses, as the dev user runs it in the workspace. */
  static List<String> command(List<Harness> harnesses) {
    var command = new ArrayList<>(List.of("bash", "-lc", HELD, "sail-sign-ins"));
    for (var harness : harnesses) {
      command.add(harness.yamlName());
      command.add(harness.signIn().status());
    }
    return command;
  }

  /**
   * The names of {@code harnesses} whose own sign-in running workspace {@code instance} holds;
   * empty when that cannot be read: Incus did not answer in {@link #TIMEOUT}, or the command
   * failed. Asked of no harness, it holds none, and nothing runs.
   */
  Optional<Set<String>> held(String instance, List<Harness> harnesses) throws InterruptedException {
    if (harnesses.isEmpty()) {
      return Optional.of(Set.of());
    }
    var names = harnesses.stream().map(Harness::yamlName).toList();
    try {
      var read = shell.exec(ContainerExec.asDevUser(instance, command(harnesses)), null, TIMEOUT);
      return read.ok()
          ? Optional.of(Set.copyOf(read.stdout().lines().filter(names::contains).toList()))
          : Optional.empty();
    } catch (IOException | TimeoutException unanswered) {
      return Optional.empty();
    }
  }
}
