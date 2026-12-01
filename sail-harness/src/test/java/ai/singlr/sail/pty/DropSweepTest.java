/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * What drops left that nothing ended, swept from the records on disk by the sweep a workspace's
 * lock makes ({@link FileScripts#DROP_SWEEP}) and by each drop's own stage run ({@link
 * FileScripts#DROP_STAGE}); their scripts run for real against a directory as the workspace's would
 * be.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropSweepTest {

  /**
   * A staging's steps in its folder ({@code $1} its stage), made up to step {@code $3}, then on to
   * step {@code $4} once told to on {@code $2/go}; killed there when {@code $5} says so, else said
   * done on {@code $2/ack}, and it stays until ended. It holds {@code $2/ack} open, so a reader
   * that opened it before telling it to go on is answered by its death too.
   */
  private static final String STAGING =
      """
      step() {
        case $1 in
          1) mkdir -m 700 -- "$stage" ;;
          2) cd -- "$stage" ;;
          3) : > .gitignore ;;
          4) mkdir d && cd d ;;
        esac
      }
      stage=$1
      mkfifo "$2/go" "$2/ack"
      exec 3<> "$2/ack"
      for ((i = 1; i <= $3; i++)); do step "$i"; done
      echo ready
      read -r _ < "$2/go"
      for ((i = $3 + 1; i <= $4; i++)); do step "$i"; done
      [ "$5" != killed ] || kill -KILL $$
      echo >&3
      read -r _
      """;

  @TempDir Path dir;
  private Path home;
  private Path workspace;
  private FileScripts files;
  private final List<Process> processes = new CopyOnWriteArrayList<>();

  @BeforeEach
  void setUp() throws IOException {
    home = Files.createDirectory(dir.toRealPath().resolve("home"));
    workspace = Files.createDirectory(home.resolve("workspace"));
    files = FileScriptsTest.over(home, new CopyOnWriteArrayList<>());
  }

  @AfterEach
  void tearDown() throws IOException, InterruptedException {
    for (var process : processes) {
      Child.end(process);
    }
  }

  /**
   * What drops left that nothing ended is swept from what is on disk: drops folders of sessions no
   * longer live, and every recorded stage no process works in, however young; a live session's
   * folder and a stage a process works in are kept; a record naming what is no stage of the home's,
   * or reached through a link, is dropped and what it names kept.
   */
  @Test
  void theSweepRemovesWhatDropsLeftThatNothingEnded() throws Exception {
    var drops = home.resolve(DropStage.DROPS);
    var dead = Files.createDirectories(drops.resolve("gone"));
    var live = Files.createDirectories(drops.resolve("mine"));
    var stages = Files.createDirectories(drops.resolve(".stages"));
    var young =
        Files.createDirectories(workspace.resolve(FileScripts.SAVING + "Young00001.part/d"));
    var held = Files.createDirectories(workspace.resolve(FileScripts.SAVING + "Held000001.part/d"));
    var unrecorded =
        Files.createDirectories(workspace.resolve(FileScripts.SAVING + "Other00001.part"));
    var outside = Files.createDirectories(dir.resolve(FileScripts.SAVING + "Outer00001.part"));
    var linked = Files.createSymbolicLink(home.resolve("linked"), dir);
    var unshaped = Files.createDirectories(workspace.resolve("keep"));
    var records = new ArrayList<Path>();
    for (var stage :
        List.of(
            young.getParent(),
            held.getParent(),
            outside,
            linked.resolve(outside.getFileName()),
            unshaped,
            workspace.resolve(FileScripts.SAVING + "Gone000001.part"))) {
      records.add(Files.createSymbolicLink(stages.resolve("r" + records.size()), stage));
    }
    var working = new ProcessBuilder("cat").directory(held.toFile()).start();
    processes.add(working);
    sweep(List.of("mine"));
    assertFalse(Files.exists(dead));
    assertTrue(Files.exists(live));
    assertFalse(Files.exists(young.getParent()), "a young stage nothing works in is swept");
    assertTrue(Files.exists(held));
    assertTrue(Files.exists(unrecorded), "only what is recorded is swept, never a walk's find");
    assertTrue(Files.exists(outside));
    assertTrue(Files.exists(unshaped));
    try (var left = Files.list(stages)) {
      assertEquals(
          List.of(records.get(1).getFileName().toString()),
          left.map(path -> path.getFileName().toString()).toList(),
          "only the held stage's record is kept");
    }
  }

  /**
   * A sweep never follows a link out: while the drops folder or the records' folder is a link,
   * nothing is removed, neither a dead session's folder nor a recorded stage nothing works in, by
   * the sweep as a lock is made or by a drop's own stage run.
   */
  @Test
  void aSweepRemovesNothingThroughALinkedDropsOrRecordsFolder() throws Exception {
    var stage = Files.createDirectories(workspace.resolve(FileScripts.SAVING + "Young00001.part"));
    var elsewhere = Files.createDirectories(dir.resolve("elsewhere"));
    var dead = Files.createDirectories(elsewhere.resolve("gone"));
    var records = Files.createDirectories(elsewhere.resolve(".stages"));
    var record = Files.createSymbolicLink(records.resolve("r0"), stage);
    var linked =
        Files.createSymbolicLink(
            Files.createDirectories(home.resolve(".sail")).resolve("drops"), elsewhere);
    sweep(List.of());
    assertTrue(Files.exists(dead), "a dead session's folder through the link is kept");
    assertTrue(Files.exists(stage), "a stage through the link is kept");
    Files.delete(linked);
    Files.createSymbolicLink(
        Files.createDirectories(home.resolve(DropStage.DROPS)).resolve(".stages"), records);
    sweep(List.of());
    assertTrue(Files.exists(stage), "a stage recorded through a linked records folder is kept");
    assertTrue(Files.isSymbolicLink(record), "its record is kept");
    try (var staging =
        files.start(
            FileScriptsTest.CONTAINER,
            FileScripts.DROP_STAGE,
            List.of(workspace.toString()),
            true,
            "0",
            "folder",
            "")) {
      assertEquals("ready", staging.field(), "the drop's stage run swept, then staged");
      staging.end();
    }
    assertTrue(Files.exists(stage), "a drop's own sweep removed nothing through the link");
    assertTrue(Files.isSymbolicLink(record), "its record is kept");
  }

  /**
   * A stage's run paused at any step before it works in its stage is kept from a sweep, stage and
   * record; killed there, it leaves nothing a sweep misses: the stage is recorded before it is
   * made, so the next sweep removes the record, and the stage once made, empty or holding its
   * {@code .gitignore}.
   */
  @Test
  void aStagingBeforeItEnteredItsStageIsKeptAndKilledLeavesNothingASweepMisses() throws Exception {
    var stages = home.resolve(DropStage.DROPS).resolve(".stages");
    for (var step : List.of("mkdir -m 700", "stage=$made", "mkdir d && cd -P d")) {
      try (var staging =
          files.start(
              FileScriptsTest.CONTAINER,
              FileScripts.DROP_STAGE.replace(
                  step, "printf 'paused\\0'; IFS= read -r -d '' _; kill -9 $$; " + step),
              List.of(workspace.toString()),
              true,
              "0",
              "folder",
              "")) {
        assertEquals("paused", staging.field(), step);
        var made = names(workspace);
        sweep(List.of());
        assertEquals(made, names(workspace), step + ": a sweep keeps its stage");
        assertEquals(1, names(stages).size(), step + ": a sweep keeps its record");
        staging.input().write(0);
        staging.input().flush();
        assertNotEquals(0, staging.status(), step);
      }
      assertEquals(1, names(stages).size(), step + ": the stage is recorded");
      sweep(List.of());
      assertEquals(List.of(), names(workspace), step);
      assertEquals(List.of(), names(stages), step);
    }
  }

  /**
   * A recorded stage not made yet, or made and still empty, is kept while its staging, the process
   * its record names, works in the folder it is made in, as it may be about to make or enter it;
   * another process working there keeps neither, so a shell sitting in that folder never keeps an
   * empty stage for its life, and once the staging is gone the sweep removes both and their
   * records. A stage holding anything was entered first, so its staging in its folder never keeps
   * it.
   */
  @Test
  void aStageNotYetEnteredIsKeptOnlyWhileItsStagingWorksInItsFolder() throws Exception {
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    var staging = new ProcessBuilder("cat").directory(workspace.toFile()).start();
    processes.add(staging);
    var shell = new ProcessBuilder("cat").directory(workspace.toFile()).start();
    processes.add(shell);
    var unmade = workspace.resolve(FileScripts.SAVING + "Unmade0001.part");
    var empty = Files.createDirectory(workspace.resolve(FileScripts.SAVING + "Empty00001.part"));
    var other = Files.createDirectory(workspace.resolve(FileScripts.SAVING + "Other00001.part"));
    var full = Files.createDirectory(workspace.resolve(FileScripts.SAVING + "Full000001.part"));
    Files.writeString(full.resolve(".gitignore"), "*\n");
    Files.createSymbolicLink(stages.resolve("Unmade0001.part." + staging.pid()), unmade);
    Files.createSymbolicLink(stages.resolve("Empty00001.part." + staging.pid()), empty);
    Files.createSymbolicLink(stages.resolve("Other00001.part"), other);
    Files.createSymbolicLink(stages.resolve("Full000001.part." + staging.pid()), full);
    sweep(List.of());
    assertEquals(
        List.of("Empty00001.part." + staging.pid(), "Unmade0001.part." + staging.pid()),
        names(stages),
        "only the records whose staging works in the folder are kept");
    assertEquals(List.of(empty.getFileName().toString()), names(workspace));
    Child.end(staging);
    sweep(List.of());
    assertEquals(List.of(), names(workspace));
    assertEquals(List.of(), names(stages));
  }

  /**
   * A staging moves forward one step (makes its stage, enters it, writes in it, enters its {@code
   * d}) while a sweep looks at its record, before each of the sweep's own steps in turn: the sweep
   * never takes its stage nor drops its record, and once the staging is gone, nothing is left that
   * the next sweep does not find. A staging that had made nothing makes its stage and goes on to
   * each later step, and is killed there, before the sweep's next step: its stage is never left
   * without its record, so the next sweep removes both.
   */
  @Test
  void aSweepNeverTakesAStageWhoseStagingMovesOnWhileItLooks() throws Exception {
    record Move(int from, int to, boolean killed) {}
    var moves = new ArrayList<Move>();
    for (var step = 0; step < 4; step++) {
      moves.add(new Move(step, step + 1, false));
    }
    for (var step = 1; step <= 4; step++) {
      moves.add(new Move(0, step, true));
    }
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    var stage = workspace.resolve(FileScripts.SAVING + "Moving0001.part");
    for (var move : moves) {
      for (var at = 1; ; at++) {
        var probe = Files.createDirectory(dir.resolve("probe-" + moves.indexOf(move) + "-" + at));
        var staging =
            new ProcessBuilder(
                    "bash",
                    "-c",
                    STAGING,
                    "staging",
                    stage.toString(),
                    probe.toString(),
                    String.valueOf(move.from()),
                    String.valueOf(move.to()),
                    move.killed() ? "killed" : "")
                .directory(workspace.toFile())
                .start();
        processes.add(staging);
        assertEquals("ready", staging.inputReader().readLine());
        var record =
            Files.createSymbolicLink(stages.resolve("Moving0001.part." + staging.pid()), stage);
        var moved = probe.resolve("moved");
        try (var sweep =
            files.start(
                FileScriptsTest.CONTAINER,
                FileScripts.DROP_SWEEP.replace(
                    "\nsweep_stages\n",
                    "\nset -T\ntrap '[ \"$BASHPID\" != \"$$\" ] || [ $((++at)) != %d ] || { exec 9< %s/ack; echo > %s/go; read -r _ <&9; exec 9<&-; : > %s; }' DEBUG\nsweep_stages\n"
                        .formatted(at, probe, probe, moved)),
                List.of(),
                false)) {
          assertEquals(0, sweep.status());
        }
        var where =
            "a staging from step " + move.from() + ", moving on before the sweep's step " + at;
        if (move.killed()) {
          assertTrue(
              Files.isSymbolicLink(record) || !Files.exists(stage, LinkOption.NOFOLLOW_LINKS),
              where
                  + ", killed at step "
                  + move.to()
                  + ": its stage is not left without its record");
        } else {
          assertTrue(Files.isSymbolicLink(record), where + ": its record is kept");
          assertEquals(
              move.from() > 0 || Files.exists(moved),
              Files.isDirectory(stage),
              where + ": its stage is kept");
        }
        Child.end(staging);
        sweep(List.of());
        assertEquals(List.of(), names(workspace), where);
        assertEquals(List.of(), names(stages), where);
        if (!Files.exists(moved)) {
          assertTrue(at > 1, "the staging moved on before the sweep's first step");
          break;
        }
      }
    }
  }

  /**
   * A drop's staging runs only these programs before it says it is ready, a record of a drop landed
   * before it still beside it: its folder resolved, that record read and dropped (no look at the
   * processes' working folders for a stage gone whose staging is gone), the disk asked, its own
   * stage recorded and made, and the stage's {@code d} made; and forks only the three shells that
   * read the folder, the record and the disk's room. Each program or shell more is a fork in the
   * workspace before the drop's first byte.
   */
  @Test
  void aStagingRunsOnlyTheseProgramsAndShellsBeforeItIsReady() throws Exception {
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    var ended = new ProcessBuilder("true").start();
    ended.waitFor();
    Files.createSymbolicLink(
        stages.resolve("Landed0001.part." + ended.pid()),
        workspace.resolve(FileScripts.SAVING + "Landed0001.part"));
    var ran = dir.resolve("ran");
    var programs = Files.createDirectory(dir.resolve("programs"));
    var counted =
        Files.writeString(
            dir.resolve("counted"),
            "#!/bin/bash\nprintf '%%s\\n' \"${0##*/}\" >> '%s'\nexec \"/usr/bin/${0##*/}\" \"$@\"\n"
                .formatted(ran));
    assertTrue(counted.toFile().setExecutable(true));
    try (var names = Files.list(Path.of("/usr/bin"))) {
      for (var name : names.map(Path::getFileName).toList()) {
        Files.createSymbolicLink(programs.resolve(name), counted);
      }
    }
    try (var staging =
        files.start(
            FileScriptsTest.CONTAINER,
            "PATH='%s'\nset -T\ntrap 'printf \"shell %%s\\n\" \"$BASHPID\" >> %s' DEBUG\n"
                    .formatted(programs, ran)
                + FileScripts.DROP_STAGE.replace(
                    "printf 'ready",
                    "trap - DEBUG; PATH=/usr/bin:/bin; echo ready >> '%s'; printf 'ready"
                        .formatted(ran)),
            List.of(workspace.toString()),
            true,
            "0",
            "folder",
            "")) {
      assertEquals("ready", staging.field());
      staging.end();
    }
    var said = Files.readAllLines(ran);
    var before = said.subList(0, said.indexOf("ready"));
    assertEquals(
        List.of("realpath", "readlink", "rm", "df", "ln", "mkdir", "mkdir"),
        before.stream().filter(line -> !line.startsWith("shell ")).toList());
    assertEquals(4, before.stream().filter(line -> line.startsWith("shell ")).distinct().count());
  }

  private static List<String> names(Path folder) throws IOException {
    if (!Files.isDirectory(folder)) {
      return List.of();
    }
    try (var names = Files.list(folder)) {
      return names.map(path -> path.getFileName().toString()).sorted().toList();
    }
  }

  /**
   * A landing a restart orphaned still holds its stage open: the workspace's ask for a stuck write
   * says it as a folder, a slash after it, so the host words it as a drop's, never a save's.
   */
  @Test
  void aLandingStillHoldingItsStageIsFoundAsAFolder() throws Exception {
    var stage = landed("Land000001");
    assertTrue(stage.toFile().setLastModified(1_700_000_000_000L));
    var holder =
        new ProcessBuilder("bash", "-c", "exec 5< \"$1\"; read -r _", "hold", stage.toString())
            .start();
    processes.add(holder);
    DropBench.awaitSeen(() -> holds(holder, stage), "the holder to hold the stage");
    try (var stuck =
        files.start(FileScriptsTest.CONTAINER, FileScripts.STUCK, List.of(), false, "10")) {
      assertEquals(stage + "/", stuck.field());
      assertEquals(FileScripts.STILL_HELD, stuck.status());
    }
    assertEquals(
        new FilesConnection.Held(stage.toString(), true), FilesConnection.Held.said(stage + "/"));
    assertEquals(
        new FilesConnection.Held(stage.toString(), false),
        FilesConnection.Held.said(stage.toString()));
  }

  private static boolean holds(Process holder, Path stage) {
    try (var fds = Files.list(Path.of("/proc/" + holder.pid() + "/fd"))) {
      return fds.anyMatch(
          fd -> {
            try {
              return Files.readSymbolicLink(fd).equals(stage);
            } catch (IOException gone) {
              return false;
            }
          });
    } catch (IOException gone) {
      return false;
    }
  }

  /** A stage in the workspace with an empty {@code d}, recorded as {@code name}'s. */
  private Path landed(String name) throws IOException {
    var stage = workspace.resolve(FileScripts.SAVING + name + ".part");
    Files.createDirectories(stage.resolve("d"));
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    Files.createSymbolicLink(stages.resolve(name + ".part"), stage);
    return stage;
  }

  /** Runs the sweep a lock's making runs, {@code live} the sessions still live. */
  private void sweep(List<String> live) throws IOException {
    try (var sweep = files.start(FileScriptsTest.CONTAINER, FileScripts.DROP_SWEEP, live, false)) {
      assertEquals(0, sweep.status());
    }
  }
}
