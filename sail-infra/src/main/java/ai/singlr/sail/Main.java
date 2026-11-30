/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import ai.singlr.sail.api.CommitAnnouncer;
import ai.singlr.sail.api.Refusals;
import ai.singlr.sail.commands.CliCommand;
import ai.singlr.sail.commands.RootRequired;
import ai.singlr.sail.commands.SailCommandLine;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.AutoUpgrader;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.RemoteCommandRunner;
import ai.singlr.sail.engine.RuntimeMode;
import ai.singlr.sail.store.Sqlite;
import java.time.Duration;
import java.util.Arrays;
import java.util.List;
import picocli.CommandLine;

public final class Main {

  /**
   * The JDK's poller mode for virtual threads' blocking I/O, set before any is done: platform
   * poller threads. In the default mode, a sub-poller that is itself a virtual thread waits on a
   * master poller, and in the native image that sub-poller sometimes never runs again after the
   * master wakes it, so every descriptor it watches (the terminal host's listener among them) waits
   * for good.
   */
  private static final String POLLER_MODE = "SYSTEM_THREADS";

  /**
   * How long the API keeps a connection open that no request is using, where the JDK's own server
   * keeps it 30 s: a person who reads or types in a terminal for a few minutes and then presses +
   * finds the app's connection still open, so the press pays no new handshake; and a request the
   * app sends on a connection it kept is seldom met by the server closing it just then, which fails
   * a request that is not safe to repeat. Each listener keeps at most 200 connections idle after an
   * answer and closes any more at once. A connection accepted that has sent no byte yet has no such
   * cap and is now held this long too, not 30 s; that widens nothing a peer could not already do,
   * since the JDK never bounds how long a request takes to be read, so one byte sent holds a
   * connection for good. The native image reads it at run time ({@code --initialize-at-run-time} of
   * the JDK server's two classes, in sail-infra's pom), as the JVM does.
   */
  static final Duration API_IDLE = Duration.ofMinutes(10);

  private Main() {}

  public static void main(String[] args) {
    configureTheJdk();
    switch (RuntimeMode.detect()) {
      case RuntimeMode.Client client ->
          System.exit(new RemoteCommandRunner(client.config()).execute(args));
      case RuntimeMode.Refused refused when refuses(args) -> {
        System.err.println(refusal(System.getProperty("user.name"), args));
        System.exit(1);
      }
      default -> {}
    }
    AutoUpgrader.upgradeIfAvailable(args);
    var cmd = SailCommandLine.of(new Sail());
    cmd.setExecutionExceptionHandler((ex, commandLine, parseResult) -> report(ex, commandLine));
    Runnable announcer = CommitAnnouncer.toThisBox();
    var exitCode = ScopedValue.where(Sqlite.ANNOUNCING, announcer).call(() -> cmd.execute(args));
    System.exit(exitCode);
  }

  /** Sets the JDK's settings for this process, before it serves or polls anything. */
  static void configureTheJdk() {
    System.setProperty("jdk.pollerMode", POLLER_MODE);
    System.setProperty("sun.net.httpserver.idleInterval", Long.toString(API_IDLE.toSeconds()));
  }

  /**
   * Whether an account that does not own this box is refused {@code args}: everything but help, the
   * version, and what only this machine runs, the person's own terminal host among it.
   */
  static boolean refuses(String[] args) {
    return !exempt(args) && !RemoteCommandRunner.runsOnThisMachine(args);
  }

  /**
   * Whether picocli reads {@code args} as a request for help or the version, which every account
   * may; a {@code --help} it would pass on as an argument, after {@code --} say, runs the command.
   */
  static boolean exempt(String[] args) {
    try {
      for (var parsed = SailCommandLine.of(new Sail()).parseArgs(args);
          parsed != null;
          parsed = parsed.subcommand()) {
        if (parsed.isUsageHelpRequested() || parsed.isVersionHelpRequested()) {
          return true;
        }
      }
      return false;
    } catch (CommandLine.ParameterException invalid) {
      return false;
    }
  }

  /** What an account that does not own this box is told, with its command to paste back. */
  static String refusal(String user, String[] args) {
    return "sail-api on this box runs as root, so "
        + user
        + "'s sail would see none of its specs, projects or FDEs. Run it with sudo: "
        + RootRequired.rerun(Arrays.asList(args));
  }

  /**
   * Prints an escaped command failure instead of swallowing it (the old handler returned 1 with no
   * output), unless {@link CliCommand#run} already printed it. The message carries the "what
   * happened AND what to do", and a refusal's fix follows it, a write the journal refused included;
   * a message-less throwable falls back to its type so the user is never left with a silent
   * non-zero exit.
   */
  public static int report(Exception thrown, CommandLine commandLine) {
    if (thrown instanceof CliCommand.Printed) {
      return 1;
    }
    var ex = Refusals.translated(thrown);
    var lines =
        Strings.isBlank(ex.getMessage()) && !(ex instanceof Remedied)
            ? List.of(ex.toString())
            : CliCommand.lines(ex, OperatorCommand.here());
    var err = commandLine.getErr();
    err.println(commandLine.getColorScheme().errorText(lines.getFirst()));
    lines.stream().skip(1).forEach(err::println);
    return 1;
  }
}
