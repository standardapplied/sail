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
   * A stage's run killed at any step before it works in its stage leaves nothing a sweep misses:
   * the stage is recorded before it is made, so the next sweep removes the record, and the stage
   * once made, empty or holding its {@code .gitignore}.
   */
  @Test
  void aStagingKilledBeforeItEnteredItsStageLeavesNothingASweepMisses() throws Exception {
    var stages = home.resolve(DropStage.DROPS).resolve(".stages");
    for (var step : List.of("mkdir -m 700", "stage=$made", "mkdir d && cd -P d")) {
      try (var staging =
          files.start(
              FileScriptsTest.CONTAINER,
              FileScripts.DROP_STAGE.replace(step, "kill -9 $$; " + step),
              List.of(workspace.toString()),
              true,
              "0",
              "folder",
              "")) {
        assertNotEquals(0, staging.status(), step);
      }
      assertEquals(1, names(stages).size(), step + ": the stage is recorded");
      sweep(List.of());
      assertEquals(List.of(), names(workspace), step);
      assertEquals(List.of(), names(stages), step);
    }
  }

  /**
   * A recorded stage not made yet, or made and still empty, is kept while a process works in the
   * folder it is made in, as its staging may be about to make or enter it; once none does, the
   * sweep removes it and its record.
   */
  @Test
  void aStageNotYetEnteredIsKeptWhileAProcessWorksInItsFolder() throws Exception {
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    var unmade = workspace.resolve(FileScripts.SAVING + "Unmade0001.part");
    var empty = Files.createDirectory(workspace.resolve(FileScripts.SAVING + "Empty00001.part"));
    Files.createSymbolicLink(stages.resolve("Unmade0001.part"), unmade);
    Files.createSymbolicLink(stages.resolve("Empty00001.part"), empty);
    var working = new ProcessBuilder("cat").directory(workspace.toFile()).start();
    processes.add(working);
    sweep(List.of());
    assertEquals(2, names(stages).size(), "both records are kept");
    assertTrue(Files.isDirectory(empty), "the empty stage is kept");
    Child.end(working);
    sweep(List.of());
    assertEquals(List.of(), names(workspace));
    assertEquals(List.of(), names(stages));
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
