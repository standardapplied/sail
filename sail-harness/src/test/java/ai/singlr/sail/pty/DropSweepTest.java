/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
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
 * FileScripts#DROP_STAGE}), what a landing cut there moved aside put back first, as a landing that
 * fails puts it back itself; their scripts run for real against a directory as the workspace's
 * would be.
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
   * A dead stage a landing was cut in (a host's restart, a stopped workspace) gives back what it
   * moved aside to replace, a hidden name among them, where that name is still free; where the new
   * item took the name, the new one stays and the old goes with the stage.
   */
  @Test
  void theSweepPutsBackWhatALandingMovedAsideWhereItsNameIsFree() throws Exception {
    var stage = workspace.resolve(FileScripts.SAVING + "Land000001.part");
    var gone = Files.createDirectories(stage.resolve("gone"));
    Files.writeString(gone.resolve("b.txt"), "old");
    Files.writeString(gone.resolve(".env"), "old env");
    Files.writeString(gone.resolve("c.txt"), "old c");
    Files.writeString(workspace.resolve("c.txt"), "new c");
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    Files.createSymbolicLink(stages.resolve("Land000001.part"), stage);
    sweep(List.of());
    assertFalse(Files.exists(stage));
    try (var listed = Files.list(workspace)) {
      assertEquals(
          List.of(".env", "b.txt", "c.txt"),
          listed.map(path -> path.getFileName().toString()).sorted().toList());
    }
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
    assertEquals("old env", Files.readString(workspace.resolve(".env")));
    assertEquals("new c", Files.readString(workspace.resolve("c.txt")));
  }

  /**
   * A landing that fails on its own (an item that finds no name) puts back what it moved aside
   * before it ends, the stage left for the host to remove.
   */
  @Test
  void aLandingThatFailsPutsBackWhatItMovedAside() throws Exception {
    var stage = workspace.resolve(FileScripts.SAVING + "Land000001.part");
    Files.writeString(Files.createDirectories(stage.resolve("d")).resolve("b.txt"), "new");
    Files.writeString(workspace.resolve("b.txt"), "old");
    var unplaceable = FileScripts.DROP_LAND.replace("mv -nT -- \"$src\" \"$dir/$final\"", "false");
    try (var landing =
        files.start(
            FileScriptsTest.CONTAINER,
            unplaceable,
            List.of(workspace.toString(), stage.toString(), "b.txt", "replace"),
            false)) {
      assertEquals(FileScripts.EXISTS, landing.status());
    }
    assertTrue(Files.exists(workspace.resolve("b.txt")), "b.txt is put back");
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
    assertTrue(Files.isDirectory(stage), "the host removes the stage");
  }

  /** Runs the sweep a lock's making runs, {@code live} the sessions still live. */
  private void sweep(List<String> live) throws IOException {
    try (var sweep = files.start(FileScriptsTest.CONTAINER, FileScripts.DROP_SWEEP, live, false)) {
      assertEquals(0, sweep.status());
    }
  }
}
