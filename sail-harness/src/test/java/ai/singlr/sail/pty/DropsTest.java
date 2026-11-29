/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.pty.PtyMessage.DropClash;
import ai.singlr.sail.pty.PtyMessage.DropItem;
import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.nio.channels.Pipe;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.UnaryOperator;
import java.util.stream.Stream;
import java.util.zip.Deflater;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * A drop served by {@link Drops} as a files connection gives itself to it, its scripts run for real
 * against a directory as the workspace's would be: every file and folder lands whole under the
 * names it was declared with, or as its clash answer says; anything wrong refuses the drop with its
 * reason and leaves nothing behind; a lost connection resumes from what the host holds, and one not
 * resumed in time is cut.
 */
@EnabledOnOs(OS.LINUX)
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class DropsTest {

  private static final String CONTAINER = "acme-dock";

  @TempDir Path dir;
  private Path home;
  private Path workspace;
  private final List<String> lines = new CopyOnWriteArrayList<>();
  private final CountDownLatch expired = new CountDownLatch(1);
  private final AtomicReference<UnaryOperator<String>> edit =
      new AtomicReference<>(UnaryOperator.identity());
  private final List<Process> processes = new CopyOnWriteArrayList<>();
  private final List<Thread> serving = new CopyOnWriteArrayList<>();
  private final List<Pipe> pipes = new CopyOnWriteArrayList<>();
  private Drops drops;

  @BeforeEach
  void setUp() throws IOException {
    home = Files.createDirectory(dir.toRealPath().resolve("home"));
    workspace = Files.createDirectory(home.resolve("workspace"));
    drops = drops(Drops.RESUMABLE);
  }

  @AfterEach
  void tearDown() throws InterruptedException, IOException {
    for (var thread : serving) {
      thread.join(Duration.ofSeconds(20));
    }
    for (var process : processes) {
      process.destroyForcibly();
      process.getInputStream().close();
      process.getOutputStream().close();
    }
    for (var pipe : pipes) {
      pipe.source().close();
      pipe.sink().close();
    }
  }

  private Drops drops(Duration resumable) {
    var files =
        new FileScripts(
            command -> {
              var edited = new ArrayList<>(command);
              var at = edited.indexOf("-c") + 1;
              edited.set(at, edit.get().apply(edited.get(at)));
              var process =
                  new ProcessBuilder(edited).redirectError(ProcessBuilder.Redirect.DISCARD).start();
              processes.add(process);
              return process;
            },
            new UploadCopy.Place(
                container -> List.of(),
                container -> List.of(),
                "/unused",
                "0",
                "1000",
                "1000",
                List.of(),
                Duration.ofSeconds(20)),
            home.toString());
    return new Drops(
        files,
        resumable,
        (event, person, container, counts) -> {
          lines.add(event + " " + person + " " + container + " " + counts);
          if (event.equals("drop-expired")) {
            expired.countDown();
          }
        });
  }

  /** One client connection: what it writes reaches the drop, what the drop says is kept. */
  private final class Client {
    final Pipe pipe = Pipe.open();
    final BlockingQueue<PtyMessage> said = new LinkedBlockingQueue<>();
    final Drops.Place place;

    Client(String person, String session) throws IOException {
      pipes.add(pipe);
      place = new Drops.Place(CONTAINER, person, writes(), name -> name.equals(session), said::add);
    }

    void begin(PtyMessage.DropBegin begin) {
      serve(() -> drops.begin(pipe.source(), begin, place));
    }

    void resume(String transfer) {
      serve(() -> drops.resume(pipe.source(), new PtyMessage.DropResume(transfer), place));
    }

    private void serve(Served body) {
      var thread =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      body.run();
                    } catch (InterruptedException stopped) {
                      Thread.currentThread().interrupt();
                    }
                  });
      serving.add(thread);
    }

    void send(PtyMessage... messages) throws IOException {
      for (var message : messages) {
        PtyWire.write(pipe.sink(), message);
      }
    }

    void lose() throws IOException {
      pipe.sink().close();
    }

    PtyMessage next() throws InterruptedException {
      var message = said.poll(30, TimeUnit.SECONDS);
      if (message == null) {
        throw new AssertionError("the drop said nothing within 30 s");
      }
      return message;
    }

    /** The next frame that is not progress. */
    PtyMessage answer() throws InterruptedException {
      var message = next();
      return message instanceof PtyMessage.DropProgress ? answer() : message;
    }
  }

  @FunctionalInterface
  private interface Served {
    void run() throws InterruptedException;
  }

  private static FilesConnection.Writes writes() {
    var lock = new FilesConnection.WorkspaceLock();
    return new FilesConnection.Writes(
        lock, ConcurrentHashMap.newKeySet(), () -> null, Duration.ZERO, Duration.ZERO);
  }

  private static PtyMessage.DropBegin into(Path folder, long items, long bytes, DropItem... tops) {
    return new PtyMessage.DropBegin(folder.toString(), "", items, bytes, List.of(tops));
  }

  private static DropItem keep(String name) {
    return new DropItem(name, DropClash.KEEP_BOTH);
  }

  private static PtyMessage.DropEntry file(String path, String content) {
    return new PtyMessage.DropEntry(path, false, false, 1_700_000_000L, content.length());
  }

  private static PtyMessage.DropEntry folder(String path) {
    return new PtyMessage.DropEntry(path, true, false, 1_700_000_000L, 0);
  }

  private static PtyMessage[] sent(PtyMessage.DropEntry entry, String content) {
    var bytes = content.getBytes(StandardCharsets.UTF_8);
    return new PtyMessage[] {
      entry, new PtyMessage.DropBytes(false, bytes), new PtyMessage.DropFileEnd(sha256(bytes))
    };
  }

  private static byte[] sha256(byte[] bytes) {
    try {
      return MessageDigest.getInstance("SHA-256").digest(bytes);
    } catch (NoSuchAlgorithmException absent) {
      throw new IllegalStateException(absent);
    }
  }

  private List<String> stages() throws IOException {
    try (var all = Files.walk(home)) {
      return all.map(Path::getFileName)
          .map(Path::toString)
          .filter(name -> name.startsWith(FileScripts.SAVING))
          .toList();
    }
  }

  private List<String> names(Path folder) throws IOException {
    try (Stream<Path> listed = Files.list(folder)) {
      return listed.map(path -> path.getFileName().toString()).sorted().toList();
    }
  }

  @Test
  void aDropLandsEveryFolderAndFileWholeUnderItsNamesAndLeavesNoStage() throws Exception {
    var client = new Client("uday", "");
    var big = "x".repeat(PtyMessage.DROP_CHUNK + 7);
    var bytes = 5 + big.length() + 3;
    client.begin(into(workspace, 5, bytes, keep("docs"), keep("report.pdf")));
    var ready = assertInstanceOf(PtyMessage.DropReady.class, client.next());
    assertEquals(32, ready.transfer().length());
    assertTrue(ready.free() > 0);
    var exec = new PtyMessage.DropEntry("docs/run.sh", false, true, 1_600_000_000L, 5);
    var chunked = big.getBytes(StandardCharsets.UTF_8);
    client.send(folder("docs"), folder("docs/deep"));
    client.send(sent(exec, "echo!"));
    client.send(
        new PtyMessage.DropEntry("docs/deep/big.txt", false, false, 1_700_000_000L, chunked.length),
        new PtyMessage.DropBytes(false, Arrays.copyOf(chunked, PtyMessage.DROP_CHUNK)),
        new PtyMessage.DropBytes(
            true, deflated(Arrays.copyOfRange(chunked, PtyMessage.DROP_CHUNK, chunked.length))),
        new PtyMessage.DropFileEnd(sha256(chunked)));
    client.send(sent(file("report.pdf", "pdf"), "pdf"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("docs", "report.pdf")), client.answer());
    assertEquals(List.of("docs", "report.pdf"), names(workspace));
    assertEquals("echo!", Files.readString(workspace.resolve("docs/run.sh")));
    assertEquals(big, Files.readString(workspace.resolve("docs/deep/big.txt")));
    assertEquals("pdf", Files.readString(workspace.resolve("report.pdf")));
    assertEquals(
        "rwxr-xr-x",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(workspace.resolve("docs/run.sh"))));
    assertEquals(
        "rw-r--r--",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(workspace.resolve("report.pdf"))));
    assertEquals(
        "rwxr-xr-x",
        PosixFilePermissions.toString(
            Files.getPosixFilePermissions(workspace.resolve("docs/deep"))));
    assertEquals(
        1_600_000_000L,
        Files.getLastModifiedTime(workspace.resolve("docs/run.sh")).toMillis() / 1000);
    assertEquals(List.of(), stages());
    assertEquals(0, drops.underWay());
    assertEquals(
        List.of("drop-landed uday acme-dock items=5 bytes=" + bytes + " ms="),
        lines.stream().map(line -> line.replaceAll("ms=[0-9]+$", "ms=")).toList());
  }

  @Test
  void aTakenNameIsKeptBothOrReplacedAsAnsweredBeforeAnExtension() throws Exception {
    Files.writeString(workspace.resolve("report.pdf"), "old");
    Files.writeString(workspace.resolve("report 2.pdf"), "older");
    Files.createDirectories(workspace.resolve("docs/kept"));
    var client = new Client("uday", "");
    client.begin(
        into(workspace, 3, 6, keep("report.pdf"), new DropItem("docs", DropClash.REPLACE)));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("report.pdf", "new"), "new"));
    client.send(folder("docs"));
    client.send(sent(file("docs/a.md", "a.m"), "a.m"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("report 3.pdf", "docs")), client.answer());
    assertEquals("old", Files.readString(workspace.resolve("report.pdf")));
    assertEquals("new", Files.readString(workspace.resolve("report 3.pdf")));
    assertEquals(List.of("a.md"), names(workspace.resolve("docs")));
    assertEquals(List.of(), stages());
  }

  @Test
  void aFileWhoseBytesAreNotTheirDigestLandsNothingAndLeavesNoStage() throws Exception {
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 3, keep("a.txt")));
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
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
    assertEquals(List.of(), stages());
    assertEquals("drop-refused failed uday acme-dock bytes=3", lines.getLast());
  }

  @Test
  void everyDropThatBreaksWhatItDeclaredIsRefusedWithItsReason() throws Exception {
    assertRefused(
        into(workspace, 1, 1, keep("a")),
        List.of(file("../a", "x")),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    assertRefused(
        into(workspace, 1, 1, keep("a")),
        List.of(file("b", "x")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: an entry is under no top-level item the drop declared.");
    assertRefused(
        into(workspace, 2, 1, keep("a")),
        List.of(file("a/b", "x")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: an entry came before its folder.");
    assertRefused(
        into(workspace, 1, 1, keep("a")),
        List.of(file("a", "xy")),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: a file is larger than the drop's bytes left.");
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(new PtyMessage.DropBytes(false, new byte[1])),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: bytes came with no file under way.");
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(new PtyMessage.FilesList(1, "/home")),
        FilesRefusal.FAILED,
        "A drop's connection carries drop frames alone.");
    assertRefused(
        into(workspace, 2, 0, keep("a")),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The drop's frames were out of order: the drop ended before every entry it declared came.");
    assertEquals(List.of(), stages());
  }

  @Test
  void aDropThatCannotStartIsRefusedBeforeAnyByte() throws Exception {
    assertRefused(
        new PtyMessage.DropBegin("/etc", "", 1, 0, List.of(keep("a"))),
        List.of(),
        FilesRefusal.OUTSIDE_HOME,
        "A drop lands in a folder of the home.");
    assertRefused(
        into(workspace, Drop.ITEMS + 1, 0, keep("a")),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    assertRefused(
        into(workspace, 1, 0, keep(".sail-save-AbCdEfGhIj.part")),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    assertRefused(
        into(workspace, 1, Long.MAX_VALUE, keep("a")), List.of(), FilesRefusal.NO_SPACE, null);
    assertRefused(
        new PtyMessage.DropBegin("", "theirs", 1, 0, List.of(keep("a"))),
        List.of(),
        FilesRefusal.NOT_PERMITTED,
        "A drop into a session lands in a live session of your own.");
    assertRefused(
        new PtyMessage.DropBegin("", "mine", Drop.SESSION_ITEMS + 1, 0, List.of(keep("a"))),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 32 items.");
    assertRefused(
        new PtyMessage.DropBegin("", "mine", 1, Drop.SESSION_BYTES + 1, List.of(keep("a"))),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop into a session holds up to 256 MB.");
    assertEquals(List.of(), stages());
  }

  @Test
  void aDropIntoASessionLandsInItsDropsFolder() throws Exception {
    var client = new Client("uday", "mine");
    client.begin(new PtyMessage.DropBegin("", "mine", 1, 4, List.of(keep("shot.png"))));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("shot.png", "png!"), "png!"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("shot.png")), client.answer());
    assertEquals("png!", Files.readString(home.resolve(".sail/drops/mine/shot.png")));
  }

  @Test
  void aLostConnectionResumesFromTheBytesTheHostHoldsAndOnlyForItsPerson() throws Exception {
    var client = new Client("uday", "");
    client.begin(into(workspace, 2, 10, keep("a.txt"), keep("b.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaaa"), "aaaa"));
    client.send(
        file("b.txt", "bbbbbb"),
        new PtyMessage.DropBytes(false, "bbb".getBytes(StandardCharsets.UTF_8)));
    client.lose();
    awaitLine("drop-lost uday acme-dock bytes=7");
    var stranger = new Client("eve", "");
    stranger.resume(transfer);
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.NOT_RESUMABLE,
            "That drop cannot be resumed: it ended, or waited more than 2 minutes. Nothing was added; drop again."),
        stranger.next());
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(1, 3), again.next());
    again.send(
        file("b.txt", "bbbbbb"),
        new PtyMessage.DropBytes(false, "bbb".getBytes(StandardCharsets.UTF_8)),
        new PtyMessage.DropFileEnd(sha256("bbbbbb".getBytes(StandardCharsets.UTF_8))),
        new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt", "b.txt")), again.answer());
    assertEquals("bbbbbb", Files.readString(workspace.resolve("b.txt")));
  }

  @Test
  void aDropNotResumedInTimeIsCutAndLeavesNothing() throws Exception {
    drops = drops(Duration.ofMillis(1));
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 4, keep("a.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaaa"));
    client.lose();
    assertTrue(expired.await(30, TimeUnit.SECONDS));
    assertEquals(List.of(), stages());
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(FilesRefusal.NOT_RESUMABLE, ((PtyMessage.FilesRefused) again.next()).kind());
    assertEquals(0, drops.underWay());
  }

  @Test
  void aCancelledDropLeavesNothingAndTheHostTakesAtMostEightAtOnce() throws Exception {
    var clients = new ArrayList<Client>();
    for (var i = 0; i < Drops.UNDER_WAY; i++) {
      var client = new Client("uday", "");
      client.begin(into(workspace, 1, 1, keep("f" + i)));
      assertInstanceOf(PtyMessage.DropReady.class, client.next());
      clients.add(client);
    }
    var ninth = new Client("uday", "");
    ninth.begin(into(workspace, 1, 1, keep("f9")));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.BUSY,
            "The runner has 8 drops under way, the most it takes; try again in a moment."),
        ninth.next());
    for (var client : clients) {
      client.send(new PtyMessage.DropCancel());
    }
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
    assertEquals(List.of(), stages());
  }

  @Test
  void aWorkspaceThatStopsTakingBytesHoldsTheReaderNotMemory() throws Exception {
    edit.set(script -> script.replace("if ! tar -x", "sleep 20; if ! tar -x"));
    var client = new Client("uday", "");
    var size = 16L * PtyMessage.DROP_CHUNK;
    client.begin(into(workspace, 1, size, keep("big")));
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
    var reader = serving.getLast();
    while (!inPut(reader)) {
      Thread.onSpinWait();
    }
    assertTrue(
        writer.isAlive(),
        "the reader holds at most the hand-off's chunks, so the client's last ones wait on the socket");
    processes.forEach(Process::destroyForcibly);
    awaitNoDrop();
    client.pipe.source().close();
    writer.join();
  }

  private static boolean inPut(Thread reader) {
    return Stream.of(reader.getStackTrace())
        .anyMatch(
            frame ->
                frame.getClassName().equals(DropIntake.class.getName())
                    && frame.getMethodName().equals("put"));
  }

  private void assertRefused(
      PtyMessage.DropBegin begin, List<PtyMessage> frames, FilesRefusal kind, String message)
      throws Exception {
    var client = new Client("uday", "mine");
    client.begin(begin);
    var first = client.next();
    if (first instanceof PtyMessage.DropReady) {
      client.send(frames.toArray(PtyMessage[]::new));
      first = client.answer();
    }
    var refused = assertInstanceOf(PtyMessage.FilesRefused.class, first);
    assertEquals(kind, refused.kind());
    if (message != null) {
      assertEquals(message, refused.message());
    }
    awaitNoDrop();
    assertFalse(Files.exists(workspace.resolve("a")));
  }

  private void awaitNoDrop() {
    while (drops.underWay() != 0) {
      Thread.onSpinWait();
    }
  }

  private void awaitLine(String line) {
    while (!lines.contains(line)) {
      Thread.onSpinWait();
    }
  }

  private static byte[] deflated(byte[] raw) {
    var deflater = new Deflater(1, true);
    deflater.setInput(raw);
    deflater.finish();
    var out = new byte[raw.length + 1024];
    var length = deflater.deflate(out);
    deflater.end();
    return Arrays.copyOf(out, length);
  }
}
