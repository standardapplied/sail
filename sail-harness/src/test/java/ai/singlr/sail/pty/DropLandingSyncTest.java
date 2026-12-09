/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static ai.singlr.sail.pty.DropFrames.file;
import static ai.singlr.sail.pty.DropFrames.folder;
import static ai.singlr.sail.pty.DropFrames.into;
import static ai.singlr.sail.pty.DropFrames.sent;
import static ai.singlr.sail.pty.DropFrames.sha256;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.stream.IntStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * What a landing saves before it says landed ({@code save_landed} of {@link
 * FileScripts#DROP_LAND}), its scripts run for real but for {@code sync}, a stand-in before the
 * real one on the landing's path that records what each run of it was given: every file and folder
 * it landed and the folder they landed in, never the filesystem, a command line's worth at a time.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 120, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropLandingSyncTest {

  /** The longest command line {@code xargs} makes unless told another. */
  private static final int COMMAND_LINE = 128 << 10;

  @TempDir Path dir;
  private DropBench bench;
  private Path runs;
  private Path bin;

  @BeforeEach
  void setUp() throws IOException {
    bench = new DropBench(dir);
    runs = Files.createDirectory(dir.resolve("runs"));
    bin = Files.createDirectory(dir.resolve("bin"));
    standIn("sync", "printf '%s\\0' \"$@\" > \"$(mktemp '" + runs + "/XXXXXXXX')\"");
    landingBegins("PATH='" + bin + "':$PATH");
  }

  @AfterEach
  void tearDown() throws InterruptedException, IOException {
    bench.close();
  }

  /**
   * A landing syncs each file it landed (its bytes), each folder it landed (its entries) and the
   * folder they were renamed into (their names there), a file landed beside a taken name under the
   * name it has; and nothing else: no flag that syncs a filesystem, nothing that was there before,
   * nothing of its stage.
   */
  @Test
  void aLandingSyncsEachFileAndFolderItLandedAndTheFolderTheyLandedIn() throws Exception {
    Files.writeString(bench.workspace.resolve("a.txt"), "old");
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 5, 6, "a.txt", "docs"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "aaa"), "aaa"));
    client.send(folder("docs"), folder("docs/empty"), folder("docs/deep"));
    client.send(sent(file("docs/deep/b.txt", "bbb"), "bbb"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a 2.txt", "docs")), client.answer());
    var given = given();
    assertEquals(
        Set.of(
            under("a 2.txt"),
            under("docs"),
            under("docs/empty"),
            under("docs/deep"),
            under("docs/deep/b.txt"),
            bench.workspace.toString()),
        new HashSet<>(given.stream().flatMap(List::stream).toList()));
    assertEquals(bench.workspace.toString(), given.getLast().getLast(), "the folder is last");
  }

  /**
   * A landing of 10,000 files in 400 folders syncs every one of them, in more runs of {@code sync}
   * than one, none given more than a command line holds.
   */
  @Test
  void aLandingOfTenThousandFilesSyncsEachACommandLinesWorthAtATime() throws Exception {
    var expected = new HashSet<>(List.of(bench.workspace.toString(), under("many")));
    var content = "x".repeat(64);
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 10_401, 10_000L * content.length(), "many"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(folder("many"));
    for (var folder = 0; folder < 400; folder++) {
      client.send(folder("many/d" + folder));
      expected.add(under("many/d" + folder));
      for (var item = 0; item < 25; item++) {
        var path = "many/d" + folder + "/f" + item;
        client.send(sent(file(path, content), content));
        expected.add(under(path));
      }
    }
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("many")), client.answer());
    var given = given();
    assertEquals(expected, new HashSet<>(given.stream().flatMap(List::stream).toList()));
    assertEquals(expected.size(), given.stream().mapToInt(List::size).sum(), "each is synced once");
    assertTrue(given.size() > 1, "in " + given.size() + " runs");
    for (var run : given) {
      var length = run.stream().mapToInt(path -> path.length() + 1).sum();
      assertTrue(length <= COMMAND_LINE, "a run was given " + length + " bytes of paths");
    }
  }

  /**
   * A landing of more top-level names than one command line holds still syncs each: the landing
   * runs where a command line holds 128 KiB, the least a Linux gives, and lands 1,000 names whose
   * paths together are longer.
   */
  @Test
  void aLandingOfMoreNamesThanACommandLineHoldsSyncsEach() throws Exception {
    landingBegins("ulimit -s 512");
    var tops = IntStream.range(0, 1000).mapToObj(top -> "n".repeat(96) + (1000 + top)).toList();
    var expected = new HashSet<>(tops.stream().map(this::under).toList());
    assertTrue(
        expected.stream().mapToInt(path -> path.length() + 1).sum() > COMMAND_LINE,
        "the names' paths are more than one command line holds");
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, tops.size(), 0, tops.toArray(String[]::new)));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    for (var top : tops) {
      client.send(file(top, ""), new PtyMessage.DropFileEnd(sha256(new byte[0])));
    }
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(tops), client.answer());
    expected.add(bench.workspace.toString());
    assertEquals(expected, new HashSet<>(given().stream().flatMap(List::stream).toList()));
  }

  /**
   * A landing that could not sync one of the items it landed, or could not walk them, is not
   * landed: the items are answered in place, not saved.
   */
  @Test
  void aLandingThatCouldNotSyncOrWalkWhatItLandedIsNotLanded() throws Exception {
    standIn("sync", "exit 1");
    assertEquals(inPlaceUnsaved("a.txt"), dropped("a.txt"));
    standIn("sync", "exit 0");
    standIn("find", "exit 1");
    assertEquals(inPlaceUnsaved("b.txt"), dropped("b.txt"));
  }

  private PtyMessage dropped(String name) throws Exception {
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 1, name));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file(name, "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    return client.answer();
  }

  private static PtyMessage inPlaceUnsaved(String name) {
    return DropLanding.unflushed(List.of(name), Drops.FLUSH_BASE).frame();
  }

  /** Puts a program {@code name} that runs {@code body} before the real one on the landing's. */
  private void standIn(String name, String body) throws IOException {
    var program = bin.resolve(name);
    Files.writeString(program, "#!/bin/bash\n" + body + "\n");
    assertTrue(program.toFile().setExecutable(true));
  }

  /** Has the landing's script begin with {@code line}, after any a test gave it before. */
  private void landingBegins(String line) {
    var before = bench.edit.get();
    bench.edit.set(
        script ->
            script.equals(FileScripts.DROP_LAND)
                ? line + "\n" + before.apply(script)
                : before.apply(script));
  }

  private String under(String path) {
    return bench.workspace.resolve(path).toString();
  }

  /**
   * What each run of the stand-in was given after its {@code --}, in the order the runs began: a
   * run that was given a flag fails here.
   */
  private List<List<String>> given() throws IOException {
    var given = new ArrayList<List<String>>();
    try (var files = Files.list(runs)) {
      for (var run : files.sorted((one, other) -> Long.compare(made(one), made(other))).toList()) {
        var arguments = List.of(Files.readString(run).split("\0"));
        assertEquals("--", arguments.getFirst(), "sync is given paths alone");
        given.add(arguments.subList(1, arguments.size()));
      }
    }
    return given;
  }

  private static long made(Path run) {
    return run.toFile().lastModified();
  }
}
