/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ProjectDefinition;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

class AgentSessionTest {

  /**
   * Note A: a terminal that ended takes its pid file with it while the file still names it, so a
   * later claim never signals a pid the box has given another process; a file a later terminal
   * wrote is left to it.
   */
  @Test
  void aPidFileIsForgottenOnlyWhileItStillNamesThePidThatEnded(@TempDir Path dir) throws Exception {
    var mine = Files.writeString(dir.resolve("mine.pid"), "3472\n");
    var later = Files.writeString(dir.resolve("later.pid"), "4262\n");

    for (var file : List.of(mine, later)) {
      var forgot =
          Child.run(
              new ProcessBuilder(
                  "bash", "-c", AgentSession.FORGET_PID_SCRIPT, "bash", file.toString(), "3472"));
      assertEquals(0, forgot.exit(), forgot.stderr());
    }

    assertFalse(Files.exists(mine), "the ended terminal's file is gone");
    assertEquals("4262\n", Files.readString(later), "another's file is kept");
    var shell = new ScriptedShellExecutor();
    new AgentSession(shell).forgetPid("acme-a", AgentUnit.TERMINAL, 3472);
    assertEquals(
        List.of(
            String.join(
                " ",
                ContainerExec.asDevUser(
                    "acme-a",
                    List.of(
                        "bash",
                        "-c",
                        AgentSession.FORGET_PID_SCRIPT,
                        "bash",
                        AgentUnit.TERMINAL.pidPath(),
                        "3472")))),
        shell.invocations());
  }

  private static final String RUN_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  private static final AgentUnit RUN_UNIT = AgentUnit.forRun(RUN_ID);

  @Test
  void ensureDirectoryRunsCorrectCommand() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var session = new AgentSession(shell);

    session.ensureDirectory("acme-health");

    var cmds = shell.invocations();
    assertEquals(1, cmds.size());
    assertTrue(cmds.getFirst().contains("mkdir -p /home/dev/.sail"));
    assertTrue(cmds.getFirst().contains("acme-health"));
  }

  @Test
  void queryStatusWhenRunning() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onOk("kill -0 12345", "")
            .onOk(
                "cat " + RUN_UNIT.sessionPath(),
                "{\"task\":\"implement auth\",\"started_at\":\"2026-02-21T03:00:00Z\","
                    + "\"branch\":\"sail/snap-20260221\",\"log_path\":\""
                    + RUN_UNIT.logPath()
                    + "\"}");
    var session = new AgentSession(shell);

    var info = session.queryStatus("acme-health", RUN_UNIT);

    assertNotNull(info);
    assertTrue(info.running());
    assertEquals(12345, info.pid());
    assertEquals("implement auth", info.task());
    assertEquals("2026-02-21T03:00:00Z", info.startedAt());
    assertEquals("sail/snap-20260221", info.branch());
    assertEquals(RUN_UNIT.logPath(), info.logPath());
  }

  @Test
  void parseStartTicksReadsField22AfterTheCommField() {
    assertEquals(
        12345L,
        AgentSession.parseStartTicks(
            "77 (my (weird) app) S 1 2 3 4 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 12345 100 5"));
    assertNull(AgentSession.parseStartTicks("no stat line"));
    assertNull(AgentSession.parseStartTicks("77 (short) S 1 2"));
  }

  @Test
  void readProcessStartTicksReadsProcStatInTheContainer() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "cat /proc/123/stat",
                "123 (bash) S 1 123 123 0 -1 4194560 0 0 0 0 0 0 0 0 20 0 1 0 555 0 0");
    var session = new AgentSession(shell);

    assertEquals(555L, session.readProcessStartTicks("acme-health", 123));
    assertNull(session.readProcessStartTicks("acme-health", 999));
  }

  @Test
  void unitActiveAsksSystemdAndNeverTheFile() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("is-active " + RUN_UNIT.service());
    var session = new AgentSession(shell);

    assertTrue(session.unitActive("acme-health", RUN_UNIT));
    assertTrue(
        shell.invocations().getFirst().contains("systemctl --user --quiet is-active"),
        shell.invocations().getFirst());
    assertFalse(new AgentSession(new ScriptedShellExecutor()).unitActive("acme-health", RUN_UNIT));
  }

  @Test
  void queryStatusWhenStopped() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onFail("kill -0 12345", "No such process")
            .onOk(
                "cat " + RUN_UNIT.sessionPath(),
                "{\"task\":\"implement auth\",\"started_at\":\"2026-02-21T03:00:00Z\","
                    + "\"branch\":\"\",\"log_path\":\""
                    + RUN_UNIT.logPath()
                    + "\"}");
    var session = new AgentSession(shell);

    var info = session.queryStatus("acme-health", RUN_UNIT);

    assertNotNull(info);
    assertFalse(info.running());
    assertEquals(12345, info.pid());
  }

  @Test
  void queryStatusWhenNoPidFile() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onFail("cat " + RUN_UNIT.pidPath(), "No such file")
            .onOk(
                "systemctl --user show " + RUN_UNIT.service() + " --property=MainPID --value",
                "0\n");
    var session = new AgentSession(shell);

    var info = session.queryStatus("acme-health", RUN_UNIT);

    assertNull(info);
  }

  @Test
  void anAgentWhoseNamedProcessIsAliveIsRunning() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onOk("kill -0 12345", "")
            .onOk("cat " + RUN_UNIT.sessionPath(), "task: fix it\nbranch: feat/auth\n");

    var presence = new AgentSession(shell).presence("acme-health", RUN_UNIT);

    var running = assertInstanceOf(AgentSession.Presence.Running.class, presence);
    assertEquals(12345, running.session().pid());
    assertEquals("fix it", running.session().task());
  }

  private static final String ASKED_WHETHER_THERE = "printf gone";

  @Test
  void anAgentTheContainerAnswersIsGoneIsGone() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onFail("kill -0 12345", "No such process")
            .onOk(ASKED_WHETHER_THERE, "gone");

    assertInstanceOf(
        AgentSession.Presence.Gone.class,
        new AgentSession(shell).presence("acme-health", RUN_UNIT));
    var asked =
        shell.invocations().stream()
            .filter(command -> command.contains(ASKED_WHETHER_THERE))
            .toList();
    assertEquals(1, asked.size(), "the question is put to the container as one script");
    assertTrue(
        asked.getFirst().endsWith(" bash " + RUN_UNIT.pidPath() + " " + RUN_UNIT.service()),
        "the run's pid file and unit travel as arguments, never as script text: "
            + asked.getFirst());
  }

  @Test
  void aContainerThatRunsNoCommandSaysNothingOfItsAgent() throws Exception {
    var unitless = AgentUnit.recorded(RUN_ID, "");
    var shell =
        new ScriptedShellExecutor(
            new ShellExec.Result(1, "", "Error: websocket: close 1006 (abnormal closure)"));

    for (var unit : List.of(RUN_UNIT, unitless)) {
      assertInstanceOf(
          AgentSession.Presence.Unanswered.class,
          new AgentSession(shell).presence("acme-health", unit),
          "every command fails alike for a process that is gone and a container that is");
    }
  }

  @Test
  void anAnswerThatIsNeitherWordIsNoAnswer() throws Exception {
    var printedNothing = new ScriptedShellExecutor().onOk(ASKED_WHETHER_THERE, "");
    var printedAndFailed =
        new ScriptedShellExecutor()
            .on(ASKED_WHETHER_THERE, new ShellExec.Result(1, "gone", "connection reset"));

    for (var shell : List.of(printedNothing, printedAndFailed)) {
      assertInstanceOf(
          AgentSession.Presence.Unanswered.class,
          new AgentSession(shell).presence("acme-health", RUN_UNIT),
          "only the word of an exec that came back whole is believed");
    }
  }

  @Test
  void commandsLostWhileAnAgentLivesNeverReadItAsGone() throws Exception {
    var lostTheFirstRead =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onceOnFail("kill -0 12345", "Error: websocket: close 1006 (abnormal closure)")
            .onOk(ASKED_WHETHER_THERE, "alive");
    var lostEveryRead =
        new ScriptedShellExecutor()
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onFail("kill -0 12345", "Error: websocket: close 1006 (abnormal closure)")
            .onOk(ASKED_WHETHER_THERE, "alive");

    assertInstanceOf(
        AgentSession.Presence.Running.class,
        new AgentSession(lostTheFirstRead).presence("acme-health", RUN_UNIT));
    assertInstanceOf(
        AgentSession.Presence.Unanswered.class,
        new AgentSession(lostEveryRead).presence("acme-health", RUN_UNIT),
        "the container says the agent is alive and its status still cannot be read: however"
            + " many commands are lost, a live agent is never read as gone");
  }

  @Test
  void aSessionThatWasNeverAUnitIsAskedAfterByItsPidFileAlone() throws Exception {
    var unitless = AgentUnit.recorded(RUN_ID, "");
    var shell = new ScriptedShellExecutor().onOk(ASKED_WHETHER_THERE, "gone");

    assertInstanceOf(
        AgentSession.Presence.Gone.class,
        new AgentSession(shell).presence("acme-health", unitless));
    assertTrue(
        shell.invocations().stream()
            .filter(command -> !command.contains(ASKED_WHETHER_THERE))
            .noneMatch(command -> command.contains("systemctl")),
        "a session that was never a unit has no manager to ask: " + shell.invocations());
    assertTrue(
        shell.invocations().getLast().endsWith(" bash " + unitless.pidPath() + " "),
        "and the script is told so, by a blank unit: " + shell.invocations().getLast());
  }

  @Test
  void aSessionFileTheAgentWroteNonsenseIntoNeverStopsItsStatusBeingRead() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk("cat " + RUN_UNIT.pidPath(), "12345\n")
            .onOk("kill -0 12345", "")
            .onOk("cat " + RUN_UNIT.sessionPath(), "{ not: [yaml");

    var info = new AgentSession(shell).queryStatus("acme-health", RUN_UNIT);

    assertTrue(info.running());
    assertEquals("", info.task(), "the agent can write that file; what it wrote is not trusted");
  }

  @Test
  void queryStatusFallsBackToSystemdMainPid() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onFail("cat " + RUN_UNIT.pidPath(), "No such file")
            .onOk(
                "systemctl --user show " + RUN_UNIT.service() + " --property=MainPID --value",
                "54321\n")
            .onOk("kill -0 54321", "")
            .onOk(
                "cat " + RUN_UNIT.sessionPath(),
                "{\"task\":\"polish ui\",\"started_at\":\"2026-05-07T03:00:00Z\","
                    + "\"branch\":\"feat/ui\",\"log_path\":\""
                    + RUN_UNIT.logPath()
                    + "\"}");
    var session = new AgentSession(shell);

    var info = session.queryStatus("acme-health", RUN_UNIT);

    assertNotNull(info);
    assertTrue(info.running());
    assertEquals(54321, info.pid());
    assertEquals("polish ui", info.task());
  }

  @Test
  void queryStatusWhenPidFileEmpty() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("cat " + RUN_UNIT.pidPath(), "");
    var session = new AgentSession(shell);

    var info = session.queryStatus("acme-health", RUN_UNIT);

    assertNull(info);
  }

  @Test
  void queryStatusWhenPidNotANumber() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("cat " + RUN_UNIT.pidPath(), "not-a-number\n");
    var session = new AgentSession(shell);

    var info = session.queryStatus("acme-health", RUN_UNIT);

    assertNull(info);
  }

  private static final String ACTIVE = "ActiveState=active\nExecMainStatus=0\nEnvironment=\n";
  private static final String INACTIVE = "ActiveState=inactive\nExecMainStatus=0\nEnvironment=\n";
  private static final String SHOW = "systemctl --user show " + RUN_UNIT.service();
  private static final String SIGTERM = "--kill-who=all --signal=SIGTERM " + RUN_UNIT.service();
  private static final String SIGKILL = "--kill-who=all --signal=SIGKILL " + RUN_UNIT.service();

  private static long count(ScriptedShellExecutor shell, String fragment) {
    return shell.invocations().stream().filter(c -> c.contains(fragment)).count();
  }

  @Test
  void killAgentKillsTheWholeUnitCgroupNeverABarePid() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", "")).onOk(SHOW, ACTIVE);
    var session = new AgentSession(shell);

    session.killAgent("acme-health", RUN_UNIT);

    assertEquals(1, count(shell, SIGTERM), "TERM must address every member of the unit cgroup");
    assertEquals(1, count(shell, "sleep 3"));
    assertEquals(
        1, count(shell, SIGKILL), "a unit still active after the grace gets a cgroup-wide SIGKILL");
    assertTrue(
        shell.invocations().stream()
            .noneMatch(c -> c.contains("kill 9999") || c.contains("kill -9 9999")),
        "the pid file names only the launch wrapper; a bare pid kill orphans the agent's"
            + " children inside the still-active unit");
  }

  @Test
  void aUnitThatDiesInTheGraceIsEndedWithNoSigkillAndItsPidFileRemoved() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", "")).onOk(SHOW, INACTIVE);
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Ended.class, halt);
    assertEquals(0, count(shell, SIGKILL));
    assertEquals(1, count(shell, "reset-failed " + RUN_UNIT.service()));
    assertEquals(1, count(shell, "rm -f " + RUN_UNIT.pidPath()));
  }

  @Test
  void aUnitThatDiesOnlyUnderSigkillIsEndedOnceTheContainerSaysSo() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onceOnOk("--property=ActiveState", ACTIVE)
            .onOk(SHOW, INACTIVE);
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Ended.class, halt);
    assertEquals(1, count(shell, SIGKILL));
    assertEquals(2, count(shell, SHOW), "asked after the grace, and again after the SIGKILL");
    assertEquals(1, count(shell, "rm -f " + RUN_UNIT.pidPath()));
  }

  @Test
  void aSigtermThatCouldNotBeDeliveredIsUnansweredAndNothingElseIsTouched() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail(SIGTERM, "Failed to connect to bus");
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Unanswered.class, halt);
    assertEquals(
        List.of(), shell.invocations().stream().filter(c -> !c.contains(SIGTERM)).toList());
  }

  @Test
  void aManagerThatDoesNotAnswerAfterTheSigtermIsUnansweredAndThePidFileIsKept() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onFail(SHOW, "Failed to connect to bus");
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Unanswered.class, halt);
    assertEquals(1, count(shell, SIGTERM), "the signal was delivered");
    assertEquals(0, count(shell, SIGKILL), "no SIGKILL at a unit nothing says is still there");
    assertEquals(0, count(shell, "reset-failed"));
    assertEquals(
        0,
        count(shell, "rm -f"),
        "the pid file is what still says the agent may be alive: it is kept");
  }

  @Test
  void aManagerThatGoesSilentAfterTheSigkillIsUnansweredAndThePidFileIsKept() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onceOnOk("--property=ActiveState", ACTIVE)
            .onFail(SHOW, "Failed to connect to bus");
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Unanswered.class, halt);
    assertEquals(1, count(shell, SIGKILL));
    assertEquals(0, count(shell, "reset-failed"));
    assertEquals(0, count(shell, "rm -f"));
  }

  @Test
  void aUnitStillActiveAfterBothSignalsSurvivedAndItsPidFileIsKept() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", "")).onOk(SHOW, ACTIVE);
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Survived.class, halt);
    assertEquals(1, count(shell, SIGTERM));
    assertEquals(1, count(shell, SIGKILL));
    assertEquals(0, count(shell, "reset-failed"));
    assertEquals(0, count(shell, "rm -f"));
    assertTrue(
        count(shell, SHOW) > 2,
        "systemd observes an exit a moment after the signal: a unit is asked more than once"
            + " before it is said to have survived");
  }

  @Test
  void aSigkillTheContainerRefusesOverALiveUnitIsSurvivedNotAnError() throws Exception {
    var shell =
        new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
            .onOk(SHOW, ACTIVE)
            .onFail(SIGKILL, "Operation not permitted");
    var session = new AgentSession(shell);

    var halt = session.killAgent("acme-health", RUN_UNIT);

    assertInstanceOf(AgentSession.Halt.Survived.class, halt);
    assertEquals(0, count(shell, "rm -f"));
  }

  private static final AgentUnit FOREGROUND = AgentUnit.recorded(RUN_ID, "");

  private static final AgentUnit CHAT = AgentUnit.chat(RUN_ID);

  /** The halt of {@code unit}'s process as it reaches the container: its paths, grace and asks. */
  private static String haltOf(AgentUnit unit) {
    return "sh " + unit.pidPath() + " " + unit.startPath() + " 3 5";
  }

  /**
   * A started process's halt is one script in the container, its paths as arguments, and only the
   * word it prints is believed: a run that failed or said nothing is unanswered, whatever it
   * printed. A unitless run's halt, a foreground session's, a live member's and a workspace's
   * terminal's, is that same script: no pid is signalled before its identity is checked.
   */
  @Test
  void aStartedProcessIsHaltedByOneScriptWhoseWordAloneIsBelieved() throws Exception {
    var answers =
        List.of(
            new ShellExec.Result(0, "gone", ""),
            new ShellExec.Result(0, "alive", ""),
            new ShellExec.Result(0, "", ""),
            new ShellExec.Result(1, "gone", "Error: websocket: close 1006"));
    for (var unit : List.of(CHAT, FOREGROUND, AgentUnit.live(RUN_ID), AgentUnit.TERMINAL)) {
      var halts = new ArrayList<AgentSession.Halt>();
      for (var answer : answers) {
        var shell = new ScriptedShellExecutor().on(haltOf(unit), answer);
        var session = new AgentSession(shell);
        halts.add(
            unit == CHAT
                ? session.killStarted("acme-try", unit)
                : session.killAgent("acme-try", unit));

        assertEquals(1, shell.invocations().size(), "one script, and nothing removed beside it");
        assertEquals(1, count(shell, haltOf(unit)), unit.pidPath());
      }

      assertEquals(
          List.of(
              AgentSession.Halt.Ended.class,
              AgentSession.Halt.Survived.class,
              AgentSession.Halt.Unanswered.class,
              AgentSession.Halt.Unanswered.class),
          halts.stream().map(Object::getClass).toList(),
          unit.pidPath());
    }
  }

  /**
   * The halt's script on this machine's real processes: the process its wrapper recorded is ended
   * and its pid file removed; a pid another process holds (one that started at another time: this
   * test's own), the pid of a process gone, and a live pid with no record are never signalled, and
   * read as gone.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void theHaltSignalsOnlyTheProcessItsWrapperRecorded(@TempDir Path dir) throws Exception {
    var right = process("sleep", "300");
    var reused = process("sleep", "300");
    var dead = process("sleep", "300");
    var deadStart = startOf(dead);
    dead.destroy();
    assertTrue(dead.waitFor(10, TimeUnit.SECONDS));
    var unrecorded = process("sleep", "300");

    var rightSaid = halted(dir, "right", right, startOf(right));
    var reusedSaid =
        halted(
            dir,
            "reused",
            reused,
            Files.readString(
                Path.of("/proc", String.valueOf(ProcessHandle.current().pid()), "stat")));
    var deadSaid = halted(dir, "dead", dead, deadStart);
    var unrecordedSaid = halted(dir, "unrecorded", unrecorded, null);

    assertEquals(
        List.of("gone", "gone", "gone", "gone"),
        List.of(rightSaid, reusedSaid, deadSaid, unrecordedSaid));
    assertTrue(right.waitFor(10, TimeUnit.SECONDS));
    assertEquals(143, right.exitValue(), "by SIGTERM");
    assertTrue(reused.isAlive(), "another process at the pid is never signalled");
    assertTrue(unrecorded.isAlive(), "a pid with no record is never signalled");
    for (var name : List.of("right", "reused", "dead", "unrecorded")) {
      assertFalse(Files.exists(dir.resolve(name + ".pid")), name + "'s pid file is removed");
    }
  }

  private static String startOf(Process process) throws IOException {
    return Files.readString(Path.of("/proc", String.valueOf(process.pid()), "stat"));
  }

  /** What the halt's script says of {@code process}, its start recorded as {@code start}. */
  private static String halted(Path dir, String name, Process process, String start)
      throws IOException, InterruptedException {
    var pid = Files.writeString(dir.resolve(name + ".pid"), process.pid() + "\n");
    var record = dir.resolve(name + ".pid.start");
    if (start != null) {
      Files.writeString(record, start);
    }
    var ran =
        Child.run(
            new ProcessBuilder(
                "sh",
                "-c",
                AgentSession.KILL_STARTED_SCRIPT,
                "sh",
                pid.toString(),
                record.toString(),
                "1",
                "5"));
    assertEquals(0, ran.exit(), ran.stderr());
    return ran.stdout();
  }

  /**
   * The halt's ladder on this machine's real processes: the process its wrapper recorded that
   * outlives its SIGTERM is sent SIGKILL, still being the one recorded, and the script answers gone
   * with its pid file removed.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aRecordedProcessThatIgnoresTheSigtermIsEndedByTheSigkill(@TempDir Path dir)
      throws Exception {
    var stubborn = process("bash", "-c", "trap '' TERM; echo ready; while :; do sleep 1; done");
    assertEquals("ready", stubborn.inputReader().readLine(), "the signal is ignored from here on");

    var said = halted(dir, "stubborn", stubborn, startOf(stubborn));

    assertEquals("gone", said);
    assertTrue(stubborn.waitFor(10, TimeUnit.SECONDS));
    assertEquals(137, stubborn.exitValue(), "by SIGKILL");
    assertFalse(Files.exists(dir.resolve("stubborn.pid")));
  }

  /**
   * A halt that judged a stale pid file's process gone removes the file only while it still holds
   * that pid: a terminal that named itself in the file meanwhile (its start, then its pid, as its
   * wrapper writes them) keeps its name, so the claim it then yields to can end it. The new write
   * is held here until the halt's last look at the old pid, just before its removal.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aHaltKeepsThePidFileANewProcessWroteAfterItJudgedTheOldOne(@TempDir Path dir)
      throws Exception {
    var old = process("sleep", "300");
    var oldStart = startOf(old);
    old.destroy();
    assertTrue(old.waitFor(10, TimeUnit.SECONDS));
    var fresh = process("sleep", "300");
    var pid = Files.writeString(dir.resolve("terminal.pid"), old.pid() + "\n");
    var record = Files.writeString(dir.resolve("terminal.pid.start"), oldStart);
    var bin = Files.createDirectories(dir.resolve("bin"));
    var held = dir.resolve("held");
    var sed =
        Files.writeString(
            bin.resolve("sed"),
            """
            #!/bin/sh
            n=$(($(cat "$COUNT" 2>/dev/null || echo 0) + 1))
            echo "$n" > "$COUNT"
            if [ "$n" = 3 ]; then
              cat "/proc/$FRESH/stat" > "$RECORD" && echo "$FRESH" > "$PID" && : > "$HELD"
            fi
            PATH=${PATH#*:} exec sed "$@"
            """);
    Files.setPosixFilePermissions(sed, PosixFilePermissions.fromString("rwx------"));
    var halt =
        new ProcessBuilder(
            "sh",
            "-c",
            AgentSession.KILL_STARTED_SCRIPT,
            "sh",
            pid.toString(),
            record.toString(),
            "0",
            "0");
    var env = halt.environment();
    env.put("PATH", bin + ":" + env.get("PATH"));
    env.put("COUNT", dir.resolve("count").toString());
    env.put("FRESH", String.valueOf(fresh.pid()));
    env.put("RECORD", record.toString());
    env.put("PID", pid.toString());
    env.put("HELD", held.toString());

    var ran = Child.run(halt);

    assertTrue(Files.exists(held), "the new name was written during the halt's last judgement");
    assertEquals("gone", ran.stdout(), ran.stderr());
    assertEquals(fresh.pid() + "\n", Files.readString(pid), "the new process keeps its name");
    assertTrue(fresh.isAlive(), "and is not signalled");
  }

  /**
   * A process may name itself with a newline, which splits its stat line in two: its start is still
   * read from the last {@code ") "} on, field 22 and no other. One at the pid whose start is not
   * the recorded one is never signalled, though every other field of the two matches; the one
   * recorded is.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aProcessWhoseNameHoldsANewlineIsTheRecordedOneByItsStartAlone(@TempDir Path dir)
      throws Exception {
    var sleep =
        Stream.of("/usr/bin/sleep", "/bin/sleep").map(Path::of).filter(Files::exists).findFirst();
    var named = Files.createSymbolicLink(dir.resolve("x\ny) z"), sleep.orElseThrow());
    var odd = process(named.toString(), "300");
    var stat = startOf(odd);
    assertTrue(stat.contains("(x\ny) z)"), "the name splits the stat line: " + stat);
    var close = stat.lastIndexOf(") ") + 2;
    var fields = stat.substring(close).split(" ", -1);
    fields[19] = String.valueOf(Long.parseLong(fields[19]) + 1);
    var otherStart = stat.substring(0, close) + String.join(" ", fields);

    var otherSaid = halted(dir, "other", odd, otherStart);
    assertTrue(odd.isAlive(), "a process at the pid that started at another time is not signalled");
    var recordedSaid = halted(dir, "odd", odd, stat);

    assertEquals(List.of("gone", "gone"), List.of(otherSaid, recordedSaid));
    assertTrue(odd.waitFor(10, TimeUnit.SECONDS));
    assertEquals(143, odd.exitValue(), "by SIGTERM: it was the process recorded");
  }

  private final List<Process> started = new ArrayList<>();

  @AfterEach
  void endEveryProcess() throws Exception {
    for (var process : started) {
      Child.end(process);
    }
  }

  /** {@code command} running, its output the one pipe it is given, ended once the test has run. */
  private Process process(String... command) throws IOException {
    var process =
        new ProcessBuilder(command)
            .redirectInput(Child.NO_INPUT)
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start();
    started.add(process);
    return process;
  }

  /** The wrapper every launch shape starts its harness with: the run's launch.env, read once. */
  private static final String READS_LAUNCH_ENV =
      "f=/home/dev/.sail/runs/"
          + RUN_ID
          + "/launch.env; set +x; while IFS= read -r kv; do case \"$kv\" in *=*) export \"$kv\""
          + " ;; ?*) unset -v -- \"$kv\" ;; esac; done < \"$f\" || exit 1; rm -f \"$f\"; exec ";

  private static final List<String> AS_DEV =
      List.of(
          "incus",
          "exec",
          "acme",
          "--user",
          "1000",
          "--group",
          "1000",
          "--env",
          "HOME=/home/dev",
          "--env",
          "XDG_RUNTIME_DIR=/run/user/1000",
          "--env",
          "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus",
          "--");

  /** The pass's tidy names the runs directory and every live run, as arguments. */
  @Test
  void removingLaunchFilesAsksTheContainerOnceNamingTheLiveRuns() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));

    assertTrue(new AgentSession(shell).removeLaunchFiles("acme", List.of("r1", "r2")));

    var expected = new ArrayList<>(AS_DEV);
    expected.addAll(
        List.of(
            "sh",
            "-c",
            AgentSession.REMOVE_LAUNCH_FILES,
            "sh",
            "/home/dev/.sail/runs",
            "r1",
            "r2"));
    assertEquals(List.of(expected), shell.arguments());
  }

  /**
   * A launch file goes once it is a minute old and its run is not live; a live run's, and one a
   * launch wrote this minute, stay; nothing else in a run's directory is touched.
   */
  @Test
  @EnabledOnOs(OS.LINUX)
  void theTidyRemovesOnlyOldLaunchFilesOfRunsNotLive(@TempDir Path runs) throws Exception {
    var old = FileTime.from(Instant.now().minus(Duration.ofMinutes(5)));
    for (var run : List.of("live", "dead", "fresh")) {
      Files.createDirectories(runs.resolve(run));
      Files.writeString(runs.resolve(run).resolve("launch.env"), "SAIL_RUN_CREDENTIAL=x\n");
      Files.writeString(runs.resolve(run).resolve("agent.log"), "log");
    }
    for (var run : List.of("live", "dead")) {
      Files.setLastModifiedTime(runs.resolve(run).resolve("launch.env"), old);
    }

    var tidy =
        Child.run(
            new ProcessBuilder(
                "sh", "-c", AgentSession.REMOVE_LAUNCH_FILES, "sh", runs.toString(), "live"));

    assertEquals(0, tidy.exit(), tidy.stderr());
    assertTrue(Files.exists(runs.resolve("live/launch.env")));
    assertFalse(Files.exists(runs.resolve("dead/launch.env")));
    assertTrue(Files.exists(runs.resolve("fresh/launch.env")));
    assertTrue(Files.exists(runs.resolve("dead/agent.log")));
  }

  @Test
  void writeTaskFileMakesTheRunsDirectoryTheDevUsersAloneBeforeWriting(@TempDir Path home)
      throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var unit = AgentUnit.forRun("0197a2f0-0000-7000-8000-000000000001");

    new AgentSession(shell).writeTaskFile("acme", "do it", unit);

    var argv = shell.arguments().getFirst();
    var script = argv.get(argv.indexOf("-c") + 1);
    assertTrue(
        script.startsWith("install -d -m 0700 \"$(dirname \"$2\")\" && printf"),
        "the run directory is private before the redirect, and before launch.env is pushed into"
            + " it: dispatch stages the task first");
    assertEquals(unit.taskPath(), argv.getLast());
    var found = Files.createDirectories(home.resolve("runs/r1"));
    Files.setPosixFilePermissions(found, PosixFilePermissions.fromString("rwxr-xr-x"));
    for (var task : List.of(home.resolve("runs/r1/task.md"), home.resolve("runs/r2/task.md"))) {
      var ran =
          Child.run(
              new ProcessBuilder("bash", "-c", script, "bash", "do it", task.toString())
                  .redirectErrorStream(true));
      assertEquals(0, ran.exit(), ran.stdout());
      assertEquals(
          "rwx------",
          PosixFilePermissions.toString(Files.getPosixFilePermissions(task.getParent())));
      assertEquals("do it", Files.readString(task));
    }
  }

  @Test
  void writeSessionCreatesTheRunScopedParentDirectoryBeforeWriting() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var unit = AgentUnit.forRun("0197a2f0-0000-7000-8000-000000000001");

    new AgentSession(shell)
        .writeSession(
            "acme", "do it", "b1", "auth", "claude-code", "r1", "build", List.of("app"), unit);

    var cmd = shell.invocations().getFirst();
    assertTrue(cmd.contains("mkdir -p \"$(dirname \"$2\")\" && printf"));
    assertTrue(cmd.contains(unit.sessionPath()));
  }

  @Test
  void launchWorkDirUsesSingleTargetRepo() {
    var repo = new ProjectDefinition.Repo("https://github.com/org/web.git", "web", null);

    assertEquals("/home/dev/workspace/web", AgentSession.launchWorkDir("dev", List.of(repo)));
  }

  @Test
  void launchWorkDirUsesWorkspaceForMultipleTargets() {
    var first = new ProjectDefinition.Repo("https://github.com/org/web.git", "web", null);
    var second = new ProjectDefinition.Repo("https://github.com/org/api.git", "api", null);

    assertEquals("/home/dev/workspace", AgentSession.launchWorkDir("dev", List.of(first, second)));
  }

  @Test
  void parseExitStateReadsActiveUnit() {
    var state =
        AgentSession.parseExitState(
            """
            ActiveState=active
            ExecMainStatus=0
            Environment=SAIL_SPEC_ID=scrum-12 SAIL_AGENT=claude-code LANG=C.UTF-8
            """);

    assertTrue(state.active());
    assertEquals(0, state.exitCode());
    assertEquals("scrum-12", state.specId());
    assertEquals("claude-code", state.agentType());
  }

  @Test
  void parseExitStateReadsTheRunRoleFromTheUnitEnvironment() {
    var state =
        AgentSession.parseExitState(
            """
            ActiveState=inactive
            ExecMainStatus=0
            Environment=SAIL_SPEC_ID=scrum-12 SAIL_AGENT=claude-code SAIL_RUN_ID=run-1 SAIL_RUN_ROLE=room
            """);

    assertEquals("room", state.role());
  }

  @Test
  void parseExitStateReadsCleanExit() {
    var state =
        AgentSession.parseExitState(
            """
            ActiveState=inactive
            ExecMainStatus=0
            Environment=SAIL_SPEC_ID=scrum-12 SAIL_AGENT=codex
            """);

    assertFalse(state.active());
    assertEquals(0, state.exitCode());
    assertEquals("scrum-12", state.specId());
    assertEquals("codex", state.agentType());
  }

  @Test
  void parseExitStateReadsFailedExitWithCode() {
    var state =
        AgentSession.parseExitState(
            """
            ActiveState=failed
            ExecMainStatus=137
            Environment=SAIL_SPEC_ID=scrum-12 SAIL_AGENT=claude-code
            """);

    assertFalse(state.active());
    assertEquals(137, state.exitCode());
    assertEquals("scrum-12", state.specId());
  }

  @Test
  void parseExitStateDefaultsToActiveWhenStateUnknown() {
    var state = AgentSession.parseExitState("");

    assertTrue(state.active());
    assertEquals(0, state.exitCode());
    assertEquals("", state.specId());
    assertEquals("", state.agentType());
  }

  @Test
  void parseExitStateToleratesMissingEnvAndGarbageExitCode() {
    var state =
        AgentSession.parseExitState(
            """
            ActiveState=inactive
            ExecMainStatus=
            Environment=
            """);

    assertFalse(state.active());
    assertEquals(0, state.exitCode());
    assertEquals("", state.specId());
    assertEquals("", state.agentType());
  }

  @Test
  void aUnitsExitStatusIsWhatItsManagerShows() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "systemctl --user show " + RUN_UNIT.service(),
                """
                ActiveState=failed
                ExecMainStatus=1
                Environment=SAIL_SPEC_ID=auth SAIL_AGENT=claude-code SAIL_RUN_ID=%s
                """
                    .formatted(RUN_ID));
    var session = new AgentSession(shell);

    var state = session.answeredExitStatus("acme", RUN_UNIT).orElseThrow();

    assertFalse(state.active());
    assertEquals(1, state.exitCode());
    assertEquals("auth", state.specId());
    assertEquals(RUN_ID, state.runId());
  }

  @Test
  void aUnitWhoseManagerDoesNotAnswerHasNoExitStatus() throws Exception {
    var shell =
        new ScriptedShellExecutor().onFail("systemctl --user show " + RUN_UNIT.service(), "boom");

    assertTrue(
        new AgentSession(shell).answeredExitStatus("acme", RUN_UNIT).isEmpty(),
        "silence is not an answer: nothing is said of a unit nobody could ask about");
  }

  @Test
  void aCollectedUnitsExitStatusRecoversItsSpecFromTheSessionFile() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "systemctl --user show " + RUN_UNIT.service(),
                """
                ActiveState=inactive
                ExecMainStatus=0
                Environment=
                """)
            .onOk(
                "cat " + RUN_UNIT.sessionPath(),
                "{\"task\":\"t\",\"branch\":\"b\",\"spec_id\":\"v1-sync-commit-integrity\","
                    + "\"agent_type\":\"claude-code\",\"run_id\":\""
                    + RUN_ID
                    + "\",\"started_at\":\"2026-06-30T16:55:14Z\",\"log_path\":\""
                    + RUN_UNIT.logPath()
                    + "\"}");
    var session = new AgentSession(shell);

    var state = session.answeredExitStatus("sail-mast", RUN_UNIT).orElseThrow();

    assertFalse(state.active(), "a successfully-exited unit is collected and reads as inactive");
    assertEquals(0, state.exitCode());
    assertEquals(
        "v1-sync-commit-integrity",
        state.specId(),
        "spec id must survive unit garbage collection via the durable session file");
    assertEquals("claude-code", state.agentType());
    assertEquals(RUN_ID, state.runId(), "run id must survive unit garbage collection too");
  }

  @Test
  void aUnitsExitStatusPrefersItsEnvironmentWhileItIsStillPresent() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "systemctl --user show " + RUN_UNIT.service(),
                """
                ActiveState=active
                ExecMainStatus=0
                Environment=SAIL_SPEC_ID=scrum-12 SAIL_AGENT=codex SAIL_RUN_ID=%s
                """
                    .formatted(RUN_ID));
    var session = new AgentSession(shell);

    var state = session.answeredExitStatus("acme", RUN_UNIT).orElseThrow();

    assertTrue(state.active());
    assertEquals("scrum-12", state.specId());
    assertEquals("codex", state.agentType());
  }

  @Test
  void writeSessionPersistsSpecIdAgentTypeAndRunIdForDurableRecovery() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var session = new AgentSession(shell);

    session.writeSession(
        "acme",
        "implement auth",
        "branch",
        "v1-sync-commit-integrity",
        "claude-code",
        RUN_ID,
        "build",
        List.of(),
        RUN_UNIT);

    var cmd = shell.invocations().getFirst();
    assertTrue(cmd.contains(RUN_UNIT.sessionPath()));
    assertTrue(cmd.contains("spec_id"), "session must persist spec_id for watcher recovery");
    assertTrue(cmd.contains("v1-sync-commit-integrity"));
    assertTrue(cmd.contains("claude-code"));
    assertTrue(cmd.contains("run_id"), "session must persist run_id for watcher recovery");
    assertTrue(cmd.contains(RUN_ID));
  }

  @Test
  void writeSessionPersistsTheSpecReposForStopGateScoping() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var session = new AgentSession(shell);

    session.writeSession(
        "acme",
        "task",
        "branch",
        "spec-1",
        "claude-code",
        RUN_ID,
        "build",
        List.of("manatee-nexus"),
        RUN_UNIT);

    var cmd = shell.invocations().getFirst();
    assertTrue(cmd.contains("repos"), "session must persist repos for stop-gate scoping");
    assertTrue(cmd.contains("manatee-nexus"), cmd);
  }

  @Test
  void writeSessionPersistsTheRoleForStopGateLaneDecisions() throws Exception {
    var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    var session = new AgentSession(shell);

    session.writeSession(
        "acme", "task", "", "spec-1", "claude-code", RUN_ID, "room", List.of(), RUN_UNIT);

    var cmd = shell.invocations().getFirst();
    assertTrue(cmd.contains("\"role\": \"room\""), cmd);
  }
}
