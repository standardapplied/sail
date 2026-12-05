/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harness;
import java.io.IOException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;

/**
 * Which harnesses' own sign-ins a running workspace holds, as each harness's own status command
 * says by its exit ({@link ai.singlr.sail.harness.SignIn#status}: 0 yes, the exit its adapter
 * declares for no ({@link ai.singlr.sail.harness.SignIn#signedOut}), {@value
 * SessionLogin#NOT_INSTALLED}, its shell's "command not found", the harness not in the workspace,
 * as a session's start finds it, anything else no answer), run as its dev user in one login shell
 * for them all, as every lookup of a harness is, since its installer puts it where only the
 * profile's {@code PATH} finds it: nothing a status prints is read, so no account's name or address
 * leaves the workspace, and Sail opens no harness's store. Read afresh on each ask, so a sign-in
 * made in a person's own terminal shows at the next.
 */
final class WorkspaceSignIns {

  /** What the read says of one harness. */
  enum Held {
    SIGNED_IN,
    SIGNED_OUT,
    NOT_INSTALLED
  }

  /**
   * Run with pairs of arguments, a harness's name and its status command: prints each harness's
   * name and how its status exited, its own output and errors thrown away and its input empty; the
   * statuses run side by side, each within 3 seconds, so the read costs about its slowest and one
   * that hangs costs only its own harness, which then exits 124, no answer.
   */
  static final String HELD =
      "while [ $# -gt 1 ]; do ( timeout 3 sh -c \"$2\" < /dev/null > /dev/null 2>&1;"
          + " echo \"$1 $?\" ) & shift 2; done; wait; exit 0";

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
   * Whether running workspace {@code instance} holds each of {@code harnesses}' own sign-ins, or
   * the harness itself, by name, for each whose status answered; empty when nothing can be read:
   * Incus did not answer in {@link #TIMEOUT}, or the command failed. Asked of no harness, nothing
   * runs.
   */
  Optional<Map<String, Held>> held(String instance, List<Harness> harnesses)
      throws InterruptedException {
    if (harnesses.isEmpty()) {
      return Optional.of(Map.of());
    }
    try {
      var read = shell.exec(ContainerExec.asDevUser(instance, command(harnesses)), null, TIMEOUT);
      return read.ok()
          ? Optional.of(answers(read.stdout(), signedOutExits(harnesses)))
          : Optional.empty();
    } catch (IOException | TimeoutException unanswered) {
      return Optional.empty();
    }
  }

  /** Each of {@code harnesses} by name, and the exit its status declares for "signed out". */
  static Map<String, String> signedOutExits(List<Harness> harnesses) {
    var exits = new HashMap<String, String>();
    harnesses.forEach(
        harness -> exits.put(harness.yamlName(), String.valueOf(harness.signIn().signedOut())));
    return Map.copyOf(exits);
  }

  /**
   * What {@code printed} by {@link #HELD} says of the harnesses named in {@code signedOut}, each
   * beside the exit its status declares for "signed out" (1 to 123, {@link
   * ai.singlr.sail.harness.SignIn}): each one's last line, so a profile's line before the read's is
   * overruled, taken for signed in at 0, signed out at its declared exit, not installed at {@value
   * SessionLogin#NOT_INSTALLED}, and for no answer at any other.
   */
  static Map<String, Held> answers(String printed, Map<String, String> signedOut) {
    var answers = new HashMap<String, Held>();
    printed
        .lines()
        .map(line -> line.split(" ", -1))
        .filter(said -> said.length == 2 && signedOut.containsKey(said[0]))
        .forEach(
            said -> {
              if (said[1].equals("0")) {
                answers.put(said[0], Held.SIGNED_IN);
              } else if (said[1].equals(signedOut.get(said[0]))) {
                answers.put(said[0], Held.SIGNED_OUT);
              } else if (said[1].equals(String.valueOf(SessionLogin.NOT_INSTALLED))) {
                answers.put(said[0], Held.NOT_INSTALLED);
              } else {
                answers.remove(said[0]);
              }
            });
    return Map.copyOf(answers);
  }
}
