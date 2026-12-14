/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

/**
 * {@code ci/fleet} against stand-ins for its cloud: {@code gcloud} answers only the dry run that
 * names a box's ssh line, and {@code ssh} records the box and the command it is given, then hands
 * its own input to the test's stand-in for the remote command, as ssh does. By default that
 * stand-in reads its input to the end, as {@code incus launch} does when its input is no terminal,
 * and keeps what it read beside the call.
 */
@EnabledOnOs(OS.LINUX)
class CiFleetTest {

  private static final Path SCRIPT = Path.of("..", "ci", "fleet").toAbsolutePath();
  private static final String READS_ITS_INPUT = "cat > \"$3.in\"\n";
  private static final String TIMERS = "apt-daily.timer apt-daily-upgrade.timer";
  private static final Path INSTALLER = Path.of("..", "install.sh").toAbsolutePath();
  private static final List<String> BOXES = List.of("main", "client");
  private static final List<String> RESILIENCE_REPORT =
      List.of(
          "PASS every box holds incus, and needrestart may not restart it",
          "PASS incus upgrade's dry run changes nothing",
          "PASS sail-api restarts on main",
          "PASS the pty host restarts on main",
          "PASS incus restarts on main");

  /** A box's curl that hands out main's installer, the real one, and reaches nothing else. */
  private static final String MAINS_INSTALLER_OFFLINE =
      """
      while (( $# )); do [[ $1 == -o ]] && out=$2; [[ $1 == http* ]] && url=$1; shift; done
      [[ $url == */main/install.sh ]] || { echo "curl: this box reaches nothing but $url" >&2; exit 7; }
      cp '%s' "$out"
      """;

  private static final String SOURCED = "source <(sed '/^case ${1:-} in$/,$d' \"$0\") && ";

  /**
   * A check limit whose timer, the stand-in {@code sleep}, runs out only once the check's remote
   * command writes to the FIFO {@code go}; a minute's grace after it runs out at once, or never
   * where the test makes the FIFO {@code grace}. Each of the two adds its own pid and its parent's,
   * the timer's shell, to {@code timers}.
   */
  private static final String LIMIT = "1000";

  /**
   * {@code wait} shadowed, as a check calls it, by one that lets it go on only once the check's
   * timer has started and its body has ended and been reaped, and a foreground command has run
   * after that, at which bash -c drops the ended job from its job table: the order a busy runner
   * gives at random, every time.
   */
  private static final String WAITS_ONCE_THE_BODY_HAS_ENDED =
      "wait() { until [[ -s $FLEET_TEST/timers ]]; do :; done;"
          + " while kill -0 \"$job\" 2> /dev/null; do :; done; env true; builtin wait \"$@\"; } && ";

  @TempDir Path dir;
  private Path runs;
  private Path calls;

  @BeforeEach
  void aCloudOfStandIns() throws IOException {
    runs = Files.createDirectories(dir.resolve("runs"));
    calls = Files.createDirectories(dir.resolve("calls"));
    var bin = Files.createDirectories(dir.resolve("bin"));
    executable(
        bin.resolve("gcloud"),
        """
        while [[ $# -gt 0 && $1 != ssh ]]; do shift; done
        [[ $* == *" --dry-run "* ]] || { echo "the stand-in gcloud answers no $*" >&2; exit 1; }
        echo "/usr/bin/ssh -t -i $FLEET_TEST/key -o StrictHostKeyChecking=yes -o HostKeyAlias=compute.1 dev@$2 -- true"
        """);
    executable(
        bin.resolve("ssh"),
        """
        destination=${*: -3:1}
        call=$FLEET_TEST/calls/$(date +%s%N).$$
        printf '%s' "${destination##*-}" > "$call.box"
        printf '%s' "${*: -1}" > "$call.command"
        exec "$FLEET_TEST/remote" "${destination##*-}" "${*: -1}" "$call"
        """);
    executable(
        bin.resolve("sleep"),
        """
        case $1 in
          %s | 60) echo "$$ $PPID" >> "$FLEET_TEST/timers" ;;
        esac
        case $1 in
          %s) exec cat "$FLEET_TEST/go" ;;
          60) [[ -p $FLEET_TEST/grace ]] && exec cat "$FLEET_TEST/grace"; exit 0 ;;
        esac
        PATH=${PATH#*:} exec sleep "$@"
        """
            .formatted(LIMIT, LIMIT));
    remote(READS_ITS_INPUT);
  }

  /**
   * A timer a failed test left waiting on one of the test's FIFOs is ended with the test; its shell
   * then runs to its end. A pid taken since by a process that names no file of the test's is left.
   */
  @AfterEach
  void noTimerOutlivesItsTest() throws IOException {
    var timers = dir.resolve("timers");
    if (Files.exists(timers)) {
      for (var line : Files.readAllLines(timers)) {
        for (var pid : line.split(" ")) {
          ProcessHandle.of(Long.parseLong(pid))
              .filter(
                  process ->
                      Stream.of(process.info().arguments().orElse(new String[0]))
                          .anyMatch(argument -> argument.startsWith(dir.toString())))
              .ifPresent(ProcessHandle::destroyForcibly);
        }
      }
    }
  }

  @Test
  void aCheckWhoseRemoteCommandReadsItsInputPassesWhileTheCallersInputIsAPipeLeftOpen()
      throws Exception {
    var ended = whileItsInputStaysOpen("resilience", "open");

    assertEquals(0, ended.exit(), ended.stdout());
    assertEquals(RESILIENCE_REPORT, report("open"));
    for (var call : calls()) {
      assertEquals("", Files.readString(call.in()), call.command());
    }
  }

  @Test
  void aRunWhoseInputIsClosedPassesAsOneWhoseInputIsDevNull() throws Exception {
    var closed =
        Child.run(
            shell("exec \"$0\" \"$@\" <&-", SCRIPT.toString(), "resilience", "closed")
                .redirectInput(Child.NO_INPUT));
    var empty = Child.run(fleet(Map.of(), "resilience", "empty").redirectInput(Child.NO_INPUT));

    assertEquals(0, empty.exit(), empty.stdout() + empty.stderr());
    assertEquals(RESILIENCE_REPORT, report("empty"));
    assertEquals(empty.exit(), closed.exit(), closed.stdout() + closed.stderr());
    assertEquals(report("empty"), report("closed"));
  }

  @Test
  void aScriptFedToARemoteCommandByAHereStringArrivesWhole() throws Exception {
    Child.run(fleet(Map.of(), "access", "fed").redirectInput(Child.NO_INPUT));

    var fed =
        calls().stream()
            .filter(call -> call.command().startsWith("cat > /tmp/sail-token-door && "))
            .findFirst()
            .orElseThrow();
    assertEquals(constant("HTTP_TOKEN_DOOR") + "\n", Files.readString(fed.in()));
  }

  @Test
  void aCheckFedByAHereStringDeliversItWholeInAParallelGroupAndAlone() throws Exception {
    var ended =
        inAGroupAndAlone("check \"$1\" fed on \"$1\" main \"cat > /tmp/fed-$1\" <<< 'the body'");

    for (var run : List.of("grouped-access", "alone")) {
      assertEquals(List.of("PASS fed"), report(run), ended.stdout() + ended.stderr());
      assertEquals("the body\n", Files.readString(callEndingWith("fed-" + run).in()), run);
    }
  }

  @Test
  void aRemoteCommandGivenNoInputReadsNoneInAParallelGroupAndAlone() throws Exception {
    var ended = inAGroupAndAlone("check \"$1\" unfed on \"$1\" client \"cat > /tmp/unfed-$1\"");

    for (var run : List.of("grouped-access", "alone")) {
      assertEquals(List.of("PASS unfed"), report(run), ended.stdout() + ended.stderr());
      assertEquals("", Files.readString(callEndingWith("unfed-" + run).in()), run);
    }
  }

  @Test
  void everyProjectIsWhatMainListsWhenItHoldsTheThree() throws Exception {
    for (var listed : List.of("acme beta gamma", "acme beta demo gamma")) {
      assertEquals(listed, everyProjectOf(listed), listed);
    }
  }

  @Test
  void everyProjectSaysWhatMainHoldsWhenOneOfTheThreeIsMissing() throws Exception {
    for (var listed : List.of("acme beta", "acme gamma", "beta gamma", "acmes beta gamma", "")) {
      assertEquals(
          "main holds '" + listed + "', not acme, beta and gamma", everyProjectOf(listed), listed);
    }
  }

  private String everyProjectOf(String listed) throws Exception {
    var ended =
        Child.run(
            shell(
                SOURCED
                    + "projects_on() { echo \"$LISTED\"; } && LISTED=$1 && every_project sourced",
                SCRIPT.toString(),
                listed));
    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    return ended.stdout().strip();
  }

  /**
   * The answers row's wait for a turn after a command was allowed always ends as soon as the
   * command asks again, as Claude Code 2.1.332 did on the fleet for a command writing through a
   * redirect, so the row names that at once instead of waiting it out as a turn that never ends;
   * and a failing step prints what the chat said since it began, never an empty page alone.
   */
  @Test
  void theAnswersRowsWaitEndsOnARequestAskedAgainAndItsFailureSaysWhatTheChatSaid()
      throws Exception {
    var row = constant("CHAT_ANSWERS");
    var start = row.indexOf("<<\"PY\"\n") + "<<\"PY\"\n".length();
    var step = dir.resolve("chat-step.py");
    Files.writeString(
        step, row.substring(start, row.indexOf("\nPY\n", start)).replace("/tmp/", dir + "/"));
    Files.writeString(
        dir.resolve("chat-items.json"),
        YamlUtil.dumpJson(
            List.of(
                Map.of("seq", 22, "type", "turn_ended"),
                Map.of("seq", 23, "type", "message", "text", "Use the Bash tool"),
                Map.of(
                    "seq",
                    25,
                    "type",
                    "permission",
                    "id",
                    "607188f7",
                    "words",
                    "Write fleet-7341 to always.txt"))));

    var settled = run("python3", "-I", step.toString(), "settled", "22", "-").stdout().strip();
    var unasked = run("python3", "-I", step.toString(), "unasked", "22", "-").stdout().strip();
    var nothingYet = run("python3", "-I", step.toString(), "settled", "25", "-").stdout().strip();
    var since = run("python3", "-I", step.toString(), "since", "22", "-").stdout();

    assertEquals(List.of("yes", "asked", "-"), List.of(settled, unasked, nothingYet));
    assertEquals(
        List.of(
            "what the chat said since seq 22:",
            "  23 message {}",
            "  25 permission {\"id\": \"607188f7\", \"words\": \"Write fleet-7341 to always.txt\"}"),
        since.strip().lines().toList());
  }

  @Test
  void aPersonsOwnSshPassesTheInputTheyGiveItOn() throws Exception {
    var ended =
        Child.run(
            fleet(Map.of(), "ssh", "given", "client", "cat"), "given on purpose\n", Child.PATIENCE);

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals("given on purpose\n", Files.readString(calls().getFirst().in()));
  }

  @Test
  void aRemoteCommandThatNeverEndsFailsItsCheckAtTheLimitNamingItAndTheNextCheckRuns()
      throws Exception {
    var never = dir.resolve("never");
    run("mkfifo", never.toString(), dir.resolve("go").toString());
    remote(
        """
        if [[ $1 == client && $2 == *"grep -qx incus"* ]]; then
          echo $$ > "$3.pid"
          echo "launching"
          echo > "$FLEET_TEST/go"
          exec cat "$FLEET_TEST/never"
        fi
        """
            + READS_ITS_INPUT);

    try (var held = new RandomAccessFile(never.toFile(), "rw")) {
      var ended =
          Child.run(
              fleet(Map.of("FLEET_CHECK_LIMIT", LIMIT), "resilience", "never")
                  .redirectInput(Child.NO_INPUT));

      assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
      var firstCheck = "every box holds incus, and needrestart may not restart it";
      var log = runs.resolve("never").resolve(logOf(firstCheck));
      assertEquals(
          List.of(
              "FAIL " + firstCheck + " (did not end within 1000 s; see " + log + ")",
              "PASS incus upgrade's dry run changes nothing",
              "PASS sail-api restarts on main",
              "PASS the pty host restarts on main",
              "PASS incus restarts on main"),
          report("never"));
      var said = Files.readString(log);
      assertTrue(
          said.contains("launching\n") && said.endsWith("did not end within 1000 s\n"), said);
      var hung =
          calls().stream()
              .filter(
                  call -> call.box().equals("client") && call.command().contains("grep -qx incus"))
              .findFirst();
      var pid = Long.parseLong(Files.readString(hung.orElseThrow().pid()).strip());
      assertFalse(
          ProcessHandle.of(pid).map(ProcessHandle::isAlive).orElse(false),
          "the remote command outlived its check");
      assertEveryTimerEnds();
    }
  }

  @Test
  void aCheckThatIgnoresTermIsKilledAfterItsGraceAndTheRunGoesOn() throws Exception {
    var never = dir.resolve("never");
    run("mkfifo", never.toString(), dir.resolve("go").toString(), dir.resolve("grace").toString());

    try (var held = new RandomAccessFile(never.toFile(), "rw")) {
      var ended =
          Child.run(
              shell(
                  "source <(sed '/^case ${1:-} in$/,$d' \"$0\") && { check_within %s stubborn"
                          .formatted(LIMIT)
                      + " 'ignores TERM' bash -c 'trap \"\" TERM; echo $$ > \"$FLEET_TEST/pid\";"
                      + " echo > \"$FLEET_TEST/go\"; exec cat \"$FLEET_TEST/never\"' || true; }"
                      + " && check stubborn after true",
                  SCRIPT.toString()));

      assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
      var log = runs.resolve("stubborn").resolve(logOf("ignores TERM"));
      assertEquals(
          List.of("FAIL ignores TERM (did not end within 1000 s; see " + log + ")", "PASS after"),
          report("stubborn"));
      var pid = Long.parseLong(Files.readString(dir.resolve("pid")).strip());
      assertFalse(
          ProcessHandle.of(pid).map(ProcessHandle::isAlive).orElse(false),
          "the check that ignored TERM outlived its grace");
      assertEveryTimerEnds();
    }
  }

  @Test
  void aCheckWhoseOwnShellIgnoresTermIsKilledWhenItsGraceRunsOutAndTheRunGoesOn() throws Exception {
    var never = dir.resolve("never");
    run("mkfifo", never.toString(), dir.resolve("go").toString());

    try (var held = new RandomAccessFile(never.toFile(), "rw")) {
      var ended =
          Child.run(
              shell(
                  SOURCED
                      + "stubborn() { trap '' TERM; echo $BASHPID > \"$FLEET_TEST/pid\";"
                      + " echo > \"$FLEET_TEST/go\"; exec cat \"$FLEET_TEST/never\"; }"
                      + " && { check_within %s stubborn 'ignores TERM' stubborn || true; }"
                          .formatted(LIMIT)
                      + " && check stubborn after true",
                  SCRIPT.toString()));

      assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
      var log = runs.resolve("stubborn").resolve(logOf("ignores TERM"));
      assertEquals(
          List.of("FAIL ignores TERM (did not end within 1000 s; see " + log + ")", "PASS after"),
          report("stubborn"));
      var pid = Long.parseLong(Files.readString(dir.resolve("pid")).strip());
      assertFalse(
          ProcessHandle.of(pid).map(ProcessHandle::isAlive).orElse(false),
          "the check that ignored TERM outlived its grace");
      assertEveryTimerEnds();
    }
  }

  @ParameterizedTest
  @CsvSource({"HUP, 129", "INT, 130", "TERM, 143"})
  void aRunStoppedWhileACheckRunsEndsTheChecksRemoteCommandAndTimerAndExitsByTheSignal(
      String signal, int exit) throws Exception {
    var never = dir.resolve("never");
    var ready = dir.resolve("ready");
    run("mkfifo", never.toString(), ready.toString(), dir.resolve("go").toString());
    remote(
        """
        if [[ $1 == client ]]; then
          until [[ -s $FLEET_TEST/timers ]]; do :; done
          echo $$ > "$FLEET_TEST/ready"
          exec cat "$FLEET_TEST/never"
        fi
        """
            + READS_ITS_INPUT);

    try (var held = new RandomAccessFile(never.toFile(), "rw")) {
      var script =
          fleet(Map.of("FLEET_CHECK_LIMIT", LIMIT), "resilience", "stopped")
              .redirectInput(Child.NO_INPUT)
              .redirectErrorStream(true)
              .redirectOutput(dir.resolve("said").toFile())
              .start();
      try {
        var hung =
            ProcessHandle.of(
                    Long.parseLong(
                        CompletableFuture.supplyAsync(() -> readFifo(ready))
                            .get(Child.PATIENCE.toMillis(), TimeUnit.MILLISECONDS)
                            .strip()))
                .orElseThrow();
        run("kill", "-" + signal, Long.toString(script.pid()));

        assertTrue(script.waitFor(Child.PATIENCE.toMillis(), TimeUnit.MILLISECONDS));
        assertEquals(exit, script.exitValue(), Files.readString(dir.resolve("said")));
        hung.onExit().get(Child.PATIENCE.toMillis(), TimeUnit.MILLISECONDS);
        assertEveryTimerEnds();
      } finally {
        Child.end(script);
      }
    }
  }

  /**
   * The stop that lands in the one place no command can be hooked, after the timer's fork and
   * before {@code timer=$!}: a DEBUG trap sends it as {@code timer=$!} is about to run, once the
   * timer has started, and bash runs the stop's trap before that assignment.
   */
  @Test
  void aCheckStoppedAsItsTimerStartsEndsTheTimerToo() throws Exception {
    var never = dir.resolve("never");
    run("mkfifo", never.toString(), dir.resolve("go").toString());

    try (var held = new RandomAccessFile(never.toFile(), "rw")) {
      var ended =
          Child.run(
              shell(
                  SOURCED
                      + "set -T && trap '[[ $BASH_COMMAND == \"timer=\\$!\" ]]"
                      + " && { until [[ -s $FLEET_TEST/timers ]]; do :; done; kill -TERM $$; }'"
                      + " DEBUG && check_within %s stopped 'stopped as its timer starts' cat"
                          .formatted(LIMIT)
                      + " \"$FLEET_TEST/never\"",
                  SCRIPT.toString()));

      assertEquals(143, ended.exit(), ended.stdout() + ended.stderr());
      assertFalse(Files.exists(runs.resolve("stopped").resolve("report.txt")), "it reported");
      assertEveryTimerEnds();
    }
  }

  @Test
  void aRunStartedWithTermIgnoredRefusesToRunAnyCheckAndSaysWhy() throws Exception {
    var command = new ArrayList<>(List.of("env", "--ignore-signal=TERM", SCRIPT.toString()));
    command.addAll(List.of("resilience", "ignored"));
    var ended =
        Child.run(
            builder(Map.of("FLEET_CHECK_LIMIT", LIMIT), command).redirectInput(Child.NO_INPUT));

    assertEquals(2, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals(
        "ci/fleet: SIGTERM is ignored where it was started, so no check could be stopped; start it"
            + " where TERM is delivered.\n",
        ended.stderr());
    assertFalse(Files.exists(runs.resolve("ignored")), "a check ran");
    assertEquals(List.of(), calls());
  }

  @Test
  void aCheckBodyGoesOnPastAFailingCommandAsItDidUnderAnIf() throws Exception {
    var ended =
        Child.run(
            shell(
                "source <(sed '/^case ${1:-} in$/,$d' \"$0\")"
                    + " && body() { false; echo went on; } && check body-run 'goes on' body",
                SCRIPT.toString()));

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals(List.of("PASS goes on"), report("body-run"));
  }

  @Test
  void aCheckWhoseBodyEndedBeforeItsWaitPassesAtOnceAndLeavesNoTimerRunning() throws Exception {
    var ended = beforeItsWait("ended before its wait", "true");

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals(List.of("PASS ended before its wait"), report("early"));
  }

  @Test
  void aCheckWhoseBodyFailedBeforeItsWaitFailsByItsBodyNotByItsTimer() throws Exception {
    var ended = beforeItsWait("failed before its wait", "bash -c 'echo said; exit 3'");

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    var log = runs.resolve("early").resolve(logOf("failed before its wait"));
    assertEquals(List.of("FAIL failed before its wait (see " + log + ")"), report("early"));
    assertEquals("said\n", Files.readString(log));
  }

  /**
   * The check {@code name} of {@code body} at {@link #LIMIT}, its body over before its wait is
   * reached; then every process of its timer ends.
   */
  private Child.Ended beforeItsWait(String name, String body) throws Exception {
    run("mkfifo", dir.resolve("go").toString());
    var ended =
        Child.run(
            shell(
                SOURCED
                    + WAITS_ONCE_THE_BODY_HAS_ENDED
                    + "check_within %s early '%s' %s".formatted(LIMIT, name, body),
                SCRIPT.toString()));
    assertEveryTimerEnds();
    return ended;
  }

  /**
   * Every timer a check started, its shell and its {@code sleep}, ends. Its shell has ended when
   * the check returns; its {@code sleep}, signalled with it, may finish dying just after.
   */
  private void assertEveryTimerEnds() throws Exception {
    var timers = Files.readAllLines(dir.resolve("timers"));
    assertFalse(timers.isEmpty(), "no check started a timer");
    for (var pid : timers.stream().flatMap(timer -> Stream.of(timer.split(" "))).toList()) {
      var process = ProcessHandle.of(Long.parseLong(pid));
      if (process.isPresent()) {
        try {
          process.get().onExit().get(Child.PATIENCE.toMillis(), TimeUnit.MILLISECONDS);
        } catch (TimeoutException running) {
          throw new AssertionError("the timer's process " + pid + " outlived its check", running);
        }
      }
    }
  }

  @Test
  void provisioningTurnsOffUbuntusDailyUpgradeAndLetsARunningOneFinishBeforeSailIsInstalled()
      throws Exception {
    boxesWhoseCurlRuns(
        """
        while (( $# )); do [[ $1 == -o ]] && out=$2; shift; done
        [[ -n ${out:-} ]] || { echo "curl: the installer would go straight into a pipe" >&2; exit 2; }
        printf '%s\\n' 'echo "install $*" >> "$FLEET_TEST/events-$BOX"' \\
          'echo "$0" > "$FLEET_TEST/installer-$BOX"' > "$out"
        """);

    var ended = Child.run(fleet(Map.of(), "install", "quiet", "0.76.0"));

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    for (var name : BOXES) {
      assertEquals(
          List.of(
              "systemctl disable --now " + TIMERS,
              "upgrade activating",
              "upgrade inactive",
              "install 0.76.0"),
          Files.readAllLines(dir.resolve("events-" + name)),
          name);
      var installer = Path.of(Files.readString(dir.resolve("installer-" + name)).strip());
      assertFalse(Files.exists(installer), installer + " was left on " + name);
    }
    assertTrue(
        report("quiet").contains("PASS no box runs Ubuntu's daily package timers"),
        String.join("\n", report("quiet")));
  }

  /** A candidate that prints no version would otherwise install the latest release in its stead. */
  @Test
  void aCandidateThatNamesNoReleaseFailsItsInstallWithTheInstallersRefusal() throws Exception {
    boxesWhoseCurlRuns(MAINS_INSTALLER_OFFLINE.formatted(INSTALLER));
    var candidate = dir.resolve("candidate");
    executable(candidate, "exit 0\n");

    var ended = Child.run(fleet(Map.of(), "install", "quiet", candidate.toString()));

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertEveryInstallFailedSaying(candidate.toString(), "Not a Sail version: \"\"");
  }

  @Test
  void aReleaseHoldingASemicolonRunsNoSecondCommandOnTheBox() throws Exception {
    boxesWhoseCurlRuns(MAINS_INSTALLER_OFFLINE.formatted(INSTALLER));
    var injected = dir.resolve("injected");
    var release = "9.9.9;touch " + injected;

    var ended = Child.run(fleet(Map.of(), "install", "quiet", release));

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertEveryInstallFailedSaying(release, "Not a Sail version: \"9.9.9?touch?");
    assertFalse(Files.exists(injected), injected + " was made on a box");
  }

  @Test
  void aBoxWhoseDailyUpgradeTimerIsStillOnFailsTheCheckNamingIt() throws Exception {
    Files.writeString(dir.resolve("timers-client"), "inactive\nactive\ndisabled\nenabled\n");
    remote(READS_ITS_INPUT + answersTimers());

    var ended = Child.run(fleet(Map.of(), "install", "loud", "0.76.0"));

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    var name = "no box runs Ubuntu's daily package timers";
    var log = runs.resolve("loud").resolve(logOf(name));
    assertTrue(report("loud").contains("FAIL " + name + " (see " + log + ")"));
    assertTrue(
        Files.readString(log).contains("client: inactive active disabled enabled"),
        Files.readString(log));
  }

  /**
   * The stand-in's answer to the timers check: each box's states, or both off, ending as {@code
   * systemctl is-enabled} does, 1 when none is enabled.
   */
  private void assertEveryInstallFailedSaying(String version, String words) throws Exception {
    for (var box : BOXES) {
      var name = "install " + version + " on " + box;
      var log = runs.resolve("quiet").resolve(logOf(name));
      assertTrue(
          report("quiet").contains("FAIL " + name + " (see " + log + ")"),
          String.join("\n", report("quiet")));
      assertTrue(Files.readString(log).contains(words), Files.readString(log));
    }
  }

  /** Boxes whose {@code curl} runs {@code curl}, each provisioned through the box's own tools. */
  private void boxesWhoseCurlRuns(String curl) throws IOException {
    var box = Files.createDirectories(dir.resolve("box"));
    executable(box.resolve("sudo"), "exec \"$@\"\n");
    executable(box.resolve("sleep"), "exit 0\n");
    executable(box.resolve("curl"), curl);
    executable(
        box.resolve("systemctl"),
        """
        case $1 in
          disable) echo "systemctl $*" >> "$FLEET_TEST/events-$BOX" ;;
          is-active)
            state=inactive
            [[ -e $FLEET_TEST/upgraded-$BOX ]] || { state=activating; : > "$FLEET_TEST/upgraded-$BOX"; }
            echo "upgrade $state" >> "$FLEET_TEST/events-$BOX"
            [[ $2 == --quiet ]] || printf 'inactive\\n%s\\n' "$state"
            exit 3 ;;
        esac
        """);
    remote(
        READS_ITS_INPUT
            + """
            case $2 in
              *"disable --now"*) PATH=$FLEET_TEST/box:$PATH BOX=$1 exec bash -c "$2" ;;
              *"main/install.sh"*) PATH=$FLEET_TEST/box:$PATH BOX=$1 exec bash -c "$2" ;;
            esac
            """
            + answersTimers());
  }

  private static String answersTimers() {
    return """
        case $2 in
          *"is-enabled %s"*)
            cat "$FLEET_TEST/timers-$1" 2> /dev/null && exit 0
            printf 'inactive\\ninactive\\ndisabled\\ndisabled\\n'
            exit 1 ;;
        esac
        """
        .formatted(TIMERS);
  }

  /**
   * The script's functions sourced, its caller's input a line that ends, and {@code checks} run
   * twice with the run as {@code $1}: once as a group's fleet under {@code in_parallel}, as {@code
   * ci/fleet run} runs it, in run {@code grouped-access}, then once alone, as a serial run does, in
   * run {@code alone}.
   */
  private Child.Ended inAGroupAndAlone(String checks) throws Exception {
    return Child.run(
        shell(
            "source <(sed '/^case ${1:-} in$/,$d' \"$0\") && checks() { "
                + checks
                + "; } && fleet() { checks \"$1\"; } && mkdir -p \"$RUNS/grouped\""
                + " && { in_parallel grouped 0.76.0 '' access || true; checks alone || true; }",
            SCRIPT.toString()),
        "the caller's input\n",
        Child.PATIENCE);
  }

  private static String readFifo(Path fifo) {
    try {
      return Files.readString(fifo);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  private Call callEndingWith(String command) throws IOException {
    return calls().stream()
        .filter(call -> call.command().endsWith(command))
        .findFirst()
        .orElseThrow(() -> new AssertionError("no call ends with " + command));
  }

  /** One ssh the script made: the box, the remote command, and what that command read. */
  private record Call(String box, String command, Path in, Path pid) {}

  private List<Call> calls() throws IOException {
    try (Stream<Path> files = Files.list(calls)) {
      var made = new ArrayList<Call>();
      for (var box : files.filter(file -> file.toString().endsWith(".box")).sorted().toList()) {
        var call = box.toString().substring(0, box.toString().length() - ".box".length());
        made.add(
            new Call(
                Files.readString(box),
                Files.readString(Path.of(call + ".command")),
                Path.of(call + ".in"),
                Path.of(call + ".pid")));
      }
      return made;
    }
  }

  private List<String> report(String run) throws IOException {
    return Files.readAllLines(runs.resolve(run).resolve("report.txt"));
  }

  /** A check's log file name, as the script makes it. */
  private String logOf(String name) throws Exception {
    var named =
        Child.run(
            shell(
                "source <(sed '/^case ${1:-} in$/,$d' \"$0\") && log_name \"$1\"",
                SCRIPT.toString(),
                name));
    assertEquals(0, named.exit(), named.stderr());
    return named.stdout();
  }

  /** The text of the script's single-quoted constant {@code name}. */
  private static String constant(String name) throws IOException {
    var script = Files.readString(SCRIPT);
    var start = script.indexOf("readonly " + name + "='") + ("readonly " + name + "='").length();
    return script.substring(start, script.indexOf("'\n", start));
  }

  /**
   * The script run with {@code args} while the test holds its input open, a pipe nobody closes,
   * until it has ended or {@link Child#PATIENCE} has passed.
   */
  private Child.Ended whileItsInputStaysOpen(String... args) throws Exception {
    var builder = fleet(Map.of(), args).redirectErrorStream(true);
    var process = builder.start();
    var lines = new LinkedBlockingQueue<String>();
    var drained = Child.drain(process, lines);
    try {
      var ended = process.waitFor(Child.PATIENCE.toMillis(), TimeUnit.MILLISECONDS);
      assertTrue(ended, "still running while its input stayed open: " + lines);
      assertTrue(drained.join(Child.PATIENCE), "what it started still holds its output: " + lines);
      return new Child.Ended(process.exitValue(), String.join("\n", lines), "");
    } finally {
      Child.end(process);
      drained.join(Child.PATIENCE);
    }
  }

  private ProcessBuilder fleet(Map<String, String> env, String... args) {
    var command = new ArrayList<>(List.of(SCRIPT.toString()));
    command.addAll(List.of(args));
    return builder(env, command);
  }

  /** {@code bash -c line} with {@code args} as its {@code $0} and on, in the stand-ins' cloud. */
  private ProcessBuilder shell(String line, String... args) {
    var command = new ArrayList<>(List.of("bash", "-c", line));
    command.addAll(List.of(args));
    return builder(Map.of(), command);
  }

  private ProcessBuilder builder(Map<String, String> env, List<String> command) {
    var builder = new ProcessBuilder(command);
    builder.directory(dir.toFile());
    builder.environment().putAll(env);
    builder.environment().put("FLEET_TEST", dir.toString());
    builder.environment().put("FLEET_RUNS", runs.toString());
    builder.environment().put("PATH", dir.resolve("bin") + ":" + builder.environment().get("PATH"));
    return builder;
  }

  private void remote(String body) throws IOException {
    executable(dir.resolve("remote"), body);
  }

  private static void executable(Path file, String body) throws IOException {
    Files.writeString(file, "#!/usr/bin/env bash\n" + body);
    Files.setPosixFilePermissions(file, PosixFilePermissions.fromString("rwx------"));
  }

  private Child.Ended run(String... command) throws Exception {
    var ran = Child.run(new ProcessBuilder(command).directory(dir.toFile()));
    assertEquals(0, ran.exit(), String.join(" ", command) + ": " + ran.stdout() + ran.stderr());
    return ran;
  }
}
