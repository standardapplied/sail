/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static ai.singlr.sail.pty.DropBench.TAR;
import static ai.singlr.sail.pty.DropBench.await;
import static ai.singlr.sail.pty.DropBench.awaitSeen;
import static ai.singlr.sail.pty.DropBench.mkfifo;
import static ai.singlr.sail.pty.DropBench.readerIn;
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
import ai.singlr.sail.pty.DropBench.Later;
import ai.singlr.sail.pty.DropBench.ReaderClock;
import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * A drop's life past its first connection, served by {@link Drops} with its scripts run for real: a
 * lost connection resumes from what the host holds, a resume takes over a connection that still
 * serves it, one not resumed in time or idle past its bound is cut, and an ended drop keeps only
 * its answer.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropResumeTest {

  /** A wait to be resumed shorter than the idle bound, so a later tells an expiry from a watch. */
  private static final Duration WAIT = Duration.ofMinutes(1);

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
   * A drop begins and resumes only while its person may still change the workspace, the decision
   * asked again each time: refused before anything is staged, and a parked drop is left parked.
   */
  @Test
  void aDropBeginsAndResumesOnlyWhileThePersonMayStillChangeTheWorkspace() throws Exception {
    var revoked =
        bench.client("uday", "", writes(() -> new PtyMessage.Err("You no longer own dock.")));
    revoked.begin(into(bench.workspace, 1, 0, "a"));
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_PERMITTED, "You no longer own dock."),
        revoked.next());
    assertEquals(List.of(), bench.stages());
    assertEquals(0, bench.drops.underWay());
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 0, "a"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.lose();
    bench.awaitLine("drop-lost uday acme-dock bytes=0");
    var later =
        bench.client("uday", "", writes(() -> new PtyMessage.Err("You no longer own dock.")));
    later.resume(transfer);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_PERMITTED, "You no longer own dock."),
        later.next());
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 0), again.next());
    again.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), again.answer());
  }

  /**
   * A resumed drop with a file under way takes that file's entry again first: another entry, or its
   * bytes or its end before it, is refused.
   */
  @Test
  void aResumeThatSendsAnythingButTheEntryUnderWayFirstIsRefused() throws Exception {
    assertResumeRefused(
        "aa", file("a.txt", "aaaaa"), "the entry sent again on resuming is not the one under way");
    assertResumeRefused("aa", bytes("aa"), "bytes came with no file under way");
    assertResumeRefused("aaaa", end("aaaa"), "a file ended before all its bytes came");
  }

  private void assertResumeRefused(String held, PtyMessage first, String why) throws Exception {
    bench.lines.clear();
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 4, "a.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaaa"), bytes(held));
    client.lose();
    bench.awaitLine("drop-lost uday acme-dock bytes=" + held.length());
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, held.length()), again.next());
    again.send(first);
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The drop's frames were out of order: " + why + "."),
        again.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.stages());
  }

  /** A drop lost between two files resumes at the next entry, nothing of it under way. */
  @Test
  void aDropLostBetweenFilesResumesAtTheNextEntry() throws Exception {
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 2, 6, "a.txt", "b.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaa"), "aaa"));
    client.lose();
    bench.awaitLine("drop-lost uday acme-dock bytes=3");
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(1, 0), again.next());
    again.send(sent(file("b.txt", "bbb"), "bbb"));
    again.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt", "b.txt")), again.answer());
  }

  @Test
  void aLostConnectionResumesFromTheBytesTheHostHoldsOnlyForItsPersonInItsWorkspace()
      throws Exception {
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 2, 10, "a.txt", "b.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaaa"), "aaaa"));
    client.send(
        file("b.txt", "bbbbbb"),
        new PtyMessage.DropBytes(false, "bbb".getBytes(StandardCharsets.UTF_8)));
    client.lose();
    bench.awaitLine("drop-lost uday acme-dock bytes=7");
    var unresumable = new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE);
    var stranger = bench.client("eve", "");
    stranger.resume(transfer);
    assertEquals(unresumable, stranger.next());
    var elsewhere = bench.client("uday", "", writes(() -> null), "acme-other");
    elsewhere.resume(transfer);
    assertEquals(unresumable, elsewhere.next());
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(1, 3), again.next());
    bench.awaitLogged(
        () ->
            bench.lines.stream()
                .anyMatch(
                    line ->
                        line.matches(
                            "drop-resumed uday acme-dock ask_ms=[0-9]+ claim_ms=[0-9]+"
                                + " park_wait_ms=[0-9]+ ready_ms=[0-9]+")),
        "the resume's times, split");
    again.send(
        file("b.txt", "bbbbbb"),
        new PtyMessage.DropBytes(false, "bbb".getBytes(StandardCharsets.UTF_8)),
        new PtyMessage.DropFileEnd(sha256("bbbbbb".getBytes(StandardCharsets.UTF_8))),
        new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt", "b.txt")), again.answer());
    assertEquals("bbbbbb", Files.readString(bench.workspace.resolve("b.txt")));
  }

  /**
   * A parked drop's expiry cuts it: its stage and its slot are gone, and a resume after it is
   * answered as not resumable. The expiry is run by the test, as the drops' later would once the
   * wait passed.
   */
  @Test
  void aDropNotResumedInTimeIsCutAndLeavesNothing() throws Exception {
    var later = new Later();
    bench.drops = bench.drops(WAIT, Drops.IDLE, System::nanoTime, later);
    var transfer = lost();
    bench.awaitLine("drop-lost uday acme-dock bytes=0");
    later.runNext(WAIT);
    assertExpired(transfer);
  }

  /**
   * An expiry that looks as soon as it is asked for, before the drop's reader went on to let a
   * resume in, still cuts the drop: it is parked from the moment its lost connection was found, so
   * no order of the two leaves it parked with no expiry to come.
   */
  @Test
  void anExpiryThatLooksBeforeTheParkingEndedStillCutsTheDrop() throws Exception {
    DropSlots.Later atOnce =
        (after, then) -> {
          if (after.equals(WAIT)) {
            then.run();
          }
          return CompletableFuture.completedFuture(null);
        };
    bench.drops = bench.drops(WAIT, Drops.IDLE, System::nanoTime, atOnce);
    assertExpired(lost());
  }

  /** A drop of uday's whose connection is lost with a file under way: its transfer. */
  private String lost() throws Exception {
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 4, "a.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaaa"));
    client.lose();
    return transfer;
  }

  /** The lost drop {@code transfer} was cut by its expiry, once, and left nothing. */
  private void assertExpired(String transfer) throws Exception {
    bench.awaitLine("drop-expired uday acme-dock bytes=0");
    assertEquals(
        List.of("drop-lost uday acme-dock bytes=0", "drop-expired uday acme-dock bytes=0"),
        List.copyOf(bench.lines));
    assertEquals(List.of(), bench.stages());
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE),
        again.next());
    assertEquals(0, bench.drops.underWay());
  }

  @Test
  void aCancelledDropLeavesNothingAndTheHostTakesEightAtOnceAndAPersonTwoParkedOnesAmongThem()
      throws Exception {
    var parked = bench.client("uday", "");
    parked.begin(into(bench.workspace, 1, 1, "f0"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, parked.next()).transfer();
    parked.lose();
    bench.awaitLine("drop-lost uday acme-dock bytes=0");
    assertEquals(1, bench.drops.underWay());
    var transfers = new HashSet<>(List.of(transfer));
    var clients = new ArrayList<Client>();
    for (var i = 1; i < DropSlots.UNDER_WAY; i++) {
      var client = bench.client(i < DropSlots.PER_PERSON ? "uday" : "p" + i, "");
      client.begin(into(bench.workspace, 1, 1, "f" + i));
      transfers.add(assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer());
      clients.add(client);
    }
    assertEquals(DropSlots.UNDER_WAY, bench.drops.underWay());
    assertEquals(DropSlots.UNDER_WAY, transfers.size(), "each drop's transfer is its own");
    var ninth = bench.client("eve", "");
    ninth.begin(into(bench.workspace, 1, 1, "f9"));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.BUSY,
            "The runner has 8 drops under way, the most it takes; try again in a moment."),
        ninth.next());
    clients.getLast().send(new PtyMessage.DropCancel());
    bench.awaitLine("drop-cancelled p7 acme-dock bytes=0");
    var third = bench.client("uday", "");
    third.begin(into(bench.workspace, 1, 1, "f10"));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.BUSY,
            "You have 2 drops under way, the most one person may; drop again once one has ended."),
        third.next());
    var resumed = bench.client("uday", "");
    resumed.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 0), resumed.next());
    clients.add(resumed);
    for (var client : clients.subList(0, clients.size() - 2)) {
      client.send(new PtyMessage.DropCancel());
    }
    resumed.send(new PtyMessage.DropCancel());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.names(bench.workspace));
    assertEquals(List.of(), bench.stages());
  }

  /**
   * A resume for a drop whose connection the host still serves, one that died without a word (a
   * roam, a sleep), takes it over: that connection is closed and the drop goes on from what the
   * host holds; a stranger's resume takes nothing over.
   */
  @Test
  void aResumeTakesOverADropItsOldConnectionStillServes() throws Exception {
    var ticks = new AtomicLong();
    bench.drops =
        bench.drops(Drops.RESUMABLE, () -> ticks.getAndAdd(Drops.PROGRESS_EVERY.toNanos()));
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 6, "a.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaabbb"), bytes("aaa"));
    assertEquals(new PtyMessage.DropProgress(0, 0), client.next());
    assertEquals(new PtyMessage.DropProgress(0, 3), client.next());
    var stranger = bench.client("eve", "");
    stranger.resume(transfer);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE),
        stranger.next());
    assertTrue(client.pipe.source().isOpen(), "a stranger's resume takes nothing over");
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 3), again.next());
    assertFalse(client.pipe.source().isOpen(), "the old connection was closed");
    assertTrue(bench.lines.contains("drop-lost uday acme-dock bytes=3"), bench.lines.toString());
    again.send(
        file("a.txt", "aaabbb"),
        bytes("bbb"),
        new PtyMessage.DropFileEnd(sha256("aaabbb".getBytes(StandardCharsets.UTF_8))),
        new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
    assertEquals("aaabbb", Files.readString(bench.workspace.resolve("a.txt")));
  }

  /**
   * A resume's line splits its time on the drops' clock: the person's permission asked, its claim,
   * the old connection's letting go waited on within the claim, and the whole until it was ready.
   * The clock moves on by the next step each time the resuming thread, the one unnamed thread that
   * reads it while the resume runs, has read it: its reads are the steps' signal. The old reader's
   * reads say it took each frame, so the resume finds them held.
   */
  @Test
  void aResumesLineTimesItsAskItsClaimAndItsTakeOverOnItsClock() throws Exception {
    var clock = new ReaderClock();
    var steps = new ConcurrentLinkedQueue<Duration>();
    bench.drops =
        bench.drops(
            Drops.RESUMABLE,
            Drops.IDLE,
            () -> {
              var at = clock.getAsLong();
              var step = Thread.currentThread().getName().isEmpty() ? steps.poll() : null;
              if (step != null) {
                clock.now.addAndGet(step.toNanos());
              }
              return at;
            },
            new Later());
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 6, "a.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    clock.awaitTaken("the reader to start");
    client.send(file("a.txt", "aaabbb"));
    clock.awaitTaken("the entry");
    client.send(bytes("aaa"));
    clock.awaitTaken("the bytes");
    steps.addAll(
        List.of(
            Duration.ofMillis(200),
            Duration.ofMillis(300),
            Duration.ofMillis(700),
            Duration.ofMillis(100)));
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 3), again.next());
    bench.awaitLogged(
        () -> bench.lines.stream().anyMatch(line -> line.startsWith("drop-resumed ")),
        "the resume's line");
    assertEquals(
        List.of(
            "drop-resumed uday acme-dock ask_ms=200 claim_ms=400 park_wait_ms=700 ready_ms=1300"),
        bench.lines.stream().filter(line -> line.startsWith("drop-resumed ")).toList());
    assertTrue(steps.isEmpty(), "the resume read the clock once per step");
    again.send(new PtyMessage.DropCancel());
    bench.awaitNoDrop();
  }

  /**
   * A resume that takes over a drop its old connection is landing waits for the landing and is
   * answered as it landed: the old connection's end lets in whoever waits to take it over.
   */
  @Test
  void aResumeWhileTheOldConnectionLandsTheDropIsAnsweredLanded() throws Exception {
    var gate = bench.dir.resolve("land-gate");
    var landing = bench.dir.resolve("landing");
    mkfifo(gate);
    mkfifo(landing);
    bench.edit.set(
        script ->
            script.equals(FileScripts.DROP_LAND)
                ? "echo > '" + landing + "'; read -r _ < '" + gate + "'\n" + script
                : script);
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 3, "a.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaa"), "aaa"));
    client.send(new PtyMessage.DropEnd());
    awaitFifo(landing, "the drop's landing to begin");
    var again = bench.client("uday", "");
    again.resume(transfer);
    await(client.closed, "the resume to close the old connection");
    Files.writeString(gate, "go\n");
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
    assertEquals("aaa", Files.readString(bench.workspace.resolve("a.txt")));
    bench.awaitNoDrop();
  }

  /**
   * A drop that moves no bytes for the idle bound, its client silent or its workspace taking
   * nothing, is ended in words saying so, and leaves nothing.
   */
  @Test
  void aDropThatMovesNoBytesForTheIdleBoundIsEndedAndLeavesNothing() throws Exception {
    bench.drops =
        bench.drops(
            Drops.RESUMABLE, Duration.ofMillis(300), System::nanoTime, DropSlots.Later.REAL);
    var idled =
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.FAILED,
            "The drop moved no bytes for 2 minutes, so Sail ended it and nothing was added; drop"
                + " again.");
    var silent = bench.client("uday", "");
    silent.begin(into(bench.workspace, 1, 4, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, silent.next());
    silent.send(file("a.txt", "aaaa"));
    assertEquals(idled, silent.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.stages());
    bench.assertRunsEnded();
    bench.edit.set(script -> script.replace(TAR, "exec sleep 600; " + TAR));
    var stalled = bench.client("uday", "");
    var size = 16L * PtyMessage.DROP_CHUNK;
    stalled.begin(into(bench.workspace, 1, size, "big"));
    assertInstanceOf(PtyMessage.DropReady.class, stalled.next());
    var writer =
        Thread.ofVirtual()
            .start(
                () -> {
                  try {
                    stalled.send(new PtyMessage.DropEntry("big", false, false, 0, size));
                    for (var i = 0; i < 16; i++) {
                      stalled.send(
                          new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
                    }
                  } catch (IOException cut) {
                    var unused = cut;
                  }
                });
    assertEquals(idled, stalled.answer());
    bench.awaitNoDrop();
    assertEquals(List.of(), bench.stages());
    bench.assertRunsEnded();
    stalled.pipe.source().close();
    writer.join();
  }

  @Test
  void aWorkspaceThatStopsTakingBytesHoldsTheReaderNotMemory() throws Exception {
    bench.edit.set(script -> script.replace(TAR, "sleep 20; " + TAR));
    var client = bench.client("uday", "");
    var size = 16L * PtyMessage.DROP_CHUNK;
    client.begin(into(bench.workspace, 1, size, "big"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    var writer =
        Thread.ofVirtual()
            .start(
                () -> {
                  try {
                    client.send(new PtyMessage.DropEntry("big", false, false, 0, size));
                    for (var i = 0; i < 16; i++) {
                      client.send(new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
                    }
                  } catch (IOException stopped) {
                    var unused = stopped;
                  }
                });
    awaitSeen(DropResumeTest::readerInPut, "the drop's reader to wait on its hand-off");
    assertTrue(
        writer.isAlive(),
        "the reader holds at most the hand-off's chunks, so the client's last ones wait on the socket");
    bench.processes.forEach(Process::destroyForcibly);
    bench.awaitNoDrop();
    client.pipe.source().close();
    writer.join();
  }

  /**
   * Whether a drop's reader waits in its hand-off to the workspace: a platform thread, as only
   * those are in {@link Thread#getAllStackTraces}.
   */
  private static boolean readerInPut() {
    return Thread.getAllStackTraces().entrySet().stream()
        .filter(thread -> thread.getKey().getName().equals("pty-drop-reader"))
        .flatMap(thread -> Stream.of(thread.getValue()))
        .anyMatch(
            frame ->
                frame.getClassName().equals(DropIntake.class.getName())
                    && frame.getMethodName().equals("put"));
  }

  /**
   * A drop that landed or was refused while its client had lost its connection is answered as it
   * ended on resuming, never as one that added nothing; a person's last answers are kept, an older
   * one forgotten.
   */
  @Test
  void aResumeAfterTheDropEndedIsAnsweredAsItEnded() throws Exception {
    var landing = bench.client("uday", "");
    landing.begin(into(bench.workspace, 1, 0, "a"));
    var landed = assertInstanceOf(PtyMessage.DropReady.class, landing.next()).transfer();
    landing.send(folder("a"), new PtyMessage.DropEnd());
    landing.lose();
    assertEquals(new PtyMessage.DropLanded(List.of("a")), landing.answer());
    var refusing = bench.client("uday", "");
    refusing.begin(into(bench.workspace, 1, 0, "b"));
    var refused = assertInstanceOf(PtyMessage.DropReady.class, refusing.next()).transfer();
    refusing.send(folder("c"));
    var refusal = assertInstanceOf(PtyMessage.FilesRefused.class, refusing.answer());
    var again = bench.client("uday", "");
    again.resume(landed);
    assertEquals(new PtyMessage.DropLanded(List.of("a")), again.next());
    var twice = bench.client("uday", "");
    twice.resume(refused);
    assertEquals(refusal, twice.next());
    var third = bench.client("uday", "");
    third.begin(into(bench.workspace, 1, 0, "d"));
    assertInstanceOf(PtyMessage.DropReady.class, third.next());
    third.send(folder("d"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("d")), third.answer());
    var forgotten = bench.client("uday", "");
    forgotten.resume(landed);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE),
        forgotten.next(),
        "a person's last " + DropSlots.PER_PERSON + " answers are kept");
    assertEquals(0, bench.drops.underWay());
  }

  /**
   * A drop that keeps moving is never cut, however long it runs: each frame starts its quiet anew,
   * so its idle watch finds it moved within the bound each time it looks.
   */
  @Test
  void aDropThatKeepsMovingIsNeverCut() throws Exception {
    var later = new Later();
    var idle = Duration.ofMillis(300);
    var clock = new ReaderClock();
    bench.drops = bench.drops(Drops.RESUMABLE, idle, clock, later);
    var client = bench.client("uday", "");
    var content = "abcdefgh";
    client.begin(into(bench.workspace, 1, content.length(), "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    clock.awaitTaken("the reader to start");
    client.send(file("a.txt", content));
    clock.awaitTaken("the entry");
    for (var at = 0; at < content.length(); at += 2) {
      clock.now.addAndGet(Duration.ofMillis(200).toNanos());
      client.send(bytes(content.substring(at, at + 2)));
      clock.awaitTaken("a chunk");
      later.runNext(idle);
    }
    client.send(end(content), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.answer());
  }

  /**
   * A resumed drop starts its quiet anew: an hour parked is not quiet held against it, so its idle
   * watch finds it within the bound and it lands. The hour passes once its writer into the
   * workspace is idle, so no write of the parked drop's moves it meanwhile.
   */
  @Test
  void aResumedDropStartsItsQuietAnew() throws Exception {
    var later = new Later();
    var idle = Duration.ofMillis(300);
    var clock = new ReaderClock();
    bench.drops = bench.drops(Drops.RESUMABLE, idle, clock, later);
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 3, "a.txt"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "abc"), bytes("ab"));
    client.lose();
    bench.awaitLine("drop-lost uday acme-dock bytes=2");
    clock.awaitIntakeIdle();
    clock.now.addAndGet(Duration.ofHours(1).toNanos());
    var again = bench.client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 2), again.next());
    later.runNext(idle);
    later.runNext(idle);
    assertTrue(again.channel.isOpen(), "its quiet started anew, so it was not cut as idle");
    again.send(file("a.txt", "abc"), bytes("c"), end("abc"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
  }

  /**
   * A workspace that stops reading once the drop's last frame came (a paused instance, a stalled
   * disk) does not hold the drop: its stream's end is taken under the idle watch, which cuts it in
   * plain words on its own connection, answers the resume waiting on it the same, and leaves no
   * slot, stage or run.
   */
  @Test
  void aWorkspaceThatStopsReadingAfterTheLastFrameIsCutAtTheIdleBound() throws Exception {
    var later = new Later();
    var idle = Duration.ofMillis(300);
    var clock = new ReaderClock();
    bench.drops = bench.drops(Drops.RESUMABLE, idle, clock, later);
    var size = 8L * PtyMessage.DROP_CHUNK;
    bench.edit.set(
        script ->
            script.replace(
                TAR,
                "head -c "
                    + (512 + 4L * PtyMessage.DROP_CHUNK)
                    + " > /dev/null; exec sleep 600; "
                    + TAR));
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, size, "big"));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(new PtyMessage.DropEntry("big", false, false, 0, size));
    for (var i = 0; i < 8; i++) {
      client.send(new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
    }
    client.send(new PtyMessage.DropFileEnd(sha256(new byte[(int) size])), new PtyMessage.DropEnd());
    awaitSeen(DropResumeTest::readerFinishing, "the drop's reader to wait on its stream's end");
    clock.awaitIntakeBlocked();
    var again = bench.client("uday", "");
    again.resume(transfer);
    await(client.closed, "the resume to wait on the drop");
    clock.now.addAndGet(idle.toNanos());
    later.runNext(idle);
    var idled =
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.FAILED,
            "The drop moved no bytes for 2 minutes, so Sail ended it and nothing was added; drop"
                + " again.");
    assertEquals(idled, client.answer());
    assertEquals(idled, again.next());
    assertEquals(0, bench.drops.underWay());
    assertEquals(List.of(), bench.stages());
    bench.assertRunsEnded();
  }

  /**
   * A workspace taking a drop's last bytes slowly, its stream's end sent, is not cut as idle while
   * they move into it: each write into the workspace starts the drop's quiet anew.
   */
  @Test
  void aWorkspaceTakingTheLastBytesSlowlyIsNotCutWhileTheyMove() throws Exception {
    var later = new Later();
    var idle = Duration.ofMillis(300);
    var clock = new ReaderClock();
    bench.drops = bench.drops(Drops.RESUMABLE, idle, clock, later);
    var paused = bench.dir.resolve("paused");
    var more = bench.dir.resolve("more");
    var rest = bench.dir.resolve("rest");
    for (var fifo : List.of(paused, more, rest)) {
      mkfifo(fifo);
    }
    var blocks = PtyMessage.DROP_CHUNK / 512;
    bench.edit.set(
        script ->
            script.replace(
                TAR,
                "{ dd bs=512 count="
                    + (1 + 4 * blocks)
                    + " iflag=fullblock status=none; printf x > '"
                    + paused
                    + "'; read -r _ < '"
                    + more
                    + "'; dd bs=512 count="
                    + 2 * blocks
                    + " iflag=fullblock status=none; read -r _ < '"
                    + rest
                    + "'; exec cat; } | "
                    + TAR));
    var size = 8L * PtyMessage.DROP_CHUNK;
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, size, "big"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropEntry("big", false, false, 0, size));
    for (var i = 0; i < 8; i++) {
      client.send(new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
    }
    client.send(new PtyMessage.DropFileEnd(sha256(new byte[(int) size])), new PtyMessage.DropEnd());
    awaitFifo(paused, "the workspace to stop taking the drop's bytes");
    awaitSeen(DropResumeTest::readerFinishing, "the drop's reader to wait on its stream's end");
    var moving = clock.now.addAndGet(Duration.ofMillis(200).toNanos());
    Files.writeString(more, "go\n");
    clock.awaitWrites(moving, 2);
    clock.now.addAndGet(Duration.ofMillis(200).toNanos());
    later.runNext(idle);
    Files.writeString(rest, "go\n");
    assertEquals(new PtyMessage.DropLanded(List.of("big")), client.answer());
  }

  /**
   * Once a drop ends only its answer is kept: no drop, and with it no inflate buffer or declared
   * names, is reachable from the host's drops or the work they left for later.
   */
  @Test
  void anEndedDropKeepsOnlyItsAnswer() throws Exception {
    var later = new Later();
    bench.drops = bench.drops(Drops.RESUMABLE, Drops.IDLE, System::nanoTime, later);
    var client = bench.client("uday", "");
    client.begin(into(bench.workspace, 1, 4, "a.txt"));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(
        file("a.txt", "aaaa"),
        new PtyMessage.DropBytes(true, deflated("aaaa".getBytes(StandardCharsets.UTF_8))));
    client.send(end("aaaa"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.answer());
    assertFalse(
        DropSlotsTest.Reach.of(bench.drops, later.due).reaches(Drop.class),
        "a landed drop is let go");
  }

  /** Whether a drop's reader waits for the workspace to take its stream's end. */
  private static boolean readerFinishing() {
    return readerIn(DropIntake.class, "finish");
  }

  /** Reads FIFO {@code fifo} to its end, as a script writes it: failing after 30 s naming it. */
  private static void awaitFifo(Path fifo, String what) throws Exception {
    var read = new CompletableFuture<byte[]>();
    Thread.ofVirtual()
        .start(
            () -> {
              try {
                read.complete(Files.readAllBytes(fifo));
              } catch (IOException failed) {
                read.completeExceptionally(failed);
              }
            });
    try {
      read.get(30, TimeUnit.SECONDS);
    } catch (TimeoutException late) {
      throw new AssertionError("waited 30 s for " + what);
    }
  }
}
