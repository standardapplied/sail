/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static ai.singlr.sail.pty.DropBench.CONTAINER;
import static ai.singlr.sail.pty.DropBench.HOLDING;
import static ai.singlr.sail.pty.DropBench.SAY;
import static ai.singlr.sail.pty.DropBench.STAGED;
import static ai.singlr.sail.pty.DropBench.SYNC;
import static ai.singlr.sail.pty.DropBench.awaitSeen;
import static ai.singlr.sail.pty.DropBench.stuck;
import static ai.singlr.sail.pty.DropFrames.bytes;
import static ai.singlr.sail.pty.DropFrames.end;
import static ai.singlr.sail.pty.DropFrames.file;
import static ai.singlr.sail.pty.DropFrames.folder;
import static ai.singlr.sail.pty.DropFrames.into;
import static ai.singlr.sail.pty.DropFrames.savingWrites;
import static ai.singlr.sail.pty.DropFrames.sent;
import static ai.singlr.sail.pty.DropFrames.writes;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.stream.IntStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * A drop's landing, served by {@link Drops} with its scripts run for real: under the workspace's
 * write lock each item is renamed into place, beside a name that is taken, never over one; a
 * landing hung or cut is ended at its bound and answered from what its stage still holds; its flush
 * runs under no lock, bounded; a landing that outlives its end holds back every write.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropLandingTest {

  @TempDir Path dir;
  private DropBench bench;

  @BeforeEach
  void setUp() throws IOException {
    bench = new DropBench(dir);
  }

  @AfterEach
  void tearDown() throws InterruptedException, IOException {
    bench.close();
  }

  /**
   * A taken name is kept both: the item lands beside it, "name 2" before a file's extension, "name
   * 3" when that is taken too, a folder's name whole; what was there is never moved or changed.
   */
  @Test
  void aTakenNameIsKeptBothBeforeAnExtensionAndWhatWasThereStays() throws Exception {
    Files.writeString(bench.workspace.resolve("report.pdf"), "old");
    Files.writeString(bench.workspace.resolve("report 2.pdf"), "older");
    Files.createDirectories(bench.workspace.resolve("docs.d/kept"));
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 3, 6, "report.pdf", "docs.d"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("report.pdf", "new"), "new"));
    client.send(folder("docs.d"));
    client.send(sent(file("docs.d/a.md", "a.m"), "a.m"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("report 3.pdf", "docs.d 2")), client.answer());
    assertEquals("old", Files.readString(bench.workspace.resolve("report.pdf")));
    assertEquals("older", Files.readString(bench.workspace.resolve("report 2.pdf")));
    assertEquals("new", Files.readString(bench.workspace.resolve("report 3.pdf")));
    assertEquals(List.of("kept"), bench.names(bench.workspace.resolve("docs.d")));
    assertEquals(List.of("a.md"), bench.names(bench.workspace.resolve("docs.d 2")));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * Odd names are kept both as they are: dashes, spaces, glob and bracket characters, a backslash,
   * a leading dot, never read as an option or a pattern.
   */
  @Test
  void anOddTakenNameIsKeptBothAsItIs() throws Exception {
    var odd = List.of("-b [1]?.tar.gz", "*", " sp ", "..x", "a\\b", ".hidden", "-");
    for (var name : odd) {
      Files.writeString(bench.workspace.resolve(name), "old");
    }
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, odd.size(), odd.size(), odd.toArray(String[]::new)));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    for (var name : odd) {
      client.send(sent(file(name, "n"), "n"));
    }
    client.send(new PtyMessage.DropEnd());
    var besides =
        List.of("-b [1]?.tar 2.gz", "* 2", " sp  2", ". 2.x", "a\\b 2", ".hidden 2", "- 2");
    assertEquals(new PtyMessage.DropLanded(besides), client.answer());
    for (var i = 0; i < odd.size(); i++) {
      assertEquals("old", Files.readString(bench.workspace.resolve(odd.get(i))));
      assertEquals("n", Files.readString(bench.workspace.resolve(besides.get(i))));
    }
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A keep-both name always fits a name's 255 bytes: the stem of a long name is shortened, on a
   * UTF-8 character's boundary, before its extension; an extension that would leave less than a
   * character's four bytes of its stem is not kept apart, the whole name shortened as a folder's.
   */
  @Test
  void aLongTakenNameLandsBesideItShortenedToFitOnACharactersBoundary() throws Exception {
    var ascii = "x".repeat(250) + ".txt";
    var accented = "\u00e9".repeat(125) + ".txt";
    var shelf = "f".repeat(255);
    var tail = "a." + "e".repeat(253);
    var room = "s." + "e".repeat(248);
    var names = List.of(ascii, accented, shelf, tail, room);
    for (var name : names) {
      Files.writeString(bench.workspace.resolve(name), "old");
    }
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 5, 4, ascii, accented, shelf, tail, room));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file(ascii, "a"), "a"));
    client.send(sent(file(accented, "e"), "e"));
    client.send(folder(shelf));
    client.send(sent(file(tail, "t"), "t"));
    client.send(sent(file(room, "r"), "r"));
    client.send(new PtyMessage.DropEnd());
    var besides =
        List.of(
            "x".repeat(249) + " 2.txt",
            "\u00e9".repeat(124) + " 2.txt",
            "f".repeat(253) + " 2",
            "a." + "e".repeat(251) + " 2",
            "s 2." + "e".repeat(248));
    assertEquals(new PtyMessage.DropLanded(besides), client.answer());
    assertEquals("t", Files.readString(bench.workspace.resolve(besides.get(3))));
    assertEquals("r", Files.readString(bench.workspace.resolve(besides.get(4))));
    assertEquals(255, besides.getFirst().getBytes(StandardCharsets.UTF_8).length);
    assertEquals(254, besides.get(1).getBytes(StandardCharsets.UTF_8).length);
    assertEquals("a", Files.readString(bench.workspace.resolve(besides.getFirst())));
    assertEquals("e", Files.readString(bench.workspace.resolve(besides.get(1))));
    assertTrue(Files.isDirectory(bench.workspace.resolve(besides.get(2))));
    for (var name : names) {
      assertEquals("old", Files.readString(bench.workspace.resolve(name)));
    }
    assertEquals(List.of(), bench.stages());
  }

  @Test
  void aDropLandsOnlyWhileThePersonMayStillChangeTheWorkspaceUnderItsLock() throws Exception {
    assertLandingRefused(
        new FilesConnection.Writes(
            new FilesConnection.WorkspaceLock(),
            ConcurrentHashMap.newKeySet(),
            () -> null,
            Duration.ZERO,
            Duration.ZERO,
            FilesConnection.WorkspaceLock::new),
        FilesRefusal.FAILED,
        "The workspace's files were closed meanwhile; drop again.");
    assertLandingRefused(
        writes(afterBegin(() -> new PtyMessage.Err("You no longer own dock."))),
        FilesRefusal.NOT_PERMITTED,
        "You no longer own dock.");
    assertLandingRefused(
        writes(
            afterBegin(
                () -> {
                  throw new IOException("the control plane is away");
                })),
        FilesRefusal.FAILED,
        "Sail could not ask whether you may still change the workspace's files; try again.");
  }

  /** {@code gate}, answered from its second ask on: the first, a drop's begin, is permitted. */
  private static FilesConnection.Gate afterBegin(FilesConnection.Gate gate) {
    var asked = new AtomicBoolean();
    return () -> asked.getAndSet(true) ? gate.refusal() : null;
  }

  /**
   * A save the host found stuck once a drop streamed (one its own lock ended past its go) holds
   * back the drop's landing: refused in its words, nothing landed.
   */
  @Test
  void aSaveFoundStuckWhileADropStreamsHoldsBackItsLanding() throws Exception {
    var writes = writes(() -> null);
    var client = bench.client("uday", "", writes);
    var content = "x".repeat(20_000);
    client.begin(into(bench.workspace, 1, content.length(), "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(file("a.txt", content), bytes(content.substring(0, 15_000)));
    awaitSeen(() -> bench.inStage("a.txt"), "a.txt in the drop's stage");
    var temporary = bench.stuckSave();
    var holder = FileWritesTest.holding(temporary);
    bench.processes.add(holder);
    DropFrames.holdBack(writes, temporary);
    client.send(bytes(content.substring(15_000)), end(content), new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, stuck(temporary)), client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
  }

  /** Whether a process but {@code except} works in {@code folder} or a folder it holds. */
  private static boolean worksIn(Path folder, long except) {
    try (var all = Files.list(Path.of("/proc"))) {
      return all.filter(proc -> proc.getFileName().toString().chars().allMatch(Character::isDigit))
          .filter(proc -> !proc.getFileName().toString().equals(Long.toString(except)))
          .anyMatch(
              proc -> {
                try {
                  var cwd = Files.readSymbolicLink(proc.resolve("cwd"));
                  return cwd.startsWith(folder);
                } catch (IOException | UncheckedIOException gone) {
                  return false;
                }
              });
    } catch (IOException unread) {
      throw new UncheckedIOException(unread);
    }
  }

  /** The words a write is refused in while a drop's landing outlives its end. */
  private static final String STUCK_LANDING =
      "A drop into dock is still finishing; writes there resume once it has ended. Nothing was"
          + " changed.";

  /** A stage the workspace says is not one of a stage's shape in the home is never removed. */
  @Test
  void aStageTheWorkspaceSaysOutsideItsShapeIsNeverRemoved() throws Exception {
    bench.edit.set(
        script -> script.replace(STAGED, "printf 'ready\\0%s\\0%s\\0' \"$home\" \"$room\""));
    bench.assertRefusedAtBegin(
        into(bench.workspace, 1, 0, "a"),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    assertTrue(Files.isDirectory(bench.workspace), "the home was never removed");
    bench.assertRunsEnded();
  }

  /**
   * A stage the workspace says outside the home, even one of a stage's shape, is never removed: the
   * drop is refused, as only the stage's name and place in the home guard what a removal takes.
   */
  @Test
  void aStageSaidOutsideTheHomeIsNeverRemoved() throws Exception {
    var outside =
        Files.createDirectories(
            bench
                .workspace
                .getParent()
                .getParent()
                .resolve(FileScripts.SAVING + "Outer00001.part"));
    Files.writeString(outside.resolve("kept"), "kept");
    bench.edit.set(
        script ->
            script.replace(STAGED, "printf 'ready\\0%s\\0%s\\0' '" + outside + "' \"$room\""));
    bench.assertRefusedAtBegin(
        into(bench.workspace, 1, 0, "a"),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    assertEquals("kept", Files.readString(outside.resolve("kept")));
    bench.assertRunsEnded();
  }

  /**
   * A landing lets go of the workspace's write lock once it said every name, so a save runs while
   * the disk syncs, and the drop is answered landed only once the sync ended, its stage gone.
   */
  @Test
  void aLandingLetsGoOfTheWriteLockOnceItSaidEveryNameAndIsAnsweredOnlyOnceTheDiskSynced()
      throws Exception {
    var writes = savingWrites();
    var client = bench.client("uday", "", writes);
    client.hang(SYNC, List.of("a.txt"), false, 3);
    client.awaitFlushing();
    assertInstanceOf(
        PtyMessage.FilesWritten.class,
        DropFrames.Saving.of(bench.files, CONTAINER, writes, bench.workspace.resolve("c.txt"))
            .answer(),
        "a save runs while the disk syncs");
    assertEquals(
        List.of(),
        client.said.stream().filter(m -> !(m instanceof PtyMessage.DropProgress)).toList(),
        "no answer before the sync ended");
    Files.writeString(client.gate, "go\n");
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.answer());
    client.assertLetGo();
    assertEquals(List.of("a.txt", "c.txt"), bench.names(bench.workspace));
  }

  /**
   * A landing whose sync does not end within its flush bound, which grows with the bytes landed, is
   * ended then: answered, on its own connection and to the resume waiting on it, in words saying
   * the items are in place and the disk did not finish saving them, never landed nor nothing added;
   * logged {@code sync=cut}, its stage removed.
   */
  @Test
  void aLandingWhoseSyncOutlastsItsFlushBoundIsAnsweredInPlaceButNotSaved() throws Exception {
    var size = 1 << 20;
    var flush = Drops.flush(size);
    assertEquals(Duration.ofSeconds(10).plusNanos(9_765_625), flush);
    var client = bench.client("uday", "", writes(() -> null));
    client.hang(SYNC, List.of("a.txt"), false, size);
    client.awaitFlushing();
    var resume = client.resumed();
    client.now.addAndGet(Drops.LANDING.toNanos());
    client.later.runNext(Drops.LANDING);
    assertTrue(
        client.later.due.stream().anyMatch(task -> task.after().equals(flush.minus(Drops.LANDING))),
        "a sync within the bound its bytes give is looked at again, not ended");
    client.now.addAndGet(flush.minus(Drops.LANDING).toNanos());
    client.later.runNext(flush.minus(Drops.LANDING));
    var inPlace =
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            1,
            List.of("a.txt"),
            "The drop is in place (a.txt), but the workspace's disk did not finish saving it within"
                + " 10 s.");
    assertEquals(inPlace, client.answer());
    assertEquals(inPlace, resume.next());
    client.assertLetGo();
    assertEquals(size, Files.size(bench.workspace.resolve("a.txt")));
    assertTrue(
        bench.lines.stream()
            .anyMatch(line -> line.startsWith("drop-landed ") && line.endsWith(" sync=cut")),
        bench.lines.toString());
  }

  /**
   * A landing given more names than its two pipes hold, the one Sail writes them into and the one
   * it says them back on, lands every one: it reads them all before it says any, so Sail is never
   * still writing names to a landing that waits for someone to read what it said.
   */
  @Test
  void aLandingOfMoreNamesThanItsPipesHoldLandsEveryOne() throws Exception {
    var tops = IntStream.range(0, 2000).mapToObj(top -> "n".repeat(123) + (1000 + top)).toList();
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, tops.size(), 0, tops.toArray(String[]::new)));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    for (var top : tops) {
      client.send(file(top, ""), new PtyMessage.DropFileEnd(DropFrames.sha256(new byte[0])));
    }
    client.send(new PtyMessage.DropEnd());
    bench.awaitLandingEnded();
    assertEquals(new PtyMessage.DropLanded(tops), client.answer());
    assertEquals(tops, bench.names(bench.workspace));
  }

  /**
   * A landing on the bench is held to no real clock: its bound's look is left for a test to run, so
   * its sync of the real disk is waited for however long the disk takes, and it lands.
   */
  @Test
  void aLandingOnTheBenchIsLookedAtOnlyWhenATestSays() throws Exception {
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 1, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.answer());
    var later = assertInstanceOf(DropBench.Later.class, bench.later);
    assertEquals(
        List.of(Drops.IDLE, Drops.LANDING, Drops.RESUMABLE),
        later.due.stream().map(DropBench.Later.Task::after).toList(),
        "its idle watch, its landing's look and its answer's end all wait for a test");
  }

  /** A sync that fails is no landing: the items are answered in place, not saved. */
  @Test
  void aLandingWhoseSyncFailsIsAnsweredInPlaceButNotSaved() throws Exception {
    bench.edit.set(
        script -> script.equals(FileScripts.DROP_LAND) ? script.replace(SYNC, "false") : script);
    var client = bench.client("uday", "", writes(() -> null));
    client.begin(into(bench.workspace, 1, 1, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            1,
            List.of("a.txt"),
            "The drop is in place (a.txt), but the workspace's disk did not finish saving it within"
                + " 10 s."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of("a.txt"), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /** The flush bound: 10 s, then 10 s per GiB landed, at most 5 minutes. */
  @Test
  void aLandingsFlushBoundGrowsWithItsBytesUpToFiveMinutes() {
    assertEquals(Duration.ofSeconds(10), Drops.flush(0));
    assertEquals(Duration.ofSeconds(20), Drops.flush(1L << 30));
    assertEquals(Duration.ofSeconds(30), Drops.flush(2L << 30));
    assertEquals(Duration.ofMinutes(5), Drops.flush(29L << 30));
    assertEquals(Duration.ofMinutes(5), Drops.flush(30L << 30));
  }

  /**
   * A landing hung before its last item (a rename on a frozen disk) is ended at its bound and
   * refused naming the items in place, counted from what its stage still holds, the resume waiting
   * on it answered the same, the workspace's write lock let go and its stage removed.
   */
  @Test
  void aLandingHungBeforeItsLastItemIsEndedAtItsBoundAndRefusedNamingWhatIsInPlace()
      throws Exception {
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.PARTLY,
            1,
            List.of("a.txt"),
            "Only part of the drop was put in place, 1 of 2: a.txt; the rest was not added."),
        cutAt("final=$name n=1", List.of("a.txt", "b.txt")));
    assertEquals(List.of("a.txt"), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A landing cut once it said the name its last item is about to take, before the rename, neither
   * counts nor names that item: the stage still holds it, the one to send again.
   */
  @Test
  void aLandingCutBeforeTheRenameItSaidNamesOnlyWhatIsInPlace() throws Exception {
    Files.writeString(bench.workspace.resolve("b.txt"), "old");
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.PARTLY,
            1,
            List.of("a.txt"),
            "Only part of the drop was put in place, 1 of 2: a.txt; the rest was not added."),
        cutAt("mv -nT", List.of("a.txt", "b.txt")));
    assertEquals(List.of("a.txt", "b.txt"), bench.names(bench.workspace));
    assertEquals("old", Files.readString(bench.workspace.resolve("b.txt")));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * An item whose own name and every name beside it are taken is not added, and the answer says
   * why; what landed before it stays.
   */
  @Test
  void anItemEveryNameOfWhichIsTakenIsRefusedSayingSo() throws Exception {
    Files.writeString(bench.workspace.resolve("x.txt"), "old");
    for (var n = 2; n <= FileScripts.KEEP_BOTH; n++) {
      Files.createFile(bench.workspace.resolve("x " + n + ".txt"));
    }
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 2, 2, "a.txt", "x.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(sent(file("x.txt", "x"), "x"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.PARTLY,
            1,
            List.of("a.txt"),
            "Only part of the drop was put in place, 1 of 2: a.txt; the rest was not added, as"
                + " x.txt and the 9,999 names beside it are all taken."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals("a", Files.readString(bench.workspace.resolve("a.txt")));
    assertEquals("old", Files.readString(bench.workspace.resolve("x.txt")));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * Every name taken is said only of an item the landing did not put in place: a count that says
   * every item is in place answers that, whatever the run's status; a landing that put none in
   * place says why nothing was added.
   */
  @Test
  void everyNameTakenIsSaidOnlyOfAnItemNotInPlace() {
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            1,
            List.of("a.txt"),
            "The drop is in place (a.txt), but its landing was cut before the workspace's disk"
                + " saved it."),
        DropOutcome.partly(
                new DropLanding.Cut(List.of("a.txt"), null, true), List.of("a.txt"), "/w", false, 0)
            .frame());
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.FAILED,
            "The drop could not be put in place, as x.txt and the 9,999 names beside it are all"
                + " taken; nothing was added."),
        DropOutcome.partly(
                new DropLanding.Cut(List.of(), "x 10000.txt", true),
                List.of("x.txt"),
                "/w",
                false,
                1)
            .frame());
  }

  /**
   * A landing whose stage holds fewer items than it said it put in place (its run outlived its end
   * unheld and went on renaming) is answered unsure, never as the rest not added: an item it never
   * said may be in place, so none is offered to be sent again.
   */
  @Test
  void aStageThatLostMoreItemsThanItsLandingSaidIsAnsweredUnsure() {
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNSURE,
            2,
            List.of("a.txt", "b 2.txt"),
            "Part of the drop is in place, at least 2 of 4: a.txt, b 2.txt; the rest may be in"
                + " place. Look in /w before dropping any of it again."),
        DropOutcome.partly(
                new DropLanding.Cut(List.of("a.txt"), "b 2.txt", false),
                List.of("a.txt", "b.txt", "c.txt", "e"),
                "/w",
                false,
                0)
            .frame());
  }

  /**
   * A landing whose run says an item is in place before it said the name it was to take is ended
   * there: no name it did not say is ever answered.
   */
  @Test
  void aLandingThatSaysAnItemInPlaceBeforeItsNameNamesNothing() throws Exception {
    assertLandingEdited("final=$name n=1", SAY + "; exit 1; final=$name n=1");
  }

  /**
   * A landing whose rename fails with its name free (an error of the disk, never a name taken) ends
   * there, refused as nothing added, never trying the names beside it nor saying they are taken.
   */
  @Test
  void aRenameThatFailsWithItsNameFreeEndsTheLanding() throws Exception {
    assertLandingEdited("final=$name n=1", "mv() { return 1; }; final=$name n=1");
  }

  /**
   * A landing whose item is not in its stage ends there, refused as nothing added: an item the
   * stage does not hold is never said in place.
   */
  @Test
  void anItemItsStageDoesNotHoldIsNeverSaidInPlace() throws Exception {
    assertLandingEdited(
        "there \"$name\" || exit 1",
        "rm -f -- \"$name\"; there \"$name\" || exit 1",
        new PtyMessage.DropInPlace(
            FilesRefusal.UNSURE,
            0,
            List.of(),
            "None of the drop is known to be in place; some of it may be in place. Look in "
                + bench.workspace
                + " before dropping any of it again."));
  }

  /**
   * Lands {@code a.txt} with its landing's {@code step} made {@code into}: refused as nothing
   * added, nothing in the workspace, and no stage.
   */
  private void assertLandingEdited(String step, String into) throws Exception {
    assertLandingEdited(
        step,
        into,
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The drop could not be put in place; nothing was added."));
  }

  /** As above, answered {@code answer}. */
  private void assertLandingEdited(String step, String into, PtyMessage answer) throws Exception {
    bench.edit.set(
        script -> script.equals(FileScripts.DROP_LAND) ? script.replace(step, into) : script);
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 1, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(answer, client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /** A landing cut before any item took its name is refused, nothing added. */
  @Test
  void aLandingCutBeforeAnyItemAddsNothing() throws Exception {
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The drop could not be put in place; nothing was added."),
        cutAt("final=$name n=1", List.of("a.txt")));
    assertEquals(List.of(), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A landing cut once its last item took its name, before it said so, counts that item in place
   * from what its stage no longer holds, never only from what it said, so no item is offered to be
   * sent again: every one is in place, the disk not asked to save them. The item whose name was
   * taken landed beside it and is named as it is, by the name the landing said it was about to
   * take, never as the person's own file it landed beside; what was there stays.
   */
  @Test
  void aLandingCutBetweenItsLastItemsRenameAndItsNameCountsThatItemInPlace() throws Exception {
    Files.writeString(bench.workspace.resolve("b.txt"), "old");
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            2,
            List.of("a.txt", "b 2.txt"),
            "The drop is in place (a.txt, b 2.txt), but its landing was cut before the workspace's"
                + " disk saved it."),
        cutAt(SAY, List.of("a.txt", "b.txt")));
    assertEquals(List.of("a.txt", "b 2.txt", "b.txt"), bench.names(bench.workspace));
    assertEquals("old", Files.readString(bench.workspace.resolve("b.txt")));
    assertEquals("aaa", Files.readString(bench.workspace.resolve("b 2.txt")));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A landing that ends between an item's rename and its saying the name, an item still after it,
   * counts that item in place from what its stage holds, even with a drop's sweep run just before
   * the count: the stage's own run still holds the stage then, so no sweep takes it (its run here
   * holds it by itself alone, no {@code sleep} of its own holding it a moment longer). Only the
   * item after it is not added, the one to send again; the stage is removed once the workspace's
   * write lock is let go.
   */
  @Test
  void aLandingEndedBetweenAnItemsRenameAndItsNameCountsThatItemInPlace() throws Exception {
    var writes = writes(() -> null);
    var held = new CopyOnWriteArrayList<Boolean>();
    bench.edit.set(
        script -> {
          if (script.equals(FileScripts.DROP_STAGE)) {
            return script.replace(
                HOLDING, "while printf '\\0' 2>/dev/null; do read -r -t 1 _; done");
          } else if (script.equals(FileScripts.DROP_LAND)) {
            return script.replace(SAY, "[ \"$name\" = b.txt ] && exit 1; " + SAY);
          } else if (script.equals(FileScripts.DROP_LEFT)) {
            sweep();
          } else if (script.equals(FileScripts.REMOVE)) {
            held.add(writes.lock().isLocked());
          }
          return script;
        });
    var client = bench.client("uday", "", writes);
    client.begin(into(bench.workspace, 3, 3, "a.txt", "b.txt", "c.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    for (var name : List.of("a.txt", "b.txt", "c.txt")) {
      client.send(sent(file(name, "a"), "a"));
    }
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.PARTLY,
            2,
            List.of("a.txt", "b.txt"),
            "Only part of the drop was put in place, 2 of 3: a.txt, b.txt; the rest was not added."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(false), held, "the stage is removed once the write lock was let go");
    assertEquals(List.of("a.txt", "b.txt"), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /** Runs the sweep a workspace's lock makes, as a host's restart would. */
  private void sweep() {
    try (var sweep = bench.files.start(CONTAINER, FileScripts.DROP_SWEEP, List.of(), false)) {
      assertEquals(0, sweep.status());
    } catch (IOException unstarted) {
      throw new UncheckedIOException(unstarted);
    }
  }

  /**
   * Hangs the landing of {@code tops} at its step {@code at} (its last item's), then passes its
   * bound: its answer, the resume waiting on it answered the same and the workspace's write lock
   * let go.
   */
  private PtyMessage cutAt(String at, List<String> tops) throws Exception {
    var client = bench.client("uday", "", writes(() -> null));
    var resume = client.hungLanding(at, tops);
    var answer = client.answer();
    assertEquals(answer, resume.next());
    client.assertLetGoOfItsRuns();
    return answer;
  }

  /**
   * A landing whose process outlives its end at the bound (one a frozen disk holds, still able to
   * rename) holds back every write in the workspace, as a save's does: the save queued behind it is
   * refused, as is a drop begun meanwhile, whose sweep keeps the stage; once that process has
   * ended, the next save is written, and the next drop's sweep removes the stage.
   */
  @Test
  void aLandingThatOutlivesItsBoundHoldsBackWritesUntilItsProcessEnds() throws Exception {
    var writes = savingWrites();
    var client = bench.client("uday", "", writes);
    var landing = client.hang("final=$name n=1", List.of("a.txt", "b.txt"), true, 3);
    try {
      var resume = client.resumed();
      var queued =
          DropFrames.Saving.of(bench.files, CONTAINER, writes, bench.workspace.resolve("c.txt"));
      awaitSeen(() -> writes.lock().hasQueuedThreads(), "the save to wait behind the landing");
      client.passBound();
      var refused =
          new PtyMessage.DropInPlace(
              FilesRefusal.UNSURE,
              1,
              List.of("a.txt"),
              "Part of the drop is in place, at least 1 of 2: a.txt; the rest may still be put in"
                  + " place, as its landing has not ended. Look in "
                  + bench.workspace
                  + " before dropping any of it again.");
      assertEquals(refused, client.answer());
      assertEquals(refused, resume.next());
      var kept =
          bench.stages().stream().map(bench.workspace::resolve).filter(Files::isDirectory).toList();
      assertEquals(1, kept.size(), "the stage its process holds is kept");
      var stage = kept.getFirst();
      assertEquals(
          new PtyMessage.FilesRefused(7, FilesRefusal.FAILED, STUCK_LANDING),
          queued.answer(),
          "the save queued behind the landing is held back");
      awaitSeen(
          () -> !worksIn(stage, landing), "only the landing's own process to work in its stage");
      var meanwhile = bench.client("uday", "", writes);
      meanwhile.begin(into(bench.workspace, 1, 1, "m.txt"));
      assertInstanceOf(PtyMessage.DropReady.class, meanwhile.next());
      assertEquals(
          new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, STUCK_LANDING), meanwhile.answer());
      assertTrue(Files.isDirectory(stage), "a drop's sweep keeps the stage the landing works in");
      var ended = ProcessHandle.of(landing).orElseThrow().onExit();
      Files.writeString(client.gate, "go\n");
      ended.get(30, TimeUnit.SECONDS);
      assertInstanceOf(
          PtyMessage.FilesWritten.class,
          DropFrames.Saving.of(bench.files, CONTAINER, writes, bench.workspace.resolve("d.txt"))
              .answer());
      awaitSeen(() -> !worksIn(stage, -1), "no process to work in the kept stage");
      var next = bench.client("uday", "", writes);
      next.begin(into(bench.workspace, 1, 1, "e.txt"));
      assertInstanceOf(PtyMessage.DropReady.class, next.next());
      next.send(sent(file("e.txt", "e"), "e"));
      next.send(new PtyMessage.DropEnd());
      assertEquals(new PtyMessage.DropLanded(List.of("e.txt")), next.answer());
      assertEquals(List.of(), bench.stages(), "the next drop's sweep removed the stage");
      assertEquals(List.of("a.txt", "d.txt", "e.txt"), bench.names(bench.workspace));
    } finally {
      if (ProcessHandle.of(landing).isPresent()) {
        Files.writeString(client.gate, "go\n");
      }
    }
  }

  /**
   * The drop's own look for a stuck save before its first frame, under no lock, forgets only the
   * save it asked about once that save's process is gone, never one another write recorded
   * meanwhile: the drop is refused in the later save's words.
   */
  @Test
  void aDropsCheckBeforeItsFirstFrameForgetsOnlyTheStuckSaveItAskedAbout() throws Exception {
    var writes = writes(() -> null);
    var client = bench.client("uday", "", writes);
    assertEquals(null, client.place.connection().askedOnce());
    var gone = bench.home.resolve(FileScripts.SAVING + "Gone000001.part");
    var later = bench.stuckSave();
    var holder = FileWritesTest.holding(later);
    bench.processes.add(holder);
    DropFrames.holdBack(writes, gone);
    var recorded = new AtomicBoolean();
    bench.edit.set(
        script -> {
          if (script.equals(FileScripts.HELD) && !recorded.getAndSet(true)) {
            try {
              DropFrames.holdBack(writes, later);
            } catch (ReflectiveOperationException unset) {
              throw new IllegalStateException(unset);
            }
          }
          return script;
        });
    client.begin(into(bench.workspace, 1, 1, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, stuck(later)), client.answer());
    assertTrue(recorded.get(), "the drop asked about the save it found");
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
  }

  /**
   * A landing ended before it said every name whose stage the workspace cannot count (its exec
   * cannot start) is answered unsure, with only the names it said, and says the rest may be in
   * place, never that it was not added: nothing is offered to be sent again.
   */
  @Test
  void aCutLandingWhoseStageCannotBeCountedSaysTheRestMayBeInPlace() throws Exception {
    bench.edit.set(
        script ->
            script.equals(FileScripts.DROP_LAND)
                ? script.replace(SAY, "[ \"$name\" = b.txt ] && exit 1; " + SAY)
                : script);
    bench.unstartable.set(FileScripts.DROP_LEFT);
    var client = bench.client("uday", "", writes(() -> null));
    client.begin(into(bench.workspace, 2, 2, "a.txt", "b.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    for (var name : List.of("a.txt", "b.txt")) {
      client.send(sent(file(name, "a"), "a"));
    }
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNSURE,
            1,
            List.of("a.txt"),
            "Part of the drop is in place, at least 1 of 2: a.txt; the rest may be in place. Look"
                + " in "
                + bench.workspace
                + " before dropping any of it again."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of("a.txt", "b.txt"), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A held landing that said no name yet names none, and never a name it was about to take: none of
   * the items is known in place, and none is offered to be sent again.
   */
  @Test
  void aHeldLandingThatSaidNoNameNamesNone() {
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNSURE,
            0,
            List.of(),
            "None of the drop is known to be in place yet; some of it may still be put in place, as"
                + " its landing has not ended. Look in /w before dropping any of it again."),
        DropOutcome.partly(
                new DropLanding.Cut(List.of(), "a.txt", false),
                List.of("a.txt", "b.txt"),
                "/w",
                true,
                DropOutcome.UNKNOWN)
            .frame());
  }

  /**
   * A sentence names at most five of the items in place, in at most 400 chars of names, the rest
   * counted.
   */
  @Test
  void aSentenceNamesAtMostFiveItemsInFourHundredCharsAndCountsTheRest() {
    assertEquals("a", DropOutcome.named(List.of("a")));
    assertEquals(
        "a, b, c, d, e and 2 more", DropOutcome.named(List.of("a", "b", "c", "d", "e", "f", "g")));
    var two = "x".repeat(200);
    assertEquals(two + ", " + two + " and 1 more", DropOutcome.named(List.of(two, two, "y")));
    assertEquals(two + " and 1 more", DropOutcome.named(List.of(two, "z".repeat(201))));
  }

  private void assertLandingRefused(
      FilesConnection.Writes writes, FilesRefusal kind, String message) throws Exception {
    var client = bench.client("uday", "", writes);
    client.begin(into(bench.workspace, 1, 0, "a"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.FilesRefused(0, kind, message), client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }
}
