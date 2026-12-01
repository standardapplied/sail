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
   * A dead stage a landing was cut in (a host's restart, a stopped workspace) gives back every
   * original it moved aside: at its name where that is free, a hidden one and one with a newline
   * among them, else beside it, whatever its name holds; what an item replaced once it took its
   * name goes with the stage.
   */
  @Test
  void theSweepPutsBackEveryOriginalALandingMovedAsideAtOrBesideItsName() throws Exception {
    var stage = landed("Land000001");
    var gone = stage.resolve("gone");
    Files.writeString(gone.resolve("b.txt"), "old");
    Files.writeString(gone.resolve(".env"), "old env");
    Files.writeString(gone.resolve("new\nline.txt"), "old newline");
    Files.writeString(gone.resolve("c.txt"), "old c");
    Files.writeString(workspace.resolve("c.txt"), "new c");
    Files.writeString(gone.resolve("-x [1]?*.txt"), "old odd");
    Files.writeString(workspace.resolve("-x [1]?*.txt"), "new odd");
    Files.writeString(Files.createDirectories(stage.resolve("replaced")).resolve("r.txt"), "gone");
    sweep(List.of());
    assertFalse(Files.exists(stage));
    assertEquals(
        List.of(
            "-x [1]?* 2.txt", "-x [1]?*.txt", ".env", "b.txt", "c 2.txt", "c.txt", "new\nline.txt"),
        listed());
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
    assertEquals("old env", Files.readString(workspace.resolve(".env")));
    assertEquals("old newline", Files.readString(workspace.resolve("new\nline.txt")));
    assertEquals("old c", Files.readString(workspace.resolve("c 2.txt")));
    assertEquals("new c", Files.readString(workspace.resolve("c.txt")));
    assertEquals("old odd", Files.readString(workspace.resolve("-x [1]?* 2.txt")));
  }

  /**
   * An original the sweep cannot put back (a rename failing as on a full disk) keeps its stage and
   * its record, and a drop's own sweep then refuses to stage, naming where it is kept.
   */
  @Test
  void aStageWhoseOriginalCannotBePutBackIsKeptAndRefusesTheNextDrop() throws Exception {
    var stage = landed("Land000001");
    Files.writeString(stage.resolve("gone/b.txt"), "old");
    var failing = "mv -nT -- \"$1\" \"$2/$final\"";
    try (var sweep =
        files.start(
            FileScriptsTest.CONTAINER,
            once(FileScripts.DROP_SWEEP, failing, "false"),
            List.of(),
            false)) {
      assertEquals(0, sweep.status());
    }
    assertEquals("old", Files.readString(stage.resolve("gone/b.txt")));
    assertTrue(Files.isSymbolicLink(record("Land000001")), "its record is kept");
    try (var staging =
        files.start(
            FileScriptsTest.CONTAINER,
            once(FileScripts.DROP_STAGE, failing, "false"),
            List.of(workspace.toString()),
            true,
            "0",
            "folder",
            "")) {
      assertEquals(stage.resolve("gone").toString(), staging.field());
      assertEquals(FileScripts.KEPT, staging.status());
    }
    assertEquals(List.of(stage.getFileName().toString()), listed(), "no stage was made");
    try (var removing =
        files.start(
            FileScriptsTest.CONTAINER,
            once(FileScripts.DROP_REMOVE, failing, "false"),
            List.of(stage.toString()),
            false)) {
      assertEquals("b.txt", removing.field());
      assertEquals("", removing.field());
      assertEquals(FileScripts.KEPT, removing.status());
    }
    assertEquals("old", Files.readString(stage.resolve("gone/b.txt")), "the stage is left whole");
    sweep(List.of());
    assertEquals(List.of("b.txt"), listed());
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
  }

  /**
   * A landing that fails on its own (a replacing item whose name was taken again after its original
   * was moved aside) makes one attempt, never a name beside, and ends with that original in {@code
   * gone}, which the stage's removal puts back beside the name now taken.
   */
  @Test
  void aReplaceWhoseNameIsTakenAgainEndsAndItsOriginalIsPutBackBeside() throws Exception {
    var stage = workspace.resolve(FileScripts.SAVING + "Land000001.part");
    Files.writeString(Files.createDirectories(stage.resolve("d")).resolve("b.txt"), "new");
    Files.writeString(workspace.resolve("b.txt"), "old");
    var retaken =
        once(
            FileScripts.DROP_LAND,
            "aside=$gone/$name",
            "aside=$gone/$name; printf third > \"$dir/$name\"");
    try (var landing =
        files.start(
            FileScriptsTest.CONTAINER,
            retaken,
            List.of(workspace.toString(), stage.toString(), "b.txt", "replace"),
            false)) {
      assertEquals(null, landing.field(), "no name is said");
      assertEquals(1, landing.status());
    }
    assertEquals("old", Files.readString(stage.resolve("gone/b.txt")));
    try (var removing =
        files.start(
            FileScriptsTest.CONTAINER, FileScripts.DROP_REMOVE, List.of(stage.toString()), false)) {
      assertEquals("b.txt", removing.field());
      assertEquals("b 2.txt", removing.field());
      assertEquals("", removing.field(), "the item never took the name");
      assertEquals(0, removing.status());
    }
    assertEquals(List.of("b 2.txt", "b.txt"), listed());
    assertEquals("old", Files.readString(workspace.resolve("b 2.txt")));
    assertEquals("third", Files.readString(workspace.resolve("b.txt")));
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
    DropsTest.awaitSeen(() -> holds(holder, stage), "the holder to hold the stage");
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

  /** A stage in the workspace with an empty {@code gone}, recorded as {@code name}'s. */
  private Path landed(String name) throws IOException {
    var stage = workspace.resolve(FileScripts.SAVING + name + ".part");
    Files.createDirectories(stage.resolve("gone"));
    var stages = Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"));
    Files.createSymbolicLink(stages.resolve(name + ".part"), stage);
    return stage;
  }

  private Path record(String name) {
    return home.resolve(DropStage.DROPS).resolve(".stages").resolve(name + ".part");
  }

  private List<String> listed() throws IOException {
    try (var listed = Files.list(workspace)) {
      return listed.map(path -> path.getFileName().toString()).sorted().toList();
    }
  }

  /** {@code script} with {@code old}, found there once, made {@code now}. */
  private static String once(String script, String old, String now) {
    assertEquals(script.indexOf(old), script.lastIndexOf(old), "found once: " + old);
    assertTrue(script.contains(old), "found: " + old);
    return script.replace(old, now);
  }

  /** Runs the sweep a lock's making runs, {@code live} the sessions still live. */
  private void sweep(List<String> live) throws IOException {
    try (var sweep = files.start(FileScriptsTest.CONTAINER, FileScripts.DROP_SWEEP, live, false)) {
      assertEquals(0, sweep.status());
    }
  }
}
