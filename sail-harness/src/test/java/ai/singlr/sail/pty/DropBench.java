/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static ai.singlr.sail.pty.DropFrames.bytes;
import static ai.singlr.sail.pty.DropFrames.end;
import static ai.singlr.sail.pty.DropFrames.file;
import static ai.singlr.sail.pty.DropFrames.folder;
import static ai.singlr.sail.pty.DropFrames.into;
import static ai.singlr.sail.pty.DropFrames.writes;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.ByteBuffer;
import java.nio.channels.Pipe;
import java.nio.channels.ReadableByteChannel;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.LongSupplier;
import java.util.function.UnaryOperator;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * The drop tests' shared bench: a home and its workspace in a test's folder, the files scripts run
 * there for real (each script started passing through {@link #edit} first, one {@link #unstartable}
 * refused as an unreachable workspace), a {@link Drops} logging into {@link #lines} whose bounds
 * only a test passes ({@link #drops(Duration, Duration, LongSupplier)}), and clients that serve a
 * drop as a host does; what they started is ended by {@link #close}.
 */
final class DropBench {

  static final String CONTAINER = "acme-dock";

  /** Where the stage's run starts its {@code tar}, for a test to put something before it. */
  static final String TAR = "{ printf '%s\\n' \"$BASHPID\"";

  /** Where the stage's run says it is ready, for a test to put something before it. */
  static final String STAGED = "printf 'ready\\0%s\\0%s\\0' \"$stage\" \"$room\"";

  /** Where the landing says the name an item is about to take, before its rename. */
  static final String TAKING = "printf '%s\\0' \"$final\"";

  /** Where the landing says an item is in place, once it took the name it said it would take. */
  static final String SAY = "printf '\\0'";

  /** How the stage's run holds its stage once it is staged, until the host lets it go. */
  static final String HOLDING = "while printf '\\0' 2>/dev/null; do sleep 1; done";

  /**
   * The landing's sync of what it landed, which a test holds the landing at once it said every
   * name.
   */
  static final String SYNC = "save_landed 2>/dev/null";

  /**
   * The landing {@code script} with its sync left out, for a test of the host itself, whose flush
   * bound runs on the real clock: a disk slow to sync never cuts its landings.
   */
  static String unsynced(String script) {
    assertTrue(script.contains(SYNC), "the landing syncs what it landed");
    return script.replace(SYNC, ":");
  }

  final Path dir;
  Path home;
  Path workspace;
  final List<String> lines = new CopyOnWriteArrayList<>();
  final List<String> readies = new CopyOnWriteArrayList<>();
  final AtomicReference<UnaryOperator<String>> edit =
      new AtomicReference<>(UnaryOperator.identity());
  final AtomicReference<String> unstartable = new AtomicReference<>();
  final List<Process> processes = new CopyOnWriteArrayList<>();
  final List<Process> runs = new CopyOnWriteArrayList<>();
  final List<Thread> serving = new CopyOnWriteArrayList<>();
  final List<Pipe> pipes = new CopyOnWriteArrayList<>();
  final DropSlots.Later later = new Later();

  /** The last landing's run, once it started. */
  volatile Process landing;

  FileScripts files;
  Drops drops;

  DropBench(Path dir) throws IOException {
    this.dir = dir;
    home = Files.createDirectory(dir.toRealPath().resolve("home"));
    workspace = Files.createDirectory(home.resolve("workspace"));
    drops = drops(Drops.RESUMABLE, System::nanoTime);
  }

  /** Every drop a test served has ended within one shared 30 s, and what it started is closed. */
  void close() throws InterruptedException, IOException {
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

  Drops drops(Duration resumable, LongSupplier clock) {
    return drops(resumable, Drops.IDLE, clock);
  }

  /**
   * Drops whose work for later is left on {@link #later}, which a test runs or none does: no bound
   * of the host's, a landing's flush among them, is held against the real disk on the real clock,
   * so no drop here is cut because the disk was slow.
   */
  Drops drops(Duration resumable, Duration idle, LongSupplier clock) {
    return drops(resumable, idle, clock, later);
  }

  Drops drops(Duration resumable, Duration idle, LongSupplier clock, DropSlots.Later later) {
    files =
        new FileScripts(
            command -> {
              var edited = new ArrayList<>(command);
              var at = edited.indexOf("-c") + 1;
              if (edited.get(at).equals(unstartable.get())) {
                throw new IOException("Error: the workspace could not be reached");
              }
              var isLanding = edited.get(at).equals(FileScripts.DROP_LAND);
              edited.set(at, edit.get().apply(edited.get(at)));
              var process =
                  new ProcessBuilder(edited).redirectError(ProcessBuilder.Redirect.DISCARD).start();
              processes.add(process);
              runs.add(process);
              if (isLanding) {
                this.landing = process;
              }
              return process;
            },
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(20)),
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
  final class Client {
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
                return name.equals(session) ? DropGate.OPEN : DropGate.CLOSED;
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
    long hang(String at, List<String> tops, boolean outlives, int size) throws Exception {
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
                          : "[ \"$name\" = '" + tops.getLast() + "' ] && { " + hang + "; }; " + at)
                  : script);
      begin(into(workspace, tops.size(), (long) size * tops.size(), tops.toArray(String[]::new)));
      transfer = assertInstanceOf(PtyMessage.DropReady.class, next()).transfer();
      var content = "a".repeat(size);
      for (var top : tops) {
        send(file(top, content));
        for (var from = 0; from < size; from += PtyMessage.DROP_CHUNK) {
          send(bytes(content.substring(from, Math.min(size, from + PtyMessage.DROP_CHUNK))));
        }
        send(end(content));
      }
      send(new PtyMessage.DropEnd());
      var said = readFifo(reached, "the landing to reach its hung step");
      var atPos = FileScripts.DROP_LAND.indexOf(at);
      var takingPos = FileScripts.DROP_LAND.indexOf(TAKING);
      var sayPos = FileScripts.DROP_LAND.indexOf(SAY);
      assertTrue(atPos >= 0 && takingPos >= 0 && sayPos >= 0, "expected steps in DROP_LAND");
      var lastFields = (atPos > takingPos ? 1 : 0) + (atPos > sayPos ? 1 : 0);
      var expected = 1 + 2 * (tops.size() - 1) + lastFields;
      if (!heard.tryAcquire(expected, 30, TimeUnit.SECONDS)) {
        throw new AssertionError("waited 30 s for the host to hear the names said before the hang");
      }
      return Long.parseLong(said);
    }

    /**
     * {@link #hang}s the landing before it said every name, then passes its bound on its clock: the
     * resume waiting on it.
     */
    Client hungLanding(String at, List<String> tops) throws Exception {
      hang(at, tops, false, 3);
      var resume = resumed();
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

  List<String> stages() throws IOException {
    try (var all = Files.walk(home)) {
      return all.map(Path::getFileName)
          .map(Path::toString)
          .filter(name -> name.startsWith(FileScripts.SAVING))
          .toList();
    }
  }

  List<String> names(Path folder) throws IOException {
    try (var listed = Files.list(folder)) {
      return listed.map(path -> path.getFileName().toString()).sorted().toList();
    }
  }

  static long count(String line, String name) {
    var found = Pattern.compile(" " + name + "=([0-9]+)").matcher(line);
    assertTrue(found.find(), name + " in " + line);
    return Long.parseLong(found.group(1));
  }

  /** A save's temporary in the home, older than any bound. */
  Path stuckSave() throws IOException {
    var temporary = Files.writeString(home.resolve(FileScripts.SAVING + "Stuck00001.part"), "x");
    assertTrue(temporary.toFile().setLastModified(1_700_000_000_000L));
    return temporary;
  }

  /** The words a write is refused in while the save of {@code temporary} is stuck. */
  static String stuck(Path temporary) {
    return "A save in dock has not ended since Sail ended it: a process there still holds "
        + temporary
        + "; when it ends, or once that file is removed, writes resume. Nothing was changed.";
  }

  /**
   * The drop's clock, at {@link #now}: each look a drop's reader takes released on {@link #taken},
   * so a test knows the frame before it was taken; each look its writer into the workspace takes
   * kept by the time it was given, so a test knows the drop moved at a time.
   */
  static final class ReaderClock implements LongSupplier {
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
     * takes nothing more: every write before it said, with its look at this clock. Its stack says
     * so, as no seam does: the writer looks at the clock after each write and whenever its pieces
     * run dry, so no count of its looks tells a write blocked for good from one still moving.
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

  /** Whether a drop's reader is inside {@code type}'s {@code method}. */
  static boolean readerIn(Class<?> type, String method) {
    return Thread.getAllStackTraces().entrySet().stream()
        .filter(thread -> thread.getKey().getName().equals("pty-drop-reader"))
        .flatMap(thread -> Stream.of(thread.getValue()))
        .anyMatch(
            frame ->
                frame.getClassName().equals(type.getName())
                    && frame.getMethodName().equals(method));
  }

  /** Its message, said {@code message} unless that is null. */
  String assertRefused(
      PtyMessage.DropBegin begin, List<PtyMessage> frames, FilesRefusal kind, String message)
      throws Exception {
    var client = new Client("uday", "mine");
    client.begin(begin);
    var first = client.next();
    if (first instanceof PtyMessage.DropReady) {
      client.send(frames.toArray(PtyMessage[]::new));
      first = client.answer();
    }
    return assertRefused(client, first, kind, message);
  }

  /**
   * A drop refused as its first answer, so one said ready fails at once rather than waiting on an
   * answer to frames never sent.
   */
  String assertRefusedAtBegin(PtyMessage.DropBegin begin, FilesRefusal kind, String message)
      throws Exception {
    var client = new Client("uday", "mine");
    client.begin(begin);
    return assertRefused(client, client.next(), kind, message);
  }

  private String assertRefused(Client client, PtyMessage first, FilesRefusal kind, String message)
      throws Exception {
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

  /** Whether a drop's stage holds {@code name} now; not while the stage is walked away. */
  boolean inStage(String name) {
    try (var all = Files.walk(workspace)) {
      return all.anyMatch(
          path ->
              path.toString().contains("/" + FileScripts.SAVING)
                  && path.getFileName().toString().equals(name));
    } catch (IOException | UncheckedIOException walking) {
      return false;
    }
  }

  /** Every run started so far has ended, and the host closed its output. */
  void assertRunsEnded() throws Exception {
    for (var run : runs) {
      run.onExit().get(20, TimeUnit.SECONDS);
      assertThrows(IOException.class, () -> run.getInputStream().read(), "its output is closed");
    }
    runs.clear();
  }

  /**
   * Waits for the landing's run to end, as it does once it landed or its host ended it, however
   * slow the machine: {@link Child#PATIENCE} is the ceiling on one that never ends. Fails at once,
   * the run ended, when it said anything while the drop's reader was still writing it its names:
   * nothing reads what it says until they are all written, so past two pipes' worth of names each
   * waits on the other until the scripts' patience ends the run.
   */
  void awaitLandingEnded() {
    var ceiling = System.nanoTime() + Child.PATIENCE.toNanos();
    while (landing == null || landing.isAlive()) {
      if (landing != null && said(landing) > 0 && readerIn(FileOutputStream.class, "write")) {
        var bytes = said(landing);
        landing.destroyForcibly();
        throw new AssertionError(
            "the landing said "
                + bytes
                + " bytes that nothing reads while Sail still wrote it its names: each waits on"
                + " the other");
      }
      assertTrue(System.nanoTime() < ceiling, "the landing's run never ended");
      Thread.onSpinWait();
    }
  }

  /** How many bytes {@code run} said that nothing has read; none once its output is closed. */
  private static int said(Process run) {
    try {
      return run.getInputStream().available();
    } catch (IOException closed) {
      return 0;
    }
  }

  /** Waits for every drop to end: each logs a line once it let go of its slot. */
  void awaitNoDrop() throws InterruptedException {
    awaitLogged(() -> drops.underWay() == 0, "every drop to end");
  }

  void awaitLine(String line) throws InterruptedException {
    awaitLogged(() -> lines.contains(line), "the line " + line);
  }

  /** Waits for {@code done}, asked again as each line is logged: failing after 30 s naming it. */
  void awaitLogged(BooleanSupplier done, String what) throws InterruptedException {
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
  static void await(CountDownLatch latch, String what) throws InterruptedException {
    if (!latch.await(30, TimeUnit.SECONDS)) {
      throw new AssertionError("waited 30 s for " + what);
    }
  }

  /** FIFO {@code fifo} read to its end, as a script writes it: failing after 30 s naming it. */
  static String readFifo(Path fifo, String what) throws Exception {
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

  static void mkfifo(Path path) throws Exception {
    assertEquals(0, Child.run(new ProcessBuilder("mkfifo", path.toString())).exit());
  }

  /** A client of {@code person} in its session {@code session}, as a host's files connection. */
  Client client(String person, String session) throws IOException {
    return new Client(person, session);
  }

  /** A client whose files connection writes with {@code writes}. */
  Client client(String person, String session, FilesConnection.Writes writes) throws IOException {
    return new Client(person, session, writes);
  }

  /** A client whose files connection writes with {@code writes} into {@code container}. */
  Client client(String person, String session, FilesConnection.Writes writes, String container)
      throws IOException {
    return new Client(person, session, writes, container);
  }
}
