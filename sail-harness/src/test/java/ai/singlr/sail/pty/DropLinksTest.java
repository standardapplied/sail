/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * A stage lies in the workspace, so a process there can put a link in place of anything a drop's
 * scripts name inside it: staging, landing, counting, removal and sweep each move or delete the
 * link itself, never what it points to outside the workspace's folder. Their scripts run for real
 * against a directory as the workspace's would be. What these probes prove is that no script of the
 * drop follows a link, not that nothing can redirect a drop: a process of the workspace's own user
 * that plants a link at {@code d/<top>} while {@code tar} unpacks has the drop written where it
 * points, inside its own container, which is the boundary.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropLinksTest {

  @TempDir Path dir;
  private Path home;
  private Path workspace;
  private Path outside;
  private Path precious;
  private FileScripts files;

  @BeforeEach
  void setUp() throws IOException {
    var real = dir.toRealPath();
    home = Files.createDirectory(real.resolve("home"));
    workspace = Files.createDirectory(home.resolve("workspace"));
    outside = Files.createDirectory(real.resolve("outside"));
    precious = Files.writeString(outside.resolve("a.txt"), "precious");
    files = FileScriptsTest.over(home, new CopyOnWriteArrayList<>());
  }

  /** Staging never writes its {@code .gitignore} nor unpacks through a link put in their place. */
  @Test
  void stagingNeverWritesThroughALinkInItsStage() throws Exception {
    for (var name : List.of(".gitignore", "d")) {
      var planted = name.equals("d") ? outside : precious;
      try (var staging =
          files.start(
              FileScriptsTest.CONTAINER,
              plantedAfter(
                  FileScripts.DROP_STAGE,
                  "stage=$made\n",
                  "stage=$made; ln -s -- '" + planted + "' \"$stage/" + name + "\"\n"),
              List.of(workspace.toString()),
              false,
              "0",
              "folder",
              "")) {
        assertEquals(null, staging.field(), name + ": nothing is staged");
        assertEquals(FileScripts.NOT_PERMITTED, staging.status(), name);
      }
      assertUntouched();
      assertEquals(List.of(), listed(workspace), name + ": the stage is removed, its link with it");
    }
  }

  /**
   * A link to a folder put at the name of a staging's record before it is written refuses the
   * staging: no record is written into that folder, and no stage is made.
   */
  @Test
  void stagingNeverWritesItsRecordThroughALinkInItsPlace() throws Exception {
    var record = "\"$stages/${made##*/" + FileScripts.SAVING + "}.$$\"";
    try (var staging =
        files.start(
            FileScriptsTest.CONTAINER,
            plantedAfter(
                FileScripts.DROP_STAGE,
                "2>/dev/null; } && ln ",
                "2>/dev/null; } && ln -s -- '" + outside + "' " + record + " && ln "),
            List.of(workspace.toString()),
            false,
            "0",
            "folder",
            "")) {
      assertEquals(null, staging.field(), "nothing is staged");
      assertEquals(FileScripts.NOT_PERMITTED, staging.status());
    }
    assertUntouched();
    assertEquals(List.of(), listed(workspace), "no stage is made");
  }

  /**
   * A landing whose stage's {@code d} is a link moves nothing; one whose item is a link moves the
   * link itself into the folder, never what it points to.
   */
  @Test
  void aLandingMovesALinkInItsStageAsItself() throws Exception {
    var stage = Files.createDirectory(workspace.resolve(FileScripts.SAVING + "Land000001.part"));
    var d = Files.createSymbolicLink(stage.resolve("d"), outside);
    try (var landing = land(stage, "a.txt")) {
      assertEquals(null, landing.field(), "no name is said");
      assertEquals(1, landing.status());
    }
    assertUntouched();
    assertEquals(List.of(stage.getFileName().toString()), listed(workspace));
    Files.delete(d);
    Files.createSymbolicLink(Files.createDirectory(d).resolve("a.txt"), precious);
    try (var landing = land(stage, "a.txt")) {
      assertEquals("a.txt", landing.field());
      assertEquals("", landing.field(), "it is in place");
      assertEquals("synced", landing.field());
      assertEquals(0, landing.status());
    }
    assertEquals(precious, Files.readSymbolicLink(workspace.resolve("a.txt")));
    assertUntouched();
    assertFalse(Files.exists(stage));
  }

  /**
   * The count of what a stage still holds is never read through a link in place of its {@code d}.
   */
  @Test
  void aStagesCountIsNeverReadThroughALink() throws Exception {
    var stage = Files.createDirectory(workspace.resolve(FileScripts.SAVING + "Land000001.part"));
    Files.createSymbolicLink(stage.resolve("d"), outside);
    try (var counting =
        files.start(
            FileScriptsTest.CONTAINER, FileScripts.DROP_LEFT, List.of(stage.toString()), false)) {
      assertEquals(null, counting.field(), "no count through the link");
      assertEquals(1, counting.status());
    }
    Files.delete(stage.resolve("d"));
    Files.createSymbolicLink(Files.createDirectory(stage.resolve("d")).resolve("a.txt"), precious);
    Files.writeString(stage.resolve("d/.b"), "b");
    try (var counting =
        files.start(
            FileScriptsTest.CONTAINER, FileScripts.DROP_LEFT, List.of(stage.toString()), false)) {
      assertEquals("2", counting.field(), "a link and a hidden item each count as one");
      assertEquals(0, counting.status());
    }
    assertUntouched();
  }

  /**
   * A stage's removal by its drop and by the sweep, and a stage that is itself a link, delete the
   * links, never what they point to.
   */
  @Test
  void aStagesRemovalAndTheSweepDeleteLinksAsThemselves() throws Exception {
    var removed = linkedStage("Gone000001");
    try (var removing =
        files.start(
            FileScriptsTest.CONTAINER, FileScripts.REMOVE, List.of(removed.toString()), false)) {
      assertEquals(0, removing.status());
    }
    var swept = linkedStage("Swept00001");
    Files.createSymbolicLink(
        Files.createDirectories(home.resolve(DropStage.DROPS).resolve(".stages"))
            .resolve("Swept00001.part"),
        swept);
    var linked = workspace.resolve(FileScripts.SAVING + "Link000001.part");
    Files.createSymbolicLink(linked, outside);
    try (var removing =
        files.start(
            FileScriptsTest.CONTAINER, FileScripts.REMOVE, List.of(linked.toString()), false)) {
      assertEquals(0, removing.status());
    }
    try (var sweep =
        files.start(FileScriptsTest.CONTAINER, FileScripts.DROP_SWEEP, List.of(), false)) {
      assertEquals(0, sweep.status());
    }
    assertEquals(List.of(), listed(workspace));
    assertUntouched();
  }

  /** A stage whose {@code d}, item and {@code .gitignore} are links out of the workspace. */
  private Path linkedStage(String name) throws IOException {
    var stage = Files.createDirectory(workspace.resolve(FileScripts.SAVING + name + ".part"));
    Files.createSymbolicLink(stage.resolve(".gitignore"), precious);
    Files.createSymbolicLink(stage.resolve("d"), outside);
    return stage;
  }

  private FileScripts.Script land(Path stage, String name) throws IOException {
    return files.start(
        FileScriptsTest.CONTAINER,
        FileScripts.DROP_LAND,
        List.of(workspace.toString(), stage.toString(), name),
        false);
  }

  /** Nothing outside the workspace's folder was read through, moved or deleted. */
  private void assertUntouched() throws IOException {
    assertEquals(List.of("a.txt"), listed(outside));
    assertTrue(Files.isRegularFile(precious));
    assertEquals("precious", Files.readString(precious));
  }

  private static List<String> listed(Path folder) throws IOException {
    try (var listed = Files.list(folder)) {
      return listed.map(path -> path.getFileName().toString()).sorted().toList();
    }
  }

  /** {@code script} with {@code now} in place of {@code old}, found there once. */
  private static String plantedAfter(String script, String old, String now) {
    assertEquals(script.indexOf(old), script.lastIndexOf(old), "found once: " + old);
    assertTrue(script.contains(old), "found: " + old);
    return script.replace(old, now);
  }
}
