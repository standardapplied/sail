/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static ai.singlr.sail.pty.DropBench.HOLDING;
import static ai.singlr.sail.pty.DropBench.STAGED;
import static ai.singlr.sail.pty.DropBench.TAR;
import static ai.singlr.sail.pty.DropBench.await;
import static ai.singlr.sail.pty.DropBench.awaitSeen;
import static ai.singlr.sail.pty.DropBench.count;
import static ai.singlr.sail.pty.DropBench.mkfifo;
import static ai.singlr.sail.pty.DropBench.stuck;
import static ai.singlr.sail.pty.DropFrames.bytes;
import static ai.singlr.sail.pty.DropFrames.deflated;
import static ai.singlr.sail.pty.DropFrames.end;
import static ai.singlr.sail.pty.DropFrames.file;
import static ai.singlr.sail.pty.DropFrames.folder;
import static ai.singlr.sail.pty.DropFrames.into;
import static ai.singlr.sail.pty.DropFrames.sent;
import static ai.singlr.sail.pty.DropFrames.sha256;
import static ai.singlr.sail.pty.DropFrames.writes;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.pty.DropBench.Client;
import ai.singlr.sail.pty.DropBench.ReaderClock;
import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.LockSupport;
import java.util.function.UnaryOperator;
import java.util.stream.IntStream;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * A drop served by {@link Drops} as a files connection gives itself to it, its scripts run for real
 * against a directory as the workspace's would be: its begin, its frames and their order, its
 * limits and its progress; every file and folder lands whole under the names it was declared with,
 * and anything wrong refuses the drop with its reason and leaves nothing behind.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropsTest {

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

  @Test
  void aDropLandsEveryFolderAndFileWholeUnderItsNamesAndLeavesNoStage() throws Exception {
    var started = System.nanoTime();
    var client = bench.client("uday", "");
    var big = "x".repeat(PtyMessage.DROP_CHUNK + 7);
    var bytes = 5 + big.length() + 3;
    client.begin(into(bench.workspace, 6, bytes, "docs", "report.pdf"));
    var ready = assertInstanceOf(PtyMessage.DropReady.class, client.next());
    assertEquals(32, ready.transfer().length());
    assertTrue(ready.free() > 0);
    var exec = new PtyMessage.DropEntry("docs/run.sh", false, true, 1_600_000_000L, 5);
    var chunked = big.getBytes(StandardCharsets.UTF_8);
    client.send(folder("docs"), folder("docs/deep"));
    client.send(
        new PtyMessage.DropEntry("docs/deep/big.txt", false, false, 1_700_000_000L, chunked.length),
        new PtyMessage.DropBytes(true, deflated(Arrays.copyOf(chunked, PtyMessage.DROP_CHUNK))),
        new PtyMessage.DropBytes(
            true, deflated(Arrays.copyOfRange(chunked, PtyMessage.DROP_CHUNK, chunked.length))),
        new PtyMessage.DropFileEnd(sha256(chunked)));
    client.send(file("docs/empty.txt", ""), new PtyMessage.DropFileEnd(sha256(new byte[0])));
    client.send(sent(exec, "echo!"));
    client.send(sent(file("report.pdf", "pdf"), "pdf"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("docs", "report.pdf")), client.answer());
    var elapsed = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started);
    assertEquals(List.of("docs", "report.pdf"), bench.names(bench.workspace));
    assertEquals("echo!", Files.readString(bench.workspace.resolve("docs/run.sh")));
    assertEquals(big, Files.readString(bench.workspace.resolve("docs/deep/big.txt")));
    assertEquals("pdf", Files.readString(bench.workspace.resolve("report.pdf")));
    assertEquals(0, Files.size(bench.workspace.resolve("docs/empty.txt")));
    assertEquals(
        "rwxr-xr-x",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(bench.workspace.resolve("docs/run.sh"))));
    assertEquals(
        "rw-r--r--",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(bench.workspace.resolve("report.pdf"))));
    assertEquals(
        "rwxr-xr-x",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(bench.workspace.resolve("docs/deep"))));
    assertEquals(
        1_600_000_000L,
        Files.getLastModifiedTime(bench.workspace.resolve("docs/run.sh")).toMillis() / 1000);
    assertEquals(List.of(), bench.stages());
    assertEquals(0, bench.drops.underWay());
    assertEquals(
        List.of(
            "drop-landed uday acme-dock items=6 bytes="
                + bytes
                + " ms= hash_ms= wait_ms= lock_ms= flush_ms="),
        bench.lines.stream()
            .map(line -> line.replaceAll(" (ms|hash_ms|wait_ms|lock_ms|flush_ms)=[0-9]+", " $1="))
            .toList());
    var landed = bench.lines.getFirst();
    var ms = count(landed, "ms");
    assertTrue(
        count(landed, "hash_ms")
                    + count(landed, "wait_ms")
                    + count(landed, "lock_ms")
                    + count(landed, "flush_ms")
                <= ms
            && ms <= elapsed,
        "the drop's time holds its hashing, waiting, lock and flush, within the test's: " + landed);
  }

  @Test
  void aFileWhoseBytesAreNotTheirDigestLandsNothingAndLeavesNoStage() throws Exception {
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 3, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(
        file("a.txt", "abc"),
        new PtyMessage.DropBytes(false, "abc".getBytes(StandardCharsets.UTF_8)),
        new PtyMessage.DropFileEnd(sha256("abd".getBytes(StandardCharsets.UTF_8))));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.FAILED,
            "The bytes of a dropped file did not match their SHA-256, so nothing was added."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
    assertEquals("drop-refused failed uday acme-dock bytes=3", bench.lines.getLast());
  }

  @Test
  void everyDropThatBreaksWhatItDeclaredIsRefusedWithItsReason() throws Exception {
    bench.assertRefused(
        into(bench.workspace, 1, 1, "a"),
        List.of(file("../a", "x")),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    bench.assertRefused(
        into(bench.workspace, 1, 1, "a"),
        List.of(file("b", "x")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: an entry is under no top-level item the drop declared.");
    bench.assertRefused(
        into(bench.workspace, 2, 1, "a"),
        List.of(file("a/b", "x")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: an entry came before its folder.");
    bench.assertRefused(
        into(bench.workspace, 1, 1, "a"),
        List.of(file("a", "xy")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: a file is larger than the drop's bytes left.");
    bench.assertRefused(
        into(bench.workspace, 3, 3, "a"),
        List.of(folder("a"), file("a/x", "xx"), bytes("xx"), end("xx"), file("a/y", "yy")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: a file is larger than the drop's bytes left.");
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(new PtyMessage.DropBytes(false, new byte[1])),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: bytes came with no file under way.");
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(new PtyMessage.FilesList(1, "/home")),
        FilesRefusal.FAILED,
        "A drop's connection carries drop frames alone.");
    bench.assertRefused(
        into(bench.workspace, 2, 0, "a"),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: the drop ended before every entry it declared came.");
    assertBroken(
        into(bench.workspace, 2, 1, "a", "b"),
        List.of(folder("a"), file("a/x", "x"), bytes("x"), end("x"), new PtyMessage.DropEnd()),
        "the drop ended before every entry it declared came");
    assertBroken(
        into(bench.workspace, 4, 0, "a"),
        List.of(folder("a"), folder("a/b"), folder("a/c"), folder("a/b/d")),
        "an entry came before its folder");
    assertBroken(
        into(bench.workspace, 2, 0, "a"),
        List.of(folder("a"), folder("a")),
        "a top-level item came twice");
    assertBroken(
        into(bench.workspace, 1, 1, "a"),
        List.of(new PtyMessage.DropEntry("a", true, false, 0, 1)),
        "a folder came with bytes");
    assertBroken(
        into(bench.workspace, 1, 0, "a"),
        List.of(folder("a"), folder("a/b")),
        "more entries came than the drop declared");
    assertBroken(
        into(bench.workspace, 2, 2, "a", "b"),
        List.of(file("a", "x"), file("b", "x")),
        "an entry came before the last file's end");
    assertBroken(
        into(bench.workspace, 1, 0, "a"),
        List.of(new PtyMessage.DropFileEnd(new byte[32])),
        "a file ended before all its bytes came");
    assertBroken(
        into(bench.workspace, 1, 3, "a"),
        List.of(file("a", "abc"), bytes("ab"), end("ab")),
        "a file ended before all its bytes came");
    assertBroken(
        into(bench.workspace, 1, 1, "a"),
        List.of(file("a", "x"), bytes("xy")),
        "a file came with more bytes than it declared");
    assertBroken(
        into(bench.workspace, 1, 3, "a"),
        List.of(file("a", "abc"), new PtyMessage.DropBytes(true, new byte[] {(byte) 0xff})),
        "a deflated chunk was not deflate");
    var whole = deflated("abc".getBytes(StandardCharsets.UTF_8));
    assertBroken(
        into(bench.workspace, 1, 3, "a"),
        List.of(
            file("a", "abc"),
            new PtyMessage.DropBytes(true, Arrays.copyOf(whole, whole.length - 1))),
        "a deflated chunk was not whole, or held more than a chunk");
    assertBroken(
        into(bench.workspace, 1, 3, "a"),
        List.of(
            file("a", "abc"),
            new PtyMessage.DropBytes(true, Arrays.copyOf(whole, whole.length + 1))),
        "a deflated chunk was not whole, or held more than a chunk");
    assertBroken(
        into(bench.workspace, 1, 0, "a", "a"), List.of(), "a top-level item was declared twice");
    assertBroken(
        new PtyMessage.DropBegin(bench.workspace.toString(), "", 1, 0, List.of()),
        List.of(),
        "its top-level items are not among its entries");
    assertEquals(List.of(), bench.stages());
  }

  @Test
  void aFileSentTwiceInOneFolderLandsNothing() throws Exception {
    bench.assertRefused(
        into(bench.workspace, 3, 2, "a"),
        List.of(
            folder("a"),
            file("a/x", "x"),
            bytes("x"),
            end("x"),
            file("a/x", "x"),
            bytes("x"),
            end("x"),
            new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The workspace did not take the drop; nothing was added.");
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A drop's begin runs one script in the workspace: its stage's run asks for a stuck save too, so
   * its first byte waits on one exec, the person's decision asked alongside it, so the drop lands
   * with the separate stuck probe unable to start.
   */
  @Test
  void aDropsBeginRunsOneScriptInTheWorkspace() throws Exception {
    bench.unstartable.set(FileScripts.STUCK);
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 0, "a"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    assertEquals(1, bench.runs.size(), "the runs before the drop was ready");
    client.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), client.answer());
    assertEquals(
        2, bench.runs.size(), "the stage's run and the landing's: no save found stuck, no probe");
    assertTrue(
        bench.readies.stream()
            .anyMatch(
                line -> line.matches("drop-ready uday acme-dock stage_ms=[0-9]+ ask_ms=[0-9]+")),
        bench.readies.toString());
  }

  /**
   * A drop's ready line splits its first byte on the drop's clock: the stage's run until it said
   * ready, and the person's decision asked alongside it. The clock moves on only once the ask read
   * its end, the one read of the clock while the stage waits to say ready.
   */
  @Test
  void aDropsReadyLineTimesItsStageAndItsDecisionOnItsClock() throws Exception {
    var now = new AtomicLong(Duration.ofHours(1).toNanos());
    var asked = new CountDownLatch(1);
    var decided = new CountDownLatch(1);
    bench.drops =
        bench.drops(
            Drops.RESUMABLE,
            () -> {
              var time = now.get();
              if (asked.getCount() == 0) {
                decided.countDown();
              }
              return time;
            });
    var ready = bench.dir.resolve("ready");
    mkfifo(ready);
    bench.edit.set(script -> script.replace(STAGED, "read -r _ < '" + ready + "'; " + STAGED));
    var client =
        bench.client(
            "uday",
            "",
            writes(
                () -> {
                  now.addAndGet(Duration.ofMillis(200).toNanos());
                  asked.countDown();
                  return null;
                }));
    client.begin(into(bench.workspace, 1, 0, "a"));
    await(decided, "the ask to read the end of the person's decision");
    now.addAndGet(Duration.ofMillis(300).toNanos());
    Files.writeString(ready, "go\n");
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropCancel());
    bench.awaitNoDrop();
    assertEquals(List.of("drop-ready uday acme-dock stage_ms=500 ask_ms=200"), bench.readies);
  }

  /**
   * A drop's first answer never waits on the stuck-save ask: its stage's run says ready first, and
   * the drop takes its first frame once the ask has said.
   */
  @Test
  void aDropsFirstAnswerNeverWaitsOnTheStuckAsk() throws Exception {
    var asked = bench.dir.resolve("asked");
    mkfifo(asked);
    bench.edit.set(
        script -> script.replace("stuck_save() {", "stuck_save() {\n read -r _ < '" + asked + "'"));
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 0, "a"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next(), "ready while the ask waits");
    Files.writeString(asked, "go\n");
    client.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), client.answer());
  }

  @Test
  void aWorkspaceThatCannotStageOrLandADropRefusesItAndLeavesNothing() throws Exception {
    bench.unstartable.set(FileScripts.DROP_STAGE);
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace could not be reached; try again.");
    assertEquals(List.of(), bench.stages());
    bench.unstartable.set(null);
    var file = Files.writeString(bench.workspace.resolve("notes.md"), "n");
    bench.assertRefused(
        into(file, 1, 0, "a"),
        List.of(),
        FilesRefusal.NOT_A_FOLDER,
        "The drop's folder " + file + " cannot take it: not_a_folder.");
    bench.edit.set(script -> script.replace("exec 5< .. || exit 1", "exit 1"));
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The drop could not be put in place; nothing was added.");
    assertEquals(List.of("notes.md"), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * Every run a drop starts in the workspace has ended and is closed once the drop is answered,
   * however it ended, a run that would never end on its own among them.
   */
  @Test
  void everyRunADropStartsHasEndedAndIsClosedOnceItIsAnswered() throws Exception {
    var file = Files.writeString(bench.workspace.resolve("notes.md"), "n");
    bench.assertRefused(into(file, 1, 0, "a"), List.of(), FilesRefusal.NOT_A_FOLDER, null);
    bench.assertRunsEnded();
    bench.edit.set(script -> script.replace(TAR, "cat > /dev/null; exit 43; " + TAR));
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The workspace did not take the drop; nothing was added.");
    bench.assertRunsEnded();
    bench.edit.set(
        script -> script.replace(STAGED, "printf 'ready\\0%s\\0x\\0' \"$stage\"; exec sleep 600"));
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    bench.assertRunsEnded();
    bench.edit.set(script -> script.replace(TAR, "exec sleep 600; " + TAR));
    var writers = DropIntakeTest.writers(bench.dir);
    var cancelled = bench.client("uday", "");
    cancelled.begin(into(bench.workspace, 1, 0, "a"));
    assertInstanceOf(PtyMessage.DropReady.class, cancelled.next());
    cancelled.send(new PtyMessage.DropCancel());
    bench.awaitNoDrop();
    bench.assertRunsEnded();
    DropIntakeTest.awaitWriters(bench.dir, writers);
    assertTrue(DropIntakeTest.writers(bench.dir) <= writers, "the cancelled drop's intake ended");
    bench.edit.set(script -> script.replace(HOLDING, "exec sleep 600"));
    var landed = bench.client("uday", "");
    landed.begin(into(bench.workspace, 1, 0, "a"));
    assertInstanceOf(PtyMessage.DropReady.class, landed.next());
    landed.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), landed.answer());
    bench.assertRunsEnded();
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A save stuck in the workspace, which the drop's stage run finds once it said it is ready,
   * refuses the drop whole before any byte is taken, in the stuck save's words, as it holds back
   * every write there; once its process has ended, the next drop lands.
   */
  @Test
  void aSaveStuckInTheWorkspaceRefusesADropBeforeAnyByte() throws Exception {
    var temporary = bench.stuckSave();
    var holder = FileWritesTest.holding(temporary);
    bench.processes.add(holder);
    var writes = writes(() -> null);
    var client = bench.client("uday", "", writes);
    client.begin(into(bench.workspace, 1, 1, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, stuck(temporary)),
        client.answer(),
        "refused with nothing sent after its begin");
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
    holder.destroyForcibly();
    holder.onExit().get(10, TimeUnit.SECONDS);
    var again = bench.client("uday", "", writes);
    again.begin(into(bench.workspace, 1, 1, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, again.next());
    again.send(sent(file("a.txt", "a"), "a"));
    again.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
    assertEquals(List.of(temporary.getFileName().toString()), bench.stages());
  }

  /**
   * While a drop streams into a repository, its stage holds what has come but git never shows or
   * adds it: the stage's own {@code .gitignore} is written before its first byte. Once landed, the
   * file is a plain untracked file like any other.
   */
  @Test
  void aDropsStageNeverShowsInTheRepositorysGitStatusWhileItStreams() throws Exception {
    git("init", "-q");
    var client = bench.client("uday", "");
    var content = "x".repeat(20_000);
    client.begin(into(bench.workspace, 2, content.length(), "src"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(folder("src"), file("src/a.txt", content), bytes(content.substring(0, 15_000)));
    awaitSeen(() -> bench.inStage("a.txt"), "a.txt in the drop's stage");
    assertEquals("", git("status", "--porcelain", "--untracked-files=all"));
    assertEquals("", git("add", "--all", "--dry-run"));
    client.send(bytes(content.substring(15_000)), end(content), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("src")), client.answer());
    assertEquals("?? src/a.txt\n", git("status", "--porcelain", "--untracked-files=all"));
  }

  /** While its clock stands, the host says progress once for each 4 MiB more it took. */
  @Test
  void progressIsSaidOnceForEachFourMiBTheHostTakes() throws Exception {
    bench.drops = bench.drops(Drops.RESUMABLE, () -> Duration.ofSeconds(1).toNanos());
    var size = Drops.PROGRESS_BYTES + PtyMessage.DROP_CHUNK;
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, size, "big"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropEntry("big", false, false, 0, size));
    for (var sent = 0L; sent < size; sent += PtyMessage.DROP_CHUNK) {
      client.send(new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
    }
    client.send(new PtyMessage.DropFileEnd(sha256(new byte[(int) size])), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropProgress(0, Drops.PROGRESS_BYTES), client.next());
    assertEquals(new PtyMessage.DropLanded(List.of("big")), client.next());
  }

  /**
   * The host says progress once a quarter of a second passed since it last said it, timing the drop
   * on the same clock.
   */
  @Test
  void progressIsSaidOnceAQuarterOfASecondPassed() throws Exception {
    var ticks = new AtomicLong();
    var tick = Drops.PROGRESS_EVERY.toNanos() / 2;
    bench.drops =
        bench.drops(
            Drops.RESUMABLE,
            () ->
                Thread.currentThread().getName().equals("pty-drop-reader")
                    ? ticks.getAndAdd(tick)
                    : ticks.get());
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 3, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "abc"), "abc"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropProgress(0, 3), client.next());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.next());
    assertTrue(
        bench.lines.getFirst().startsWith("drop-landed uday acme-dock items=1 bytes=3 ms=1000 "),
        bench.lines.getFirst());
  }

  /**
   * The host times what its reading thread spends inflating and hashing, and waiting for the
   * workspace to take the bytes, each within the drop's own time.
   */
  @Test
  void theHostTimesItsHashingAndItsWaitingForTheWorkspace() throws Exception {
    var client = bench.client("uday", "");
    var started = System.nanoTime();
    var drop =
        DropStart.begin(
            into(bench.workspace, 1, 3, "a.txt"),
            client.place.connection(),
            name -> DropGate.CLOSED,
            System::nanoTime);
    try {
      drop.entry(file("a.txt", "abc"));
      drop.bytes(new PtyMessage.DropBytes(true, deflated("abc".getBytes(StandardCharsets.UTF_8))));
      var elapsed = System.nanoTime() - started;
      assertTrue(drop.hashing() > 0 && drop.hashing() <= elapsed, "hashing " + drop.hashing());
      assertTrue(drop.waiting() > 0 && drop.waiting() <= elapsed, "waiting " + drop.waiting());
    } finally {
      drop.cut();
    }
  }

  @Test
  void aDropThatCannotStartIsRefusedBeforeAnyByte() throws Exception {
    bench.assertRefused(
        new PtyMessage.DropBegin("/etc", "", 1, 0, List.of("a")),
        List.of(),
        FilesRefusal.OUTSIDE_HOME,
        "A drop lands in a folder of the home.");
    bench.assertRefused(
        into(bench.workspace, DropDeclared.ITEMS + 1, 0, "a"),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    bench.assertRefused(
        into(bench.workspace, 1, 0, ".sail-save-AbCdEfGhIj.part"),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    var noRoom =
        bench.assertRefused(
            into(bench.workspace, 1, Long.MAX_VALUE, "a"), List.of(), FilesRefusal.NO_SPACE, null);
    assertTrue(
        noRoom.matches(
            "The workspace's disk or quota has no room for this drop: [0-9]+ bytes are free\\."
                + " Nothing was added\\."),
        noRoom);
    for (var said : List.of("|| exit 42", "|| { printf '\\0'; exit 42; }")) {
      bench.edit.set(
          script -> script.replace("|| { printf '%s\\0' \"${room:-0}\"; exit 42; }", said));
      bench.assertRefused(
          into(bench.workspace, 1, Long.MAX_VALUE, "a"),
          List.of(),
          FilesRefusal.NO_SPACE,
          "The workspace's disk or quota has no room for this drop. Nothing was added.");
    }
    bench.edit.set(UnaryOperator.identity());
    bench.assertRefused(
        new PtyMessage.DropBegin("", "theirs", 1, 0, List.of("a")),
        List.of(),
        FilesRefusal.NOT_PERMITTED,
        "A drop into a session lands in a live session of your own.");
    var dropped =
        IntStream.rangeClosed(0, DropDeclared.SESSION_ITEMS).mapToObj(n -> "item" + n).toList();
    bench.assertRefused(
        new PtyMessage.DropBegin("", "mine", dropped.size(), 0, dropped),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop into a session holds up to 32 items.");
    bench.assertRefused(
        new PtyMessage.DropBegin("", "mine", 1, DropDeclared.SESSION_BYTES + 1, List.of("a")),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop into a session holds up to 256 MB.");
    assertEquals(List.of(), bench.stages());
    assertEquals(
        Stream.of(
                FilesRefusal.OUTSIDE_HOME,
                FilesRefusal.TOO_LARGE,
                FilesRefusal.UNSAFE,
                FilesRefusal.NO_SPACE,
                FilesRefusal.NO_SPACE,
                FilesRefusal.NO_SPACE,
                FilesRefusal.NOT_PERMITTED,
                FilesRefusal.TOO_LARGE,
                FilesRefusal.TOO_LARGE)
            .map(kind -> "drop-refused " + kind.wire() + " uday acme-dock bytes=0")
            .toList(),
        bench.lines);
  }

  /** Each limit a drop declares holds at its edge: the last value taken, the next refused. */
  @Test
  void theDeclaredLimitsHoldAtTheirEdges() throws Exception {
    assertStaged(into(bench.workspace, DropDeclared.ITEMS, 0, "a"));
    assertStaged(new PtyMessage.DropBegin("", "mine", 1, DropDeclared.SESSION_BYTES, List.of("a")));
    assertStaged(new PtyMessage.DropBegin("", "mine", 41, 0, List.of("a folder of forty files")));
    assertStaged(
        new PtyMessage.DropBegin(
            "",
            "mine",
            DropDeclared.SESSION_ITEMS,
            0,
            IntStream.range(0, DropDeclared.SESSION_ITEMS).mapToObj(n -> "item" + n).toList()));
    assertStaged(into(bench.workspace, 1, 0, "n".repeat(DropDeclared.NAME_BYTES)));
    bench.assertRefused(
        into(bench.workspace, 0, 0, "a"),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    bench.assertRefused(
        into(bench.workspace, 1, -1, "a"),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    bench.assertRefused(
        into(bench.workspace, 1, 0, "n".repeat(DropDeclared.NAME_BYTES + 1)),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    bench.assertRefused(
        into(bench.workspace, 1, 0, "/a"),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    assertBroken(
        into(bench.workspace, 1, 0, "a", "b"),
        List.of(),
        "its top-level items are not among its entries");
    var deep = "a/" + ("d".repeat(200) + "/").repeat(21) + "f";
    bench.assertRefused(
        into(bench.workspace, 1, 0, "a"),
        List.of(folder(deep)),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    var longest = ("x".repeat(DropDeclared.NAME_BYTES) + "/").repeat(15) + "y".repeat(128) + "/";
    assertTrue(DropDeclared.made(longest + "z".repeat(127)), "a path of 4,096 bytes");
    assertFalse(DropDeclared.made(longest + "z".repeat(128)), "a path of 4,097 bytes");
  }

  private void assertStaged(PtyMessage.DropBegin begin) throws Exception {
    var client = bench.client("uday", "mine");
    client.begin(begin);
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropCancel());
    bench.awaitNoDrop();
  }

  @Test
  void aDropIntoASessionLandsInItsDropsFolder() throws Exception {
    var client = bench.client("uday", "mine");
    client.begin(new PtyMessage.DropBegin("", "mine", 1, 4, List.of("shot.png")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("shot.png", "png!"), "png!"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("shot.png")), client.answer());
    assertEquals("png!", Files.readString(bench.home.resolve(".sail/drops/mine/shot.png")));
  }

  /**
   * A frame cut short, of a type the wire does not name, or not a drop's, ends the drop at once in
   * words saying so, never parks it: no slot, no stage and no run is left of it.
   */
  @Test
  void aMalformedFrameEndsTheDropAtOnceAndLeavesNothing() throws Exception {
    for (var frame :
        List.of(
            new byte[] {64, 0},
            new byte[] {65, 1, 0, 0},
            new byte[] {66, 0, 0, 0, 9},
            new byte[] {67},
            new byte[] {99})) {
      var client = bench.client("uday", "");
      client.begin(into(bench.workspace, 1, 4, "a.txt"));
      assertInstanceOf(PtyMessage.DropReady.class, client.next());
      client.send(file("a.txt", "aaaa"));
      client
          .pipe
          .sink()
          .write(ByteBuffer.allocate(4 + frame.length).putInt(frame.length).put(frame).flip());
      assertEquals(
          new PtyMessage.FilesRefused(
              0,
              FilesRefusal.FAILED,
              "The drop sent a frame Sail cannot read, so nothing was added."),
          client.answer(),
          "type " + frame[0]);
      bench.awaitNoDrop();
      assertEquals(List.of(), bench.stages());
      bench.assertRunsEnded();
    }
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 4, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.FilesList(1, "/"));
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "A drop's connection carries drop frames alone."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.stages());
    bench.assertRunsEnded();
  }

  /**
   * The workspace's first complaint while it unpacks (a full disk, as here a folder it cannot write
   * in) ends the drop at once, in the run's words, while the next file is still streaming: once tar
   * holds a few records past the file it could not write.
   */
  @Test
  void aWorkspaceThatCannotWriteADropEndsItAtOnce() throws Exception {
    bench.edit.set(script -> script.replace(TAR, "chmod a-w . || exit 1; " + TAR));
    var size = 2L * PtyMessage.DROP_CHUNK;
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 2, 1 + size, "a", "b"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a", "a"), "a"));
    client.send(
        new PtyMessage.DropEntry("b", false, false, 0, size),
        new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The workspace did not take the drop; nothing was added."),
        client.answer(),
        "answered with the second item and the drop's end never sent");
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.stages());
    bench.assertRunsEnded();
  }

  /**
   * A drop's reading runs on a platform thread of its own, which the system time-slices: as many
   * drops hashing flat out as the virtual threads have carriers (up to the host's bound) leave
   * every virtual thread, a terminal's among them, running; on virtual threads they would hold
   * every carrier. Their clients write on platform threads too, as a network does, so nothing a
   * drop waits on needs a carrier.
   */
  @Test
  void dropsHashingFlatOutLeaveEveryVirtualThreadRunning() throws Exception {
    var readers = ConcurrentHashMap.<Thread>newKeySet();
    bench.drops =
        bench.drops(
            Drops.RESUMABLE,
            Drops.IDLE,
            () -> {
              readers.add(Thread.currentThread());
              return System.nanoTime();
            });
    bench.edit.set(
        script ->
            script.replace("-ge \"$size\"", "-ge 0").replace(TAR, "exec cat > /dev/null; " + TAR));
    var carriers =
        Integer.getInteger(
            "jdk.virtualThreadScheduler.parallelism", Runtime.getRuntime().availableProcessors());
    var hashing = Math.min(carriers, DropSlots.UNDER_WAY);
    var size = 1L << 40;
    var chunk = new PtyMessage.DropBytes(true, deflated(new byte[PtyMessage.DROP_CHUNK]));
    var stop = new AtomicBoolean();
    var clients = new ArrayList<Client>();
    var writers = new ArrayList<Thread>();
    for (var i = 0; i < hashing; i++) {
      var client = bench.client("p" + i, "");
      client.begin(into(bench.workspace, 1, size, "big" + i));
      assertInstanceOf(PtyMessage.DropReady.class, client.next());
      client.send(new PtyMessage.DropEntry("big" + i, false, false, 0, size));
      clients.add(client);
      writers.add(
          Thread.ofPlatform()
              .start(
                  () -> {
                    try {
                      while (!stop.get()) {
                        client.send(chunk);
                      }
                      client.send(new PtyMessage.DropCancel());
                    } catch (IOException cut) {
                      throw new AssertionError(cut);
                    }
                  }));
    }
    try {
      var waiter =
          Thread.ofVirtual()
              .start(
                  () -> {
                    for (var i = 0; i < 200; i++) {
                      LockSupport.parkNanos(1_000_000);
                    }
                  });
      assertTrue(
          waiter.join(Duration.ofSeconds(20)),
          "a virtual thread parking 200 times for 1 ms ran beside " + hashing + " drops hashing");
    } finally {
      stop.set(true);
      for (var writer : writers) {
        writer.join();
      }
    }
    bench.awaitNoDrop();
    var named =
        readers.stream().filter(thread -> thread.getName().equals("pty-drop-reader")).toList();
    assertEquals(hashing, named.size(), "each drop read on a reader of its own: " + readers);
    assertTrue(
        named.stream().noneMatch(Thread::isVirtual), "every drop's reader is a platform thread");
    assertTrue(
        readers.stream()
            .filter(Thread::isVirtual)
            .allMatch(
                thread ->
                    List.of("", "pty-drop-ask", "pty-drop-intake").contains(thread.getName())),
        "no drop read on a virtual thread, only begun, asked about and written in: " + readers);
  }

  /**
   * A drop whose reading fails with a runtime error (here the reply that says its progress) is
   * still ended whole: refused as stopped on its own connection, its slot, stage and run gone.
   */
  @Test
  void aRuntimeErrorInADropsReadingEndsItAndLeavesNothing() throws Exception {
    var clock = new ReaderClock();
    bench.drops = bench.drops(Drops.RESUMABLE, clock);
    var client = bench.client("uday", "");
    client.failsProgress = true;
    client.begin(into(bench.workspace, 1, 4, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    clock.awaitTaken("the reader to start");
    clock.now.addAndGet(Drops.PROGRESS_EVERY.toNanos());
    client.send(file("a.txt", "aaaa"));
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "Sail stopped taking the drop; nothing was added."),
        client.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.stages());
    bench.assertRunsEnded();
  }

  /** A begin that fails with a runtime error lets go of its slot and stages nothing. */
  @Test
  void aRuntimeErrorInABeginLetsGoOfItsSlotAndStagesNothing() throws Exception {
    var client = bench.client("uday", "mine");
    client.failsSession = true;
    client.begin(new PtyMessage.DropBegin("", "mine", 1, 4, List.of("shot.png")));
    client.served.join(Duration.ofSeconds(30));
    assertFalse(client.served.isAlive(), "the begin ended within 30 s");
    assertEquals(0, bench.drops.underWay());
    assertEquals(List.of(), bench.runs, "nothing was run in the workspace");
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A stage's run that says it is ready and then ends, before it said its stage or before it said
   * whether a save is stuck (a workspace stopped at that moment), refuses the drop as not staged
   * before any byte is taken, its run closed and no stage left.
   */
  @Test
  void aStageRunThatEndsOnceItSaidReadyRefusesTheDrop() throws Exception {
    for (var ending :
        List.of(
            "printf 'ready\\0'; exit 0; ",
            "printf 'ready\\0%s\\0%s\\0' \"$stage\" \"$room\"; exit 0; ")) {
      bench.edit.set(script -> script.replace(STAGED, ending + STAGED));
      bench.assertRefused(
          into(bench.workspace, 1, 0, "a"),
          List.of(),
          FilesRefusal.FAILED,
          "The workspace did not stage the drop; try again.");
      bench.assertRunsEnded();
      assertEquals(List.of(), bench.stages());
    }
  }

  private void assertBroken(PtyMessage.DropBegin begin, List<PtyMessage> frames, String why)
      throws Exception {
    bench.assertRefused(
        begin, frames, FilesRefusal.FAILED, "The drop's frames were out of order: " + why + ".");
  }

  private String git(String... args) throws IOException, InterruptedException {
    var command = new ArrayList<>(List.of("git", "-C", bench.workspace.toString()));
    command.addAll(List.of(args));
    var process =
        new ProcessBuilder(command).redirectError(ProcessBuilder.Redirect.DISCARD).start();
    bench.processes.add(process);
    var out = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    assertEquals(0, process.waitFor());
    return out;
  }
}
