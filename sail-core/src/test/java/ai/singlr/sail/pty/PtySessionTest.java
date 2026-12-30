/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.baseline.GoldenFiles;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.Child;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.ValueLayout;
import java.nio.channels.Channels;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

class PtySessionTest {

  @TempDir Path dir;

  private static final class Collector implements PtySession.Client {
    final ConcurrentLinkedQueue<PtyMessage> messages = new ConcurrentLinkedQueue<>();
    final Set<Thread> deliveredOn = ConcurrentHashMap.newKeySet();
    final CountDownLatch ended = new CountDownLatch(1);
    volatile long sleepMillis;
    volatile CountDownLatch gate;

    @Override
    public void deliver(PtyMessage message) {
      deliveredOn.add(Thread.currentThread());
      var g = gate;
      if (g != null) {
        try {
          g.await();
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
        }
      }
      if (sleepMillis > 0) {
        try {
          Thread.sleep(sleepMillis);
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
        }
      }
      messages.add(message);
      synchronized (this) {
        notifyAll();
      }
      if (message instanceof PtyMessage.SessionEnded) {
        ended.countDown();
      }
    }

    /** The screen a client would show: a replay bracket replaces everything before it. */
    String outputText() {
      var out = new StringBuilder();
      for (var message : messages) {
        if (message instanceof PtyMessage.ReplayBegin) {
          out.setLength(0);
        } else if (message instanceof PtyMessage.Output(var seq, var bytes)) {
          out.append(new String(bytes, StandardCharsets.UTF_8));
        }
      }
      return out.toString();
    }

    boolean saw(Class<? extends PtyMessage> type) {
      return messages.stream().anyMatch(type::isInstance);
    }

    void awaitOutput(String marker) throws InterruptedException {
      await(
          () -> outputText().contains(marker),
          () -> "never saw '" + marker + "'; got: " + outputText());
    }

    void awaitFrame(Class<? extends PtyMessage> type) throws InterruptedException {
      await(() -> saw(type), () -> "never saw " + type.getSimpleName() + "; got: " + messages);
    }

    void awaitMessage(PtyMessage expected) throws InterruptedException {
      await(
          () -> messages.contains(expected), () -> "never saw " + expected + "; got: " + messages);
    }

    /** Blocks on this collector's monitor until {@code condition} holds; each delivery wakes it. */
    private synchronized void await(BooleanSupplier condition, Supplier<String> failure)
        throws InterruptedException {
      var deadline = System.nanoTime() + 10_000_000_000L;
      while (!condition.getAsBoolean()) {
        var remaining = deadline - System.nanoTime();
        if (remaining <= 0) {
          throw new AssertionError(failure.get());
        }
        TimeUnit.NANOSECONDS.timedWait(this, remaining);
      }
    }
  }

  private static PtySession.Origin origin(String name, String owner, String project) {
    return new PtySession.Origin(name, "inst-" + name, owner, project, "", List.of("sh"));
  }

  /** {@code sh -c script} under the shim, as the host spawns every session. */
  private List<String> sh(String script) {
    return PtyChildShimTest.shim(dir.resolve("t.exit"), "sh", "-c", script);
  }

  private PtySession session(String script) throws IOException {
    return PtySession.start(
        origin("t", "uday", "acme"),
        PtyEvents.NONE,
        sh(script),
        Map.of("TERM", "dumb"),
        Path.of("/tmp"),
        dir.resolve("t.ring"),
        64 * 1024,
        80,
        24);
  }

  /** A journal whose disk fills the moment {@code trigger} is appended (empty: at once). */
  private static final class FailingJournal implements Journal {
    private final String trigger;
    private volatile boolean closed;

    FailingJournal() {
      this("");
    }

    FailingJournal(String trigger) {
      this.trigger = trigger;
    }

    @Override
    public void append(byte[] buf, int len) throws IOException {
      if (new String(buf, 0, len, StandardCharsets.UTF_8).contains(trigger)) {
        throw new IOException("disk full");
      }
    }

    @Override
    public void markSafe() {}

    @Override
    public Tail tail(int maxBytes) {
      return new Tail(0, true, new byte[0]);
    }

    @Override
    public Tail window() {
      return tail(0);
    }

    @Override
    public java.util.Optional<byte[]> since(long fromOffset) {
      return java.util.Optional.empty();
    }

    @Override
    public long capacity() {
      return 64 * 1024;
    }

    @Override
    public long totalWritten() {
      return 0;
    }

    @Override
    public void close() {
      closed = true;
    }
  }

  private PtySession resumed(String script, boolean withShim) throws Exception {
    var files = SessionFiles.in(dir, "r");
    return resumed(files, RingJournal.open(files.ring(), 64 * 1024), script, withShim);
  }

  private PtySession resumed(SessionFiles files, Journal journal, String script, boolean withShim)
      throws Exception {
    return resumed(files, journal, script, withShim, PtyEvents.NONE);
  }

  private PtySession resumed(
      SessionFiles files, Journal journal, String script, boolean withShim, PtyEvents events)
      throws Exception {
    var exit = withShim ? files.exit() : dir.resolve("unkept.exit");
    var argv = PtyChildShimTest.shim(exit, "sh", "-c", script);
    var origin = origin("r", "uday", "");
    var pty = Pty.open(80, 24);
    var child = pty.spawn(argv, Map.of("TERM", "dumb"), dir);
    var meta =
        new SessionMeta(
            origin,
            dir.toString(),
            80,
            24,
            "uday",
            3,
            child.pid(),
            System.currentTimeMillis(),
            "t",
            true);
    return PtySession.resume(meta, events, pty, journal, files, SdNotify.NONE);
  }

  /** Reports the session's ending, which a child that exits before any attach publishes first. */
  private static final class Ending implements PtyEvents {
    private final CountDownLatch ended = new CountDownLatch(1);

    boolean await() throws InterruptedException {
      return ended.await(30, TimeUnit.SECONDS);
    }

    @Override
    public void sessionStarted(PtySession.Origin origin) {}

    @Override
    public void sessionAttached(PtySession.Origin origin, String fde) {}

    @Override
    public void sessionEnded(PtySession.Origin origin, String reason) {
      ended.countDown();
    }
  }

  /**
   * What a listing says of an ended session is what happened, once and in the past tense: a
   * program's exit with its status, a status lost across a restart, a terminal host that could no
   * longer read it, or any other reason as a sentence. (A host that stops for good lists nothing:
   * it ends and forgets every session.)
   */
  @Test
  void anEndIsRecordedAsWhatHappened() {
    assertEquals("Its program exited with status 0.", PtySession.recordOf("exited(0)"));
    assertEquals("Its program exited with status 137.", PtySession.recordOf("exited(137)"));
    assertEquals(
        "Its program exited while the terminal host restarted, and its status was lost.",
        PtySession.recordOf(PtySession.STATUS_LOST));
    assertEquals(
        "The terminal host could no longer read it: Input/output error.",
        PtySession.recordOf("io-error: Input/output error"));
    assertEquals("Yielded to dispatch 2.", PtySession.recordOf("yielded to dispatch 2"));
  }

  @Test
  void aResumedSessionNeverAdoptsAProcessThatBeganAfterItWasCreated() throws Exception {
    var files = SessionFiles.in(dir, "r");
    var journal = RingJournal.open(files.ring(), 64 * 1024);
    var pty = Pty.open(80, 24);
    var child =
        pty.spawn(
            PtyChildShimTest.shim(dir.resolve("unkept.exit"), "sh", "-c", "exit 0"),
            Map.of("TERM", "dumb"),
            dir);
    assertTrue(child.waitFor(10, TimeUnit.SECONDS), "the first child exits");
    var stranger =
        new ProcessBuilder("sleep", "60")
            .redirectInput(Child.NO_INPUT)
            .redirectOutput(ProcessBuilder.Redirect.DISCARD)
            .redirectError(ProcessBuilder.Redirect.DISCARD)
            .start();
    try {
      var createdLongBeforeTheStranger = System.currentTimeMillis() - 60_000;
      var meta =
          new SessionMeta(
              origin("r", "uday", ""),
              dir.toString(),
              80,
              24,
              "uday",
              3,
              stranger.pid(),
              createdLongBeforeTheStranger,
              "t",
              true);
      var ending = new Ending();
      var session = PtySession.resume(meta, ending, pty, journal, files, SdNotify.NONE);
      try {
        assertTrue(ending.await(), "the session ends on its own");
        assertEquals(PtySession.STATUS_LOST, session.endedReason());
      } finally {
        session.close();
      }
      assertTrue(stranger.isAlive(), "the recycled pid's owner is neither waited on nor killed");
    } finally {
      stranger.destroyForcibly();
    }
  }

  /** A ring at {@code files} holding exactly {@code history}, with no safe boundary recorded. */
  private static RingJournal ringWith(SessionFiles files, long capacity, String... history)
      throws IOException {
    try (var seed = RingJournal.open(files.ring(), capacity)) {
      for (var piece : history) {
        var bytes = piece.getBytes(StandardCharsets.UTF_8);
        seed.append(bytes, bytes.length);
      }
    }
    return RingJournal.open(files.ring(), capacity);
  }

  @Test
  void aResumedSessionRebuildsItsParserFromTheRingsSafeBoundary() throws Exception {
    var files = SessionFiles.in(dir, "osc");
    try (var seed = RingJournal.open(files.ring(), 64 * 1024)) {
      var line = "line\n".getBytes(StandardCharsets.UTF_8);
      seed.append(line, line.length);
      seed.markSafe();
      var unfinishedOsc = "\u001b]0;".getBytes(StandardCharsets.UTF_8);
      seed.append(unfinishedOsc, unfinishedOsc.length);
    }
    var journal = RingJournal.open(files.ring(), 64 * 1024);
    var session = resumed(files, journal, "read a; echo title; echo more; read b", false);
    try {
      var client = new Collector();
      var id = session.attach(client, true, "uday");
      session.input(id, 1, "go\n".getBytes(StandardCharsets.UTF_8));
      client.awaitOutput("more");
      var recent = journal.tail(8);
      assertFalse(
          recent.safe(),
          "text after an unterminated OSC is still inside it; a newline there is no safe boundary: "
              + recent);
    } finally {
      session.close();
    }
  }

  @Test
  void aResumedSessionWhoseChildNeverSpokeStillRecordsSafeBoundaries() throws Exception {
    var files = SessionFiles.in(dir, "quiet");
    var journal = ringWith(files, 64);
    var session = resumed(files, journal, "echo hello; read a; echo world; read b", false);
    try {
      var client = new Collector();
      var id = session.attach(client, true, "uday");
      client.awaitOutput("hello");
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      client.awaitOutput("world");
      var recent = journal.tail(12);
      assertTrue(
          recent.safe(), "an empty ring is exact history: the parser starts in ground state");
      assertEquals(7, recent.startOffset(), "the line end after 'hello' is a recorded checkpoint");
    } finally {
      session.close();
    }
  }

  @Test
  void aResumedSessionWithEvictedUnmarkedHistoryStopsClaimingSafeBoundaries() throws Exception {
    var files = SessionFiles.in(dir, "evicted");
    var journal = ringWith(files, 64, "x".repeat(100));
    var session = resumed(files, journal, "echo y; read a", false);
    try {
      var client = new Collector();
      session.attach(client, true, "uday");
      client.awaitOutput("y");
      assertFalse(
          journal.tail(64).safe(),
          "with the stream's start gone and no checkpoint, the parser state is unknowable");
    } finally {
      session.close();
    }
  }

  @Test
  void aResizeRacingAKeyboardTransferNeverPersistsAStaleSnapshot() throws Exception {
    var files = SessionFiles.in(dir, "race");
    var session =
        PtySession.start(
            origin("race", "uday", "acme"),
            PtyEvents.NONE,
            sh("read a"),
            Map.of("TERM", "dumb"),
            dir,
            files,
            64 * 1024,
            80,
            24,
            "t",
            SdNotify.NONE);
    try {
      var alpha = session.attach(new Collector(), true, "uday");
      var bravo = session.attach(new Collector(), false, "mady");
      for (var round = 0; round < 200; round++) {
        var holder = session.writerId();
        var taker = holder == alpha ? bravo : alpha;
        var takerFde = taker == alpha ? "uday" : "mady";
        var cols = 80 + round % 40;
        var resizing =
            Thread.ofPlatform()
                .start(
                    () -> {
                      try {
                        var unused = session.resize(holder, cols, 24);
                      } catch (IOException e) {
                        throw new AssertionError(e);
                      }
                    });
        var taking = Thread.ofPlatform().start(() -> session.takeWrite(taker, takerFde));
        resizing.join();
        taking.join();
        assertEquals(
            session.meta(),
            SessionMeta.read(files.meta()),
            "round " + round + ": the sidecar must be the newest snapshot, never an older one");
      }
    } finally {
      session.close();
    }
  }

  @Test
  void whatAChildSaysAsItIsEndedReachesItsClientBeforeTheEnding() throws Exception {
    var session = session("trap 'echo farewell; exit 0' HUP; echo ready; while :; do read x; done");
    var client = new Collector();
    session.attach(client, true, "uday");
    client.awaitOutput("ready");

    session.close();

    assertTrue(client.outputText().contains("farewell"), client.outputText());
    assertEquals("exited(0)", session.endedReason());
  }

  /** What a closing terminal does first: a hangup, which an interactive shell ends on at once. */
  @Test
  void endingASessionHangsItUpSoAnInteractiveShellEndsAtOnceWithItsHistoryWritten()
      throws Exception {
    var history = dir.resolve("history");
    var session = session("exec bash --norc --noprofile -i");
    var client = new Collector();
    var id = session.attach(client, true, "uday");
    session.input(
        id,
        1,
        ("HISTFILE=" + history + "; echo \"@$((6*7))@\"\n").getBytes(StandardCharsets.UTF_8));
    client.awaitOutput("@42@");

    session.close();

    assertEquals("exited(129)", session.endedReason(), "the hangup ended it, not a kill");
    assertTrue(Files.readString(history).contains("echo"), "bash wrote its history");
  }

  /**
   * A child that rides out the hangup is asked to terminate once the grace has passed: a second,
   * well before the kill that follows {@code SIGTERM} by five.
   */
  @Test
  void aChildThatIgnoresTheHangupIsSentTerminateAfterTheGrace() throws Exception {
    var session =
        session(
            "trap '' HUP; trap 'echo terminated; exit 0' TERM; echo ready; while :; do read x;"
                + " done");
    var client = new Collector();
    session.attach(client, true, "uday");
    client.awaitOutput("ready");

    var closing = System.nanoTime();
    session.close();
    var closed = Duration.ofNanos(System.nanoTime() - closing);

    assertTrue(client.outputText().contains("terminated"), client.outputText());
    assertEquals("exited(0)", session.endedReason());
    assertTrue(closed.compareTo(Duration.ofSeconds(3)) < 0, "terminated after a second: " + closed);
  }

  /** A session started beside {@code t.ring} that reports its ending to {@code ending}. */
  private PtySession session(String script, PtyEvents ending, long journalCapacity)
      throws IOException {
    return PtySession.start(
        origin("t", "uday", "acme"),
        ending,
        sh(script),
        Map.of("TERM", "dumb"),
        Path.of("/tmp"),
        dir.resolve("t.ring"),
        journalCapacity,
        80,
        24);
  }

  @Test
  void aChildsExitEndsItsSessionWithItsStatusWhichTheShimRecords() throws Exception {
    var ending = new Ending();
    try (var session = session("exit 7", ending, 64 * 1024)) {
      assertTrue(ending.await(), "the child's exit ends the session");
      assertEquals("exited(7)", session.endedReason());
      assertEquals("7", Files.readString(dir.resolve("t.exit")));
    }
  }

  @Test
  void aSessionWhoseShellIsGoneWhileASilentJobHoldsItsTerminalEndsOnItsOwnAtOnce()
      throws Exception {
    var ending = new Ending();
    var session = session("trap '' HUP; sleep 60 & echo job:$!:started", ending, 64 * 1024);
    var client = new Collector();
    session.attach(client, true, "uday");
    client.awaitOutput(":started");
    var job = Long.parseLong(client.outputText().replaceAll("(?s).*job:(\\d+):started.*", "$1"));
    try {
      assertTrue(
          assertTimeoutPreemptively(
              Duration.ofSeconds(3), ending::await, "within a poll interval of the shell's exit"));
      assertEquals("exited(0)", session.endedReason());
      assertTrue(ProcessHandle.of(job).map(ProcessHandle::isAlive).orElse(false), "job holds on");
    } finally {
      session.close();
      ProcessHandle.of(job).ifPresent(ProcessHandle::destroyForcibly);
    }
  }

  @Test
  void anAdoptedSessionWhoseShellIsGoneWhileASilentJobHoldsItsTerminalEndsOnItsOwn()
      throws Exception {
    var files = SessionFiles.in(dir, "r");
    var original = Pty.open(80, 24);
    var shell =
        original.spawn(
            PtyChildShimTest.shim(
                files.exit(), "sh", "-c", "trap '' HUP; sleep 60 & echo job:$!:started; read a"),
            Map.of("TERM", "dumb"),
            dir);
    original.release();
    var meta =
        new SessionMeta(
            origin("r", "uday", ""),
            dir.toString(),
            80,
            24,
            "uday",
            3,
            shell.pid(),
            System.currentTimeMillis(),
            "t",
            true);
    var ending = new Ending();
    var session =
        PtySession.resume(
            meta,
            ending,
            Pty.adopt(original.fd()),
            RingJournal.open(files.ring(), 64 * 1024),
            files,
            SdNotify.NONE);
    var client = new Collector();
    var id = session.attach(client, true, "uday");
    client.awaitOutput(":started");
    var job = Long.parseLong(client.outputText().replaceAll("(?s).*job:(\\d+):started.*", "$1"));
    try {
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      assertTrue(
          assertTimeoutPreemptively(
              Duration.ofSeconds(3), ending::await, "within a poll interval of the shell's exit"));
      assertEquals("exited(0)", session.endedReason());
    } finally {
      session.close();
      ProcessHandle.of(job).ifPresent(ProcessHandle::destroyForcibly);
    }
  }

  /**
   * The session is its shell: once it exits, the session ends after {@link Pty#DRAIN_GRACE_MILLIS}
   * of quiet, keeping what was in the terminal, while a job the shell left running is not waited
   * for. The job speaks only once the test has seen the ending (it waits for a file the test makes
   * then), and gives up on its own after a minute, so nothing outlives a failed assertion.
   */
  @Test
  void aJobTheShellLeftKeepsWhatItSaidBeforeTheExitAndNothingAfter() throws Exception {
    var go = dir.resolve("go");
    var jobPid = dir.resolve("job.pid");
    var ending = new Ending();
    var capacity = 64 * 1024;
    var session =
        session(
            "trap '' HUP; (i=0; while [ ! -e "
                + go
                + " ] && [ $i -lt 600 ]; do sleep 0.1; i=$((i+1)); done; echo tick) &"
                + " echo $! > "
                + jobPid
                + "; echo before-the-exit; exit 4",
            ending,
            capacity);
    try {
      assertTrue(ending.await(), "the shell's exit ends the session");
      assertEquals("exited(4)", session.endedReason());
      var job = ProcessHandle.of(Long.parseLong(Files.readString(jobPid).strip()));
      assertTrue(job.map(ProcessHandle::isAlive).orElse(false), "the job outlived its session");
      Files.createFile(go);
      job.get().onExit().get(30, TimeUnit.SECONDS);
    } finally {
      session.close();
      if (Files.exists(jobPid)) {
        ProcessHandle.of(Long.parseLong(Files.readString(jobPid).strip()))
            .ifPresent(ProcessHandle::destroyForcibly);
      }
    }
    try (var ring = RingJournal.open(dir.resolve("t.ring"), capacity)) {
      assertEquals(
          "before-the-exit\r\n", new String(ring.tail(capacity).bytes(), StandardCharsets.UTF_8));
    }
  }

  @Test
  void everyByteOfABurstReachesTheRingBeforeTheSessionEnds() throws Exception {
    var ending = new Ending();
    var burst = "x".repeat(400_000) + "END";
    var capacity = 1024 * 1024;
    try (var session =
        session("head -c 400000 /dev/zero | tr '\\0' x; printf END", ending, capacity)) {
      assertTrue(ending.await(), "the child's exit ends the session");
      assertEquals(burst.length(), session.journaledBytes(), "journaled before the ending");
    }
    try (var ring = RingJournal.open(dir.resolve("t.ring"), capacity)) {
      assertEquals(burst, new String(ring.tail(capacity).bytes(), StandardCharsets.UTF_8));
    }
  }

  @Test
  void aResumedSessionReadsTheExitStatusFromTheShimsFileOnEof() throws Exception {
    var session = resumed("read a; echo got:$a; exit 7", true);
    try {
      var client = new Collector();
      var id = session.attach(client, true, "uday");
      assertEquals(
          id, session.writerId(), "the restored holder's FDE reclaims the keyboard on reconnect");
      assertTrue(session.everAttached(), "attachment history is restored from the sidecar");
      session.input(id, 1, "hello\n".getBytes(StandardCharsets.UTF_8));
      client.awaitOutput("got:hello");
      assertTrue(client.ended.await(30, TimeUnit.SECONDS));
      assertEquals("exited(7)", session.endedReason());
    } finally {
      session.close();
    }
  }

  /**
   * A resumed session with no exit file ends as lost, never as a silent 0: an attach while its ring
   * is held hears that end after the replay, and one after it is closed is refused with it.
   */
  @Test
  void aResumedSessionWithoutAnExitFileEndsLoudlyNeverAsASilentZero() throws Exception {
    var files = SessionFiles.in(dir, "r");
    var ending = new Ending();
    var session =
        resumed(files, RingJournal.open(files.ring(), 64 * 1024), "exit 0", false, ending);
    try {
      assertTrue(ending.await(), "the session ends on its own");
      assertEquals(PtySession.STATUS_LOST, session.endedReason());
      var late = new Collector();
      session.attach(late, true, "uday");
      assertTrue(late.ended.await(10, TimeUnit.SECONDS), "the replay reached its end");
      assertEquals(
          List.of("Resized", "ReplayBegin", "ReplayEnd", "SessionEnded"),
          late.messages.stream()
              .map(message -> message.getClass().getSimpleName())
              .filter(kind -> !kind.equals("Output"))
              .toList());
      assertEquals(
          new PtyMessage.SessionEnded(PtySession.STATUS_LOST),
          List.copyOf(late.messages).getLast());
    } finally {
      session.close();
    }
    var refused =
        assertThrows(IOException.class, () -> session.attach(new Collector(), false, "uday"));
    assertTrue(
        refused.getMessage().contains("has ended: " + PtySession.STATUS_LOST),
        refused.getMessage());
  }

  @Test
  void aDifferentFdeDoesNotInheritARestoredKeyboardAndNewIdsNeverCollideWithIt() throws Exception {
    var session = resumed("read a", false);
    try {
      var observer = new Collector();
      var id = session.attach(observer, true, "mady");
      assertTrue(id > 3, "subscriber ids start above the restored writer id: " + id);
      assertEquals("uday", session.writerFde(), "the ghost holder keeps the keyboard");
      observer.awaitFrame(PtyMessage.WriterChanged.class);
    } finally {
      session.close();
    }
  }

  /**
   * Round 4 m1: after a handoff the keyboard's holder has no connection and no client name; the
   * same person's automatic reconnect, from any client of theirs, takes it back, and another
   * person's watches.
   */
  @Test
  void afterAHandoffThePersonsAutomaticReconnectTakesTheirKeyboardBackAndAnotherWatches()
      throws Exception {
    var session = resumed("read a", false);
    try {
      var other = new Collector();
      session.attach(other, true, "mady", "mady-mac", false);
      other.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals("uday", session.writerFde(), "another person watches");
      assertEquals(new PtyMessage.WriterChanged("uday", false), lastWriter(other));

      var back = new Collector();
      var backId = session.attach(back, true, "uday", "another-mac", false);
      back.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(backId, session.writerId(), "the person's reconnect takes their keyboard back");
      assertEquals(new PtyMessage.WriterChanged("uday", true), lastWriter(back));
    } finally {
      session.close();
    }
  }

  /**
   * Round 2 R2-1: when the keyboard's holder leaves, every client still attached hears that no one
   * holds it; the session's opener, attached to write, takes it by typing, and another person
   * attached to write does not.
   */
  @Test
  void whenTheHolderLeavesEveryoneHearsTheKeyboardIsFreeAndTheOpenerTypingTakesIt()
      throws Exception {
    try (var session = session("read a; echo got:$a; read b")) {
      var holder = new Collector();
      var holderId = session.attach(holder, true, "uday", "mac-b", true);
      var watcher = new Collector();
      var watcherId = session.attach(watcher, true, "uday", "mac-a", false);
      var admin = new Collector();
      var adminId = session.attach(admin, true, "mady", "admin-mac", false);
      admin.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(holderId, session.writerId());

      session.detach(holderId);
      watcher.awaitMessage(new PtyMessage.WriterChanged("", false));
      admin.awaitMessage(new PtyMessage.WriterChanged("", false));
      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(adminId, 1, "x\n".getBytes(StandardCharsets.UTF_8)),
          "another person's typing never takes it");
      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          session.input(watcherId, 2, "hi\n".getBytes(StandardCharsets.UTF_8)),
          "the opener's typing takes the free keyboard");
      watcher.awaitOutput("got:hi");
      assertEquals(watcherId, session.writerId());
      watcher.awaitMessage(new PtyMessage.WriterChanged("uday", true));
    }
  }

  /**
   * Item 3: without an explicit take, only the session's opener takes a free keyboard; an admin
   * restoring a tab watches until they take it, and taking it now takes it.
   */
  @Test
  void aFreeKeyboardGoesWithoutATakeOnlyToTheOpener() throws Exception {
    try (var session = session("read a")) {
      var admin = new Collector();
      session.attach(admin, true, "mady", "admin-mac", false);
      admin.awaitFrame(PtyMessage.WriterChanged.class);
      assertTrue(session.writerId() < 0, "an admin's restore watches a free keyboard");
      assertEquals(new PtyMessage.WriterChanged("", false), lastWriter(admin));

      var opener = new Collector();
      var openerId = session.attach(opener, true, "uday", "mac-a", false);
      opener.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(openerId, session.writerId(), "the opener's restore takes it");

      var asked = new Collector();
      var askedId = session.attach(asked, true, "mady", "admin-mac", true);
      asked.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(
          openerId, session.writerId(), "an admin asking now still never takes the opener's");
      session.detach(openerId);
      var again = new Collector();
      var againId = session.attach(again, true, "mady", "admin-mac-2", true);
      again.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(againId, session.writerId(), "an admin asking now takes a free keyboard");
      session.detach(askedId);
    }
  }

  @Test
  void aHandoffStopsReadingWithoutHangingTheChildUpAndTheSidecarSaysWhatItWas() throws Exception {
    var files = SessionFiles.in(dir, "h");
    var session =
        PtySession.start(
            origin("h", "uday", "acme"),
            PtyEvents.NONE,
            sh("echo ready; read a; echo got:$a"),
            Map.of("TERM", "dumb"),
            dir,
            files,
            64 * 1024,
            80,
            24,
            "0.42.0",
            SdNotify.NONE);
    var client = new Collector();
    var id = session.attach(client, true, "uday");
    client.awaitOutput("ready");
    session.resize(id, 100, 30);

    var meta = SessionMeta.read(files.meta());
    assertEquals(100, meta.cols());
    assertEquals(30, meta.rows());
    assertEquals("uday", meta.writerFde());
    assertEquals(id, meta.writerId());
    assertEquals("0.42.0", meta.hostVersion());
    assertEquals(dir.toString(), meta.cwd());
    assertTrue(meta.everAttached());
    assertTrue(ProcessHandle.of(meta.childPid()).map(ProcessHandle::isAlive).orElse(false));

    var fd = session.handoff();
    assertTrue(fd >= 0);
    assertTrue(session.live(), "a handoff is not an ending");
    assertTrue(ProcessHandle.of(meta.childPid()).map(ProcessHandle::isAlive).orElse(false));

    try (var adopted = Pty.adopt(fd)) {
      adopted.write("bye\n".getBytes(StandardCharsets.UTF_8));
      var buf = new byte[256];
      var seen = new StringBuilder();
      for (var n = adopted.read(buf); n > 0 && !seen.toString().contains("got:bye"); ) {
        seen.append(new String(buf, 0, n, StandardCharsets.UTF_8));
        n = adopted.read(buf);
      }
      assertTrue(seen.toString().contains("got:bye"), "the child converses with the adoptee");
    }
  }

  /**
   * A host that adopts every orphan and reaps none ({@code PR_SET_CHILD_SUBREAPER}, and nothing
   * waits on what it adopts), ending ten sessions in turn by a journal failure, each with a command
   * that shrugs off SIGHUP and SIGTERM: says how many of those commands were still in the process
   * table, alive or a zombie, when their ending was published. Only the shim can reap its command
   * here, so the count is zero only when the command dies before the shim does.
   */
  static final class NeverReapingHost {
    private static final int PR_SET_CHILD_SUBREAPER = 36;

    public static void main(String[] args) throws Throwable {
      var prctl =
          Native.downcall(
              "prctl",
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT, ValueLayout.JAVA_INT, ValueLayout.JAVA_LONG),
              Linker.Option.firstVariadicArg(1));
      if ((int) prctl.invokeExact(PR_SET_CHILD_SUBREAPER, 1L) != 0) {
        throw new IllegalStateException("prctl(PR_SET_CHILD_SUBREAPER) failed");
      }
      var dir = Path.of(args[0]);
      var present = 0;
      for (var i = 0; i < 10; i++) {
        var session =
            PtySession.start(
                origin("stubborn-" + i, "uday", "acme"),
                PtyEvents.NONE,
                PtyChildShimTest.shim(
                    dir.resolve(i + ".exit"),
                    "sh",
                    "-c",
                    "trap '' HUP TERM; read go; echo \"pid=$$;\"; read x; echo boom;"
                        + " while :; do sleep 1; done"),
                Map.of("TERM", "dumb"),
                dir,
                new FailingJournal("boom"),
                SessionFiles.in(dir, "t" + i),
                80,
                24,
                4096);
        try {
          var client = new Collector();
          var id = session.attach(client, true, "uday");
          session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
          client.awaitOutput(";");
          var pid = Long.parseLong(client.outputText().replaceAll("(?s).*pid=(\\d+);.*", "$1"));
          session.input(id, 2, "\n".getBytes(StandardCharsets.UTF_8));
          if (!client.ended.await(30, TimeUnit.SECONDS)) {
            throw new IllegalStateException("the failure did not end session " + i);
          }
          if (ProcessHandle.of(pid).map(ProcessHandle::isAlive).orElse(false)) {
            present++;
          }
        } finally {
          session.close();
        }
      }
      System.out.println("commands in the process table at their ending: " + present);
    }
  }

  /** {@code PR_SET_CHILD_SUBREAPER} is Linux's; no one else makes a host adopt its orphans. */
  @Test
  @EnabledOnOs(OS.LINUX)
  void aKilledCommandIsGoneBeforeItsEndingEvenWhereNoOneReapsOrphans() throws Exception {
    assertEquals(
        "commands in the process table at their ending: 0\n",
        PtyTest.said(NeverReapingHost.class, dir),
        "ten forced endings in a host that reaps no orphan");
  }

  @Test
  void aSpawnThatThrowsReleasesTheSessionsJournalAndTerminal() throws Exception {
    var journal = new FailingJournal();

    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                PtySession.start(
                    origin("bad-env", "uday", "acme"),
                    PtyEvents.NONE,
                    sh("exit 0"),
                    Map.of("NOT=A=NAME", "x"),
                    Path.of("/tmp"),
                    journal,
                    SessionFiles.in(dir, "t"),
                    80,
                    24,
                    4096));

    assertTrue(refused.getMessage().contains("NOT=A=NAME"), refused.getMessage());
    assertTrue(journal.closed, "the journal is closed with the terminal it was opened beside");
  }

  @Test
  void anIoErrorEndingReapsAChildThatIgnoresTermination() throws Exception {
    var session =
        PtySession.start(
            origin("stubborn", "uday", "acme"),
            PtyEvents.NONE,
            sh(
                "trap '' HUP TERM; read go; echo \"pid=$$;\"; read x; echo boom;"
                    + " while :; do sleep 1; done"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            new FailingJournal("boom"),
            SessionFiles.in(dir, "t"),
            80,
            24,
            4096);
    try {
      var client = new Collector();
      var id = session.attach(client, true, "uday");
      // The journal fake replays nothing, so the child speaks only once this subscriber listens.
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      client.awaitOutput(";");
      var pid = Long.parseLong(client.outputText().replaceAll("(?s).*pid=(\\d+);.*", "$1"));
      session.input(id, 2, "\n".getBytes(StandardCharsets.UTF_8));
      assertTrue(client.ended.await(10, TimeUnit.SECONDS), "the failure ends the session");

      assertFalse(
          ProcessHandle.of(pid).map(ProcessHandle::isAlive).orElse(false),
          "a child that shrugs off SIGHUP and SIGTERM is dead before the ending is published");
    } finally {
      session.close();
    }
  }

  @Test
  void anInjectedJournalFailureEndsTheSessionInsteadOfWedging() throws Exception {
    var session =
        PtySession.start(
            origin("wedge", "uday", "acme"),
            PtyEvents.NONE,
            sh("read x; echo boom"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            new FailingJournal(),
            SessionFiles.in(dir, "t"),
            80,
            24,
            4096);
    try {
      var client = new Collector();
      var id = session.attach(client, true, "uday");
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));

      assertTrue(
          client.ended.await(10, TimeUnit.SECONDS),
          "a journal that throws must end the session loudly, never wedge it");
      assertFalse(session.live(), "the failed session is no longer live");
      assertTrue(
          client.messages.stream()
              .anyMatch(
                  m ->
                      m instanceof PtyMessage.SessionEnded(var reason)
                          && reason.contains("io-error")),
          "every subscriber hears an io-error ending: " + client.messages);
    } finally {
      assertTimeoutPreemptively(
          java.time.Duration.ofSeconds(10),
          session::close,
          "close must not hang after a journal failure ended the session");
    }
  }

  @Test
  void endDeliversTheNoticeAndTheReasonEvenToASubscriberStillDraining() throws Exception {
    var endings = new java.util.concurrent.ConcurrentLinkedQueue<String>();
    var recorder =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {
            endings.add(reason);
          }
        };
    var session =
        PtySession.start(
            origin("yielded", "uday", "acme"),
            recorder,
            sh("echo up; read a"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("yielded.ring"),
            64 * 1024,
            80,
            24);
    var client = new Collector();
    var gate = new CountDownLatch(1);
    client.gate = gate;
    session.attach(client, true, "uday");
    Thread.sleep(200);

    session.end("yielded to dispatch 2");
    gate.countDown();

    assertTrue(client.ended.await(10, TimeUnit.SECONDS), "the ending must arrive");
    assertTrue(
        client.outputText().contains("[sail: session ended \u2014 yielded to dispatch 2]"),
        "the notice line reaches a subscriber that was still draining: " + client.messages);
    assertTrue(
        client.messages.stream()
            .anyMatch(
                m ->
                    m instanceof PtyMessage.SessionEnded(var reason)
                        && reason.equals("yielded to dispatch 2")),
        "the ending carries the displacing reason: " + client.messages);
    assertFalse(session.live());
    assertEquals(List.of("yielded to dispatch 2"), List.copyOf(endings));
    assertEquals("yielded to dispatch 2", session.endedReason());
  }

  @Test
  void ownershipEventsAndWriterPrincipalAreObservable() throws Exception {
    var events = new java.util.concurrent.ConcurrentLinkedQueue<String>();
    var recorder =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {
            events.add(
                "started:"
                    + origin.name()
                    + ":"
                    + origin.project()
                    + ":"
                    + origin.ownerFde()
                    + ":"
                    + origin.room()
                    + ":"
                    + String.join(" ", origin.command()));
          }

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {
            events.add("attached:" + origin.name() + ":" + fde + ":" + origin.room());
          }

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {
            events.add("ended:" + origin.name() + ":" + reason + ":" + origin.room());
          }
        };
    var session =
        PtySession.start(
            new PtySession.Origin(
                "owned", "inst-owned", "mady", "acme", "lounge", List.of("claude")),
            recorder,
            sh("read a"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("owned.ring"),
            64 * 1024,
            80,
            24);
    try {
      assertEquals("mady", session.ownerFde());
      assertEquals("acme", session.project());
      assertEquals("lounge", session.origin().room());
      assertTrue(session.origin().roomBound());
      assertTrue(
          events.contains("started:owned:acme:mady:lounge:claude"),
          "the start fact names the room and the command: " + events);

      var writer = new Collector();
      session.attach(writer, true, "mady");
      assertEquals("mady", session.writerFde(), "the token records its principal");
      assertTrue(events.contains("attached:owned:mady:lounge"), events.toString());
    } finally {
      session.close();
    }
    var deadline = System.nanoTime() + 5_000_000_000L;
    while (events.stream().noneMatch(e -> e.startsWith("ended:owned:"))
        && System.nanoTime() < deadline) {
      Thread.onSpinWait();
    }
    assertTrue(
        events.stream().anyMatch(e -> e.startsWith("ended:owned:") && e.endsWith(":lounge")),
        "the ending is a recorded fact that still names the room: " + events);
  }

  @Test
  void theWriterConversesAndOutputCarriesItsInputSequence() throws Exception {
    try (var session = session("read a; echo got:$a; read b")) {
      var writer = new Collector();
      var id = session.attach(writer, true, "uday");

      session.input(id, 7, "hello\n".getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("got:hello");

      var seqs =
          writer.messages.stream()
              .filter(m -> m instanceof PtyMessage.Output(var s, var b) && s == 7)
              .count();
      assertTrue(seqs > 0, "output frames after input 7 carry lastInputSeq 7");
    }
  }

  @Test
  void aLateObserverGetsTheReplayBracketThenLiveOutput() throws Exception {
    try (var session = session("echo early-line; read b; echo late-line; read c")) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("early-line");

      var observer = new Collector();
      session.attach(observer, false, "uday");
      observer.awaitOutput("early-line");
      assertTrue(observer.saw(PtyMessage.ReplayBegin.class), "replay is bracketed");
      observer.awaitFrame(PtyMessage.ReplayEnd.class);

      session.input(writerId, 1, "go\n".getBytes(StandardCharsets.UTF_8));
      observer.awaitOutput("late-line");
    }
  }

  /**
   * The sentinel is the child's last bytes before it blocks on {@code read}: once the writer has
   * seen it, nothing more will ever be written, so the late attacher's bracket is followed by no
   * live frame. A sentinel with a line ending after it is not: the pty may deliver the ending in a
   * read of its own, after the late attach, as a live frame behind {@code ReplayEnd}.
   */
  @Test
  void aLateAttacherReceivesTheWholeJournalInChunkedFrames() throws Exception {
    var payload = 1_572_864; // 1.5 MiB: past the wire's 1 MiB frame cap
    try (var session =
        PtySession.start(
            origin("big", "uday", "acme"),
            PtyEvents.NONE,
            sh("head -c " + payload + " /dev/zero | tr '\\0' x; echo; printf BIG-DONE; read a"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("big.ring"),
            4L * 1024 * 1024,
            80,
            24)) {
      var writer = new Collector();
      session.attach(writer, true, "uday");
      writer.awaitOutput("BIG-DONE");

      var late = new Collector();
      session.attach(late, false, "uday");
      late.awaitOutput("BIG-DONE");
      late.awaitFrame(PtyMessage.ReplayEnd.class);

      var text = late.outputText();
      assertTrue(text.chars().filter(c -> c == 'x').count() >= payload, "every byte replayed");
      var frames =
          late.messages.stream()
              .filter(m -> m instanceof PtyMessage.Output)
              .map(m -> (PtyMessage.Output) m)
              .toList();
      assertTrue(frames.size() > 1, "the tail crossed as several frames, not one oversized frame");
      assertTrue(
          frames.stream().allMatch(f -> f.bytes().length <= PtySession.REPLAY_CHUNK),
          "every replay frame fits the chunk");
      var kinds = late.messages.stream().map(m -> m.getClass().getSimpleName()).toList();
      assertEquals("ReplayBegin", kinds.get(1), "still bracketed, behind the geometry: " + kinds);
      assertTrue(
          kinds.indexOf("ReplayEnd") > kinds.lastIndexOf("Output") - 1,
          "ends the bracket after the tail");
    }
  }

  /**
   * A program sets bracketed paste and pushes its Kitty keyboard flags once, then writes enough to
   * wrap the ring: an attach while the ring still holds its first byte replays them as they came,
   * and one after they were let go hears them restored right after {@code ReplayBegin}. The late
   * attach's frames are written where the kit's tests read them ({@code replay/}), which feed them
   * to a client as a reattach.
   */
  @Test
  void aReplayAfterTheRingLetGoOfTheModesAProgramSetStartsByRestoringThem() throws Exception {
    var modes = "\u001b[?2004h\u001b[>1u";
    var capacity = 1024;
    try (var session =
        session(
            "printf '\\033[?2004h\\033[>1uREADY'; read a; head -c 4000 /dev/zero | tr '\\0' x;"
                + " printf DONE; read b",
            PtyEvents.NONE,
            capacity)) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("READY");
      var readyLen = (modes + "READY").length();
      assertEquals(
          wires(
              new PtyMessage.ReplayBegin(true, false, readyLen),
              new PtyMessage.Output(-1, (modes + "READY").getBytes(StandardCharsets.UTF_8)),
              new PtyMessage.ReplayEnd()),
          wires(replayOf(session).toArray(PtyMessage[]::new)),
          "a ring that holds the stream's first byte needs nothing restored");

      session.input(writerId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("DONE");
      var late = new Collector();
      session.attach(late, false, "uday");
      late.awaitFrame(PtyMessage.WriterChanged.class);
      var frames = late.messages.toArray(PtyMessage[]::new);
      assertEquals(
          wires(
              new PtyMessage.Resized(80, 24),
              new PtyMessage.ReplayBegin(false, false, session.journaledBytes()),
              new PtyMessage.Output(1, modes.getBytes(StandardCharsets.UTF_8)),
              new PtyMessage.Output(
                  1, ("x".repeat(capacity - 4) + "DONE").getBytes(StandardCharsets.UTF_8)),
              new PtyMessage.ReplayEnd(),
              new PtyMessage.WriterChanged("uday", false)),
          wires(frames));
      var golden =
          Arrays.stream(frames)
              .map(
                  frame ->
                      new TreeMap<>(
                          Map.of(
                              "name",
                              frame.getClass().getSimpleName(),
                              "hex",
                              wires(frame).getFirst())))
              .toList();
      GoldenFiles.check(
          Path.of("..", "clients", "SailKit", "Tests", "Goldens", "replay"),
          new TreeMap<>(
              Map.of(
                  "modes-restored.json",
                  YamlUtil.dumpJsonPretty(Map.of("frames", golden)) + "\n")));
    }
  }

  /**
   * A host restarted in place reads the modes from all its ring holds, though the ring starts at no
   * safe boundary, so a replay after they too have been let go still restores them.
   */
  @Test
  void aResumedSessionRestoresTheModesItsWrappedUnsafeRingHeld() throws Exception {
    var files = SessionFiles.in(dir, "wrapped");
    var modes = "\u001b[?2004h\u001b[>1u";
    var journal = ringWith(files, 64, "x".repeat(100) + modes + "y".repeat(20));
    var session =
        resumed(files, journal, "head -c 100 /dev/zero | tr '\\0' z; printf END; read a", false);
    try {
      var writer = new Collector();
      session.attach(writer, true, "uday");
      writer.awaitOutput("END");
      var replay = replayOf(session);
      assertEquals(
          wires(new PtyMessage.Output(-1, modes.getBytes(StandardCharsets.UTF_8))),
          wires(replay.get(1)),
          "the replay after ReplayBegin starts by restoring them: " + replay);
    } finally {
      session.close();
    }
  }

  /** The replay an observer that attaches now is sent, without its geometry and writer. */
  private static List<PtyMessage> replayOf(PtySession session) throws Exception {
    var observer = new Collector();
    session.attach(observer, false, "uday");
    observer.awaitFrame(PtyMessage.WriterChanged.class);
    var frames = List.copyOf(observer.messages);
    return frames.subList(1, frames.size() - 1);
  }

  /** Each message as {@link PtyWire} writes it, in hex: what a client reads. */
  private static List<String> wires(PtyMessage... messages) {
    var hex = new ArrayList<String>();
    for (var message : messages) {
      var out = new ByteArrayOutputStream();
      try {
        PtyWire.write(Channels.newChannel(out), message);
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
      hex.add(HexFormat.of().formatHex(out.toByteArray()));
    }
    return hex;
  }

  @Test
  void onlyTheTokenHolderWritesAndTakeoverIsExplicitAndAnnounced() throws Exception {
    try (var session = session("read a; echo done:$a")) {
      var first = new Collector();
      var second = new Collector();
      var firstId = session.attach(first, true, "uday");
      var secondId = session.attach(second, false, "uday");

      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(secondId, 1, "nope\n".getBytes(StandardCharsets.UTF_8)),
          "a non-writer's input is refused, not fatal");

      session.takeWrite(secondId, "mady");
      first.awaitFrame(PtyMessage.WriterChanged.class);

      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(firstId, 2, "stale\n".getBytes(StandardCharsets.UTF_8)),
          "the demoted writer can no longer write");
      session.input(secondId, 3, "fresh\n".getBytes(StandardCharsets.UTF_8));
      second.awaitOutput("done:fresh");
    }
  }

  @Test
  void attachAnswersWithTheGeometryThenTheReplayThenTheWriter() throws Exception {
    try (var session = session("echo wide-line; read a")) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("wide-line");
      assertTrue(session.resize(writerId, 126, 40), "the writer sizes the pty");

      var observer = new Collector();
      session.attach(observer, false, "uday");
      observer.awaitOutput("wide-line");
      observer.awaitFrame(PtyMessage.WriterChanged.class);

      var frames = List.copyOf(observer.messages);
      assertEquals(
          new PtyMessage.Resized(126, 40),
          frames.getFirst(),
          "the pty's live geometry comes before anything else: " + frames);
      var kinds = frames.stream().map(m -> m.getClass().getSimpleName()).toList();
      assertEquals("ReplayBegin", kinds.get(1), "then the replay: " + kinds);
      assertEquals(
          new PtyMessage.WriterChanged("uday", false),
          frames.get(kinds.indexOf("ReplayEnd") + 1),
          "and the token holder right after the replay: " + frames);
    }
  }

  @Test
  void aResizeRacingTheAttachCannotStripTheGeometryAheadOfTheReplay() throws Exception {
    var onAttached = new java.util.concurrent.atomic.AtomicReference<Runnable>(() -> {});
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {
            onAttached.get().run();
          }

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {}
        };
    try (var session =
        PtySession.start(
            origin("race", "uday", "acme"),
            events,
            sh("echo wide-line; read a"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("race.ring"),
            64 * 1024,
            80,
            24)) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("wide-line");
      assertTrue(session.resize(writerId, 126, 40));

      // The attach event fires after the observer's queue is seeded and before its sender runs:
      // the writer resizing in that window is the race.
      onAttached.set(
          () -> {
            try {
              session.resize(writerId, 100, 30);
            } catch (IOException e) {
              throw new RuntimeException(e);
            }
          });
      var observer = new Collector();
      session.attach(observer, false, "mady");
      observer.awaitMessage(new PtyMessage.Resized(100, 30));

      var frames = List.copyOf(observer.messages);
      assertEquals(
          new PtyMessage.Resized(126, 40),
          frames.getFirst(),
          "the replay was produced at 126 columns, so that geometry precedes it: " + frames);
      var kinds = frames.stream().map(m -> m.getClass().getSimpleName()).toList();
      assertEquals("ReplayBegin", kinds.get(1), "then the replay: " + kinds);
      assertTrue(
          frames.indexOf(new PtyMessage.Resized(100, 30)) > kinds.indexOf("ReplayEnd"),
          "and the racing resize lands after it, where the stream it governs begins: " + frames);
    }
  }

  @Test
  void theSameFdeReclaimsTheTokenFromItsGhostWhileAnotherFdeWaits() throws Exception {
    try (var session = session("read a; echo got:$a; read b")) {
      var ghost = new Collector();
      var ghostId = session.attach(ghost, true, "uday");
      var returning = new Collector();
      var returningId = session.attach(returning, true, "uday");
      ghost.awaitFrame(PtyMessage.WriterChanged.class);

      assertEquals(
          returningId, session.writerId(), "the same FDE's new connection holds the token");
      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(ghostId, 1, "stale\n".getBytes(StandardCharsets.UTF_8)),
          "the ghost's next keystroke is refused");
      session.input(returningId, 2, "fresh\n".getBytes(StandardCharsets.UTF_8));
      returning.awaitOutput("got:fresh");

      var other = new Collector();
      var otherId = session.attach(other, true, "mady");
      other.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(
          returningId, session.writerId(), "a different FDE never takes the token by attaching");
      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(otherId, 3, "nope\n".getBytes(StandardCharsets.UTF_8)));
      var kinds = other.messages.stream().map(m -> m.getClass().getSimpleName()).toList();
      assertEquals(
          new PtyMessage.WriterChanged("uday", false),
          List.copyOf(other.messages).get(kinds.indexOf("ReplayEnd") + 1),
          "and is told who holds it right after the replay: " + other.messages);
    }
  }

  /**
   * An automatic reconnect asks for the keyboard without taking it: it never takes it from the
   * person's other live client, which keeps typing, and the reconnect hears it is not its own. It
   * takes it back from its own lost connection, and asking now takes it from the other client. Each
   * connection hears whether the keyboard is its own.
   */
  @Test
  void anAutomaticReconnectNeverTakesTheKeyboardFromThePersonsOtherLiveClient() throws Exception {
    try (var session = session("read a; echo got:$a; read b; echo got:$b; read c")) {
      var other = new Collector();
      var otherId = session.attach(other, true, "uday", "mac-b", true);
      other.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(new PtyMessage.WriterChanged("uday", true), lastWriter(other));

      var waking = new Collector();
      var wakingId = session.attach(waking, true, "uday", "mac-a", false);
      waking.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(otherId, session.writerId(), "the other Mac keeps typing");
      assertEquals(
          new PtyMessage.WriterChanged("uday", false),
          lastWriter(waking),
          "the reconnect hears the keyboard is with the person, and not its own");
      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(wakingId, 1, "x\n".getBytes(StandardCharsets.UTF_8)));

      var again = new Collector();
      var againId = session.attach(again, true, "uday", "mac-b", false);
      again.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(againId, session.writerId(), "a client takes it back from its own ghost");
      assertEquals(new PtyMessage.WriterChanged("uday", true), lastWriter(again));
      other.awaitMessage(new PtyMessage.WriterChanged("uday", false));
      waking.awaitMessage(new PtyMessage.WriterChanged("uday", false));

      var asked = new Collector();
      var askedId = session.attach(asked, true, "uday", "mac-a", true);
      asked.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(askedId, session.writerId(), "asking now takes it from the other client");
      again.awaitMessage(new PtyMessage.WriterChanged("uday", false));

      session.detach(askedId);
      var back = new Collector();
      var backId = session.attach(back, true, "uday", "mac-c", false);
      back.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(backId, session.writerId(), "a keyboard no client holds is taken back");
    }
  }

  private static PtyMessage lastWriter(Collector client) {
    return List.copyOf(client.messages).reversed().stream()
        .filter(PtyMessage.WriterChanged.class::isInstance)
        .findFirst()
        .orElseThrow();
  }

  /**
   * Every subscriber hears the ending; an attach after it is replayed what the session printed and
   * how it ended, at once and as no subscriber, and one after the session closed is refused.
   */
  @Test
  void everySubscriberHearsTheEndingAndALateAttachItsReplayAndEnd() throws Exception {
    var session = session("read go; echo bye; exit 3");
    try {
      var client = new Collector();
      var id = session.attach(client, true, "uday");
      // The child exits only once this subscriber is attached, so the ending has someone to reach.
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      assertTrue(client.ended.await(10, TimeUnit.SECONDS), "the ending reaches subscribers");
      assertEquals("exited(3)", session.endedReason());
      session.detach(id);

      var late = new Collector();
      session.attach(late, true, "uday");
      assertTrue(late.ended.await(10, TimeUnit.SECONDS), "the replay reached its end");
      assertTrue(late.outputText().contains("bye"), late.outputText());
      assertEquals(new PtyMessage.SessionEnded("exited(3)"), List.copyOf(late.messages).getLast());
      assertEquals(-1, session.writerId(), "nor the keyboard");
    } finally {
      session.close();
    }
    assertThrows(IOException.class, () -> session.attach(new Collector(), false, "uday"));
  }

  /**
   * A late attach's replay is sent by a sender of its own, never on the attaching thread, so a
   * client that does not read holds up no one but itself (the host attaches under the session's
   * lock, which its close takes); and while it is under way it counts as attached, which the
   * subscriber cap bounds, and no longer once its end is sent, holding no keyboard throughout.
   */
  @Test
  void aLateAttachsReplayIsSentOffTheAttachingThreadAndCountedUntilItsEnd() throws Exception {
    var session = session("read go; echo bye; exit 3");
    try {
      var first = new Collector();
      var id = session.attach(first, true, "uday");
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      assertTrue(first.ended.await(10, TimeUnit.SECONDS), "the session ended");
      var late = new Collector();
      session.attach(late, true, "uday");
      assertTrue(late.ended.await(10, TimeUnit.SECONDS), "the replay reached its end");
      assertFalse(late.deliveredOn.contains(Thread.currentThread()), "sent on the attach's thread");
      for (var sender : late.deliveredOn) {
        sender.join();
      }
      assertEquals(1, session.attachedCount(), "a replay whose end was sent still counts");
      var stalled = new Collector();
      stalled.gate = new CountDownLatch(1);

      session.attach(stalled, true, "uday");

      assertEquals(2, session.attachedCount(), "the first subscriber and the stalled replay");
      assertEquals(id, session.writerId(), "the replay took the keyboard");
      stalled.gate.countDown();
      assertTrue(stalled.ended.await(10, TimeUnit.SECONDS), "the stalled replay reached its end");
    } finally {
      session.close();
    }
    assertEquals(
        0, session.attachedCount(), "a replay whose end was sent still counts as attached");
  }

  @Test
  void aFloodNeverBlocksTheChildEvenWithAStalledObserver() throws Exception {
    try (var session =
        PtySession.start(
            origin("slow", "uday", "acme"),
            PtyEvents.NONE,
            sh(
                "read a; i=0; while [ $i -lt 400 ]; do echo line-$i; i=$((i+1)); done;"
                    + " echo flood-done; read b"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("slow.ring"),
            256 * 1024,
            80,
            24,
            2)) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      var stalled = new Collector();
      stalled.sleepMillis = 1000;
      session.attach(stalled, false, "uday");

      session.input(writerId, 1, "go\n".getBytes(StandardCharsets.UTF_8));
      var deadline = System.nanoTime() + 10_000_000_000L;
      while (session.journaledBytes() < 3500) {
        if (System.nanoTime() > deadline) {
          throw new AssertionError(
              "the flood stalled at " + session.journaledBytes() + " journaled bytes");
        }
        Thread.onSpinWait();
      }

      assertTrue(session.live(), "the child never blocked on the stalled observer");
    }
  }

  @Test
  void aChildThatStoppedReadingBoundsQueuedInputByBytesNotJustFrames() throws Exception {
    try (var session = session("stty raw -echo; echo raw-ready; sleep 60")) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("raw-ready");

      var chunk = new byte[256 * 1024];
      var accepted = 0;
      var refused = false;
      for (var i = 0; i < 16 && !refused; i++) {
        switch (session.input(writerId, i, chunk)) {
          case ACCEPTED -> accepted++;
          case BACKLOG -> refused = true;
          case NOT_WRITER -> throw new AssertionError("the writer holds the token");
        }
      }

      assertTrue(refused, "a child that stopped reading must back input up to BACKLOG");
      assertTrue(
          (long) accepted * chunk.length <= PtySession.MAX_INPUT_BACKLOG_BYTES,
          "queued plus in-flight input exceeded the byte budget: " + accepted + " chunks");
      assertTrue(session.live(), "backlog is refusable, never fatal");
    }
  }

  @Test
  void aFailingEndEventStillReleasesTheSessionInsteadOfWedgingClose() throws Exception {
    var brittle =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {
            throw new RuntimeException("the event sink is down");
          }
        };
    var session =
        PtySession.start(
            origin("brittle", "uday", "acme"),
            brittle,
            sh("exit 0"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("brittle.ring"),
            64 * 1024,
            80,
            24);
    assertTimeoutPreemptively(
        java.time.Duration.ofSeconds(10),
        session::close,
        "close must not hang when the end-of-session event throws");
  }

  @Test
  void anEventsImplThatAlwaysThrowsNeverKillsOrStallsTheSession() throws Exception {
    var hostile =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {
            throw new RuntimeException("the event sink is down");
          }

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {
            throw new RuntimeException("the event sink is down");
          }

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {
            throw new RuntimeException("the event sink is down");
          }
        };
    var session =
        PtySession.start(
            origin("hostile", "uday", "acme"),
            hostile,
            sh("echo up; read a"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("hostile.ring"),
            64 * 1024,
            80,
            24);
    try {
      var client = new Collector();
      session.attach(client, true, "uday");
      client.awaitOutput("up");
      session.end("displaced");
      assertTrue(
          client.ended.await(10, TimeUnit.SECONDS),
          "the ending must reach the subscriber despite the throwing sink");
    } finally {
      assertTimeoutPreemptively(java.time.Duration.ofSeconds(10), session::close);
    }
  }

  @Test
  void aResyncCarriesTheGeometryAndTheWriterTheOverflowDiscarded() throws Exception {
    var session =
        PtySession.start(
            origin("resync-answer", "uday", "acme"),
            PtyEvents.NONE,
            sh(
                "read _; i=0; while [ $i -lt 300 ]; do printf '%01000d' $i; i=$((i+1)); done;"
                    + " printf BURST-END; read _"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("resync-answer.ring"),
            1024 * 1024,
            80,
            24,
            1);
    try {
      var client = new Collector();
      var gate = new CountDownLatch(1);
      client.gate = gate;
      var id = session.attach(client, true, "uday");
      // The sender is parked on the attach's first frame while the pty grows past the queue: the
      // overflow clears the replay and the writer answer still pending behind that frame.
      assertTrue(session.resize(id, 126, 40), "the writer sizes the pty before the burst");
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      var deadline = System.nanoTime() + 10_000_000_000L;
      while (session.journaledBytes() < 300_000) {
        if (System.nanoTime() > deadline) {
          throw new AssertionError("burst never landed; journaled=" + session.journaledBytes());
        }
        Thread.onSpinWait();
      }

      client.gate = null;
      gate.countDown();
      client.awaitOutput("BURST-END");
      client.awaitFrame(PtyMessage.WriterChanged.class);

      var frames = List.copyOf(client.messages);
      var kinds = frames.stream().map(m -> m.getClass().getSimpleName()).toList();
      var continuedAt = kinds.indexOf("Continued");
      assertTrue(continuedAt >= 0, "the drain resumed the subscriber: " + kinds);
      assertEquals(
          new PtyMessage.Resized(126, 40),
          frames.get(continuedAt + 1),
          "the snapshot is parsed in the geometry that produced it: " + kinds);
      assertEquals("ReplayBegin", kinds.get(continuedAt + 2), "then the replay: " + kinds);
      var replayEndAt = kinds.subList(continuedAt, kinds.size()).indexOf("ReplayEnd") + continuedAt;
      assertEquals(
          new PtyMessage.WriterChanged("uday", true),
          frames.get(replayEndAt + 1),
          "and the writer the overflow discarded is answered again after it: " + kinds);
    } finally {
      session.close();
    }
  }

  @Test
  void aResyncAfterALongLineReplaysTheWindowNeverAnEmptySafeTail() throws Exception {
    var session =
        PtySession.start(
            origin("longline", "uday", "acme"),
            PtyEvents.NONE,
            sh(
                "printf '\\033[?2004h\\033[>1u'; read _; head -c 400000 /dev/zero | tr '\\0' x;"
                    + " printf BURST-END; echo; read _"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("longline.ring"),
            1024 * 1024,
            80,
            24,
            1);
    try {
      var client = new Collector();
      var gate = new CountDownLatch(1);
      client.gate = gate;
      var id = session.attach(client, true, "uday");
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      var deadline = System.nanoTime() + 10_000_000_000L;
      while (session.journaledBytes() < 400_011) {
        if (System.nanoTime() > deadline) {
          throw new AssertionError("burst never landed; journaled=" + session.journaledBytes());
        }
        Thread.onSpinWait();
      }
      client.gate = null;
      gate.countDown();

      client.awaitOutput("BURST-END");
      assertTrue(client.saw(PtyMessage.Continued.class), "the drain resumed a paused subscriber");
      var text = client.outputText();
      assertTrue(
          text.length() > 200_000,
          "the resync replays the window, not the empty tail after the line's end: "
              + text.length());
      var messages = List.copyOf(client.messages);
      var resync = messages.subList(messages.indexOf(new PtyMessage.Continued()), messages.size());
      assertEquals(
          wires(
              new PtyMessage.Output(1, "\u001b[?2004h\u001b[>1u".getBytes(StandardCharsets.UTF_8))),
          wires(
              resync.get(
                  resync.stream()
                          .map(PtyMessage::getClass)
                          .toList()
                          .indexOf(PtyMessage.ReplayBegin.class)
                      + 1)),
          "a resync's tail starts after the modes the program set, so it restores them first");
    } finally {
      session.close();
    }
  }

  @Test
  void aPausedSubscriberIsResyncedFromTheJournalNotLeftCorrupt() throws Exception {
    var session =
        PtySession.start(
            origin("resync", "uday", "acme"),
            PtyEvents.NONE,
            sh(
                "read _; i=0; while [ $i -lt 300 ]; do printf '%01000d' $i; i=$((i+1)); done;"
                    + " printf BURST-END; read _; printf PHASE2; read _"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("resync.ring"),
            1024 * 1024,
            80,
            24,
            1);
    try {
      var client = new Collector();
      var gate = new CountDownLatch(1);
      client.gate = gate;
      var id = session.attach(client, true, "uday");

      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      var deadline = System.nanoTime() + 10_000_000_000L;
      while (session.journaledBytes() < 300_000) {
        if (System.nanoTime() > deadline) {
          throw new AssertionError("burst never landed; journaled=" + session.journaledBytes());
        }
        Thread.onSpinWait();
      }

      client.gate = null;
      gate.countDown();

      client.awaitOutput("BURST-END");
      assertTrue(client.saw(PtyMessage.Paused.class), "the overflow paused the subscriber");
      assertTrue(client.saw(PtyMessage.Continued.class), "the drain resumed it");
      var kinds = client.messages.stream().map(m -> m.getClass().getSimpleName()).toList();
      var continuedAt = kinds.indexOf("Continued");
      assertTrue(
          kinds.subList(continuedAt, kinds.size()).contains("ReplayBegin"),
          "the resync is bracketed as a replay after Continued, got: " + kinds);

      session.input(id, 2, "\n".getBytes(StandardCharsets.UTF_8));
      client.awaitOutput("PHASE2");
      var text = client.outputText();
      assertEquals(text.indexOf("PHASE2"), text.lastIndexOf("PHASE2"), "no duplicated bytes");
      var kindsAfter = client.messages.stream().map(m -> m.getClass().getSimpleName()).toList();
      assertEquals(
          text.indexOf("BURST-END"),
          text.lastIndexOf("BURST-END"),
          "no duplicated resync; messages: " + kindsAfter);
    } finally {
      session.close();
    }
  }

  /**
   * I17: a parked attachment receives live output and exit frames, does not count in {@link
   * PtySession#attachedCount()}, does not hold or steal the keyboard, releases the keyboard on
   * parking and reclaims a free keyboard on unparking, emits {@link PtyEvents#attachmentChanged}
   * only on actual shown-state transitions (never on no-ops), and never underflows on detach.
   */
  @Test
  void parkedAttachmentsReceiveOutputWithoutCountingAsAttachedOrHoldingTheKeyboard()
      throws Exception {
    var changes = new java.util.concurrent.atomic.AtomicInteger();
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {}

          @Override
          public void attachmentChanged(PtySession.Origin origin) {
            changes.incrementAndGet();
          }
        };
    try (var session =
        session("printf READY; read a; printf AFTER; read b; printf END", events, 64 * 1024)) {
      var parked = new Collector();
      var parkedId =
          session.attach(parked, true, "uday", "pane-a", true, false, PtyMessage.Attach.NO_RESUME);
      parked.awaitOutput("READY");
      parked.awaitFrame(PtyMessage.WriterChanged.class);

      assertEquals(0, session.attachedCount(), "parked client does not count as attached");
      assertEquals(1, session.subscriberCount(), "parked client still counts toward cap");
      assertEquals("", session.writerFde(), "parked attach does not take keyboard");
      assertEquals(0, changes.get(), "parked attach does not change active attachment count");
      assertEquals(
          PtySession.WriteOutcome.NOT_WRITER,
          session.input(parkedId, 1, "x".getBytes(StandardCharsets.UTF_8)),
          "parked client cannot steal the free keyboard");
      assertFalse(session.resize(parkedId, 100, 30), "parked client cannot resize");

      // No-op park emits nothing.
      assertFalse(session.presence(parkedId, false), "already parked is a no-op");
      assertEquals(0, changes.get());

      // Unpark -> counts as attached, reclaims free keyboard, emits once.
      assertTrue(session.presence(parkedId, true));
      assertEquals(1, session.attachedCount());
      assertEquals("uday", session.writerFde());
      assertEquals(1, changes.get());
      assertFalse(session.presence(parkedId, true), "already shown is a no-op");
      assertEquals(1, changes.get());

      // Another shown client attaches as observer while parked client is shown.
      var other = new Collector();
      var otherId = session.attach(other, true, "uday", "pane-b", false);
      other.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(2, session.attachedCount());
      assertEquals(2, changes.get());

      // Park pane-a -> releases keyboard, attachedCount drops to 1, still receives live output.
      assertTrue(session.presence(parkedId, false));
      assertEquals(1, session.attachedCount());
      assertEquals("", session.writerFde(), "parking releases the write token");
      assertEquals(3, changes.get());

      // pane-b takes write and drives the child; parked pane-a still receives live output!
      session.takeWrite(otherId, "uday");
      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          session.input(otherId, 1, "\n".getBytes(StandardCharsets.UTF_8)));
      parked.awaitOutput("AFTER");

      // Unparking pane-a while pane-b holds keyboard does NOT steal keyboard from pane-b.
      assertTrue(session.presence(parkedId, true));
      assertEquals(2, session.attachedCount());
      assertEquals(otherId, session.writerId(), "unparking never steals an active writer's token");
      assertEquals(4, changes.get());

      // Re-park pane-a and detach it: attachedCount stays 1 (no underflow), no extra event!
      assertTrue(session.presence(parkedId, false));
      assertEquals(1, session.attachedCount());
      assertEquals(5, changes.get());
      session.detach(parkedId);
      assertEquals(1, session.attachedCount(), "detaching parked client never underflows");
      assertEquals(5, changes.get(), "detaching parked client emits no attachmentChanged");

      // Detaching shown pane-b drops attachedCount to 0 and emits attachmentChanged.
      session.detach(otherId);
      assertEquals(0, session.attachedCount());
      assertEquals(6, changes.get());
    }
  }

  /**
   * I18: {@code resume_from} replays only the exact delta when still inside the ring (without
   * repeating modes or clearing the screen), falls back to a full ring replay with {@code
   * resumed=false} when the ring has wrapped past it or when out of range, and preserves zero gaps
   * and zero duplicates across concurrent live output and host handover.
   */
  @Test
  void deltaResumeServesExactBytesAndFallsBackCleanlyAfterRingWrap() throws Exception {
    var modes = "\u001b[?2004h";
    var capacity = 256;
    try (var session =
        session(
            "printf '\\033[?2004hAAA'; read a; printf BBB; read b;"
                + " head -c 400 /dev/zero | tr '\\0' x; printf WRAP; read c",
            PtyEvents.NONE,
            capacity)) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("AAA");

      // Cold attach reports exact end offset and resumed=false.
      var cold = new Collector();
      var coldId = session.attach(cold, false, "uday");
      cold.awaitFrame(PtyMessage.WriterChanged.class);
      var coldBegin =
          cold.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertFalse(coldBegin.resumed());
      var offsetAtA = coldBegin.offset();
      assertEquals(session.journaledBytes(), offsetAtA);
      session.detach(coldId);

      // Caught-up resume (resumeFrom == totalWritten): resumed=true, ZERO Output frames in replay!
      var caughtUp = new Collector();
      var caughtUpId = session.attach(caughtUp, false, "uday", "", false, true, offsetAtA);
      caughtUp.awaitFrame(PtyMessage.WriterChanged.class);
      var caughtBegin =
          caughtUp.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertTrue(caughtBegin.resumed(), "caught-up resume is resumed=true");
      assertTrue(caughtBegin.safe());
      assertEquals(offsetAtA, caughtBegin.offset());
      assertEquals(
          0,
          caughtUp.messages.stream().filter(PtyMessage.Output.class::isInstance).count(),
          "caught-up resume sends zero Output frames");
      session.detach(caughtUpId);

      // Advance child to print BBB; resume from offsetAtA -> ONLY delta (no modes.restore)!
      session.input(writerId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("BBB");
      var mid = new Collector();
      var midId = session.attach(mid, false, "uday", "", false, true, offsetAtA);
      mid.awaitFrame(PtyMessage.WriterChanged.class);
      var midBegin =
          mid.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertTrue(midBegin.resumed());
      assertEquals(session.journaledBytes(), midBegin.offset());
      var midText = mid.outputText();
      assertTrue(midText.contains("BBB"), "delta includes new output: " + midText);
      assertFalse(midText.contains("AAA"), "delta omits pre-cursor output: " + midText);
      assertFalse(midText.contains(modes), "delta never resends modes.restore");
      session.detach(midId);

      // resumeFrom > totalWritten -> falls back to full replay (resumed=false).
      var future = new Collector();
      var futureId =
          session.attach(future, false, "uday", "", false, true, midBegin.offset() + 999);
      future.awaitFrame(PtyMessage.WriterChanged.class);
      var futureBegin =
          future.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertFalse(futureBegin.resumed(), "future resumeFrom falls back to full replay");
      assertTrue(future.outputText().contains("AAA"), "full replay includes earlier bytes");
      session.detach(futureId);

      // Invalid negative resumeFrom < -1 throws cleanly.
      assertThrows(
          IllegalArgumentException.class,
          () -> session.attach(new Collector(), false, "uday", "", false, true, -2L));

      // Overflow the 256-byte ring -> resumeFrom=offsetAtA is now older than windowStart!
      session.input(writerId, 2, "\n".getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("WRAP");
      var wrapped = new Collector();
      var wrappedId = session.attach(wrapped, false, "uday", "", false, true, offsetAtA);
      wrapped.awaitFrame(PtyMessage.WriterChanged.class);
      var wrappedBegin =
          wrapped.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertFalse(wrappedBegin.resumed(), "stale offset past ring wrap falls back to full replay");
      assertEquals(session.journaledBytes(), wrappedBegin.offset());
      assertTrue(wrapped.outputText().contains(modes), "full fallback restores terminal modes");
      assertTrue(wrapped.outputText().contains("WRAP"));
      session.detach(wrappedId);
    }
  }

  /**
   * I18 concurrency invariant: reconnecting with {@code cursor = replayBegin.offset +
   * sum(liveOutput.length)} while the child continuously streams output produces the exact
   * reference byte stream with zero gaps and zero duplicated bytes.
   */
  @Test
  void concurrentDeltaResumeHasZeroGapsAndZeroDuplicateBytes() throws Exception {
    try (var session =
        session(
            "i=0; while [ $i -lt 200 ]; do printf 'LINE-%04d-payload\\n' $i; i=$((i+1)); done;"
                + " printf STREAM-DONE",
            PtyEvents.NONE, 1024 * 1024)) {
      var reference = new Collector();
      session.attach(reference, false, "uday");

      // Client 1 attaches cold, tracks exact cursor = offset + live bytes, disconnects mid-stream.
      var first = new java.io.ByteArrayOutputStream();
      var firstDone = new CountDownLatch(1);
      var firstStopped = new java.util.concurrent.atomic.AtomicBoolean();
      var firstCursor = new java.util.concurrent.atomic.AtomicLong();
      var firstReplaying = new java.util.concurrent.atomic.AtomicBoolean();
      var firstId =
          session.attach(
              msg -> {
                synchronized (first) {
                  if (firstStopped.get()) {
                    return;
                  }
                  switch (msg) {
                    case PtyMessage.ReplayBegin b -> {
                      firstReplaying.set(true);
                      firstCursor.set(b.offset());
                    }
                    case PtyMessage.ReplayEnd e -> firstReplaying.set(false);
                    case PtyMessage.Output o -> {
                      first.writeBytes(o.bytes());
                      if (!firstReplaying.get()) {
                        firstCursor.addAndGet(o.bytes().length);
                      }
                      if (first.size() >= 1000) {
                        firstDone.countDown();
                      }
                    }
                    case PtyMessage.SessionEnded e -> firstDone.countDown();
                    default -> {}
                  }
                }
              },
              false,
              "uday");
      assertTrue(firstDone.await(10, TimeUnit.SECONDS), "first client received initial stream");
      long savedCursor;
      var combined = new java.io.ByteArrayOutputStream();
      synchronized (first) {
        firstStopped.set(true);
        savedCursor = firstCursor.get();
        combined.writeBytes(first.toByteArray());
      }
      session.detach(firstId);

      // Client 2 resumes from savedCursor while output may still be streaming concurrently!
      var resumedFlag = new java.util.concurrent.atomic.AtomicBoolean();
      var secondDone = new CountDownLatch(1);
      var secondCursor = new java.util.concurrent.atomic.AtomicLong();
      var secondReplaying = new java.util.concurrent.atomic.AtomicBoolean();
      session.attach(
          msg -> {
            switch (msg) {
              case PtyMessage.ReplayBegin b -> {
                secondReplaying.set(true);
                resumedFlag.set(b.resumed());
                secondCursor.set(b.offset());
              }
              case PtyMessage.ReplayEnd e -> secondReplaying.set(false);
              case PtyMessage.Output o -> {
                combined.writeBytes(o.bytes());
                if (!secondReplaying.get()) {
                  secondCursor.addAndGet(o.bytes().length);
                }
              }
              case PtyMessage.SessionEnded e -> secondDone.countDown();
              default -> {}
            }
          },
          false,
          "uday",
          "",
          false,
          true,
          savedCursor);

      reference.awaitFrame(PtyMessage.SessionEnded.class);
      assertTrue(secondDone.await(10, TimeUnit.SECONDS), "resumed client saw session end");
      assertTrue(resumedFlag.get(), "mid-stream reconnect resumed from delta");
      assertEquals(
          session.journaledBytes(),
          secondCursor.get(),
          "cursor tracks exact monotonic totalWritten across replay->live handoff");
      assertEquals(
          reference.outputText(),
          combined.toString(StandardCharsets.UTF_8),
          "reconstructed stream matches reference byte-for-byte with zero gaps or duplicates");
    }
  }

  /**
   * Regression coverage for parked {@link PtySession#takeWrite} refusal, non-owner unpark keyboard
   * protection, and unlocked {@link PtyEvents} callbacks during {@link PtySession#attach}.
   */
  @Test
  void parkedCannotTakeWriteNonOwnerUnparkDoesNotGrabKeyboardAndEventsRunUnlocked()
      throws Exception {
    var sessionRef = new java.util.concurrent.atomic.AtomicReference<PtySession>();
    var heldOnAttach = new java.util.concurrent.atomic.AtomicBoolean();
    var heldOnChange = new java.util.concurrent.atomic.AtomicBoolean();
    var changeCount = new java.util.concurrent.atomic.AtomicInteger();
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {
            var s = sessionRef.get();
            if (s != null && Thread.holdsLock(s)) {
              heldOnAttach.set(true);
            }
          }

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {}

          @Override
          public void attachmentChanged(PtySession.Origin origin) {
            var s = sessionRef.get();
            if (s != null && Thread.holdsLock(s)) {
              heldOnChange.set(true);
            }
            changeCount.incrementAndGet();
          }
        };
    try (var session = session("printf READY; read a", events, 64 * 1024)) {
      sessionRef.set(session);
      var ownerParked = new Collector();
      var ownerId =
          session.attach(
              ownerParked, false, "uday", "pane-u", true, false, PtyMessage.Attach.NO_RESUME);
      assertFalse(
          session.takeWrite(ownerId, "uday"), "parked subscriber may not seize the write token");
      assertEquals("", session.writerFde());
      assertEquals(0, session.attachedCount());
      assertFalse(heldOnAttach.get(), "sessionAttached runs without holding session monitor");

      // Non-owner attaching parked with wantsWrite=true and then unparking must NOT silently grab
      // a free keyboard (only the opener does; others must call takeWrite once shown).
      var other = new Collector();
      var otherId =
          session.attach(other, true, "mady", "pane-m", false, false, PtyMessage.Attach.NO_RESUME);
      assertEquals(0, changeCount.get(), "parked attaches emit no attachmentChanged");
      assertTrue(session.presence(otherId, true));
      assertEquals(1, session.attachedCount());
      assertEquals("", session.writerFde(), "non-owner unpark never silently grabs free keyboard");
      assertTrue(session.takeWrite(otherId, "mady"), "shown non-owner may explicitly takeWrite");
      assertEquals("mady", session.writerFde());

      // Capped attach also emits events after releasing the session monitor.
      var third = new Collector();
      assertTrue(
          session.attach(
                  new PtySession.AttachRequest(
                      third, true, "uday", "", false, true, PtyMessage.Attach.NO_RESUME, 4, null))
              > 0);
      assertFalse(heldOnAttach.get(), "sessionAttached runs unlocked on capped attach");
      assertFalse(heldOnChange.get(), "attachmentChanged runs unlocked on capped attach");
      assertEquals(
          -1L,
          session.attach(
              new PtySession.AttachRequest(
                  new Collector(),
                  false,
                  "uday",
                  "",
                  false,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  3,
                  null)),
          "capped attach refuses when at subscriber capacity");
    }
  }

  @Test
  void localPtyTracksCdEmitsCwdOnChangeAndAfterReplayBeginAndAcrossHandoff() throws Exception {
    org.junit.jupiter.api.Assumptions.assumeTrue(
        Native.PLATFORM == Native.LINUX, "local /proc/<pgrp>/cwd probe runs on Linux");
    var subA = Files.createDirectory(dir.resolve("sub-a")).toRealPath();
    var subB = Files.createDirectory(dir.resolve("sub-b")).toRealPath();
    var files = SessionFiles.in(dir, "cwd-local");
    var origin =
        new PtySession.Origin("cwd-local", "inst-cwd-local", "uday", "", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(List.of("sh"));
    var tracking = new CwdProbe.Tracking(null, "", Duration.ofMillis(80), Duration.ofMillis(120));
    var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir.toRealPath(),
            files.ring(),
            64 * 1024,
            80,
            24,
            tracking);
    try {
      var writer = new Collector();
      var writerId =
          session.attach(
              new PtySession.AttachRequest(
                  writer,
                  true,
                  "uday",
                  "",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_CWD),
                  0,
                  null));
      writer.awaitFrame(PtyMessage.WriterChanged.class);

      session.input(
          writerId, 1, ("cd '" + subA + "' && echo IN_A\n").getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("IN_A");
      awaitCondition(
          () ->
              writer.messages.stream()
                  .anyMatch(m -> m instanceof PtyMessage.Cwd(var p) && p.equals(subA.toString())),
          "writer receives Cwd(" + subA + ")");

      // Same directory after another command must NOT emit a duplicate Cwd frame.
      var cwdCountBeforeEcho =
          writer.messages.stream().filter(PtyMessage.Cwd.class::isInstance).count();
      session.input(writerId, 2, "echo STILL_A\n".getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("STILL_A");
      Thread.sleep(200);
      assertEquals(
          cwdCountBeforeEcho,
          writer.messages.stream().filter(PtyMessage.Cwd.class::isInstance).count(),
          "unchanged folder must not emit duplicate Cwd frames");

      // Second cd emits a new Cwd frame and persists lastCwd in SessionMeta.
      session.input(
          writerId, 3, ("cd '" + subB + "' && echo IN_B\n").getBytes(StandardCharsets.UTF_8));
      writer.awaitOutput("IN_B");
      awaitCondition(
          () ->
              writer.messages.stream()
                  .anyMatch(m -> m instanceof PtyMessage.Cwd(var p) && p.equals(subB.toString())),
          "writer receives Cwd(" + subB + ")");
      assertEquals(subB.toString(), session.lastCwd());
      awaitCondition(
          () -> {
            try {
              return subB.toString().equals(SessionMeta.read(files.meta()).lastCwd());
            } catch (IOException ignored) {
              return false;
            }
          },
          "SessionMeta persists lastCwd=" + subB);

      // Late observer advertising "cwd" receives Cwd inside the replay bracket, right before
      // ReplayEnd (after Outputs).
      var observer = new Collector();
      session.attach(
          new PtySession.AttachRequest(
              observer,
              false,
              "uday",
              "",
              true,
              true,
              PtyMessage.Attach.NO_RESUME,
              Set.of(PtyMessage.Attach.READ_CWD),
              0,
              null));
      observer.awaitFrame(PtyMessage.WriterChanged.class);
      var frames = List.copyOf(observer.messages);
      var replayBeginIdx = -1;
      var cwdIdx = -1;
      var replayEndIdx = -1;
      for (var i = 0; i < frames.size(); i++) {
        if (frames.get(i) instanceof PtyMessage.ReplayBegin && replayBeginIdx < 0) {
          replayBeginIdx = i;
        } else if (frames.get(i) instanceof PtyMessage.Cwd(var p)
            && p.equals(subB.toString())
            && cwdIdx < 0) {
          cwdIdx = i;
        } else if (frames.get(i) instanceof PtyMessage.ReplayEnd && replayEndIdx < 0) {
          replayEndIdx = i;
        }
      }
      assertTrue(
          replayBeginIdx >= 0 && cwdIdx > replayBeginIdx && cwdIdx == replayEndIdx - 1,
          "expected Cwd after replay Outputs and right before ReplayEnd: " + frames);

      // Handoff preserves lastCwd via SessionMeta so the resumed host sends it on attach.
      var masterFd = session.handoff();
      session = null;
      var meta = SessionMeta.read(files.meta());
      assertEquals(subB.toString(), meta.lastCwd());
      try (var resumed =
          PtySession.resume(
              meta,
              PtyEvents.NONE,
              Pty.adopt(masterFd),
              RingJournal.open(files.ring(), 64 * 1024),
              files,
              SdNotify.NONE,
              4096,
              tracking)) {
        var afterHandoff = new Collector();
        resumed.attach(
            new PtySession.AttachRequest(
                afterHandoff,
                true,
                "uday",
                "",
                true,
                true,
                PtyMessage.Attach.NO_RESUME,
                Set.of(PtyMessage.Attach.READ_CWD),
                0,
                null));
        afterHandoff.awaitFrame(PtyMessage.WriterChanged.class);
        assertTrue(
            afterHandoff.messages.contains(new PtyMessage.Cwd(subB.toString())),
            "resumed session sends persisted Cwd after ReplayBegin: " + afterHandoff.messages);
      }
    } finally {
      if (session != null) {
        session.close();
      }
    }
  }

  @Test
  void seededContainerCwdIsSentAfterReplayBeginAndUpdatedByMockProbe() throws Exception {
    var probed = new AtomicReference<>(new CwdProbe.Reading("/home/dev/workspace", true));
    var files = SessionFiles.in(dir, "cwd-mock");
    var origin =
        new PtySession.Origin("cwd-mock", "inst-cwd-mock", "uday", "acme", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(List.of("sh", "-c", "printf READY; read a; printf DONE; read b"));
    var tracking =
        new CwdProbe.Tracking(
            () -> Optional.of(probed.get()),
            "/home/dev/workspace",
            Duration.ofMillis(40),
            Duration.ofMillis(80));
    try (var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir,
            files.ring(),
            64 * 1024,
            80,
            24,
            tracking)) {
      var client = new Collector();
      var id =
          session.attach(
              new PtySession.AttachRequest(
                  client,
                  true,
                  "uday",
                  "",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_CWD),
                  0,
                  null));
      client.awaitFrame(PtyMessage.WriterChanged.class);
      var initial = List.copyOf(client.messages);
      var endIdx = initial.indexOf(new PtyMessage.ReplayEnd());
      assertTrue(endIdx > 1, initial.toString());
      assertEquals(
          new PtyMessage.Cwd("/home/dev/workspace"), initial.get(endIdx - 1), initial.toString());

      probed.set(new CwdProbe.Reading("/home/dev/workspace/packages/web", true));
      session.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      client.awaitOutput("DONE");
      awaitCondition(
          () -> client.messages.contains(new PtyMessage.Cwd("/home/dev/workspace/packages/web")),
          "mocked container probe broadcasts updated Cwd");
    }
  }

  @Test
  void detachedSessionDoesNotProbeDuringStreamingAndProbesOnceQuietForProgramUpdates()
      throws Exception {
    var probeCalls = new java.util.concurrent.atomic.AtomicInteger();
    var programEvents = new java.util.concurrent.atomic.AtomicInteger();
    var files = SessionFiles.in(dir, "cwd-detached");
    var stopStreaming = dir.resolve("cwd-detached.stop");
    var origin =
        new PtySession.Origin(
            "cwd-detached", "inst-cwd-detached", "uday", "acme", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(
        List.of(
            "sh",
            "-c",
            "printf READY; read a; printf GO; while [ ! -f \"$1\" ]; do printf 'tick\\n'; sleep 0.02; done; printf FIN; read b",
            "sh",
            stopStreaming.toString()));
    var tracking =
        new CwdProbe.Tracking(
            () -> {
              probeCalls.incrementAndGet();
              return Optional.of(
                  new CwdProbe.Reading(
                      "/home/dev/workspace/after-detach",
                      true,
                      new PtyMessage.Program("node", "codex")));
            },
            "/home/dev/workspace",
            Duration.ofMillis(400),
            Duration.ofMillis(450));
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin o) {}

          @Override
          public void sessionAttached(PtySession.Origin o, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin o, String reason) {}

          @Override
          public void programChanged(PtySession.Origin o) {
            programEvents.incrementAndGet();
          }
        };
    try (var session =
        PtySession.start(
            origin,
            events,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir,
            files.ring(),
            64 * 1024,
            80,
            24,
            tracking)) {
      var first = new Collector();
      var firstId = session.attach(first, true, "uday");
      first.awaitOutput("READY");
      // Confirm streaming loop started before detaching so there is no startup scheduling gap.
      session.input(firstId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      first.awaitOutput("GO");
      session.detach(firstId);
      // Continuous streaming (~20ms ticks << 400ms settle) defers probing past the settle span.
      Thread.sleep(450);
      assertEquals(0, probeCalls.get(), "continuous streaming must defer probe until quiet");

      // Stop streaming so output goes quiet while detached; quiet probe updates Cwd + Program +
      // event.
      Files.writeString(stopStreaming, "stop");
      awaitCondition(
          () ->
              new PtyMessage.Program("node", "codex").equals(session.lastProgram())
                  && "/home/dev/workspace/after-detach".equals(session.lastCwd())
                  && programEvents.get() == 1,
          "detached quiet settle probes updated Cwd, Program, and programChanged event");
      assertTrue(probeCalls.get() >= 1, "detached quiet settle must run probe once quiet");

      var reattached = new Collector();
      session.attach(
          new PtySession.AttachRequest(
              reattached,
              true,
              "uday",
              "",
              true,
              true,
              PtyMessage.Attach.NO_RESUME,
              Set.of(PtyMessage.Attach.READ_CWD, PtyMessage.Attach.READ_PROGRAM),
              0,
              null));
      reattached.awaitFrame(PtyMessage.WriterChanged.class);
      var frames = List.copyOf(reattached.messages);
      var endIdx = frames.indexOf(new PtyMessage.ReplayEnd());
      assertTrue(endIdx >= 3, frames.toString());
      assertEquals(new PtyMessage.Cwd("/home/dev/workspace/after-detach"), frames.get(endIdx - 2));
      assertEquals(new PtyMessage.Program("node", "codex"), frames.get(endIdx - 1));
    }
  }

  /**
   * I24: Clients that do not advertise {@link PtyMessage.Attach#READ_CWD} (default legacy attach,
   * empty reads, or unknown reads) receive zero {@link PtyMessage.Cwd} frames during attach replay,
   * slow-client resync, and live CWD changes, while a sibling client advertising {@code "cwd"} on
   * the same session receives them all, and CWD tracking/persistence still updates while only
   * legacy clients are attached.
   */
  @Test
  void cwdFramesAreDeliveredOnlyToSubscribersAdvertisingCwdAcrossAttachResyncAndLiveUpdates()
      throws Exception {
    var probed = new AtomicReference<>(new CwdProbe.Reading("/home/dev/workspace", true));
    var files = SessionFiles.in(dir, "cwd-gated");
    var origin =
        new PtySession.Origin("cwd-gated", "inst-cwd-gated", "uday", "acme", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(
        List.of(
            "sh",
            "-c",
            "printf READY; read a; printf STEP1; read b; head -c 400000 /dev/zero | tr '\\0' x;"
                + " printf BURST-END; read c"));
    var tracking =
        new CwdProbe.Tracking(
            () -> Optional.of(probed.get()),
            "/home/dev/workspace",
            Duration.ofMillis(30),
            Duration.ofMillis(50));
    try (var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir,
            files.ring(),
            1024 * 1024,
            80,
            24,
            1,
            tracking)) {
      // Legacy client (default attach, no reads) attaches alone and triggers a CWD change.
      var legacy = new Collector();
      var legacyId = session.attach(legacy, true, "uday");
      legacy.awaitFrame(PtyMessage.WriterChanged.class);
      legacy.awaitOutput("READY");
      assertTrue(
          legacy.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "legacy attach must receive zero Cwd frames on replay: " + legacy.messages);

      probed.set(new CwdProbe.Reading("/home/dev/workspace/from-legacy", true));
      session.input(legacyId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      legacy.awaitOutput("STEP1");
      awaitCondition(
          () -> "/home/dev/workspace/from-legacy".equals(session.lastCwd()),
          "cwd watcher still tracks CWD even when only a legacy client is attached");
      awaitCondition(
          () -> {
            try {
              return "/home/dev/workspace/from-legacy"
                  .equals(SessionMeta.read(files.meta()).lastCwd());
            } catch (IOException ignored) {
              return false;
            }
          },
          "SessionMeta still persists lastCwd while only a legacy client is attached");
      assertTrue(
          legacy.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "legacy client must receive zero Cwd frames on live update: " + legacy.messages);

      // Sibling clients on the same session: empty reads, unknown reads, and cwd-capable.
      var emptyReads = new Collector();
      session.attach(
          new PtySession.AttachRequest(
              emptyReads,
              false,
              "uday",
              "",
              false,
              true,
              PtyMessage.Attach.NO_RESUME,
              Set.of(),
              0,
              null));
      emptyReads.awaitFrame(PtyMessage.WriterChanged.class);
      assertTrue(
          emptyReads.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "empty reads receives zero Cwd frames: " + emptyReads.messages);

      var unknownReads = new Collector();
      session.attach(
          new PtySession.AttachRequest(
              unknownReads,
              false,
              "uday",
              "",
              false,
              true,
              PtyMessage.Attach.NO_RESUME,
              Set.of("something-else"),
              0,
              null));
      unknownReads.awaitFrame(PtyMessage.WriterChanged.class);
      assertTrue(
          unknownReads.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "unknown reads receives zero Cwd frames: " + unknownReads.messages);

      var capable = new Collector();
      session.attach(
          new PtySession.AttachRequest(
              capable,
              false,
              "uday",
              "",
              false,
              true,
              PtyMessage.Attach.NO_RESUME,
              Set.of(PtyMessage.Attach.READ_CWD),
              0,
              null));
      capable.awaitFrame(PtyMessage.WriterChanged.class);
      assertTrue(
          capable.messages.contains(new PtyMessage.Cwd("/home/dev/workspace/from-legacy")),
          "cwd-capable sibling immediately gets persisted latest Cwd on attach replay: "
              + capable.messages);

      // Force slow-client resync on BOTH legacy and cwd-capable subscribers simultaneously, plus
      // trigger a live CWD change right after the burst.
      var legacyGate = new CountDownLatch(1);
      var capableGate = new CountDownLatch(1);
      legacy.gate = legacyGate;
      capable.gate = capableGate;
      probed.set(new CwdProbe.Reading("/home/dev/workspace/after-burst", true));
      session.input(legacyId, 2, "\n".getBytes(StandardCharsets.UTF_8));
      awaitCondition(
          () -> session.journaledBytes() >= 300_000,
          "burst overflows queueCapacity=1 for both gated subscribers");
      legacy.gate = null;
      capable.gate = null;
      legacyGate.countDown();
      capableGate.countDown();

      legacy.awaitOutput("BURST-END");
      capable.awaitOutput("BURST-END");
      awaitCondition(
          () -> legacy.saw(PtyMessage.Continued.class) && capable.saw(PtyMessage.Continued.class),
          "both subscribers undergo resync");
      awaitCondition(
          () -> capable.messages.contains(new PtyMessage.Cwd("/home/dev/workspace/after-burst")),
          "cwd-capable subscriber receives live Cwd after burst");

      assertTrue(
          legacy.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "legacy client receives ZERO Cwd frames across attach, resync, and live update: "
              + legacy.messages);
      assertTrue(
          emptyReads.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "empty-reads client receives ZERO Cwd frames across live update: " + emptyReads.messages);
      assertTrue(
          unknownReads.messages.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "unknown-reads client receives ZERO Cwd frames across live update: "
              + unknownReads.messages);
      var capableSnapshot = List.copyOf(capable.messages);
      var capableAfterContinued =
          capableSnapshot.subList(
              capableSnapshot.indexOf(new PtyMessage.Continued()), capableSnapshot.size());
      assertTrue(
          capableAfterContinued.stream().anyMatch(PtyMessage.Cwd.class::isInstance),
          "cwd-capable subscriber receives Cwd during resync/after continued: "
              + capableAfterContinued);
    }
  }

  /**
   * I25: {@link PtySession#resize} refuses out-of-range dimensions as defense in depth, accepts the
   * exact {@code 1..1000} x {@code 1..500} boundaries, and {@link PtySession#resume} heals
   * out-of-range persisted geometry left by an older host.
   */
  @Test
  void resizeRefusesOutOfRangeDimensionsAndResumeHealsPoisonedMetaGeometry() throws Exception {
    var files = SessionFiles.in(dir, "resize-bounds");
    var origin =
        new PtySession.Origin("resize-bounds", "inst-resize-bounds", "uday", "", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(List.of("sh", "-c", "printf UP; read a"));
    var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir,
            files.ring(),
            64 * 1024,
            80,
            24);
    try {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitFrame(PtyMessage.WriterChanged.class);
      var observer = new Collector();
      session.attach(observer, false, "uday");
      observer.awaitFrame(PtyMessage.WriterChanged.class);

      for (var bad :
          List.of(
              new int[] {0, 0},
              new int[] {-1, 24},
              new int[] {80, 0},
              new int[] {1001, 24},
              new int[] {80, 501})) {
        assertFalse(
            session.resize(writerId, bad[0], bad[1]),
            "out-of-range resize " + bad[0] + "x" + bad[1] + " must be refused");
      }
      assertEquals(80, session.meta().cols());
      assertEquals(24, session.meta().rows());
      assertEquals(
          List.of(new PtyMessage.Resized(80, 24)),
          observer.messages.stream().filter(PtyMessage.Resized.class::isInstance).toList(),
          "out-of-range resizes must not broadcast Resized");

      assertTrue(session.resize(writerId, 1, 1));
      observer.awaitMessage(new PtyMessage.Resized(1, 1));
      assertEquals(1, session.meta().cols());
      assertEquals(1, session.meta().rows());

      assertTrue(session.resize(writerId, 1000, 500));
      observer.awaitMessage(new PtyMessage.Resized(1000, 500));
      assertEquals(1000, session.meta().cols());
      assertEquals(500, session.meta().rows());

      // Handoff and simulate a poisoned 0x0 sidecar left by an older host -> resume heals to 80x24.
      var masterFd = session.handoff();
      session = null;
      var saved = SessionMeta.read(files.meta());
      var poisonedZero =
          new SessionMeta(
              saved.origin(),
              saved.cwd(),
              0,
              0,
              saved.writerFde(),
              saved.writerId(),
              saved.childPid(),
              saved.createdAt(),
              saved.hostVersion(),
              saved.everAttached(),
              saved.lastCwd());
      poisonedZero.write(files.meta());
      try (var healed =
          PtySession.resume(
              SessionMeta.read(files.meta()),
              PtyEvents.NONE,
              Pty.adopt(masterFd),
              RingJournal.open(files.ring(), 64 * 1024),
              files,
              SdNotify.NONE)) {
        assertEquals(80, healed.meta().cols());
        assertEquals(24, healed.meta().rows());
        assertEquals(80, SessionMeta.read(files.meta()).cols());
        assertEquals(24, SessionMeta.read(files.meta()).rows());
        var client = new Collector();
        healed.attach(client, true, "uday");
        client.awaitFrame(PtyMessage.WriterChanged.class);
        assertEquals(new PtyMessage.Resized(80, 24), client.messages.peek());

        // Also verify oversized sidecar dimensions clamp cleanly to 1000x500 on resume.
        var fd2 = healed.handoff();
        var oversized =
            new SessionMeta(
                saved.origin(),
                saved.cwd(),
                2000,
                900,
                saved.writerFde(),
                saved.writerId(),
                saved.childPid(),
                saved.createdAt(),
                saved.hostVersion(),
                saved.everAttached(),
                saved.lastCwd());
        try (var clamped =
            PtySession.resume(
                oversized,
                PtyEvents.NONE,
                Pty.adopt(fd2),
                RingJournal.open(files.ring(), 64 * 1024),
                files,
                SdNotify.NONE)) {
          assertEquals(1000, clamped.meta().cols());
          assertEquals(500, clamped.meta().rows());
        }
      }
    } finally {
      if (session != null) {
        session.close();
      }
    }
  }

  /**
   * I26: records real multi-client session geometry wire sequences under {@code
   * clients/SailKit/Tests/Goldens/session-size/}: observer attach sees the writer's {@code 110x32}
   * geometry, replay, and writer status; a valid non-writer resize is silently ignored; after
   * taking the keyboard and resizing to {@code 56x20}, the new writer sees only {@code
   * WriterChanged} (never an echoed {@code Resized}) while the displaced writer sees {@code
   * WriterChanged} followed by {@code Resized(56, 20)}.
   */
  @Test
  void multiClientSessionGeometryAttachAndTakeoverMatchesRecordedGoldens() throws Exception {
    try (var session =
        PtySession.start(
            origin("t", "uday", "acme"),
            PtyEvents.NONE,
            sh("printf READY; exec sleep 60"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("t.ring"),
            64 * 1024,
            110,
            32)) {
      assertEquals(110, session.meta().cols());
      assertEquals(32, session.meta().rows());

      var writerA = new Collector();
      session.attach(writerA, true, "uday", "client-a", true, true, PtyMessage.Attach.NO_RESUME);
      writerA.awaitOutput("READY");
      writerA.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(5L, session.journaledBytes());
      writerA.messages.clear();

      // Client B attaches while A holds the keyboard (write=true, takes=false -> observer).
      var clientB = new Collector();
      var bId =
          session.attach(
              clientB, true, "uday", "client-b", false, true, PtyMessage.Attach.NO_RESUME);
      clientB.awaitFrame(PtyMessage.WriterChanged.class);
      var observerAttach = List.copyOf(clientB.messages);
      assertEquals(
          wires(
              new PtyMessage.Resized(110, 32),
              new PtyMessage.ReplayBegin(true, false, 5L),
              new PtyMessage.Output(-1, "READY".getBytes(StandardCharsets.UTF_8)),
              new PtyMessage.ReplayEnd(),
              new PtyMessage.WriterChanged("uday", false)),
          wires(observerAttach.toArray(PtyMessage[]::new)),
          "observer attach frames must match the attach order contract");
      clientB.messages.clear();

      // Non-writer resize is silently ignored: zero frames queued, geometry stays 110x32.
      assertFalse(session.resize(bId, 56, 20), "valid non-writer resize must be silently ignored");
      assertEquals(110, session.meta().cols());
      assertEquals(32, session.meta().rows());

      // Client B takes the keyboard, then resizes the PTY to its own view (56x20).
      assertTrue(session.takeWrite(bId, "uday"));
      writerA.awaitMessage(new PtyMessage.WriterChanged("uday", false));
      clientB.awaitMessage(new PtyMessage.WriterChanged("uday", true));

      assertTrue(session.resize(bId, 56, 20));
      writerA.awaitMessage(new PtyMessage.Resized(56, 20));
      assertEquals(56, session.meta().cols());
      assertEquals(20, session.meta().rows());

      var clientBAfterTakeover = List.copyOf(clientB.messages);
      var writerAAfterTakeover = List.copyOf(writerA.messages);
      assertEquals(
          wires(new PtyMessage.WriterChanged("uday", true)),
          wires(clientBAfterTakeover.toArray(PtyMessage[]::new)),
          "new writer receives WriterChanged only and never an echoed Resized");
      assertEquals(
          wires(new PtyMessage.WriterChanged("uday", false), new PtyMessage.Resized(56, 20)),
          wires(writerAAfterTakeover.toArray(PtyMessage[]::new)),
          "displaced writer receives WriterChanged followed by Resized(56, 20)");

      var markedResizeFrames = recordMarkedWriterResize();

      GoldenFiles.check(
          Path.of("..", "clients", "SailKit", "Tests", "Goldens", "session-size"),
          new TreeMap<>(
              Map.of(
                  "observer-attach.json",
                  framesGoldenJson(observerAttach),
                  "client-b-after-takeover.json",
                  framesGoldenJson(clientBAfterTakeover),
                  "writer-a-after-takeover.json",
                  framesGoldenJson(writerAAfterTakeover),
                  "writer-resize-marked.json",
                  framesGoldenJson(markedResizeFrames))));
    }
  }

  /**
   * M3: records a writer attached with {@link PtyMessage.Attach#READ_RESIZE_MARK} resizing a live
   * PTY from {@code 110x32} to {@code 56x20}. Pre-resize output ({@code BEFORE}) lands strictly
   * before {@code Resized(56, 20)} in the writer's stream, and post-SIGWINCH output ({@code AFTER})
   * lands strictly after it.
   */
  private List<PtyMessage> recordMarkedWriterResize() throws Exception {
    var script =
        "stty -echo; pid='';"
            + " trap 'kill \"$pid\" 2>/dev/null || :' EXIT;"
            + " trap 'kill \"$pid\" 2>/dev/null || :; exit 0' HUP TERM;"
            + " trap 'printf \"AFTER\"' WINCH;"
            + " printf 'READY';"
            + " read _;"
            + " sleep 30 & pid=$!;"
            + " printf 'BEFORE';"
            + " while :; do wait \"$pid\" || :; kill \"$pid\" 2>/dev/null || :; sleep 30 & pid=$!; done";
    try (var marked =
        PtySession.start(
            origin("marked", "uday", "acme"),
            PtyEvents.NONE,
            sh(script),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("marked.ring"),
            64 * 1024,
            110,
            32)) {
      var writer = new Collector();
      var writerId =
          marked.attach(
              new PtySession.AttachRequest(
                  writer,
                  true,
                  "uday",
                  "client-marked",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_RESIZE_MARK),
                  0,
                  null));
      writer.awaitOutput("READY");
      writer.awaitFrame(PtyMessage.WriterChanged.class);
      writer.messages.clear();

      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          marked.input(writerId, 1L, "\n".getBytes(StandardCharsets.UTF_8)));
      writer.awaitOutput("BEFORE");

      assertTrue(marked.resize(writerId, 56, 20));
      writer.awaitMessage(new PtyMessage.Resized(56, 20));
      writer.awaitOutput("AFTER");

      var recorded = List.copyOf(writer.messages);
      assertEquals(
          wires(
              new PtyMessage.Output(1L, "BEFORE".getBytes(StandardCharsets.UTF_8)),
              new PtyMessage.Resized(56, 20),
              new PtyMessage.Output(1L, "AFTER".getBytes(StandardCharsets.UTF_8))),
          wires(recorded.toArray(PtyMessage[]::new)),
          "writer with resize_mark must see BEFORE, Resized(56, 20), AFTER in exact causal order");
      return recorded;
    }
  }

  /**
   * M3: when {@link PtyMessage.Attach#READ_RESIZE_MARK} is advertised, size-changing resizes place
   * {@code Resized} in the writer's stream between pre-resize and post-resize output, while a
   * same-size {@code Resize} (I27) still delivers {@code SIGWINCH} without emitting a redundant
   * {@code Resized}.
   */
  @Test
  void resizeMarkOrdersPreAndPostOutputAroundResizedAndSkipsSameSizeWinch() throws Exception {
    var script =
        "stty -echo; pid=''; n=0;"
            + " trap 'kill \"$pid\" 2>/dev/null || :' EXIT;"
            + " trap 'kill \"$pid\" 2>/dev/null || :; exit 0' HUP TERM;"
            + " trap 'n=$((n+1)); printf \"WINCH:%d\\n\" \"$n\"' WINCH;"
            + " sleep 30 & pid=$!;"
            + " printf 'READY\\n';"
            + " while :; do wait \"$pid\" || :; kill \"$pid\" 2>/dev/null || :; sleep 30 & pid=$!; done";
    try (var session = session(script)) {
      var writer = new Collector();
      var writerId =
          session.attach(
              new PtySession.AttachRequest(
                  writer,
                  true,
                  "uday",
                  "client-m3",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_RESIZE_MARK),
                  0,
                  null));
      writer.awaitOutput("READY");
      writer.awaitFrame(PtyMessage.WriterChanged.class);
      writer.messages.clear();

      // Same-size resize (80x24) triggers WINCH:1 (I27) without emitting Resized even with
      // resize_mark.
      assertTrue(session.resize(writerId, 80, 24));
      writer.awaitOutput("WINCH:1");
      assertFalse(
          writer.messages.stream().anyMatch(PtyMessage.Resized.class::isInstance),
          "same-size resize must not emit Resized even when resize_mark is advertised: "
              + writer.messages);
      writer.messages.clear();

      // Size-changing resize (96x30) emits Resized(96, 30) strictly before WINCH:2 output.
      assertTrue(session.resize(writerId, 96, 30));
      writer.awaitMessage(new PtyMessage.Resized(96, 30));
      writer.awaitOutput("WINCH:2");
      var frames = List.copyOf(writer.messages);
      var resizedIdx = frames.indexOf(new PtyMessage.Resized(96, 30));
      var winchIdx = -1;
      for (var i = 0; i < frames.size(); i++) {
        if (frames.get(i) instanceof PtyMessage.Output out
            && new String(out.bytes(), StandardCharsets.UTF_8).contains("WINCH:2")) {
          winchIdx = i;
          break;
        }
      }
      assertTrue(
          resizedIdx >= 0 && winchIdx > resizedIdx,
          "Resized(96, 30) must precede post-SIGWINCH output WINCH:2: " + frames);
    }
  }

  /**
   * M3 pre-resize drain & teardown safety: proves that bytes already written into the PTY master
   * before {@code resize()} runs are drained and emitted strictly before {@code Resized(cols,
   * rows)} (even when {@code resize()} fires immediately behind a burst of pre-resize output), and
   * that calling {@code resize()} after the session ends returns {@code false} cleanly without
   * throwing {@code IOException}.
   */
  @Test
  void preResizeDrainFlushesBufferedBytesBeforeResizedAndResizeAfterEndReturnsFalse()
      throws Exception {
    var script =
        "stty -echo; pid='';"
            + " trap 'kill \"$pid\" 2>/dev/null || :' EXIT;"
            + " trap 'kill \"$pid\" 2>/dev/null || :; exit 0' HUP TERM;"
            + " trap 'printf \"POST_WINCH\\n\"; exit 0' WINCH;"
            + " printf 'READY\\n';"
            + " read _;"
            + " i=0; while [ \"$i\" -lt 40 ]; do printf 'PRE_%02d\\n' \"$i\"; i=$((i+1)); done;"
            + " sleep 30 & pid=$!;"
            + " while :; do wait \"$pid\" || :; kill \"$pid\" 2>/dev/null || :; sleep 30 & pid=$!; done";
    try (var session = session(script)) {
      var writer = new Collector();
      var writerId =
          session.attach(
              new PtySession.AttachRequest(
                  writer,
                  true,
                  "uday",
                  "client-drain",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_RESIZE_MARK),
                  0,
                  null));
      writer.awaitOutput("READY");
      writer.awaitFrame(PtyMessage.WriterChanged.class);
      writer.messages.clear();

      // Trigger the burst of PRE_00..PRE_39 lines, wait briefly so lines enter the PTY kernel
      // buffer, then resize while output is in flight.
      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          session.input(writerId, 1L, "\n".getBytes(StandardCharsets.UTF_8)));
      writer.awaitOutput("PRE_00");
      assertTrue(session.resize(writerId, 56, 20));
      writer.awaitFrame(PtyMessage.SessionEnded.class);

      var before = new StringBuilder();
      var after = new StringBuilder();
      var sawResized = false;
      for (var msg : List.copyOf(writer.messages)) {
        if (msg instanceof PtyMessage.Resized r && r.cols() == 56 && r.rows() == 20) {
          sawResized = true;
        } else if (msg instanceof PtyMessage.Output out) {
          (sawResized ? after : before).append(new String(out.bytes(), StandardCharsets.UTF_8));
        }
      }
      assertTrue(sawResized, "expected Resized(56, 20) marker in writer stream");
      assertTrue(
          before.toString().contains("PRE_00"),
          "pre-resize output must appear before Resized: before=" + before);
      assertTrue(
          after.toString().contains("POST_WINCH"),
          "post-SIGWINCH output must appear after Resized: after=" + after);
      assertFalse(
          before.toString().contains("POST_WINCH"),
          "post-SIGWINCH output must never appear before Resized: before=" + before);

      // Resizing directly on an ended PtySession still throws IOException (I27 contract).
      assertThrows(IOException.class, () -> session.resize(writerId, 80, 24));
    }
  }

  /**
   * M3 wake-probe guarantee: repeating {@code Presence(shown)} equal to the client's current state
   * is a strict no-op — returns {@code false}, emits zero {@code attachmentChanged} events, emits
   * zero {@code WriterChanged} frames, and leaves unread attention untouched.
   */
  @Test
  void presenceRepeatingCurrentStateIsAStrictNoOp() throws Exception {
    var attachmentEvents = new AtomicInteger();
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {}

          @Override
          public void attachmentChanged(PtySession.Origin origin) {
            attachmentEvents.incrementAndGet();
          }
        };
    try (var session =
        PtySession.start(
            origin("probe", "uday", "acme"),
            events,
            sh(
                "printf '\\033]7501;state=blocked:kind=question:msg=UmVhZHk/\\007READY\\n'; exec sleep 60"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("probe.ring"),
            64 * 1024,
            80,
            24)) {
      // Wait for unattached session to observe OSC 7501 attention.
      var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
      while (session.lastAttention().kind().isEmpty() && System.nanoTime() < deadline) {
        Thread.sleep(10);
      }
      assertFalse(
          session.lastAttention().kind().isEmpty(), "expected unread attention before attach");

      // Attach parked (shown=false): preserves unread attention, emits no attachmentChanged.
      var parked = new Collector();
      var parkedId =
          session.attach(parked, true, "uday", "phone", true, false, PtyMessage.Attach.NO_RESUME);
      parked.awaitFrame(PtyMessage.WriterChanged.class);
      parked.messages.clear();
      assertEquals(0, attachmentEvents.get());
      assertFalse(session.lastAttention().kind().isEmpty());

      // Repeating Presence(false) while already parked is a pure no-op.
      assertFalse(session.presence(parkedId, false));
      assertEquals(0, attachmentEvents.get());
      assertFalse(
          session.lastAttention().kind().isEmpty(),
          "no-op parked presence must not clear attention");
      assertTrue(parked.messages.isEmpty(), "no-op parked presence must emit no frames");

      // Transition parked -> shown clears attention, grants write, and emits one attachmentChanged.
      assertTrue(session.presence(parkedId, true));
      parked.awaitMessage(new PtyMessage.WriterChanged("uday", true));
      assertEquals(1, attachmentEvents.get());
      assertTrue(session.lastAttention().kind().isEmpty());
      parked.messages.clear();

      // Repeating Presence(true) while already shown (wake probe) is a pure no-op.
      assertFalse(session.presence(parkedId, true));
      assertEquals(1, attachmentEvents.get());
      assertTrue(session.isWriter(parkedId));
      assertTrue(parked.messages.isEmpty(), "no-op shown presence must emit no frames");
    }
  }

  /**
   * I27: a writer's same-size {@code Resize(80, 24)} explicitly delivers {@code SIGWINCH} to the
   * foreground child without broadcasting a redundant {@code Resized} to attached observers, while
   * a non-writer's same-size {@code Resize} does neither.
   */
  @Test
  void writerSameSizeResizeDeliversSigwinchWithoutRedundantResizedAndIgnoresNonWriter()
      throws Exception {
    var script =
        "pid=''; n=0;"
            + " trap 'kill \"$pid\" 2>/dev/null || :' EXIT;"
            + " trap 'kill \"$pid\" 2>/dev/null || :; exit 0' HUP TERM;"
            + " trap 'n=$((n+1)); printf \"WINCH:%d\\n\" \"$n\"' WINCH;"
            + " sleep 30 & pid=$!;"
            + " printf 'READY\\n';"
            + " while :; do wait \"$pid\" || :; kill \"$pid\" 2>/dev/null || :; sleep 30 & pid=$!; done";
    try (var session = session(script)) {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("READY");
      writer.awaitFrame(PtyMessage.WriterChanged.class);

      var observer = new Collector();
      var observerId = session.attach(observer, false, "mady");
      observer.awaitFrame(PtyMessage.WriterChanged.class);
      observer.messages.clear();

      // Non-writer same-size resize returns false and raises no SIGWINCH.
      assertFalse(session.resize(observerId, 80, 24));

      // Writer same-size resize returns true, delivers WINCH:1 (proving non-writer did not raise
      // one), and does not broadcast a redundant Resized to the observer.
      assertTrue(session.resize(writerId, 80, 24));
      writer.awaitOutput("WINCH:1");
      observer.awaitOutput("WINCH:1");
      assertFalse(
          observer.messages.stream().anyMatch(PtyMessage.Resized.class::isInstance),
          "same-size resize must not broadcast redundant Resized: " + observer.messages);

      // A subsequent size-changing resize still broadcasts Resized to the observer.
      assertTrue(session.resize(writerId, 96, 30));
      observer.awaitMessage(new PtyMessage.Resized(96, 30));
      assertEquals(96, session.meta().cols());
      assertEquals(30, session.meta().rows());
    }
  }

  /**
   * I27: the optional {@code sameSizeWinch} hook fires strictly on a live session's writer
   * same-size {@code Resize} — never on size-changing {@code Resize}, non-writer {@code Resize}, or
   * an ended session.
   */
  @Test
  void sameSizeWinchHookFiresOnlyOnLiveWriterSameSizeResize() throws Exception {
    var hookCalls = new AtomicInteger();
    var files = SessionFiles.in(dir, "winch-hook");
    var session =
        PtySession.start(
            origin("winch-hook", "uday", "acme"),
            PtyEvents.NONE,
            sh("printf READY; read go; exit 0"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            files,
            64 * 1024,
            80,
            24,
            "0.42.0",
            SdNotify.NONE,
            CwdProbe.Tracking.NONE,
            hookCalls::incrementAndGet);
    try {
      var writer = new Collector();
      var writerId = session.attach(writer, true, "uday");
      writer.awaitOutput("READY");
      writer.awaitFrame(PtyMessage.WriterChanged.class);

      var observer = new Collector();
      var observerId = session.attach(observer, false, "mady");
      observer.awaitFrame(PtyMessage.WriterChanged.class);

      // Non-writer same-size resize -> no hook.
      assertFalse(session.resize(observerId, 80, 24));
      assertEquals(0, hookCalls.get());

      // Writer size-changing resize -> no hook.
      assertTrue(session.resize(writerId, 100, 30));
      assertEquals(0, hookCalls.get());

      // Writer same-size resize at new size -> hook fires once.
      assertTrue(session.resize(writerId, 100, 30));
      assertEquals(1, hookCalls.get());

      // End session, then verify resize fails and hook does not fire.
      session.input(writerId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      assertTrue(writer.ended.await(10, TimeUnit.SECONDS), "session ended");
      assertThrows(IOException.class, () -> session.resize(writerId, 100, 30));
      assertEquals(1, hookCalls.get());
    } finally {
      session.close();
    }
  }

  @Test
  void programFramesAreCapabilityGatedPersistedAcrossHandoffAndTrackDetachedExit()
      throws Exception {
    var probed =
        new java.util.concurrent.atomic.AtomicReference<>(
            new CwdProbe.Reading("/home/dev/workspace", true, PtyMessage.Program.NONE));
    var programEvents = new java.util.concurrent.atomic.AtomicInteger();
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin o) {}

          @Override
          public void sessionAttached(PtySession.Origin o, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin o, String reason) {}

          @Override
          public void programChanged(PtySession.Origin o) {
            programEvents.incrementAndGet();
          }
        };
    var files = SessionFiles.in(dir, "prog-gated");
    var origin =
        new PtySession.Origin("prog-gated", "inst-prog-gated", "uday", "acme", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(
        List.of(
            "sh",
            "-c",
            "printf READY; read a; printf LAUNCHED; sleep 0.35; printf PROMPT; read b"));
    var tracking =
        new CwdProbe.Tracking(
            () -> Optional.of(probed.get()),
            "/home/dev/workspace",
            Duration.ofMillis(30),
            Duration.ofMillis(40));

    var session =
        PtySession.start(
            origin,
            events,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir,
            files,
            64 * 1024,
            80,
            24,
            "0.84.13",
            SdNotify.NONE,
            tracking);
    PtySession resumed = null;
    try {
      var cwdOnly = new Collector();
      var cwdOnlyId =
          session.attach(
              new PtySession.AttachRequest(
                  cwdOnly,
                  true,
                  "uday",
                  "",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_CWD),
                  0,
                  null));
      cwdOnly.awaitOutput("READY");
      cwdOnly.awaitFrame(PtyMessage.WriterChanged.class);

      var progClient = new Collector();
      var progId =
          session.attach(
              new PtySession.AttachRequest(
                  progClient,
                  false,
                  "mady",
                  "",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_CWD, PtyMessage.Attach.READ_PROGRAM),
                  0,
                  null));
      progClient.awaitFrame(PtyMessage.WriterChanged.class);
      awaitCondition(
          () -> progClient.messages.contains(PtyMessage.Program.NONE),
          "initial startup probe observes shell in front without firing programChanged");
      assertEquals(0, programEvents.get(), "plain shell startup must not fire programChanged");

      // User starts claude via node: Program("node", "claude") broadcasts only to "program" client.
      probed.set(
          new CwdProbe.Reading(
              "/home/dev/workspace", false, new PtyMessage.Program("node", "claude")));
      session.input(cwdOnlyId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      cwdOnly.awaitOutput("LAUNCHED");
      awaitCondition(
          () -> progClient.messages.contains(new PtyMessage.Program("node", "claude")),
          "program-capable subscriber receives live Program frame");
      // The session tells its events after it has let go of its lock, so the frame comes first.
      awaitCondition(() -> programEvents.get() == 1, "programChanged fired on NONE -> claude");
      assertEquals(new PtyMessage.Program("node", "claude"), session.lastProgram());
      assertTrue(
          cwdOnly.messages.stream().noneMatch(PtyMessage.Program.class::isInstance),
          "cwd-only client must receive zero Program frames: " + cwdOnly.messages);
      awaitCondition(
          () -> {
            try {
              return new PtyMessage.Program("node", "claude")
                  .equals(SessionMeta.read(files.meta()).lastProgram());
            } catch (IOException e) {
              return false;
            }
          },
          "SessionMeta persists lastProgram");

      // Hand off to a successor host while detached and let the program exit with zero typing.
      session.detach(cwdOnlyId);
      session.detach(progId);
      var fd = session.handoff();
      var meta = SessionMeta.read(files.meta());
      assertEquals(new PtyMessage.Program("node", "claude"), meta.lastProgram());
      resumed =
          PtySession.resume(
              meta,
              events,
              Pty.adopt(fd),
              RingJournal.open(files.ring(), 64 * 1024),
              files,
              SdNotify.NONE,
              tracking);

      // Client attaching right after handoff immediately gets persisted Program before ReplayEnd.
      var afterHandoff = new Collector();
      var afterId =
          resumed.attach(
              new PtySession.AttachRequest(
                  afterHandoff,
                  false,
                  "uday",
                  "",
                  true,
                  true,
                  PtyMessage.Attach.NO_RESUME,
                  Set.of(PtyMessage.Attach.READ_PROGRAM),
                  0,
                  null));
      afterHandoff.awaitFrame(PtyMessage.WriterChanged.class);
      var handoffFrames = List.copyOf(afterHandoff.messages);
      var endIdx = handoffFrames.indexOf(new PtyMessage.ReplayEnd());
      assertTrue(endIdx >= 2, handoffFrames.toString());
      assertEquals(new PtyMessage.Program("node", "claude"), handoffFrames.get(endIdx - 1));
      resumed.detach(afterId);

      // Now program exits while detached (zero typing, only shell prompt output).
      probed.set(new CwdProbe.Reading("/home/dev/workspace", true, PtyMessage.Program.NONE));
      var resumedFinal = resumed;
      awaitCondition(
          () -> PtyMessage.Program.NONE.equals(resumedFinal.lastProgram()),
          "detached exit after handoff transitions lastProgram back to NONE");
      awaitCondition(() -> programEvents.get() == 2, "programChanged fired on claude -> NONE");
    } finally {
      if (resumed != null) {
        resumed.close();
      } else {
        session.close();
      }
    }
  }

  /**
   * L1/L2: unattached output raises unread attention and persists it in {@link SessionMeta}; parked
   * attachments neither clear nor suppress it; transitioning to shown clears it and suppresses
   * further signals while shown; detached {@code OSC 7501;?} queries receive an automatic host
   * reply; and {@link PtySession#handoff}/{@link PtySession#resume} keeps persisted attention
   * without replaying old bells from the ring journal.
   */
  @Test
  void attentionTracksUnattachedAndParkedOutputClearsOnShownAnswers7501QueryAndSurvivesHandoff()
      throws Exception {
    var attentionEvents = new java.util.concurrent.atomic.AtomicInteger();
    var events =
        new PtyEvents() {
          @Override
          public void sessionStarted(PtySession.Origin origin) {}

          @Override
          public void sessionAttached(PtySession.Origin origin, String fde) {}

          @Override
          public void sessionEnded(PtySession.Origin origin, String reason) {}

          @Override
          public void attentionChanged(PtySession.Origin origin) {
            attentionEvents.incrementAndGet();
          }
        };
    var files = SessionFiles.in(dir, "attn-life");
    var origin =
        new PtySession.Origin("attn-life", "inst-attn-life", "uday", "acme", "", List.of("sh"));
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(
        List.of(
            "sh",
            "-c",
            "printf '\\007READY\\n'; read a;"
                + " printf '\\033]7501;state=blocked:kind=permission:msg=dHJ1c3QgdGhpcyBmb2xkZXI=\\007BLOCKED\\n';"
                + " read b;"
                + " printf '\\007WHILE_SHOWN\\n'; read c"));
    var session =
        PtySession.start(
            origin,
            events,
            argv,
            Map.of("TERM", "xterm-256color"),
            dir,
            files,
            64 * 1024,
            80,
            24,
            "0.84.16",
            SdNotify.NONE);
    PtySession resumed = null;
    try {
      // Unattached BEL raises bell, persists it, and dispatches attentionChanged (outside the lock
      // after lastAttention flips, so await both before reading meta).
      awaitCondition(
          () -> "bell".equals(session.lastAttention().kind()) && attentionEvents.get() >= 1,
          "unattached BEL raised");
      assertEquals("bell", SessionMeta.read(files.meta()).lastAttention().kind());

      // Parked attach (shown=false) does not clear unread attention.
      var parked = new Collector();
      var parkedId =
          session.attach(parked, true, "uday", "pane-p", true, false, PtyMessage.Attach.NO_RESUME);
      parked.awaitOutput("READY");
      assertEquals("bell", session.lastAttention().kind(), "parked attach must not clear");

      // Shown attach clears unread attention and persists NONE.
      var driver = new Collector();
      var driverId =
          session.attach(driver, true, "uday", "pane-d", true, true, PtyMessage.Attach.NO_RESUME);
      driver.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(
          PtyMessage.Attention.NONE,
          session.lastAttention(),
          "shown attach clears unread attention");
      assertEquals(PtyMessage.Attention.NONE, SessionMeta.read(files.meta()).lastAttention());

      // OSC 7501 blocked and BEL while shown are both suppressed.
      session.input(driverId, 1, "\n".getBytes(StandardCharsets.UTF_8));
      driver.awaitOutput("BLOCKED");
      assertEquals(
          PtyMessage.Attention.NONE,
          session.lastAttention(),
          "shown subscriber suppresses new attention");

      session.input(driverId, 2, "\n".getBytes(StandardCharsets.UTF_8));
      driver.awaitOutput("WHILE_SHOWN");
      assertEquals(PtyMessage.Attention.NONE, session.lastAttention());

      session.detach(driverId);
      session.detach(parkedId);

      // Handoff with cleared attention -> resume must NOT replay old BEL/OSC 7501 from ring!
      var fd = session.handoff();
      var metaAfterClear = SessionMeta.read(files.meta());
      assertEquals(PtyMessage.Attention.NONE, metaAfterClear.lastAttention());
      resumed =
          PtySession.resume(
              metaAfterClear,
              events,
              Pty.adopt(fd),
              RingJournal.open(files.ring(), 64 * 1024),
              files,
              SdNotify.NONE);
      assertEquals(
          PtyMessage.Attention.NONE,
          resumed.lastAttention(),
          "resume must not replay old bells from the ring journal");
    } finally {
      if (resumed != null) {
        resumed.close();
      } else {
        session.close();
      }
    }

    // Separate focused check: parked Presence(true) clears unread attention, and handoff preserves
    // unread attention across resume.
    var files2 = SessionFiles.in(dir, "attn-presence");
    var origin2 =
        new PtySession.Origin(
            "attn-presence", "inst-attn-presence", "uday", "acme", "", List.of("sh"));
    var argv2 = new ArrayList<>(PtyChildShim.onClassPath(files2.exit()));
    argv2.addAll(
        List.of(
            "sh",
            "-c",
            "printf '\\033]7501;state=blocked:kind=permission:msg=dHJ1c3QgdGhpcyBmb2xkZXI=\\007WAIT\\n';"
                + " read a"));
    var session2 =
        PtySession.start(
            origin2,
            events,
            argv2,
            Map.of("TERM", "xterm-256color"),
            dir,
            files2,
            64 * 1024,
            80,
            24,
            "0.84.16",
            SdNotify.NONE);
    PtySession resumed2 = null;
    try {
      awaitCondition(
          () ->
              "blocked".equals(session2.lastAttention().kind())
                  && "permission".equals(session2.lastAttention().why())
                  && "trust this folder".equals(session2.lastAttention().body()),
          "unattached OSC 7501 blocked raised");

      // Handoff preserves unread attention across restart.
      var fd2 = session2.handoff();
      var meta2 = SessionMeta.read(files2.meta());
      assertEquals("blocked", meta2.lastAttention().kind());
      assertEquals("permission", meta2.lastAttention().why());
      resumed2 =
          PtySession.resume(
              meta2,
              events,
              Pty.adopt(fd2),
              RingJournal.open(files2.ring(), 64 * 1024),
              files2,
              SdNotify.NONE);
      assertEquals(meta2.lastAttention(), resumed2.lastAttention());

      // Parked attach keeps it; Presence(true) clears it!
      var parked2 = new Collector();
      var parkedId2 =
          resumed2.attach(
              parked2, true, "uday", "pane-p2", true, false, PtyMessage.Attach.NO_RESUME);
      parked2.awaitOutput("WAIT");
      assertEquals("blocked", resumed2.lastAttention().kind());
      assertTrue(resumed2.presence(parkedId2, true));
      assertEquals(PtyMessage.Attention.NONE, resumed2.lastAttention());
      assertEquals(PtyMessage.Attention.NONE, SessionMeta.read(files2.meta()).lastAttention());
    } finally {
      if (resumed2 != null) {
        resumed2.close();
      } else {
        session2.close();
      }
    }

    // L2: detached session automatically answers OSC 7501;? so CLIs like claude & agy emit
    // structured OSC 7501 even with no attached terminal emulator; cooldown prevents echo loops
    // and never starves user input.
    try (var querySession =
        session(
            "stty -echo -icanon min 1 time 0; printf '\\033]7501;?\\007';"
                + " hex=$(dd bs=1 count=9 2>/dev/null | od -An -tx1 | tr -d ' \\n');"
                + " if [ \"$hex\" = 1b5d373530313b3f07 ]; then"
                + " printf '\\033]7501;state=done:msg=b2s=\\007'; fi;"
                + " stty icanon; read line; printf 'ECHO=%s\\n' \"$line\"",
            events, 64 * 1024)) {
      awaitCondition(
          () ->
              "done".equals(querySession.lastAttention().kind())
                  && "ok".equals(querySession.lastAttention().body()),
          "detached host auto-replied to OSC 7501;? and child emitted OSC 7501 done");

      // Attaching shown clears attention and user input succeeds with zero starvation.
      var user = new Collector();
      var userId = querySession.attach(user, true, "uday");
      user.awaitFrame(PtyMessage.WriterChanged.class);
      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          querySession.input(userId, 1, "hello\n".getBytes(StandardCharsets.UTF_8)));
      user.awaitOutput("ECHO=hello");
    }
  }

  @Test
  void everyHostReplayPathEmitsNonNegativeReplayBeginOffset() throws Exception {
    // 1. Live full attach (empty journal -> offset == 0, non-empty -> offset > 0),
    // 2. Live delta resume (resumed == true, offset >= 0),
    // 3. Ended-session attach (ReplayBegin.offset >= 0 -> SessionEnded),
    // 4. Slow-client overflow resync (Paused -> Continued -> ReplayBegin.offset >= 0).
    try (var session =
        PtySession.start(
            origin("offsets", "uday", "acme"),
            PtyEvents.NONE,
            sh("read line; printf '%s\\n' \"$line\"; printf 'MARKER-END\\n'; read done"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("offsets.ring"),
            64 * 1024,
            80,
            24)) {
      // Live attach on fresh (empty) session: offset == 0.
      var initial = new Collector();
      var initialId = session.attach(initial, true, "uday");
      initial.awaitFrame(PtyMessage.WriterChanged.class);
      var initialBegin =
          initial.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertEquals(0L, initialBegin.offset(), "fresh session replay offset must be 0");
      assertFalse(initialBegin.resumed());

      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          session.input(initialId, 1, "HELLO\n".getBytes(StandardCharsets.UTF_8)));
      initial.awaitOutput("MARKER-END");

      // Live full attach on non-empty journal: offset > 0.
      var full = new Collector();
      session.attach(full, false, "uday");
      full.awaitFrame(PtyMessage.WriterChanged.class);
      var fullBegin =
          full.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertTrue(fullBegin.offset() > 0, "non-empty full attach must carry offset > 0");
      assertFalse(fullBegin.resumed());

      // Live delta resume: resumed == true and offset >= fullBegin.offset().
      var delta = new Collector();
      session.attach(delta, false, "uday", "client-d", false, true, fullBegin.offset());
      delta.awaitFrame(PtyMessage.WriterChanged.class);
      var deltaBegin =
          delta.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertTrue(deltaBegin.resumed());
      assertTrue(deltaBegin.offset() >= fullBegin.offset());

      // End the session, then attach to the ended session (corpse still holding its ring).
      assertEquals(
          PtySession.WriteOutcome.ACCEPTED,
          session.input(initialId, 2, "bye\n".getBytes(StandardCharsets.UTF_8)));
      initial.awaitFrame(PtyMessage.SessionEnded.class);

      var endedAttach = new Collector();
      session.attach(endedAttach, false, "uday");
      endedAttach.awaitFrame(PtyMessage.SessionEnded.class);
      var endedBegin =
          endedAttach.messages.stream()
              .filter(PtyMessage.ReplayBegin.class::isInstance)
              .map(PtyMessage.ReplayBegin.class::cast)
              .findFirst()
              .orElseThrow();
      assertTrue(
          endedBegin.offset() >= fullBegin.offset(),
          "ended-session attach must still carry offset >= 0: " + endedBegin);
    }

    // Overflow resync path on a 1-slot queue session: Paused -> Continued -> ReplayBegin(offset>0).
    try (var tiny =
        PtySession.start(
            origin("tiny-resync", "uday", "acme"),
            PtyEvents.NONE,
            sh("read _; head -c 300000 /dev/zero | tr '\\0' x; printf BURST-END; read _"),
            Map.of("TERM", "dumb"),
            Path.of("/tmp"),
            dir.resolve("tiny-resync.ring"),
            1024 * 1024,
            80,
            24,
            1)) {
      var client = new Collector();
      var gate = new CountDownLatch(1);
      client.gate = gate;
      var id = tiny.attach(client, true, "uday");
      tiny.input(id, 1, "\n".getBytes(StandardCharsets.UTF_8));
      awaitCondition(() -> tiny.journaledBytes() >= 300_000, "burst landed in journal");
      client.gate = null;
      gate.countDown();
      client.awaitOutput("BURST-END");
      client.awaitFrame(PtyMessage.WriterChanged.class);
      var frames = List.copyOf(client.messages);
      var continuedAt = -1;
      for (var i = 0; i < frames.size(); i++) {
        if (frames.get(i) instanceof PtyMessage.Continued) {
          continuedAt = i;
          break;
        }
      }
      assertTrue(continuedAt >= 0, "overflow resync emitted Continued: " + frames);
      var resyncBegin = assertInstanceOf(PtyMessage.ReplayBegin.class, frames.get(continuedAt + 2));
      assertFalse(resyncBegin.resumed());
      assertTrue(
          resyncBegin.offset() >= 300_000,
          "overflow resync ReplayBegin must carry offset >= 0: " + resyncBegin);
    }
  }

  private static String framesGoldenJson(List<PtyMessage> frames) {
    var entries =
        frames.stream()
            .map(
                frame ->
                    new TreeMap<>(
                        Map.of(
                            "name",
                            frame.getClass().getSimpleName(),
                            "hex",
                            wires(frame).getFirst())))
            .toList();
    return YamlUtil.dumpJsonPretty(Map.of("frames", entries)) + "\n";
  }

  private static void awaitCondition(java.util.function.BooleanSupplier check, String what)
      throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
    while (!check.getAsBoolean()) {
      if (System.nanoTime() > deadline) {
        throw new AssertionError("timed out waiting for: " + what);
      }
      Thread.sleep(20);
    }
  }
}
