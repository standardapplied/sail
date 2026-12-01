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
import static ai.singlr.sail.pty.DropFrames.savingWrites;
import static ai.singlr.sail.pty.DropFrames.sent;
import static ai.singlr.sail.pty.DropFrames.sha256;
import static ai.singlr.sail.pty.DropFrames.writes;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import ai.singlr.sail.pty.PtyMessage.DropClash;
import ai.singlr.sail.pty.PtyMessage.DropItem;
import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.Pipe;
import java.nio.channels.ReadableByteChannel;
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
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.LockSupport;
import java.util.function.BooleanSupplier;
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

  /** Where the stage's run starts its {@code tar}, for a test to put something before it. */
  private static final String TAR = "{ printf '%s\\n' \"$BASHPID\"";

  /** Where the stage's run says it is ready, for a test to put something before it. */
  private static final String STAGED = "printf 'ready\\0%s\\0%s\\0' \"$stage\" \"$room\"";

  /** Where the landing says an item's name, once the item took it. */
  private static final String SAY = "printf '%s\\0' \"$final\"";

  /** The landing's sync, which a test holds the landing at once it said every name. */
  private static final String SYNC = "sync -f -- \"$dir\" 2>/dev/null";

  @TempDir Path dir;
  private Path home;
  private Path workspace;
  private final List<String> lines = new CopyOnWriteArrayList<>();
  private final List<String> readies = new CopyOnWriteArrayList<>();
  private final AtomicReference<UnaryOperator<String>> edit =
      new AtomicReference<>(UnaryOperator.identity());
  private volatile String unstartable;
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

  /** Every drop a test served has ended within one shared 30 s, and what it started is closed. */
  @AfterEach
  void tearDown() throws InterruptedException, IOException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
    var left = new ArrayList<Thread>();
    for (var thread : serving) {
      if (!thread.join(Duration.ofNanos(Math.max(1, deadline - System.nanoTime())))) {
        left.add(thread);
      }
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
    assertEquals(List.of(), left, "every drop's serving ended within 30 s of its test");
  }

  private Drops drops(Duration resumable, LongSupplier clock) {
    return drops(resumable, Drops.IDLE, clock);
  }

  private Drops drops(Duration resumable, Duration idle, LongSupplier clock) {
    return drops(resumable, idle, clock, DropSlots.Later.REAL);
  }

  private Drops drops(
      Duration resumable, Duration idle, LongSupplier clock, DropSlots.Later later) {
    files =
        new FileScripts(
            command -> {
              var edited = new ArrayList<>(command);
              var at = edited.indexOf("-c") + 1;
              if (edited.get(at).equals(unstartable)) {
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
        idle,
        clock,
        (event, person, container, counts) -> {
          var line = event + " " + person + " " + container + " " + counts;
          if (event.equals("drop-ready")) {
            readies.add(line);
            return;
          }
          synchronized (lines) {
            lines.add(line);
            lines.notifyAll();
          }
        },
        later);
  }

  /**
   * The work a drop leaves for later, run when a test says: each span asked, what then runs, and
   * whether it was called off.
   */
  static final class Later implements DropSlots.Later {
    record Task(Duration after, Runnable then, CompletableFuture<Void> done) {}

    final BlockingQueue<Task> due = new LinkedBlockingQueue<>();

    @Override
    public CompletableFuture<Void> after(Duration after, Runnable then) {
      var task = new Task(after, then, new CompletableFuture<>());
      due.add(task);
      return task.done();
    }

    /** Runs the next task asked for at most {@code within}, the ones before it kept. */
    void runNext(Duration within) throws InterruptedException {
      var skipped = new ArrayList<Task>();
      try {
        while (true) {
          var task = due.poll(30, TimeUnit.SECONDS);
          if (task == null) {
            throw new AssertionError("nothing was left to run within " + within + " in 30 s");
          }
          if (task.after().compareTo(within) > 0) {
            skipped.add(task);
            continue;
          }
          if (!task.done().isCancelled()) {
            task.then().run();
            task.done().complete(null);
          }
          return;
        }
      } finally {
        due.addAll(skipped);
      }
    }
  }

  /** One client connection: what it writes reaches the drop, what the drop says is kept. */
  private final class Client {
    final Pipe pipe = Pipe.open();
    final BlockingQueue<PtyMessage> said = new LinkedBlockingQueue<>();
    final CountDownLatch closed = new CountDownLatch(1);
    final ReadableByteChannel channel =
        new ReadableByteChannel() {
          @Override
          public int read(ByteBuffer into) throws IOException {
            return pipe.source().read(into);
          }

          @Override
          public boolean isOpen() {
            return pipe.source().isOpen();
          }

          @Override
          public void close() throws IOException {
            pipe.source().close();
            closed.countDown();
          }
        };
    final Drops.Place place;
    volatile Thread served;

    /** Whether the host's reply fails as it says progress, and its session ask fails. */
    volatile boolean failsProgress;

    volatile boolean failsSession;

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
              name -> {
                if (failsSession) {
                  throw new IllegalStateException("the session ask failed");
                }
                return name.equals(session);
              },
              message -> {
                if (failsProgress && message instanceof PtyMessage.DropProgress) {
                  throw new IllegalStateException("the reply failed");
                }
                said.add(message);
              });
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
                        drops.resume(channel, resumed, place);
                      } else {
                        drops.begin(channel, (PtyMessage.DropBegin) first, place);
                      }
                    } catch (InterruptedException stopped) {
                      Thread.currentThread().interrupt();
                    }
                  });
      serving.add(thread);
      served = thread;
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

    /** The FIFO a hung landing waits on, once {@link #hang} hung it. */
    Path gate;

    /** The drop {@link #hang} sent, and its landing's clock and later. */
    String transfer;

    AtomicLong now;
    Later later;

    /**
     * Counted down at the drop's reader's first look at the clock once its landing let go of the
     * write lock: its flush's start, read before it waits for the sync.
     */
    CountDownLatch flushing;

    /**
     * A drop of the files {@code tops}, each of {@code size} bytes of "a", whose landing waits on a
     * FIFO ({@link #gate}) at its step {@code at} (before its last item's when it has more, in
     * place of the step when it has one), sent by this client; once the host heard every name said
     * before it. {@code outlives}: the wait is a process of its own, which outlives the landing's
     * end, holding the stage as the landing does; what it is said, its pid. The host heard a name
     * when its landing read the clock under the workspace's write lock, which only a landing reads
     * there: once as it starts, then once per name.
     */
    long hang(String at, List<DropItem> tops, boolean outlives, int size) throws Exception {
      later = new Later();
      now = new AtomicLong(Duration.ofHours(1).toNanos());
      var heard = new Semaphore(0);
      var landed = new AtomicBoolean();
      flushing = new CountDownLatch(1);
      drops =
          drops(
              Drops.RESUMABLE,
              Drops.IDLE,
              () -> {
                var time = now.get();
                if (place.connection().writes().lock().isHeldByCurrentThread()) {
                  heard.release();
                  landed.set(true);
                } else if (landed.get()
                    && Thread.currentThread().getName().equals("pty-drop-reader")) {
                  flushing.countDown();
                }
                return time;
              },
              later);
      var reached = dir.resolve("reached");
      gate = dir.resolve("gate");
      mkfifo(reached);
      mkfifo(gate);
      var hang =
          outlives
              ? "( printf '%s' \"$BASHPID\" > '"
                  + reached
                  + "'; read -r _ < '"
                  + gate
                  + "' ) > /dev/null 2>&1"
              : "printf 0 > '" + reached + "'; read -r _ < '" + gate + "'";
      edit.set(
          script ->
              script.equals(FileScripts.DROP_LAND)
                  ? script.replace(
                      at,
                      tops.size() == 1
                          ? hang
                          : "[ \"$name\" = '"
                              + tops.getLast().name()
                              + "' ] && { "
                              + hang
                              + "; }; "
                              + at)
                  : script);
      begin(into(workspace, tops.size(), (long) size * tops.size(), tops.toArray(DropItem[]::new)));
      transfer = assertInstanceOf(PtyMessage.DropReady.class, next()).transfer();
      var content = "a".repeat(size);
      for (var top : tops) {
        send(file(top.name(), content));
        for (var from = 0; from < size; from += PtyMessage.DROP_CHUNK) {
          send(bytes(content.substring(from, Math.min(size, from + PtyMessage.DROP_CHUNK))));
        }
        send(end(content));
      }
      send(new PtyMessage.DropEnd());
      var said = readFifo(reached, "the landing to reach its hung step");
      if (!heard.tryAcquire(1 + Math.max(1, tops.size() - 1), 30, TimeUnit.SECONDS)) {
        throw new AssertionError("waited 30 s for the host to hear the names said before the hang");
      }
      return Long.parseLong(said);
    }

    /**
     * {@link #hang}s the landing before it said every name, then passes its bound on its clock: the
     * resume waiting on it.
     */
    Client hungLanding(String at, List<DropItem> tops) throws Exception {
      return hungLanding(at, tops, () -> true);
    }

    /**
     * {@link #hungLanding(String, List)}, doing {@code meanwhile} before its bound passes, which
     * says it was done.
     */
    Client hungLanding(String at, List<DropItem> tops, BooleanSupplier meanwhile) throws Exception {
      hang(at, tops, false, 3);
      var resume = resumed();
      assertTrue(meanwhile.getAsBoolean(), "what the test does while the landing hangs is done");
      passBound();
      return resume;
    }

    /**
     * Passes the bound of the landing {@link #hang} hung before it said every name, on its clock,
     * once it looked again a millisecond short of it.
     */
    void passBound() throws InterruptedException {
      assertFalse(
          place.connection().writes().lock().tryLock(),
          "the landing holds the workspace's write lock");
      now.addAndGet(Drops.LANDING.minusMillis(1).toNanos());
      later.runNext(Drops.LANDING);
      assertTrue(
          later.due.stream().anyMatch(task -> task.after().equals(Duration.ofMillis(1))),
          "a landing quiet for less than its bound is looked at again, not ended");
      now.addAndGet(Duration.ofMillis(1).toNanos());
      later.runNext(Duration.ofMillis(1));
    }

    /** Waits until the landing {@link #hang} hung at its sync started its flush on its clock. */
    void awaitFlushing() throws InterruptedException {
      await(flushing, "the drop's reader to start the landing's flush on its clock");
    }

    /** A resume of the drop {@link #hang} sent, waiting on it as it lands. */
    Client resumed() throws Exception {
      var resume = new Client("uday", "");
      resume.resume(transfer);
      await(closed, "the resume to wait on the landing");
      return resume;
    }

    /** The hung landing let go of the write lock, its serving, its stage and its runs. */
    void assertLetGo() throws Exception {
      assertLetGoOfItsRuns();
      assertEquals(List.of(), stages());
    }

    /** The hung landing let go of the write lock, its serving and its runs. */
    void assertLetGoOfItsRuns() throws Exception {
      assertTrue(
          place.connection().writes().lock().tryLock(), "the workspace's write lock was let go");
      place.connection().writes().lock().unlock();
      served.join(Duration.ofSeconds(30));
      assertFalse(served.isAlive(), "the drop's serving ended within 30 s");
      assertEquals(0, drops.underWay());
      assertRunsEnded();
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
        List.of(
            "drop-landed uday acme-dock items=6 bytes="
                + bytes
                + " ms= hash_ms= wait_ms= lock_ms= flush_ms="),
        lines.stream()
            .map(line -> line.replaceAll(" (ms|hash_ms|wait_ms|lock_ms|flush_ms)=[0-9]+", " $1="))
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
   * A drop's begin runs one script in the workspace: its stage's run asks for a stuck save too, so
   * its first byte waits on one exec, the person's decision asked alongside it, so the drop lands
   * with the separate stuck probe unable to start.
   */
  @Test
  void aDropsBeginRunsOneScriptInTheWorkspace() throws Exception {
    unstartable = FileScripts.STUCK;
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 0, keep("a")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    assertEquals(1, runs.size(), "the runs before the drop was ready");
    client.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), client.answer());
    assertEquals(
        2, runs.size(), "the stage's run and the landing's: no save found stuck, no probe");
    assertTrue(
        readies.stream()
            .anyMatch(
                line -> line.matches("drop-ready uday acme-dock stage_ms=[0-9]+ ask_ms=[0-9]+")),
        readies.toString());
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
    drops =
        drops(
            Drops.RESUMABLE,
            () -> {
              var time = now.get();
              if (asked.getCount() == 0) {
                decided.countDown();
              }
              return time;
            });
    var ready = dir.resolve("ready");
    mkfifo(ready);
    edit.set(script -> script.replace(STAGED, "read -r _ < '" + ready + "'; " + STAGED));
    var client =
        new Client(
            "uday",
            "",
            writes(
                () -> {
                  now.addAndGet(Duration.ofMillis(200).toNanos());
                  asked.countDown();
                  return null;
                }));
    client.begin(into(workspace, 1, 0, keep("a")));
    await(decided, "the ask to read the end of the person's decision");
    now.addAndGet(Duration.ofMillis(300).toNanos());
    Files.writeString(ready, "go\n");
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropCancel());
    awaitNoDrop();
    assertEquals(List.of("drop-ready uday acme-dock stage_ms=500 ask_ms=200"), readies);
  }

  /**
   * A drop's first answer never waits on the stuck-save ask: its stage's run says ready first, and
   * the drop takes its first frame once the ask has said.
   */
  @Test
  void aDropsFirstAnswerNeverWaitsOnTheStuckAsk() throws Exception {
    var asked = dir.resolve("asked");
    mkfifo(asked);
    edit.set(
        script -> script.replace("stuck_save() {", "stuck_save() {\n read -r _ < '" + asked + "'"));
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 0, keep("a")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next(), "ready while the ask waits");
    Files.writeString(asked, "go\n");
    client.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), client.answer());
  }

  @Test
  void aWorkspaceThatCannotStageOrLandADropRefusesItAndLeavesNothing() throws Exception {
    unstartable = FileScripts.DROP_STAGE;
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace could not be reached; try again.");
    assertEquals(List.of(), stages());
    unstartable = null;
    var file = Files.writeString(workspace.resolve("notes.md"), "n");
    assertRefused(
        into(file, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.NOT_A_FOLDER,
        "The drop's folder " + file + " cannot take it: not_a_folder.");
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
    edit.set(script -> script.replace(TAR, "cat > /dev/null; exit 43; " + TAR));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(folder("a"), new PtyMessage.DropEnd()),
        FilesRefusal.FAILED,
        "The workspace did not take the drop; nothing was added.");
    assertRunsEnded();
    edit.set(
        script -> script.replace(STAGED, "printf 'ready\\0%s\\0x\\0' \"$stage\"; exec sleep 600"));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    assertRunsEnded();
    edit.set(script -> script.replace(TAR, "exec sleep 600; " + TAR));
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
   * A drop begins and resumes only while its person may still change the workspace, the decision
   * asked again each time: refused before anything is staged, and a parked drop is left parked.
   */
  @Test
  void aDropBeginsAndResumesOnlyWhileThePersonMayStillChangeTheWorkspace() throws Exception {
    var revoked =
        new Client("uday", "", writes(() -> new PtyMessage.Err("You no longer own dock.")));
    revoked.begin(into(workspace, 1, 0, keep("a")));
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_PERMITTED, "You no longer own dock."),
        revoked.next());
    assertEquals(List.of(), stages());
    assertEquals(0, drops.underWay());
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 0, keep("a")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.lose();
    awaitLine("drop-lost uday acme-dock bytes=0");
    var later = new Client("uday", "", writes(() -> new PtyMessage.Err("You no longer own dock.")));
    later.resume(transfer);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_PERMITTED, "You no longer own dock."),
        later.next());
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 0), again.next());
    again.send(folder("a"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a")), again.answer());
  }

  /**
   * A save stuck in the workspace, which the drop's stage run finds once it said it is ready,
   * refuses the drop whole before any byte is taken, in the stuck save's words, as it holds back
   * every write there; once its process has ended, the next drop lands.
   */
  @Test
  void aSaveStuckInTheWorkspaceRefusesADropBeforeAnyByte() throws Exception {
    var temporary = stuckSave();
    var holder = FileWritesTest.holding(temporary);
    processes.add(holder);
    var writes = writes(() -> null);
    var client = new Client("uday", "", writes);
    client.begin(into(workspace, 1, 1, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, stuck(temporary)),
        client.answer(),
        "refused with nothing sent after its begin");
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
   * A save the host found stuck once a drop streamed (one its own lock ended past its go) holds
   * back the drop's landing: refused in its words, nothing landed.
   */
  @Test
  void aSaveFoundStuckWhileADropStreamsHoldsBackItsLanding() throws Exception {
    var writes = writes(() -> null);
    var client = new Client("uday", "", writes);
    var content = "x".repeat(20_000);
    client.begin(into(workspace, 1, content.length(), keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(file("a.txt", content), bytes(content.substring(0, 15_000)));
    awaitSeen(() -> inStage("a.txt"), "a.txt in the drop's stage");
    var temporary = stuckSave();
    var holder = FileWritesTest.holding(temporary);
    processes.add(holder);
    DropFrames.holdBack(writes, temporary);
    client.send(bytes(content.substring(15_000)), end(content), new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, stuck(temporary)), client.answer());
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
  }

  /** A save's temporary in the home, older than any bound. */
  private Path stuckSave() throws IOException {
    var temporary = Files.writeString(home.resolve(FileScripts.SAVING + "Stuck00001.part"), "x");
    assertTrue(temporary.toFile().setLastModified(1_700_000_000_000L));
    return temporary;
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
      "A drop into dock is still finishing; writes there resume once it has ended, and any file it"
          + " was replacing is put back before the next drop. Nothing was changed.";

  /** The words a write is refused in while the save of {@code temporary} is stuck. */
  private static String stuck(Path temporary) {
    return "A save in dock has not ended since Sail ended it: a process there still holds "
        + temporary
        + "; when it ends, or once that file is removed, writes resume. Nothing was changed.";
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
    awaitSeen(() -> inStage("a.txt"), "a.txt in the drop's stage");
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
    drops =
        drops(
            Drops.RESUMABLE,
            () ->
                Thread.currentThread().getName().equals("pty-drop-reader")
                    ? ticks.getAndAdd(tick)
                    : ticks.get());
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 3, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "abc"), "abc"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropProgress(0, 3), client.next());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.next());
    assertTrue(
        lines.getFirst().startsWith("drop-landed uday acme-dock items=1 bytes=3 ms=875 "),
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
        DropStart.begin(
            into(workspace, 1, 3, keep("a.txt")),
            client.place.connection(),
            name -> false,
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
    var unresumable = new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE);
    var stranger = new Client("eve", "");
    stranger.resume(transfer);
    assertEquals(unresumable, stranger.next());
    var elsewhere = new Client("uday", "", writes(() -> null), "acme-other");
    elsewhere.resume(transfer);
    assertEquals(unresumable, elsewhere.next());
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(1, 3), again.next());
    awaitLogged(
        () ->
            lines.stream()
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
  void aCancelledDropLeavesNothingAndTheHostTakesEightAtOnceAndAPersonTwoParkedOnesAmongThem()
      throws Exception {
    var parked = new Client("uday", "");
    parked.begin(into(workspace, 1, 1, keep("f0")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, parked.next()).transfer();
    parked.lose();
    awaitLine("drop-lost uday acme-dock bytes=0");
    assertEquals(1, drops.underWay());
    var transfers = new HashSet<>(List.of(transfer));
    var clients = new ArrayList<Client>();
    for (var i = 1; i < DropSlots.UNDER_WAY; i++) {
      var client = new Client(i < DropSlots.PER_PERSON ? "uday" : "p" + i, "");
      client.begin(into(workspace, 1, 1, keep("f" + i)));
      transfers.add(assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer());
      clients.add(client);
    }
    assertEquals(DropSlots.UNDER_WAY, drops.underWay());
    assertEquals(DropSlots.UNDER_WAY, transfers.size(), "each drop's transfer is its own");
    var ninth = new Client("eve", "");
    ninth.begin(into(workspace, 1, 1, keep("f9")));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.BUSY,
            "The runner has 8 drops under way, the most it takes; try again in a moment."),
        ninth.next());
    clients.getLast().send(new PtyMessage.DropCancel());
    awaitLine("drop-cancelled p7 acme-dock bytes=0");
    var third = new Client("uday", "");
    third.begin(into(workspace, 1, 1, keep("f10")));
    assertEquals(
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.BUSY,
            "You have 2 drops under way, the most one person may; drop again once one has ended."),
        third.next());
    var resumed = new Client("uday", "");
    resumed.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 0), resumed.next());
    clients.add(resumed);
    for (var client : clients.subList(0, clients.size() - 2)) {
      client.send(new PtyMessage.DropCancel());
    }
    resumed.send(new PtyMessage.DropCancel());
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
    assertEquals(List.of(), stages());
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
      var client = new Client("uday", "");
      client.begin(into(workspace, 1, 4, keep("a.txt")));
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
      awaitNoDrop();
      assertEquals(List.of(), stages());
      assertRunsEnded();
    }
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 4, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.FilesList(1, "/"));
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "A drop's connection carries drop frames alone."),
        client.answer());
    awaitNoDrop();
    assertEquals(List.of(), stages());
    assertRunsEnded();
  }

  /**
   * A resume for a drop whose connection the host still serves, one that died without a word (a
   * roam, a sleep), takes it over: that connection is closed and the drop goes on from what the
   * host holds; a stranger's resume takes nothing over.
   */
  @Test
  void aResumeTakesOverADropItsOldConnectionStillServes() throws Exception {
    var ticks = new AtomicLong();
    drops = drops(Drops.RESUMABLE, () -> ticks.getAndAdd(Drops.PROGRESS_EVERY.toNanos()));
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 6, keep("a.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "aaabbb"), bytes("aaa"));
    assertEquals(new PtyMessage.DropProgress(0, 0), client.next());
    assertEquals(new PtyMessage.DropProgress(0, 3), client.next());
    var stranger = new Client("eve", "");
    stranger.resume(transfer);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE),
        stranger.next());
    assertTrue(client.pipe.source().isOpen(), "a stranger's resume takes nothing over");
    var again = new Client("uday", "");
    again.resume(transfer);
    assertEquals(new PtyMessage.DropProgress(0, 3), again.next());
    assertFalse(client.pipe.source().isOpen(), "the old connection was closed");
    assertTrue(lines.contains("drop-lost uday acme-dock bytes=3"), lines.toString());
    again.send(
        file("a.txt", "aaabbb"),
        bytes("bbb"),
        new PtyMessage.DropFileEnd(sha256("aaabbb".getBytes(StandardCharsets.UTF_8))),
        new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
    assertEquals("aaabbb", Files.readString(workspace.resolve("a.txt")));
  }

  /**
   * A resume that takes over a drop its old connection is landing waits for the landing and is
   * answered as it landed: the old connection's end lets in whoever waits to take it over.
   */
  @Test
  void aResumeWhileTheOldConnectionLandsTheDropIsAnsweredLanded() throws Exception {
    var gate = dir.resolve("land-gate");
    var landing = dir.resolve("landing");
    mkfifo(gate);
    mkfifo(landing);
    edit.set(
        script ->
            script.equals(FileScripts.DROP_LAND)
                ? "echo > '" + landing + "'; read -r _ < '" + gate + "'\n" + script
                : script);
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 3, keep("a.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(sent(file("a.txt", "aaa"), "aaa"));
    client.send(new PtyMessage.DropEnd());
    awaitFifo(landing, "the drop's landing to begin");
    var again = new Client("uday", "");
    again.resume(transfer);
    await(client.closed, "the resume to close the old connection");
    Files.writeString(gate, "go\n");
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), again.answer());
    assertEquals("aaa", Files.readString(workspace.resolve("a.txt")));
    awaitNoDrop();
  }

  /**
   * A drop that moves no bytes for the idle bound, its client silent or its workspace taking
   * nothing, is ended in words saying so, and leaves nothing.
   */
  @Test
  void aDropThatMovesNoBytesForTheIdleBoundIsEndedAndLeavesNothing() throws Exception {
    drops = drops(Drops.RESUMABLE, Duration.ofMillis(300), System::nanoTime);
    var idled =
        new PtyMessage.FilesRefused(
            0,
            FilesRefusal.FAILED,
            "The drop moved no bytes for 2 minutes, so Sail ended it and nothing was added; drop"
                + " again.");
    var silent = new Client("uday", "");
    silent.begin(into(workspace, 1, 4, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, silent.next());
    silent.send(file("a.txt", "aaaa"));
    assertEquals(idled, silent.answer());
    awaitNoDrop();
    assertEquals(List.of(), stages());
    assertRunsEnded();
    edit.set(script -> script.replace(TAR, "exec sleep 600; " + TAR));
    var stalled = new Client("uday", "");
    var size = 16L * PtyMessage.DROP_CHUNK;
    stalled.begin(into(workspace, 1, size, keep("big")));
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
    awaitNoDrop();
    assertEquals(List.of(), stages());
    assertRunsEnded();
    stalled.pipe.source().close();
    writer.join();
  }

  @Test
  void aWorkspaceThatStopsTakingBytesHoldsTheReaderNotMemory() throws Exception {
    edit.set(script -> script.replace(TAR, "sleep 20; " + TAR));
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
    awaitSeen(DropsTest::readerInPut, "the drop's reader to wait on its hand-off");
    assertTrue(
        writer.isAlive(),
        "the reader holds at most the hand-off's chunks, so the client's last ones wait on the socket");
    processes.forEach(Process::destroyForcibly);
    awaitNoDrop();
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
    var landing = new Client("uday", "");
    landing.begin(into(workspace, 1, 0, keep("a")));
    var landed = assertInstanceOf(PtyMessage.DropReady.class, landing.next()).transfer();
    landing.send(folder("a"), new PtyMessage.DropEnd());
    landing.lose();
    assertEquals(new PtyMessage.DropLanded(List.of("a")), landing.answer());
    var refusing = new Client("uday", "");
    refusing.begin(into(workspace, 1, 0, keep("b")));
    var refused = assertInstanceOf(PtyMessage.DropReady.class, refusing.next()).transfer();
    refusing.send(folder("c"));
    var refusal = assertInstanceOf(PtyMessage.FilesRefused.class, refusing.answer());
    var again = new Client("uday", "");
    again.resume(landed);
    assertEquals(new PtyMessage.DropLanded(List.of("a")), again.next());
    var twice = new Client("uday", "");
    twice.resume(refused);
    assertEquals(refusal, twice.next());
    var third = new Client("uday", "");
    third.begin(into(workspace, 1, 0, keep("d")));
    assertInstanceOf(PtyMessage.DropReady.class, third.next());
    third.send(folder("d"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("d")), third.answer());
    var forgotten = new Client("uday", "");
    forgotten.resume(landed);
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.NOT_RESUMABLE, Drops.UNRESUMABLE),
        forgotten.next(),
        "a person's last " + DropSlots.PER_PERSON + " answers are kept");
    assertEquals(0, drops.underWay());
  }

  /**
   * The workspace's first complaint while it unpacks (a full disk, as here a folder it cannot write
   * in) ends the drop at once, in the run's words, while the next file is still streaming: once tar
   * holds a few records past the file it could not write.
   */
  @Test
  void aWorkspaceThatCannotWriteADropEndsItAtOnce() throws Exception {
    edit.set(script -> script.replace(TAR, "chmod a-w . || exit 1; " + TAR));
    var size = 2L * PtyMessage.DROP_CHUNK;
    var client = new Client("uday", "");
    client.begin(into(workspace, 2, 1 + size, keep("a"), keep("b")));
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
    awaitNoDrop();
    assertEquals(List.of(), stages());
    assertRunsEnded();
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
    drops =
        drops(
            Drops.RESUMABLE,
            Drops.IDLE,
            () -> {
              readers.add(Thread.currentThread());
              return System.nanoTime();
            });
    edit.set(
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
      var client = new Client("p" + i, "");
      client.begin(into(workspace, 1, size, keep("big" + i)));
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
    awaitNoDrop();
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
   * A drop that keeps moving is never cut, however long it runs: each frame starts its quiet anew,
   * so its idle watch finds it moved within the bound each time it looks.
   */
  @Test
  void aDropThatKeepsMovingIsNeverCut() throws Exception {
    var later = new Later();
    var idle = Duration.ofMillis(300);
    var clock = new ReaderClock();
    drops = drops(Drops.RESUMABLE, idle, clock, later);
    var client = new Client("uday", "");
    var content = "abcdefgh";
    client.begin(into(workspace, 1, content.length(), keep("a.txt")));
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
    drops = drops(Drops.RESUMABLE, idle, clock, later);
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 3, keep("a.txt")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(file("a.txt", "abc"), bytes("ab"));
    client.lose();
    awaitLine("drop-lost uday acme-dock bytes=2");
    clock.awaitIntakeIdle();
    clock.now.addAndGet(Duration.ofHours(1).toNanos());
    var again = new Client("uday", "");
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
    drops = drops(Drops.RESUMABLE, idle, clock, later);
    var size = 8L * PtyMessage.DROP_CHUNK;
    edit.set(
        script ->
            script.replace(
                TAR,
                "head -c "
                    + (512 + 4L * PtyMessage.DROP_CHUNK)
                    + " > /dev/null; exec sleep 600; "
                    + TAR));
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, size, keep("big")));
    var transfer = assertInstanceOf(PtyMessage.DropReady.class, client.next()).transfer();
    client.send(new PtyMessage.DropEntry("big", false, false, 0, size));
    for (var i = 0; i < 8; i++) {
      client.send(new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
    }
    client.send(new PtyMessage.DropFileEnd(sha256(new byte[(int) size])), new PtyMessage.DropEnd());
    awaitSeen(DropsTest::readerFinishing, "the drop's reader to wait on its stream's end");
    clock.awaitIntakeBlocked();
    var again = new Client("uday", "");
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
    assertEquals(0, drops.underWay());
    assertEquals(List.of(), stages());
    assertRunsEnded();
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
    drops = drops(Drops.RESUMABLE, idle, clock, later);
    var paused = dir.resolve("paused");
    var more = dir.resolve("more");
    var rest = dir.resolve("rest");
    for (var fifo : List.of(paused, more, rest)) {
      mkfifo(fifo);
    }
    var blocks = PtyMessage.DROP_CHUNK / 512;
    edit.set(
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
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, size, keep("big")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(new PtyMessage.DropEntry("big", false, false, 0, size));
    for (var i = 0; i < 8; i++) {
      client.send(new PtyMessage.DropBytes(false, new byte[PtyMessage.DROP_CHUNK]));
    }
    client.send(new PtyMessage.DropFileEnd(sha256(new byte[(int) size])), new PtyMessage.DropEnd());
    awaitFifo(paused, "the workspace to stop taking the drop's bytes");
    awaitSeen(DropsTest::readerFinishing, "the drop's reader to wait on its stream's end");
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
    drops = drops(Drops.RESUMABLE, Drops.IDLE, System::nanoTime, later);
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 4, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(
        file("a.txt", "aaaa"),
        new PtyMessage.DropBytes(true, deflated("aaaa".getBytes(StandardCharsets.UTF_8))));
    client.send(end("aaaa"), new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.answer());
    assertFalse(
        DropSlotsTest.Reach.of(drops, later.due).reaches(Drop.class), "a landed drop is let go");
  }

  /** A stage the workspace says is not one of a stage's shape in the home is never removed. */
  @Test
  void aStageTheWorkspaceSaysOutsideItsShapeIsNeverRemoved() throws Exception {
    edit.set(script -> script.replace(STAGED, "printf 'ready\\0%s\\0%s\\0' \"$home\" \"$room\""));
    assertRefused(
        into(workspace, 1, 0, keep("a")),
        List.of(),
        FilesRefusal.FAILED,
        "The workspace did not stage the drop; try again.");
    assertTrue(Files.isDirectory(workspace), "the home was never removed");
    assertRunsEnded();
  }

  /**
   * Keeping both stops at a name's 255 bytes rather than trying ten thousand names under the write
   * lock; and a replace that finds no name for the new item puts back what it would have replaced.
   */
  @Test
  void aLandingThatFindsNoNameStopsAtOnceAndPutsBackWhatItReplaced() throws Exception {
    var longest = "n".repeat(254);
    Files.writeString(workspace.resolve(longest), "old");
    var client = new Client("uday", "");
    client.begin(into(workspace, 1, 0, keep(longest)));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(folder(longest), new PtyMessage.DropEnd());
    var refused = client.said.poll(5, TimeUnit.SECONDS);
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The drop could not be put in place; nothing more was added."),
        refused);
    assertEquals("old", Files.readString(workspace.resolve(longest)));
    edit.set(script -> script.replace("mv -nT -- \"$src\" \"$dir/$final\"", "false"));
    Files.writeString(workspace.resolve("a.txt"), "old");
    var replacing = new Client("uday", "");
    replacing.begin(into(workspace, 1, 3, new DropItem("a.txt", DropClash.REPLACE)));
    assertInstanceOf(PtyMessage.DropReady.class, replacing.next());
    replacing.send(sent(file("a.txt", "new"), "new"));
    replacing.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "The drop could not be put in place; nothing more was added."),
        replacing.answer());
    assertEquals("old", Files.readString(workspace.resolve("a.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * A drop whose reading fails with a runtime error (here the reply that says its progress) is
   * still ended whole: refused as stopped on its own connection, its slot, stage and run gone.
   */
  @Test
  void aRuntimeErrorInADropsReadingEndsItAndLeavesNothing() throws Exception {
    var clock = new ReaderClock();
    drops = drops(Drops.RESUMABLE, clock);
    var client = new Client("uday", "");
    client.failsProgress = true;
    client.begin(into(workspace, 1, 4, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    clock.awaitTaken("the reader to start");
    clock.now.addAndGet(Drops.PROGRESS_EVERY.toNanos());
    client.send(file("a.txt", "aaaa"));
    assertEquals(
        new PtyMessage.FilesRefused(
            0, FilesRefusal.FAILED, "Sail stopped taking the drop; nothing was added."),
        client.answer());
    awaitNoDrop();
    assertEquals(List.of(), stages());
    assertRunsEnded();
  }

  /** A begin that fails with a runtime error lets go of its slot and stages nothing. */
  @Test
  void aRuntimeErrorInABeginLetsGoOfItsSlotAndStagesNothing() throws Exception {
    var client = new Client("uday", "mine");
    client.failsSession = true;
    client.begin(new PtyMessage.DropBegin("", "mine", 1, 4, List.of(keep("shot.png"))));
    client.served.join(Duration.ofSeconds(30));
    assertFalse(client.served.isAlive(), "the begin ended within 30 s");
    assertEquals(0, drops.underWay());
    assertEquals(List.of(), runs, "nothing was run in the workspace");
    assertEquals(List.of(), stages());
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
      edit.set(script -> script.replace(STAGED, ending + STAGED));
      assertRefused(
          into(workspace, 1, 0, keep("a")),
          List.of(),
          FilesRefusal.FAILED,
          "The workspace did not stage the drop; try again.");
      assertRunsEnded();
      assertEquals(List.of(), stages());
    }
  }

  /**
   * A landing lets go of the workspace's write lock once it said every name, so a save runs while
   * the disk syncs, and the drop is answered landed only once the sync ended, its stage gone.
   */
  @Test
  void aLandingLetsGoOfTheWriteLockOnceItSaidEveryNameAndIsAnsweredOnlyOnceTheDiskSynced()
      throws Exception {
    var writes = savingWrites();
    var client = new Client("uday", "", writes);
    client.hang(SYNC, List.of(keep("a.txt")), false, 3);
    client.awaitFlushing();
    assertInstanceOf(
        PtyMessage.FilesWritten.class,
        DropFrames.Saving.of(files, CONTAINER, writes, workspace.resolve("c.txt")).answer(),
        "a save runs while the disk syncs");
    assertEquals(
        List.of(),
        client.said.stream().filter(m -> !(m instanceof PtyMessage.DropProgress)).toList(),
        "no answer before the sync ended");
    Files.writeString(client.gate, "go\n");
    assertEquals(new PtyMessage.DropLanded(List.of("a.txt")), client.answer());
    client.assertLetGo();
    assertEquals(List.of("a.txt", "c.txt"), names(workspace));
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
    var client = new Client("uday", "", writes(() -> null));
    client.hang(SYNC, List.of(keep("a.txt")), false, size);
    client.awaitFlushing();
    var resume = client.resumed();
    client.now.addAndGet(Drops.LANDING.toNanos());
    client.later.runNext(Drops.LANDING);
    assertTrue(
        client.later.due.stream().anyMatch(task -> task.after().equals(flush.minus(Drops.LANDING))),
        "a sync within the bound its bytes give is looked at again, not ended");
    client.now.addAndGet(flush.minus(Drops.LANDING).toNanos());
    client.later.runNext(flush.minus(Drops.LANDING));
    PtyMessage inPlace =
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            1,
            List.of("a.txt"),
            "The drop is in place (a.txt), but the workspace's disk did not finish saving it within"
                + " 10 s.");
    assertEquals(inPlace, client.answer());
    assertEquals(inPlace, resume.next());
    client.assertLetGo();
    assertEquals(size, Files.size(workspace.resolve("a.txt")));
    assertTrue(
        lines.stream()
            .anyMatch(line -> line.startsWith("drop-landed ") && line.endsWith(" sync=cut")),
        lines.toString());
  }

  /**
   * A landing cut after it said its last item, before that item's original left {@code gone}, is
   * answered in place, not saved, saying the original now stands beside the item.
   */
  @Test
  void aLandingCutAfterItsLastNameBeforeItsOriginalLeftGoneSaysWhereTheOriginalIs()
      throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    var flush = Drops.flush(6);
    var client = new Client("uday", "", writes(() -> null));
    client.hang("[ -z \"$aside\" ] || mv", keepThenReplace("a.txt", "b.txt"), false, 3);
    client.awaitFlushing();
    var resume = client.resumed();
    client.now.addAndGet(Drops.LANDING.toNanos());
    assertEquals(Drops.LANDING, flush, "a flush of a few bytes is bounded as a landing's quiet");
    client.later.runNext(Drops.LANDING);
    PtyMessage inPlace =
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            2,
            List.of("a.txt", "b.txt"),
            "The drop is in place (a.txt, b.txt), but the workspace's disk did not finish saving it"
                + " within 10 s."
                + besideItself("b.txt", "b 2.txt"));
    assertEquals(inPlace, client.answer());
    assertEquals(inPlace, resume.next());
    client.assertLetGo();
    assertEquals("aaa", Files.readString(workspace.resolve("b.txt")));
    assertEquals("old", Files.readString(workspace.resolve("b 2.txt")));
  }

  /** A sync that fails is no landing: the items are answered in place, not saved. */
  @Test
  void aLandingWhoseSyncFailsIsAnsweredInPlaceButNotSaved() throws Exception {
    edit.set(
        script -> script.equals(FileScripts.DROP_LAND) ? script.replace(SYNC, "false") : script);
    var client = new Client("uday", "", writes(() -> null));
    client.begin(into(workspace, 1, 1, keep("a.txt")));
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
    awaitNoDrop();
    assertEquals(List.of("a.txt"), names(workspace));
    assertEquals(List.of(), stages());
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
   * A landing hung before it said every name (a rename on a frozen disk) is ended at its bound and
   * refused naming the items in place, the resume waiting on it answered the same, the workspace's
   * write lock let go and its stage removed.
   */
  @Test
  void aLandingHungBeforeItsLastNameIsEndedAtItsBoundAndRefusedNamingWhatIsInPlace()
      throws Exception {
    var client = new Client("uday", "", writes(() -> null));
    var resume = client.hungLanding("src=$stage/d/$name", List.of(keep("a.txt"), keep("b.txt")));
    var refused = partly("");
    assertEquals(refused, client.answer());
    assertEquals(refused, resume.next());
    client.assertLetGo();
    assertEquals(List.of("a.txt"), names(workspace));
  }

  /**
   * The answer to a landing cut once it put a.txt of a.txt and b.txt in place, then {@code more}.
   */
  private static PtyMessage partly(String more) {
    return new PtyMessage.DropInPlace(
        FilesRefusal.PARTLY,
        1,
        List.of("a.txt"),
        "Only part of the drop was put in place, 1 of 2: a.txt; the rest was not added." + more);
  }

  /** What a cut landing put back beside its name, in its answer's words. */
  private static String beside(String was, String now) {
    return " %s was in the way of putting your old %s back; it is now %s.".formatted(was, was, now);
  }

  /** What a cut landing put back beside the item that took its name, in its answer's words. */
  private static String besideItself(String was, String now) {
    return " Your old %s is now %s, beside the %s the drop put in its place."
        .formatted(was, now, was);
  }

  /** Something else takes {@code name} in the workspace while a landing hangs: done. */
  private boolean taken(String name) {
    try {
      Files.writeString(workspace.resolve(name), "third");
    } catch (IOException failed) {
      throw new UncheckedIOException(failed);
    }
    return true;
  }

  /**
   * Hangs the landing of {@code tops} at its step {@code at} (its last item's), does {@code
   * meanwhile}, then passes its bound: its answer, the resume waiting on it answered the same and
   * the workspace's write lock let go.
   */
  private PtyMessage cutAt(String at, List<DropItem> tops, BooleanSupplier meanwhile)
      throws Exception {
    var client = new Client("uday", "", writes(() -> null));
    var resume = client.hungLanding(at, tops, meanwhile);
    var answer = client.answer();
    assertEquals(answer, resume.next());
    client.assertLetGoOfItsRuns();
    return answer;
  }

  private static List<DropItem> keepThenReplace(String keep, String replace) {
    return List.of(keep(keep), new DropItem(replace, DropClash.REPLACE));
  }

  /** Cut before it moved aside the file an item replaces: that file stays where it was. */
  @Test
  void aLandingCutBeforeItsAsideLeavesTheOriginalAtItsName() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    assertEquals(
        partly(""),
        cutAt("if [ \"$clash\" = replace ]", keepThenReplace("a.txt", "b.txt"), () -> true));
    assertEquals(List.of("a.txt", "b.txt"), names(workspace));
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * Cut after it moved aside the file an item replaces, before the item took its name: the stage's
   * removal puts that file back at its name.
   */
  @Test
  void aLandingCutAfterItMovedAsideWhatAnItemReplacesPutsItBack() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    assertEquals(
        partly(""), cutAt("final=$name n=1", keepThenReplace("a.txt", "b.txt"), () -> true));
    assertEquals(List.of("a.txt", "b.txt"), names(workspace));
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * Cut once the item took its name, before it was said and its original left {@code gone}: the
   * original is put beside the item, an extra file, never a lost one, and the answer says where and
   * that the item is in place: every item is, the disk not asked to save them.
   */
  @Test
  void aLandingCutOnceTheItemTookItsNamePutsTheOriginalBesideIt() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.UNFLUSHED,
            2,
            List.of("a.txt", "b.txt"),
            "The drop is in place (a.txt, b.txt), but its landing was cut before the workspace's"
                + " disk saved it."
                + besideItself("b.txt", "b 2.txt")),
        cutAt(SAY, keepThenReplace("a.txt", "b.txt"), () -> true));
    assertEquals(List.of("a.txt", "b 2.txt", "b.txt"), names(workspace));
    assertEquals("aaa", Files.readString(workspace.resolve("b.txt")));
    assertEquals("old", Files.readString(workspace.resolve("b 2.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * A landing ended once an item took its name, before it said so, with an item still to land: that
   * item is answered in place after those said, its original beside it; only the item after it is
   * not added, the one to send again.
   */
  @Test
  void aLandingEndedOnceAnItemTookItsNameAnswersThatItemInPlace() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    edit.set(
        script ->
            script.equals(FileScripts.DROP_LAND)
                ? script.replace(SAY, "[ \"$name\" = b.txt ] && exit 1; " + SAY)
                : script);
    var client = new Client("uday", "", writes(() -> null));
    client.begin(
        into(
            workspace,
            3,
            3,
            keep("a.txt"),
            new DropItem("b.txt", DropClash.REPLACE),
            keep("c.txt")));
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
            "Only part of the drop was put in place, 2 of 3: a.txt, b.txt; the rest was not added."
                + besideItself("b.txt", "b 2.txt")),
        client.answer());
    awaitNoDrop();
    assertEquals(List.of("a.txt", "b 2.txt", "b.txt"), names(workspace));
    assertEquals("a", Files.readString(workspace.resolve("b.txt")));
    assertEquals("old", Files.readString(workspace.resolve("b 2.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * A name taken by something else while the landing hung (an agent, a terminal, a build): the
   * original is put beside it, never deleted, and the answer says where.
   */
  @Test
  void anOriginalWhoseNameIsTakenAtItsRestoreIsPutBesideIt() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    assertEquals(
        partly(beside("b.txt", "b 2.txt")),
        cutAt("final=$name n=1", keepThenReplace("a.txt", "b.txt"), () -> taken("b.txt")));
    assertEquals("third", Files.readString(workspace.resolve("b.txt")));
    assertEquals("old", Files.readString(workspace.resolve("b 2.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * An original that cannot be put back (a folder made read-only meanwhile) stays in the stage,
   * which nothing removes: the answer says where it is, the next drop is refused saying so, and
   * once the folder takes changes again, the next drop puts it back first and lands.
   */
  @Test
  void anOriginalThatCannotBePutBackIsKeptUntilALaterDropPutsItBack() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    PtyMessage answer;
    try {
      answer =
          cutAt(
              "final=$name n=1",
              keepThenReplace("a.txt", "b.txt"),
              () -> workspace.toFile().setWritable(false, false));
      var stage = workspace.resolve(stages().getFirst());
      var gone = stage.resolve("gone");
      assertEquals(
          partly(
              " Your old b.txt could not be put back, so Sail keeps it in "
                  + gone
                  + " and puts it back before the next drop."),
          answer);
      assertEquals("old", Files.readString(gone.resolve("b.txt")));
      awaitSeen(() -> !worksIn(stage, -1), "no process to work in the kept stage");
      var refused = new Client("uday", "", writes(() -> null));
      refused.begin(into(workspace, 1, 1, keep("c.txt")));
      assertEquals(
          new PtyMessage.FilesRefused(
              0,
              FilesRefusal.FAILED,
              "An earlier drop could not put back a file it was replacing, so Sail keeps it in "
                  + gone
                  + "; drops into this workspace resume once it is put back, which each drop tries"
                  + " first. Nothing was added."),
          refused.next());
      assertEquals("old", Files.readString(gone.resolve("b.txt")));
    } finally {
      assertTrue(workspace.toFile().setWritable(true, true));
    }
    var next = new Client("uday", "", writes(() -> null));
    next.begin(into(workspace, 1, 1, keep("c.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, next.next());
    next.send(sent(file("c.txt", "c"), "c"));
    next.send(new PtyMessage.DropEnd());
    assertEquals(new PtyMessage.DropLanded(List.of("c.txt")), next.answer());
    assertEquals(List.of("a.txt", "b.txt", "c.txt"), names(workspace));
    assertEquals("old", Files.readString(workspace.resolve("b.txt")));
    assertEquals(List.of(), stages());
  }

  /**
   * Two items replacing, the first landed and the second cut after its aside: the first's original
   * is replaced, never put back beside it, and the second's is put back at its name.
   */
  @Test
  void ofTwoReplacingItemsOnlyTheOneThatNeverLandedGetsItsOriginalBack() throws Exception {
    Files.writeString(workspace.resolve("a.txt"), "oldA");
    Files.writeString(workspace.resolve("b.txt"), "oldB");
    assertEquals(
        partly(""),
        cutAt(
            "final=$name n=1",
            List.of(
                new DropItem("a.txt", DropClash.REPLACE), new DropItem("b.txt", DropClash.REPLACE)),
            () -> true));
    assertEquals(List.of("a.txt", "b.txt"), names(workspace));
    assertEquals("aaa", Files.readString(workspace.resolve("a.txt")));
    assertEquals("oldB", Files.readString(workspace.resolve("b.txt")));
  }

  /**
   * A replaced folder whose name a file took meanwhile is put back whole beside it, named as a
   * folder is ("b.txt 2", no extension split).
   */
  @Test
  void aReplacedFolderIsPutBackWholeBesideAFileThatTookItsName() throws Exception {
    Files.writeString(Files.createDirectories(workspace.resolve("b.txt")).resolve("f"), "old-f");
    assertEquals(
        partly(beside("b.txt", "b.txt 2")),
        cutAt("final=$name n=1", keepThenReplace("a.txt", "b.txt"), () -> taken("b.txt")));
    assertEquals("old-f", Files.readString(workspace.resolve("b.txt 2/f")));
    assertEquals("third", Files.readString(workspace.resolve("b.txt")));
  }

  /**
   * Names with spaces, a leading dash and glob characters are put back as they are, beside a name
   * taken meanwhile before the last extension, and a name the glob would match is never touched.
   */
  @Test
  void oddNamesArePutBackAsTheyAre() throws Exception {
    var odd = "-b [1]?.tar.gz";
    Files.writeString(workspace.resolve(odd), "old-odd");
    Files.writeString(workspace.resolve("[1]?.tar.gz"), "decoy");
    var answer = cutAt("final=$name n=1", keepThenReplace("-x *.txt", odd), () -> taken(odd));
    assertEquals(
        new PtyMessage.DropInPlace(
            FilesRefusal.PARTLY,
            1,
            List.of("-x *.txt"),
            "Only part of the drop was put in place, 1 of 2: -x *.txt; the rest was not added."
                + beside(odd, "-b [1]?.tar 2.gz")),
        answer);
    assertEquals("old-odd", Files.readString(workspace.resolve("-b [1]?.tar 2.gz")));
    assertEquals("third", Files.readString(workspace.resolve(odd)));
    assertEquals("decoy", Files.readString(workspace.resolve("[1]?.tar.gz")));
  }

  /**
   * A landing whose process outlives its end at the bound (one a frozen disk holds, still able to
   * rename) holds back every write in the workspace, as a save's does: the save queued behind it is
   * refused, as is a drop begun meanwhile, whose sweep keeps the stage; once that process has
   * ended, the next save is written, and the next drop's sweep removes the stage.
   */
  @Test
  void aLandingThatOutlivesItsBoundHoldsBackWritesUntilItsProcessEnds() throws Exception {
    Files.writeString(workspace.resolve("b.txt"), "old");
    var writes = savingWrites();
    var client = new Client("uday", "", writes);
    var landing =
        client.hang(
            "final=$name n=1",
            List.of(keep("a.txt"), new DropItem("b.txt", DropClash.REPLACE)),
            true,
            3);
    try {
      var resume = client.resumed();
      var queued = DropFrames.Saving.of(files, CONTAINER, writes, workspace.resolve("c.txt"));
      awaitSeen(() -> writes.lock().hasQueuedThreads(), "the save to wait behind the landing");
      client.passBound();
      var refused =
          new PtyMessage.DropInPlace(
              FilesRefusal.PARTLY,
              1,
              List.of("a.txt"),
              "Only part of the drop was put in place, 1 of 2: a.txt; the rest may still be put in"
                  + " place, as its landing has not ended. Any file it was replacing is kept, and"
                  + " put back before the next drop.");
      assertEquals(refused, client.answer());
      assertEquals(refused, resume.next());
      var kept = stages().stream().map(workspace::resolve).filter(Files::isDirectory).toList();
      assertEquals(1, kept.size(), "the stage its process holds is kept");
      var stage = kept.getFirst();
      assertEquals("old", Files.readString(stage.resolve("gone/b.txt")), "the original is kept");
      assertFalse(Files.exists(workspace.resolve("b.txt")));
      assertEquals(
          new PtyMessage.FilesRefused(7, FilesRefusal.FAILED, STUCK_LANDING),
          queued.answer(),
          "the save queued behind the landing is held back");
      awaitSeen(
          () -> !worksIn(stage, landing), "only the landing's own process to work in its stage");
      var meanwhile = new Client("uday", "", writes);
      meanwhile.begin(into(workspace, 1, 1, keep("m.txt")));
      assertInstanceOf(PtyMessage.DropReady.class, meanwhile.next());
      assertEquals(
          new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, STUCK_LANDING), meanwhile.answer());
      assertTrue(Files.isDirectory(stage), "a drop's sweep keeps the stage the landing works in");
      Files.writeString(client.gate, "go\n");
      ProcessHandle.of(landing).orElseThrow().onExit().get(30, TimeUnit.SECONDS);
      assertInstanceOf(
          PtyMessage.FilesWritten.class,
          DropFrames.Saving.of(files, CONTAINER, writes, workspace.resolve("d.txt")).answer());
      awaitSeen(() -> !worksIn(stage, -1), "no process to work in the kept stage");
      var next = new Client("uday", "", writes);
      next.begin(into(workspace, 1, 1, keep("e.txt")));
      assertInstanceOf(PtyMessage.DropReady.class, next.next());
      next.send(sent(file("e.txt", "e"), "e"));
      next.send(new PtyMessage.DropEnd());
      assertEquals(new PtyMessage.DropLanded(List.of("e.txt")), next.answer());
      assertEquals(List.of(), stages(), "the next drop's sweep removed the stage");
      assertEquals(List.of("a.txt", "b.txt", "d.txt", "e.txt"), names(workspace));
      assertEquals("old", Files.readString(workspace.resolve("b.txt")), "the sweep put it back");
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
    var client = new Client("uday", "", writes);
    assertEquals(null, client.place.connection().askedOnce());
    var gone = home.resolve(FileScripts.SAVING + "Gone000001.part");
    var later = stuckSave();
    var holder = FileWritesTest.holding(later);
    processes.add(holder);
    DropFrames.holdBack(writes, gone);
    var recorded = new AtomicBoolean();
    edit.set(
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
    client.begin(into(workspace, 1, 1, keep("a.txt")));
    assertInstanceOf(PtyMessage.DropReady.class, client.next());
    client.send(sent(file("a.txt", "a"), "a"));
    client.send(new PtyMessage.DropEnd());
    assertEquals(
        new PtyMessage.FilesRefused(0, FilesRefusal.FAILED, stuck(later)), client.answer());
    assertTrue(recorded.get(), "the drop asked about the save it found");
    awaitNoDrop();
    assertEquals(List.of(), names(workspace));
  }

  /**
   * A sentence names at most five of the items in place, in at most 400 chars of names, the rest
   * counted.
   */
  @Test
  void aSentenceNamesAtMostFiveItemsInFourHundredCharsAndCountsTheRest() {
    assertEquals("a", DropLanding.named(List.of("a")));
    assertEquals(
        "a, b, c, d, e and 2 more", DropLanding.named(List.of("a", "b", "c", "d", "e", "f", "g")));
    var two = "x".repeat(200);
    assertEquals(two + ", " + two + " and 1 more", DropLanding.named(List.of(two, two, "y")));
    assertEquals(two + " and 1 more", DropLanding.named(List.of(two, "z".repeat(201))));
  }

  /**
   * The drop's clock, at {@link #now}: each look a drop's reader takes released on {@link #taken},
   * so a test knows the frame before it was taken; each look its writer into the workspace takes
   * kept by the time it was given, so a test knows the drop moved at a time.
   */
  private static final class ReaderClock implements LongSupplier {
    final AtomicLong now = new AtomicLong(Duration.ofHours(1).toNanos());
    final Semaphore taken = new Semaphore(0);

    private long latest;
    private int writesAtLatest;
    private volatile Thread intake;

    @Override
    public long getAsLong() {
      var at = now.get();
      var thread = Thread.currentThread().getName();
      if (thread.equals("pty-drop-reader")) {
        taken.release();
      } else if (thread.equals("pty-drop-intake")) {
        intake = Thread.currentThread();
        synchronized (this) {
          writesAtLatest = at == latest ? writesAtLatest + 1 : 1;
          latest = at;
          notifyAll();
        }
      }
      return at;
    }

    /**
     * Waits for {@code count} writes looked at {@code at}, the clock held there: the drop moved
     * then, as the writer looks once it set the time of the one before.
     */
    synchronized void awaitWrites(long at, int count) throws InterruptedException {
      var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
      while (latest != at || writesAtLatest < count) {
        var left = deadline - System.nanoTime();
        if (left <= 0) {
          throw new AssertionError("waited 30 s for " + count + " writes into the workspace");
        }
        TimeUnit.NANOSECONDS.timedWait(this, left);
      }
    }

    /**
     * Waits until the drop's writer into the workspace is idle: it took its last look at this clock
     * and waits for a piece, every piece handed to it written.
     */
    void awaitIntakeIdle() {
      awaitSeen(
          () -> {
            var writer = intake;
            return writer != null
                && writer.getState() == Thread.State.WAITING
                && Stream.of(writer.getStackTrace())
                    .anyMatch(
                        frame ->
                            frame.getClassName().equals(DropIntake.class.getName())
                                && frame.getMethodName().equals("next"));
          },
          "the drop's writer into the workspace to be idle");
    }

    /**
     * Waits until the drop's writer into the workspace is blocked writing into a workspace that
     * takes nothing more: every write before it said, with its look at this clock.
     */
    void awaitIntakeBlocked() {
      awaitSeen(
          () -> {
            var writer = intake;
            if (writer == null) {
              return false;
            }
            var stack = writer.getStackTrace();
            return stack.length > 0
                && stack[0].isNativeMethod()
                && Stream.of(stack)
                    .anyMatch(
                        frame ->
                            frame.getClassName().equals(DropIntake.class.getName())
                                && frame.getMethodName().equals("write"));
          },
          "the drop's writer into the workspace to block writing into it");
    }

    void awaitTaken(String what) throws InterruptedException {
      if (!taken.tryAcquire(30, TimeUnit.SECONDS)) {
        throw new AssertionError("waited 30 s for the drop's reader to take " + what);
      }
    }
  }

  /** Whether a drop's reader waits for the workspace to take its stream's end. */
  private static boolean readerFinishing() {
    return readerIn(DropIntake.class, "finish");
  }

  /** Whether a drop's reader is inside {@code type}'s {@code method}. */
  private static boolean readerIn(Class<?> type, String method) {
    return Thread.getAllStackTraces().entrySet().stream()
        .filter(thread -> thread.getKey().getName().equals("pty-drop-reader"))
        .flatMap(thread -> Stream.of(thread.getValue()))
        .anyMatch(
            frame ->
                frame.getClassName().equals(type.getName())
                    && frame.getMethodName().equals(method));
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
    client.served.join(Duration.ofSeconds(30));
    assertFalse(client.served.isAlive(), "the drop's serving ended within 30 s");
    assertEquals(List.of(), List.copyOf(client.said), "the drop is answered once");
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

  /** Whether a drop's stage holds {@code name} now; not while the stage is walked away. */
  private boolean inStage(String name) {
    try (var all = Files.walk(workspace)) {
      return all.anyMatch(
          path ->
              path.toString().contains("/" + FileScripts.SAVING)
                  && path.getFileName().toString().equals(name));
    } catch (IOException | UncheckedIOException walking) {
      return false;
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

  /** Waits for every drop to end: each logs a line once it let go of its slot. */
  private void awaitNoDrop() throws InterruptedException {
    awaitLogged(() -> drops.underWay() == 0, "every drop to end");
  }

  private void awaitLine(String line) throws InterruptedException {
    awaitLogged(() -> lines.contains(line), "the line " + line);
  }

  /** Waits for {@code done}, asked again as each line is logged: failing after 30 s naming it. */
  private void awaitLogged(BooleanSupplier done, String what) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
    synchronized (lines) {
      while (!done.getAsBoolean()) {
        var left = deadline - System.nanoTime();
        if (left <= 0) {
          throw new AssertionError("waited 30 s for " + what + "; logged: " + lines);
        }
        lines.wait(TimeUnit.NANOSECONDS.toMillis(left) + 1);
      }
    }
  }

  /**
   * Waits for {@code done}, a state no event announces (a file on disk, a thread's stack), looked
   * at until it holds: failing after 30 s naming it.
   */
  static void awaitSeen(BooleanSupplier done, String what) {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
    while (!done.getAsBoolean()) {
      if (System.nanoTime() > deadline) {
        throw new AssertionError("waited 30 s for " + what);
      }
      Thread.onSpinWait();
    }
  }

  /** Waits for {@code latch}: failing after 30 s naming {@code what}. */
  private static void await(CountDownLatch latch, String what) throws InterruptedException {
    if (!latch.await(30, TimeUnit.SECONDS)) {
      throw new AssertionError("waited 30 s for " + what);
    }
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

  /** FIFO {@code fifo} read to its end, as a script writes it: failing after 30 s naming it. */
  private static String readFifo(Path fifo, String what) throws Exception {
    var read = new CompletableFuture<String>();
    Thread.ofVirtual()
        .start(
            () -> {
              try {
                read.complete(Files.readString(fifo));
              } catch (IOException failed) {
                read.completeExceptionally(failed);
              }
            });
    try {
      return read.get(30, TimeUnit.SECONDS);
    } catch (TimeoutException late) {
      throw new AssertionError("waited 30 s for " + what);
    }
  }

  private static void mkfifo(Path path) throws Exception {
    assertEquals(0, Child.run(new ProcessBuilder("mkfifo", path.toString())).exit());
  }
}
