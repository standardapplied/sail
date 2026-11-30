/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static ai.singlr.sail.pty.DropFrames.bytes;
import static ai.singlr.sail.pty.DropFrames.deflated;
import static ai.singlr.sail.pty.DropFrames.end;
import static ai.singlr.sail.pty.DropFrames.file;
import static ai.singlr.sail.pty.DropFrames.folder;
import static ai.singlr.sail.pty.DropFrames.into;
import static ai.singlr.sail.pty.DropFrames.keep;
import static ai.singlr.sail.pty.DropFrames.sent;
import static ai.singlr.sail.pty.DropFrames.sha256;
import static ai.singlr.sail.pty.DropFrames.writes;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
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
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.LongSupplier;
import java.util.function.UnaryOperator;
import java.util.regex.Pattern;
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
  private final AtomicReference<UnaryOperator<String>> edit =
      new AtomicReference<>(UnaryOperator.identity());
  private final AtomicReference<String> unstartable = new AtomicReference<>();
  private final List<Process> processes = new CopyOnWriteArrayList<>();
  private final List<Process> runs = new CopyOnWriteArrayList<>();
  private final List<Thread> serving = new CopyOnWriteArrayList<>();
  private final List<Pipe> pipes = new CopyOnWriteArrayList<>();
  private FileScripts files;
  private Drops drops;

  @BeforeEach
  void setUp() throws IOException {
    home = Files.createDirectory(dir.toRealPath().resolve("home"));
    workspace = Files.createDirectory(home.resolve("workspace"));
    drops = drops(Drops.RESUMABLE, System::nanoTime);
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

  private Drops drops(Duration resumable, LongSupplier clock) {
    files =
        new FileScripts(
            command -> {
              var edited = new ArrayList<>(command);
              var at = edited.indexOf("-c") + 1;
              if (edited.get(at).equals(unstartable.get())) {
                throw new IOException("Error: the workspace could not be reached");
              }
              edited.set(at, edit.get().apply(edited.get(at)));
              var process =
                  new ProcessBuilder(edited).redirectError(ProcessBuilder.Redirect.DISCARD).start();
              processes.add(process);
              runs.add(process);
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
        resumable,
        clock,
        (event, person, container, counts) -> {
          lines.add(event + " " + person + " " + container + " " + counts);
        });
  }

  /** One client connection: what it writes reaches the drop, what the drop says is kept. */
  private final class Client {
    final Pipe pipe = Pipe.open();
    final BlockingQueue<PtyMessage> said = new LinkedBlockingQueue<>();
    final Drops.Place place;

    Client(String person, String session) throws IOException {
      this(person, session, writes(() -> null));
    }

    Client(String person, String session, FilesConnection.Writes writes) throws IOException {
      this(person, session, writes, CONTAINER);
    }

    Client(String person, String session, FilesConnection.Writes writes, String container)
        throws IOException {
      pipes.add(pipe);
      place =
          new Drops.Place(
              person,
              new FilesConnection(
                  files, container, "dock", said::add, () -> null, ended -> {}, writes, null),
              name -> name.equals(session),
              said::add);
    }

    void begin(PtyMessage.DropBegin begin) {
      serve(begin);
    }

    void resume(String transfer) {
      serve(new PtyMessage.DropResume(transfer));
    }

    /** Serves the drop {@code first} begins or resumes on a thread of its own, as a host does. */
    private void serve(PtyMessage first) {
      var thread =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      if (first instanceof PtyMessage.DropResume resumed) {
                        drops.resume(pipe.source(), resumed, place);
                      } else {
                        drops.begin(pipe.source(), (PtyMessage.DropBegin) first, place);
                      }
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

  private List<String> stages() throws IOException {
    try (var all = Files.walk(home)) {
      return all.map(Path::getFileName)
          .map(Path::toString)
          .filter(name -> name.startsWith(FileScripts.SAVING))
          .toList();
    }
  }

  private List<String> names(Path folder) throws IOException {
    try (var listed = Files.list(folder)) {
      return listed.map(path -> path.getFileName().toString()).sorted().toList();
    }
  }

  @Test
  void aDropLandsEveryFolderAndFileWholeUnderItsNamesAndLeavesNoStage() throws Exception {
    var started = System.nanoTime();
    var client = new Client("uday", "");
    var big = "x".repeat(PtyMessage.DROP_CHUNK + 7);
    var bytes = 5 + big.length() + 3;
    client.begin(into(workspace, 6, bytes, keep("docs"), keep("report.pdf")));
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
    assertEquals(List.of("docs", "report.pdf"), names(workspace));
    assertEquals("echo!", Files.readString(workspace.resolve("docs/run.sh")));
    assertEquals(big, Files.readString(workspace.resolve("docs/deep/big.txt")));
    assertEquals("pdf", Files.readString(workspace.resolve("report.pdf")));
    assertEquals(0, Files.size(workspace.resolve("docs/empty.txt")));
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
        List.of("drop-landed uday acme-dock items=6 bytes=" + bytes + " ms= hash_ms= wait_ms="),
        lines.stream()
            .map(line -> line.replaceAll(" (ms|hash_ms|wait_ms)=[0-9]+", " $1="))
            .toList());
    var landed = lines.getFirst();
    var ms = count(landed, "ms");
    assertTrue(
        count(landed, "hash_ms") + count(landed, "wait_ms") <= ms && ms <= elapsed,
        "the drop's time holds its hashing and waiting, within the test's: " + landed);
  }

  private static long count(String line, String name) {
    var found = Pattern.compile(" " + name + "=([0-9]+)").matcher(line);
    assertTrue(found.find(), name + " in " + line);
    return Long.parseLong(found.group(1));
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
        into(workspace, 3, 3, keep("a")),
        List.of(folder("a"), file("a/x", "xx"), bytes("xx"), end("xx"), file("a/y", "yy")),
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
    assertBroken(
        into(workspace, 2, 1, keep("a"), keep("b")),
        List.of(folder("a"), file("a/x", "x"), bytes("x"), end("x"), new PtyMessage.DropEnd()),
        "the drop ended before every entry it declared came");
    assertBroken(
        into(workspace, 4, 0, keep("a")),
        List.of(folder("a"), folder("a/b"), folder("a/c"), folder("a/b/d")),
        "an entry came before its folder");
    assertBroken(
        into(workspace, 2, 0, keep("a")),
        List.of(folder("a"), folder("a")),
        "a top-level item came twice");
    assertBroken(
        into(workspace, 1, 1, keep("a")),
        List.of(new PtyMessage.DropEntry("a", true, false, 0, 1)),
        "a folder came with bytes");
    assertBroken(
        into(workspace, 1, 0, keep("a")),
        List.of(folder("a"), folder("a/b")),
        "more entries came than the drop declared");
    assertBroken(
        into(workspace, 2, 2, keep("a"), keep("b")),
        List.of(file("a", "x"), file("b", "x")),
        "an entry came before the last file's end");
    assertBroken(
        into(workspace, 1, 0, keep("a")),
        List.of(new PtyMessage.DropFileEnd(new byte[32])),
        "a file ended before all its bytes came");
    assertBroken(
        into(workspace, 1, 3, keep("a")),
        List.of(file("a", "abc"), bytes("ab"), end("ab")),
        "a file ended before all its bytes came");
    assertBroken(
        into(workspace, 1, 1, keep("a")),
        List.of(file("a", "x"), bytes("xy")),
        "a file came with more bytes than it declared");
    assertBroken(
        into(workspace, 1, 3, keep("a")),
        List.of(file("a", "abc"), new PtyMessage.DropBytes(true, new byte[] {(byte) 0xff})),
        "a deflated chunk was not deflate");
    var whole = deflated("abc".getBytes(StandardCharsets.UTF_8));
    assertBroken(
        into(workspace, 1, 3, keep("a")),
        List.of(
            file("a", "abc"),
            new PtyMessage.DropBytes(true, Arrays.copyOf(whole, whole.length - 1))),
        "a deflated chunk was not whole, or held more than a chunk");
    assertBroken(
        into(workspace, 1, 3, keep("a")),
        List.of(
            file("a", "abc"),
            new PtyMessage.DropBytes(true, Arrays.copyOf(whole, whole.length + 1))),
        "a deflated chunk was not whole, or held more than a chunk");
    assertBroken(
        into(workspace, 1, 0, keep("a"), keep("a")),
        List.of(),
        "a top-level item was declared twice");
    assertBroken(
        new PtyMessage.DropBegin(workspace.toString(), "", 1, 0, List.of()),
        List.of(),
        "its top-level items are not among its entries");
    assertEquals(List.of(), stages());
  }

  @Test
  void aFileSentTwiceInOneFolderLandsNothing() throws Exception {
    assertRefused(
        into(workspace, 3, 2, keep("a")),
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
    assertEquals(List.of(), stages());
  }

  /**
   * The workspace is asked for a stuck save while the drop's stage is made, not before it: an ask
   * that waits for the stage to exist still lets the drop start.
   */
  @Test
  void theAskForAStuckSaveRunsWhileTheStageIsMade() throws Exception {
    edit.set(
        script ->
            script.replace(
                "home=$1 bound=$2",
                "until ls -a '"
                    + workspace
                    + "' | grep -q '^"
                    + FileScripts.SAVING
                    + "'; do :; done; home=$1 bound=$2"));
    assertStaged(into(workspace, 1, 0, keep("a")));
    assertEquals(List.of(), stages());
  }

  @Test
  void aWorkspaceThatCannotStageOrLandADropRefusesItAndLeavesNothing() throws Exception {
    unstartable.set(FileScripts.DROP_STAGE);
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace could not be reached; try again.");
    unstartable.set(FileScripts.STUCK);
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "Sail could not ask whether a save in dock is still ending, so nothing was changed; try"
            + " again.");
    assertEquals(List.of(), stages());
    unstartable.set(null);
    var file = Files.writeString(workspace.resolve("notes.md"), "n");
    assertRefused(
        into(file, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.NOT_A_FOLDER,
        "The drop's folder " + file + " cannot take it: not_a_folder.");
    edit.set(
        script -> script.replace("printf 'ready\\0%s\\0%s\\0'", "printf 'ready\\0'; exit 0 #"));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    edit.set(script -> script.replace("gone=$stage/gone", "exit 1"));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The drop could not be put in place; nothing more was added.");
    assertEquals(List.of("notes.md"), names(workspace));
    assertEquals(List.of(), stages());
  }

  /**
   * Every run a drop starts in the workspace has ended and is closed once the drop is answered,
   * however it ended, a run that would never end on its own among them.
   */
  @Test
  void everyRunADropStartsHasEndedAndIsClosedOnceItIsAnswered() throws Exception {
    var file = Files.writeString(workspace.resolve("notes.md"), "n");
    assertRefused(into(file, 1, 0, keep("a")), List.of(), FilesRefusal.NOT_A_FOLDER, null);
    assertRunsEnded();
    edit.set(
        script -> script.replace("if ! tar -x", "if ! { cat > /dev/null; false; } || ! tar -x"));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The workspace did not take the drop; nothing was added.");
    assertRunsEnded();
    edit.set(
        script ->
            script.replace(
                "printf 'ready\\0%s\\0%s\\0'",
                "printf 'ready\\0%s\\0x\\0' \"$stage\"; exec sleep 600 #"));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    assertRunsEnded();
    edit.set(script -> script.replace("if ! tar -x", "exec sleep 600; if ! tar -x"));
    var writers = DropIntakeTest.writers(dir);
    var cancelled = new Client("uday", "");
    cancelled.begin(into(workspace, 1, 0, keep("a")));
    assertInstanceOf(PtyMessage.DropReady.class, cancelled.next());
    cancelled.send(new PtyMessage.DropCancel());
    awaitNoDrop();
    assertRunsEnded();
    DropIntakeTest.awaitWriters(dir, writers);
    assertTrue(DropIntakeTest.writers(dir) <= writers, "the cancelled drop's intake ended");
    edit.set(
        script ->
            script.replace("while printf '\\0' 2>/dev/null; do sleep 1; done", "exec sleep 600"));
    var landed = new Client("uday", "");
    landed.begin(into(workspace, 1, 0, keep("a")));
    assertInstanceOf(PtyMessage.DropReady.class, landed.next());
    landed.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), landed.answer());
    assertRunsEnded();
    assertEquals(List.of(), stages());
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
        writes(() -> new PtyMessage.Err("You no longer own dock.")),
        FilesRefusal.NOT_PERMITTED,
        "You no longer own dock.");
    assertLandingRefused(
        writes(
            () -> {
              throw new IOException("the control plane is away");
            }),
        FilesRefusal.FAILED,
        "Sail could not ask whether you may still change the workspace's files; try again.");
  }

  /**
   * A save stuck in the workspace holds back a drop's landing as it holds back every write there:
   * refused in the stuck save's words, nothing landed; once its process has ended, the next drop
   * lands.
   */
  @Test
  void aSaveStuckInTheWorkspaceHoldsBackADropsLandingAsItDoesAWrite() throws Exception {
    var temporary = Files.writeString(home.resolve(FileScripts.SAVING + "Stuck00001.part"), "x");
    assertTrue(temporary.toFile().setLastModified(1_700_000_000_000L));
    var holder = FileWritesTest.holding(temporary);
    processes.add(holder);
    var writes = writes(() -> null);
    var client = new Client("uday", "", writes);
    client.begin(into(workspace, 1, 1, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.FAILED,
            "A save in dock has not ended since Sail ended it: a process there still holds "
                + temporary
                + "; when it ends, or once that file is removed, writes resume. Nothing was"
                + " changed."),
        client.answer());
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
    holder.destroyForcibly();
    holder.onExit().get(10, TimeUnit.SECONDS);
    var again = new Client("uday", "", writes);
    again.begin(into(workspace, 1, 1, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, again.next());
    again.send(sent(file("a.txt", "a"), "a"));
    again.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
    assertEquals(List.of(temporary.getFileName().toString()), stages());
  }

  /**
   * While a drop streams into a repository, its stage holds what has come but git never shows or
   * adds it: the stage's own {@code .gitignore} is written before its first byte. Once landed, the
   * file is a plain untracked file like any other.
   */
  @Test
  void aDropsStageNeverShowsInTheRepositorysGitStatusWhileItStreams() throws Exception {
    git("init", "-q");
    var client = new Client("uday", "");
    var content = "x".repeat(20_000);
    client.begin(into(workspace, 2, content.length(), keep("src")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(folder("src"), file("src/a.txt", content), bytes(content.substring(0, 15_000)));
    while (staged("a.txt").isEmpty()) {
      Thread.onSpinWait();
    }
    assertEquals("", git("status", "--porcelain", "--untracked-files=all"));
    assertEquals("", git("add", "--all", "--dry-run"));
    client.send(bytes(content.substring(15_000)), end(content), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("src")), client.answer());
    assertEquals("?? src/a.txt\n", git("status", "--porcelain", "--untracked-files=all"));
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
    lines.clear();
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 4, keep("a.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaaa"), bytes(held));
    client.lose();
    awaitLine("drop-lost uday acme-dock bytes=" + held.length());
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, held.length()), again.next());
    again.send(first);
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The drop's frames were out of order: " + why + "."),
        again.answer());
    awaitNoDrop();
    assertEquals(List.of(), stages());
  }

  /** A drop lost between two files resumes at the next entry, nothing of it under way. */
  @Test
  void aDropLostBetweenFilesResumesAtTheNextEntry() throws Exception {
    var client = new Client("uday", "");
    client.begin(into(workspace, 2, 6, keep("a.txt"), keep("b.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaa"), "aaa"));
    client.lose();
    awaitLine("drop-lost uday acme-dock bytes=3");
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(1, 0), again.next());
    again.send(sent(file("b.txt", "bbb"), "bbb"));
    again.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt", "b.txt")), again.answer());
  }

  /** While its clock stands, the host says progress once for each 4 MiB more it took. */
  @Test
  void progressIsSaidOnceForEachFourMiBTheHostTakes() throws Exception {
    drops = drops(Drops.RESUMABLE, () -> Duration.ofSeconds(1).toNanos());
    var size = Drops.PROGRESS_BYTES + PtyMessage.DROP_CHUNK;
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, size, keep("big")));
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
    drops = drops(Drops.RESUMABLE, () -> ticks.getAndAdd(tick));
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 3, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "abc"), "abc"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropProgress(0, 3), client.next());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.next());
    assertTrue(
        lines.getFirst().startsWith("drop-landed uday acme-dock items=1 bytes=3 ms=625 "),
        lines.getFirst());
  }

  /**
   * The host times what its reading thread spends inflating and hashing, and waiting for the
   * workspace to take the bytes, each within the drop's own time.
   */
  @Test
  void theHostTimesItsHashingAndItsWaitingForTheWorkspace() throws Exception {
    var client = new Client("uday", "");
    var started = System.nanoTime();
    var drop =
        Drop.begin(into(workspace, 1, 3, keep("a.txt")), client.place.connection(), name -> false);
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
    assertRefused(
        new PtyMessage.DropBegin("/etc", "", 1, 0, List.of(keep("a"))),
        List.of(),
        FilesRefusal.OUTSIDE_HOME,
        "A drop lands in a folder of the home.");
    assertRefused(
        into(workspace, DropDeclared.ITEMS + 1, 0, keep("a")),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    assertRefused(
        into(workspace, 1, 0, keep(".sail-save-AbCdEfGhIj.part")),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    var noRoom =
        assertRefused(
            into(workspace, 1, Long.MAX_VALUE, keep("a")), List.of(), FilesRefusal.NO_SPACE, null);
    assertTrue(
        noRoom.matches(
            "The workspace's disk or quota has no room for this drop: [0-9]+ bytes are free\\."
                + " Nothing was added\\."),
        noRoom);
    for (var said : List.of("|| exit 42", "|| { printf '\\0'; exit 42; }")) {
      edit.set(script -> script.replace("|| { printf '%s\\0' \"${room:-0}\"; exit 42; }", said));
      assertRefused(
          into(workspace, 1, Long.MAX_VALUE, keep("a")),
          List.of(),
          FilesRefusal.NO_SPACE,
          "The workspace's disk or quota has no room for this drop. Nothing was added.");
    }
    edit.set(UnaryOperator.identity());
    assertRefused(
        new PtyMessage.DropBegin("", "theirs", 1, 0, List.of(keep("a"))),
        List.of(),
        FilesRefusal.NOT_PERMITTED,
        "A drop into a session lands in a live session of your own.");
    assertRefused(
        new PtyMessage.DropBegin("", "mine", DropDeclared.SESSION_ITEMS + 1, 0, List.of(keep("a"))),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 32 items.");
    assertRefused(
        new PtyMessage.DropBegin("", "mine", 1, DropDeclared.SESSION_BYTES + 1, List.of(keep("a"))),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop into a session holds up to 256 MB.");
    assertEquals(List.of(), stages());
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
        lines);
  }

  /** Each limit a drop declares holds at its edge: the last value taken, the next refused. */
  @Test
  void theDeclaredLimitsHoldAtTheirEdges() throws Exception {
    assertStaged(into(workspace, DropDeclared.ITEMS, 0, keep("a")));
    assertStaged(
        new PtyMessage.DropBegin("", "mine", 1, DropDeclared.SESSION_BYTES, List.of(keep("a"))));
    assertStaged(into(workspace, 1, 0, keep("n".repeat(DropDeclared.NAME_BYTES))));
    assertRefused(
        into(workspace, 0, 0, keep("a")),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    assertRefused(
        into(workspace, 1, -1, keep("a")),
        List.of(),
        FilesRefusal.TOO_LARGE,
        "A drop holds 1 to 100000 items.");
    assertRefused(
        into(workspace, 1, 0, keep("n".repeat(DropDeclared.NAME_BYTES + 1))),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    assertRefused(
        into(workspace, 1, 0, keep("/a")),
        List.of(),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    assertBroken(
        into(workspace, 1, 0, keep("a"), keep("b")),
        List.of(),
        "its top-level items are not among its entries");
    var deep = "a/" + ("d".repeat(200) + "/").repeat(21) + "f";
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(folder(deep)),
        FilesRefusal.UNSAFE,
        "A dropped item has a name Sail does not make.");
    var longest = ("x".repeat(DropDeclared.NAME_BYTES) + "/").repeat(15) + "y".repeat(128) + "/";
    assertTrue(DropDeclared.made(longest + "z".repeat(127)), "a path of 4,096 bytes");
    assertFalse(DropDeclared.made(longest + "z".repeat(128)), "a path of 4,097 bytes");
  }

  private void assertStaged(PtyMessage.DropBegin begin) throws Exception {
    var client = new Client("uday", "mine");
    client.begin(begin);
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropCancel());
    awaitNoDrop();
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
  void aLostConnectionResumesFromTheBytesTheHostHoldsOnlyForItsPersonInItsWorkspace()
      throws Exception {
    var client = new Client("uday", "");
    client.begin(into(workspace, 2, 10, keep("a.txt"), keep("b.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaaa"), "aaaa"));
    client.send(
        file("b.txt", "bbbbbb"),
        new PtyMessage.DropBytes(false, "bbb".getBytes(StandardCharsets.UTF_8)));
    client.lose();
    awaitLine("drop-lost uday acme-dock bytes=7");
    var unresumable =
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.NOT_RESUMABLE,
            "That drop cannot be resumed: it ended, or waited more than 2 minutes. Nothing was added; drop again.");
    var stranger = new Client("eve", "");
    stranger.resume(transfer);
    assertEquals(unresumable, stranger.next());
    var elsewhere = new Client("uday", "", writes(() -> null), "acme-other");
    elsewhere.resume(transfer);
    assertEquals(unresumable, elsewhere.next());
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
    drops = drops(Duration.ofMillis(1), System::nanoTime);
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 4, keep("a.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaaa"));
    client.lose();
    awaitLine("drop-expired uday acme-dock bytes=0");
    assertEquals(List.of(), stages());
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(FilesRefusal.NOT_RESUMABLE, ((PtyMessage.FilesRefused) again.next()).kind());
    assertEquals(0, drops.underWay());
  }

  @Test
  void aCancelledDropLeavesNothingAndTheHostTakesAtMostEightAtOnceAParkedOneAmongThem()
      throws Exception {
    var parked = new Client("uday", "");
    parked.begin(into(workspace, 1, 1, keep("f0")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, parked.next()).transfer();
    parked.lose();
    awaitLine("drop-lost uday acme-dock bytes=0");
    assertEquals(1, drops.underWay());
    var transfers = new HashSet<>(List.of(transfer));
    var clients = new ArrayList<Client>();
    for (var i = 1; i < Drops.UNDER_WAY; i++) {
      var client = new Client("uday", "");
      client.begin(into(workspace, 1, 1, keep("f" + i)));
      transfers.add(assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer());
      clients.add(client);
    }
    assertEquals(Drops.UNDER_WAY, drops.underWay());
    assertEquals(Drops.UNDER_WAY, transfers.size(), "each drop's transfer is its own");
    var ninth = new Client("uday", "");
    ninth.begin(into(workspace, 1, 1, keep("f9")));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.BUSY,
            "The runner has 8 drops under way, the most it takes; try again in a moment."),
        ninth.next());
    var resumed = new Client("uday", "");
    resumed.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 0), resumed.next());
    clients.add(resumed);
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

  /** Its message, said {@code message} unless that is null. */
  private String assertRefused(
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
    return refused.message();
  }

  private void assertBroken(PtyMessage.DropBegin begin, List<PtyMessage> frames, String why)
      throws Exception {
    assertRefused(
        begin, frames, FilesRefusal.FAILED, "The drop's frames were out of order: " + why + ".");
  }

  private void assertLandingRefused(
      FilesConnection.Writes writes, FilesRefusal kind, String message) throws Exception {
    var client = new Client("uday", "", writes);
    client.begin(into(workspace, 1, 0, keep("a")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.FilesRefused(0, kind, message), client.answer());
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
    assertEquals(List.of(), stages());
  }

  private List<Path> staged(String name) throws IOException {
    try (var all = Files.walk(workspace)) {
      return all.filter(path -> path.toString().contains("/" + FileScripts.SAVING))
          .filter(path -> path.getFileName().toString().equals(name))
          .toList();
    }
  }

  private String git(String... args) throws IOException, InterruptedException {
    var command = new ArrayList<>(List.of("git", "-C", workspace.toString()));
    command.addAll(List.of(args));
    var process =
        new ProcessBuilder(command).redirectError(ProcessBuilder.Redirect.DISCARD).start();
    processes.add(process);
    var out = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    assertEquals(0, process.waitFor());
    return out;
  }

  /** Every run started so far has ended, and the host closed its output. */
  private void assertRunsEnded() throws Exception {
    for (var run : runs) {
      run.onExit().get(20, TimeUnit.SECONDS);
      assertThrows(IOException.class, () -> run.getInputStream().read(), "its output is closed");
    }
    runs.clear();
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
}
