/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.SubscriptionEnv;
import ai.singlr.sail.store.LoginStore;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * How an agent session in a workspace starts signed in as its person: the login's lines, as {@link
 * LaunchEnv} writes them, reach the workspace only as a {@code 0600} file of the dev user's in a
 * directory of the session's own ({@link #file}), written from its input ({@link #HAND}), and the
 * session's shell reads them into its environment and removes the file before the harness starts
 * ({@link #command}). Nothing of the login is on any command line, here or in the workspace.
 */
public final class SessionLogin {

  /** Where sessions' login files are handed over in a workspace, one directory each. */
  public static final String DIR = ContainerExec.DEV_HOME + "/.sail/sessions";

  /**
   * Run as the dev user, {@code $1} the login file and its lines on stdin: removes every session's
   * directory there older than a minute, what an exec killed before its read left, then makes the
   * file's own directory, refused when the name is there already, a link included, and writes the
   * file in it: a directory just made holds nothing a name could already stand for.
   */
  public static final String HAND =
      """
      set -eu
      umask 077
      d=${1%/*}
      mkdir -p -- "${d%/*}"
      find "${d%/*}" -mindepth 1 -maxdepth 1 -mmin +1 -exec rm -rf -- {} +
      mkdir -- "$d"
      cat > "$1"
      """;

  /** Run as the dev user, {@code $1} a login file: removes its directory, the file within it. */
  public static final String REMOVE = "rm -rf -- \"${1%/*}\"";

  private SessionLogin() {}

  /** The file the login of the session of {@code instanceId} is handed over as. */
  public static String file(String instanceId) {
    return DIR + "/" + instanceId + "/login.env";
  }

  /**
   * What a session running {@code harness} in {@code mode} runs in its workspace, as {@code bash
   * -lc} takes it: with {@code stored}, its login's file at {@code file} read into the environment
   * and removed with its directory, and the login given to the harness as it takes one ({@link
   * Harness#interactiveLogin}); without, nothing of a login. A harness its workspace does not hold
   * says so and ends 127.
   *
   * @throws IllegalArgumentException when the harness takes no {@code mode}
   */
  public static List<String> command(
      Harness harness, String mode, Optional<LoginStore.Login> stored, String file) {
    var steps = new ArrayList<String>();
    stored.ifPresentOrElse(
        login -> {
          steps.add(LaunchEnv.read(file));
          steps.add("rmdir -- " + file.substring(0, file.lastIndexOf('/')));
        },
        () -> steps.add(SubscriptionEnv.unsetCommand(harness)));
    steps.add(installed(harness));
    var login =
        stored
            .map(given -> harness.interactiveLogin(given.kind()))
            .orElse(Harness.InteractiveLogin.READS_ITS_VARIABLE);
    if (!login.step().isEmpty()) {
      steps.add(login.step());
    }
    steps.add(
        "exec " + harness.interactive(mode) + harness.interactiveNotificationArgs() + login.args());
    return List.of("bash", "-lc", String.join("; ", steps));
  }

  /**
   * How many minutes a sign-in waits for its person before it ends, freeing its session's place.
   */
  static final int SIGN_IN_MINUTES = 15;

  /**
   * What a session of {@code harness}'s own sign-in runs in its workspace, as {@code bash -lc}
   * takes it: its {@link ai.singlr.sail.harness.SignIn#command}, with nothing of a login, which the
   * person completes in the session, within {@link #SIGN_IN_MINUTES}, so one abandoned ends and
   * says why: asked to end, then, a harness that does not, killed 10 seconds later. A harness its
   * workspace does not hold says so and ends 127.
   */
  public static List<String> signIn(Harness harness) {
    return List.of(
        "bash",
        "-lc",
        SubscriptionEnv.unsetCommand(harness)
            + "; "
            + installed(harness)
            + "; timeout -k 10s --foreground "
            + SIGN_IN_MINUTES
            + "m "
            + harness.signIn().command()
            + "; ended=$?; case $ended in 124|137) echo \"The sign-in waited "
            + SIGN_IN_MINUTES
            + " minutes for a code, so it stopped.\";; esac; exit $ended");
  }

  /** The command the session shows as running: the harness's own, never what started it. */
  public static List<String> shown(Harness harness, String mode) {
    return List.of(harness.interactive(mode).split(" "));
  }

  /** The command a session of {@code harness}'s own sign-in shows as running. */
  public static List<String> signInShown(Harness harness) {
    return List.of(harness.signIn().command().split(" "));
  }

  /**
   * How a process ends whose command its shell did not find: in a workspace, a harness the
   * workspace does not hold.
   */
  public static final int NOT_INSTALLED = 127;

  /** What a person does where a harness is not installed in their workspace. */
  public static final String START_ELSEWHERE = "Start it in a new workspace.";

  /**
   * Why the harness shown as {@code display} does not start in a workspace that does not hold it: a
   * session, a chat and the agents route say it alike.
   */
  public static String notInstalled(String display) {
    return display
        + " is not installed in this workspace: its template was built before the project"
        + " installed it.";
  }

  /**
   * The step that ends a session {@value #NOT_INSTALLED}, saying why, in a workspace that does not
   * hold {@code harness}.
   */
  private static String installed(Harness harness) {
    return "command -v "
        + harness.binaryName()
        + " > /dev/null 2>&1 || { echo \""
        + notInstalled(harness.displayName())
        + " "
        + START_ELSEWHERE
        + "\"; exit "
        + NOT_INSTALLED
        + "; }";
  }
}
