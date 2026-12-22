/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.locks.Condition;
import java.util.concurrent.locks.ReentrantLock;

/**
 * One live conversation: a {@link Pty} and its child, a gather thread that drains the pty
 * unconditionally into the {@link RingJournal} (the child is never backpressured — the ghostty
 * discipline), and any number of subscribers, each served by its own sender thread over a bounded
 * queue. Attach (journal snapshot + subscription) and the gather fanout (append + delivery)
 * serialize on one lock so no byte falls between a subscriber's replay and its live stream; the
 * blocking pty read stays outside the lock. A subscriber that cannot keep up is paused — its
 * backlog dropped, marked by {@code Paused}/{@code Continued} frames — while the writer and
 * everyone else stay live.
 *
 * <p>Exactly one subscriber holds the write token; input from anyone else is refused. Input never
 * blocks the connection that sends it: the write-token holder's keystrokes are offered onto a queue
 * bounded in frames and bytes, drained by a dedicated platform writer thread (the mirror of the
 * gather thread), so a child that has stopped reading (Ctrl-S, a stopped job) backs up the queue —
 * answered {@code BACKLOG} — rather than pinning the caller's virtual thread inside a blocking
 * foreign write or growing the host heap. Attach answers with the pty's live geometry ({@code
 * Resized}), the journal tail bracketed by {@code ReplayBegin}/{@code ReplayEnd}, then who holds
 * the write token ({@code WriterChanged}) — so the replay is parsed in the geometry that produced
 * it and an observer knows it is one — and streams from there. The tail is preceded by the input
 * modes in force where it starts ({@link TermModes}), which the client's reset before a replay
 * would otherwise lose with the bytes that set them. When the child exits — or a pty or journal
 * failure ends it — every subscriber hears {@code SessionEnded} and the corpse stays readable until
 * the host reaps it.
 *
 * <p>A session outlives its host. At creation the master is pushed into systemd's descriptor store
 * ({@link SdNotify}) and a {@link SessionMeta} sidecar is kept current beside the ring; a host that
 * is being replaced {@link #handoff() hands off} — stops reading without closing anything — and its
 * successor {@link #resume resumes} from the inherited master, the ring and the sidecar. The child
 * never notices: bytes it writes meanwhile wait in the kernel. Its exit status crosses the gap
 * through the exit file its {@link PtyChildShim} records, since only a parent can collect it.
 */
public final class PtySession implements AutoCloseable {

  /** A connected client; {@code deliver} is called from this subscriber's own sender thread. */
  public interface Client {
    void deliver(PtyMessage message);
  }

  /**
   * The outcome of offering input: taken onto the writer queue, refused, or refused for backlog.
   */
  public enum WriteOutcome {
    ACCEPTED,
    NOT_WRITER,
    BACKLOG
  }

  /** Capabilities this host understands and retains per subscriber; unknown names are ignored. */
  private static final Set<String> KNOWN_READS =
      Set.of(
          PtyMessage.Attach.READ_CWD,
          PtyMessage.Attach.READ_PROGRAM,
          PtyMessage.Attach.READ_RESIZE_MARK);

  /** Bounded chunks drained from the PTY master immediately before applying a size change. */
  private static final int PRE_RESIZE_DRAIN_CHUNKS = 4;

  private record OutputEffects(
      PtyMessage.Attention beforeAttention,
      PtyMessage.Attention afterAttention,
      boolean attentionChanged,
      byte[] statusQueryReply) {}

  private record Subscriber(
      long id,
      Client client,
      SubscriberQueue queue,
      String asker,
      String fde,
      boolean wantsWrite,
      AtomicBoolean shown,
      Set<String> reads) {
    boolean reads(String capability) {
      return reads.contains(capability);
    }
  }

  private record Keystroke(long seq, byte[] bytes) {}

  /** What was lost when no exit file survives a handoff: the reason names it, never a silent 0. */
  public static final String STATUS_LOST = "exited (status lost across a host handoff)";

  private static final String IO_ERROR = "io-error: ";
  private static final java.util.regex.Pattern EXITED =
      java.util.regex.Pattern.compile("exited\\((-?\\d+)\\)");

  private static final long PID_REUSE_SLACK_MILLIS = 5_000;

  private static final long KILL_WAIT_SECONDS = 5;

  /**
   * How long a session whose terminal was hung up has to end before it is asked to terminate: a
   * shell ends on a hangup at once, its history written, where an interactive one ignores {@code
   * SIGTERM}.
   */
  static final Duration HANGUP_GRACE = Duration.ofSeconds(1);

  /**
   * The child as this host can reach it: the {@link Process} it spawned, or — after a handoff — an
   * orphan it only knows by pid, whose status is read from the exit file its shim wrote.
   */
  private sealed interface Child {
    long pid();

    /** Sends the child {@code SIGHUP}, as a terminal that closes does, while it runs. */
    void hangUp();

    void destroy();

    /** Kills the child's tree as {@link #killTree} does; {@code session} names it in the log. */
    void destroyForcibly(String session);

    /** Completes once the child is gone. */
    CompletableFuture<?> exited();

    /** Waits for the child to be gone and names how it ended. */
    String exitReason();
  }

  private record Spawned(Process process) implements Child {
    @Override
    public long pid() {
      return process.pid();
    }

    @Override
    public void hangUp() {
      if (process.isAlive()) {
        Native.kill(process.pid(), Native.SIGHUP);
      }
    }

    @Override
    public void destroy() {
      process.destroy();
    }

    @Override
    public void destroyForcibly(String session) {
      killTree(process.toHandle(), session);
    }

    @Override
    public CompletableFuture<?> exited() {
      return process.onExit();
    }

    @Override
    public String exitReason() {
      return "exited(" + process.onExit().join().exitValue() + ")";
    }
  }

  private record Adopted(long pid, Optional<ProcessHandle> handle, Path exitFile) implements Child {
    @Override
    public void hangUp() {
      handle
          .filter(ProcessHandle::isAlive)
          .ifPresent(shim -> Native.kill(shim.pid(), Native.SIGHUP));
    }

    @Override
    public void destroy() {
      handle.ifPresent(ProcessHandle::destroy);
    }

    @Override
    public void destroyForcibly(String session) {
      handle.ifPresent(shim -> killTree(shim, session));
    }

    @Override
    public CompletableFuture<?> exited() {
      return handle
          .<CompletableFuture<?>>map(ProcessHandle::onExit)
          .orElseGet(() -> CompletableFuture.completedFuture(null));
    }

    /**
     * The shim is this process's own child when the host became another binary in place, and the
     * JDK waits for a process it did not start without collecting it: it is collected here.
     */
    @Override
    public String exitReason() {
      handle.ifPresent(
          shim -> {
            shim.onExit().join();
            Native.reap(shim.pid());
          });
      try {
        return "exited(" + Integer.parseInt(Files.readString(exitFile).strip()) + ")";
      } catch (IOException | NumberFormatException lost) {
        return STATUS_LOST;
      }
    }
  }

  /**
   * Kills the session's command and everything else under its shim first, then gives the shim up to
   * {@value #KILL_WAIT_SECONDS} s to exit on its own, which it does only once it has reaped its
   * command, and kills it if it has not. Killing the shim first would leave the command's zombie to
   * whoever reaps orphans, and the ending would be published while it is still in the process
   * table. A shim that outlives the wait is said so, by session and pid.
   */
  private static void killTree(ProcessHandle shim, String session) {
    var descendants = shim.descendants().toList();
    descendants.forEach(ProcessHandle::destroyForcibly);
    if (!descendants.isEmpty() && !exitsWithinTheKillWait(shim)) {
      System.err.println(
          "pty-host: kill-wait-expired session="
              + session
              + " pid="
              + shim.pid()
              + " reason=its shim had not exited "
              + KILL_WAIT_SECONDS
              + " s after its command was killed, so it is killed too");
    }
    shim.destroyForcibly();
  }

  private static boolean exitsWithinTheKillWait(ProcessHandle shim) {
    try {
      shim.onExit().get(KILL_WAIT_SECONDS, TimeUnit.SECONDS);
      return true;
    } catch (TimeoutException | ExecutionException late) {
      return false;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return false;
    }
  }

  /**
   * What a session was born as: its name, the id of this incarnation of that name, the FDE who
   * created it, the project whose container it runs in (blank for the node itself), the room it is
   * pinned to (blank for none), the child as requested, and the harness it runs ({@link
   * PtyMessage.Agent#NONE} for a command), whose {@code command} is the harness's own and never the
   * line that started it — the facts every listing and every emitted event carry. Names are
   * reusable (a corpse's name may be created again); {@code instanceId} is minted once per create
   * and never reused, so a client that only ever saw two corpses of one name can still tell which
   * life each belonged to.
   */
  public record Origin(
      String name,
      String instanceId,
      String ownerFde,
      String project,
      String room,
      List<String> command,
      String workspace,
      PtyMessage.Agent agent) {
    public Origin {
      if (instanceId == null || instanceId.isBlank()) {
        throw new IllegalArgumentException("A session incarnation needs a non-blank instance id.");
      }
      command = List.copyOf(command);
      workspace = Objects.toString(workspace, "");
      agent = Objects.requireNonNullElse(agent, PtyMessage.Agent.NONE);
    }

    /** A session that runs {@code command} in {@code workspace}. */
    public Origin(
        String name,
        String instanceId,
        String ownerFde,
        String project,
        String room,
        List<String> command,
        String workspace) {
      this(name, instanceId, ownerFde, project, room, command, workspace, PtyMessage.Agent.NONE);
    }

    /** A session in the project's own container, or on the host when it names no project. */
    public Origin(
        String name,
        String instanceId,
        String ownerFde,
        String project,
        String room,
        List<String> command) {
      this(name, instanceId, ownerFde, project, room, command, "");
    }

    /**
     * The instance the session runs in: the project's container, or for a workspace its own
     * instance, {@code <project>-<workspace>}, which the host admitted by name and keys first.
     */
    public String instance() {
      return workspace.isBlank() ? project : project + "-" + workspace;
    }

    public boolean roomBound() {
      return room != null && !room.isBlank();
    }
  }

  private static final Runnable NO_OP = () -> {};

  private final Origin origin;
  private final PtyEvents events;
  private final Pty pty;
  private final Child child;
  private final Journal journal;
  private final SessionFiles files;
  private final SdNotify notify;
  private final String cwd;
  private final String hostVersion;
  private final long createdAtMillis;
  private final TermBoundary boundary = new TermBoundary();
  private final TermModes modes;
  private final TermAttention attention;
  private final CwdWatcher cwdWatcher;
  private final Runnable sameSizeWinch;

  /**
   * Whether {@link #boundary} reflects the stream exactly. Always for a session born here; for a
   * resumed one only if its state could be rebuilt from retained history that starts at a recorded
   * safe boundary (or at the stream's start). Otherwise the ring may end inside an escape sequence
   * a fresh parser would mistake for text, so no new safe checkpoints are recorded — every later
   * replay is best-effort, never falsely safe.
   */
  private boolean boundaryKnown = true;

  private final int queueCapacity;

  /** A replayed journal crosses the wire in frames this large — well under the 1 MiB frame cap. */
  static final int REPLAY_CHUNK = 256 * 1024;

  /**
   * A resync replays only this recent a tail — the link just proved too slow for the whole ring.
   */
  static final int RESYNC_TAIL = 256 * 1024;

  /** The writer queue backs up to this many keystrokes before input is refused as backlog. */
  static final int MAX_INPUT_BACKLOG = 512;

  /**
   * Queued plus in-flight input is held to this many bytes: a writer whose child stopped reading
   * hears {@code BACKLOG} before it can grow the host heap, however large its legal frames are.
   */
  static final int MAX_INPUT_BACKLOG_BYTES = 1 << 20;

  /** Minimum interval between host-synthesized {@code OSC 7501;?} replies (stops echo loops). */
  static final long HOST_REPLY_COOLDOWN_NANOS = TimeUnit.SECONDS.toNanos(1);

  /** Minimum interval between sidecar writes for rapid same-kind attention updates on gather. */
  private static final long ATTENTION_PERSIST_COOLDOWN_NANOS = TimeUnit.SECONDS.toNanos(1);

  /** The attach replay window: everything the journal holds. */
  private final int replayMax;

  private final Map<Long, Subscriber> subscribers = new ConcurrentHashMap<>();
  private final Set<Thread> senders = ConcurrentHashMap.newKeySet();

  /** Replays of its end under way to attaches that came after it ended ({@link #replayEnded}). */
  private final AtomicInteger replaying = new AtomicInteger();

  private final ReentrantLock inputLock = new ReentrantLock();
  private final Condition inputAvailable = inputLock.newCondition();
  private final Deque<Keystroke> inputQueue = new ArrayDeque<>(MAX_INPUT_BACKLOG);
  private final Semaphore inputBudget = new Semaphore(MAX_INPUT_BACKLOG_BYTES);
  private final HostReplySlot hostReplies = new HostReplySlot();

  /** Single coalesced, cooldown-throttled slot for detached {@code OSC 7501;?} host replies. */
  private static final class HostReplySlot {
    private byte[] pending;
    private long lastReplyNanos;
    private boolean hasReplied;

    boolean offer(byte[] bytes, long nowNanos) {
      if (hasReplied && nowNanos - lastReplyNanos < HOST_REPLY_COOLDOWN_NANOS) {
        return false;
      }
      hasReplied = true;
      lastReplyNanos = nowNanos;
      pending = bytes;
      return true;
    }

    boolean isEmpty() {
      return pending == null;
    }

    byte[] poll() {
      var reply = pending;
      pending = null;
      return reply;
    }

    void clear() {
      pending = null;
    }
  }

  private final Object fanout = new Object();
  private final AtomicLong subscriberIds = new AtomicLong();
  private final AtomicLong lastInputSeq = new AtomicLong(-1);
  private final CountDownLatch gatherDone = new CountDownLatch(1);
  private volatile Thread writerThread;
  private final long createdAt = System.nanoTime();
  private volatile long writerId = -1;
  private volatile String writerFde = "";
  private volatile String writerClient = "";
  private int cols;
  private int rows;
  private volatile String endedReason;
  private volatile String yieldedReason;
  private volatile String yieldedRecord;
  private volatile long endedAtNanos;
  private volatile boolean everAttached;

  /** Closed: its ring is let go, so an ended session has nothing left to replay. */
  private volatile boolean released;

  private volatile boolean handedOff;
  private volatile PtyMessage.Program currentProgram;

  private PtySession(
      Origin origin,
      PtyEvents events,
      Pty pty,
      Child child,
      Journal journal,
      SessionFiles files,
      SdNotify notify,
      String cwd,
      String hostVersion,
      long createdAtMillis,
      int queueCapacity,
      int cols,
      int rows,
      CwdProbe.Tracking cwdTracking,
      String initialCwd,
      PtyMessage.Program initialProgram,
      PtyMessage.Attention initialAttention,
      Runnable sameSizeWinch) {
    this.origin = origin;
    this.events = events;
    this.pty = pty;
    this.child = child;
    this.journal = journal;
    this.files = files;
    this.notify = notify;
    this.cwd = cwd;
    this.hostVersion = hostVersion;
    this.createdAtMillis = createdAtMillis;
    this.queueCapacity = queueCapacity;
    this.cols = cols;
    this.rows = rows;
    this.replayMax = (int) Math.min(journal.capacity(), Integer.MAX_VALUE);
    this.modes = new TermModes(journal.capacity());
    this.attention = new TermAttention(initialAttention);
    this.currentProgram = initialProgram;
    var tracking = Objects.requireNonNullElse(cwdTracking, CwdProbe.Tracking.LOCAL);
    this.cwdWatcher =
        new CwdWatcher(
            origin.name(),
            tracking.resolve(pty, child.pid()),
            initialCwd,
            tracking.settle(),
            tracking.cooldown(),
            () -> true,
            this::updateReading,
            true);
    this.sameSizeWinch = Objects.requireNonNullElse(sameSizeWinch, NO_OP);
  }

  /**
   * Spawns {@code argv} — the process actually executed, which may wrap {@code origin.command()} in
   * a container exec lane — and starts gathering its output. The master goes into the descriptor
   * store at once, so a host crash from here on preserves the session as well as a restart does.
   */
  public static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      SessionFiles files,
      long journalCapacity,
      int cols,
      int rows,
      String hostVersion,
      SdNotify notify)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        files,
        journalCapacity,
        cols,
        rows,
        hostVersion,
        notify,
        CwdProbe.Tracking.LOCAL);
  }

  /**
   * As {@link #start(Origin, PtyEvents, List, Map, Path, SessionFiles, long, int, int, String,
   * SdNotify)}, with explicit folder tracking ({@link CwdProbe.Tracking}).
   */
  public static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      SessionFiles files,
      long journalCapacity,
      int cols,
      int rows,
      String hostVersion,
      SdNotify notify,
      CwdProbe.Tracking cwdTracking)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        files,
        journalCapacity,
        cols,
        rows,
        hostVersion,
        notify,
        cwdTracking,
        NO_OP);
  }

  /**
   * As {@link #start(Origin, PtyEvents, List, Map, Path, SessionFiles, long, int, int, String,
   * SdNotify, CwdProbe.Tracking)}, with an optional {@code sameSizeWinch} hook invoked outside the
   * fanout lock when the writer re-asserts the PTY's current size.
   */
  public static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      SessionFiles files,
      long journalCapacity,
      int cols,
      int rows,
      String hostVersion,
      SdNotify notify,
      CwdProbe.Tracking cwdTracking,
      Runnable sameSizeWinch)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        RingJournal.open(files.ring(), journalCapacity),
        files,
        cols,
        rows,
        hostVersion,
        notify,
        4096,
        cwdTracking,
        sameSizeWinch);
  }

  /** A session beside {@code journalPath}, outside any host: no version, no store. */
  public static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      Path journalPath,
      long journalCapacity,
      int cols,
      int rows)
      throws IOException {
    return start(origin, events, argv, env, cwd, journalPath, journalCapacity, cols, rows, 4096);
  }

  static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      Path journalPath,
      long journalCapacity,
      int cols,
      int rows,
      int queueCapacity)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        RingJournal.open(journalPath, journalCapacity),
        SessionFiles.beside(journalPath),
        cols,
        rows,
        "",
        SdNotify.NONE,
        queueCapacity,
        CwdProbe.Tracking.LOCAL,
        NO_OP);
  }

  static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      Journal journal,
      SessionFiles files,
      int cols,
      int rows,
      int queueCapacity)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        journal,
        files,
        cols,
        rows,
        "",
        SdNotify.NONE,
        queueCapacity,
        CwdProbe.Tracking.LOCAL,
        NO_OP);
  }

  static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      Path journalPath,
      long journalCapacity,
      int cols,
      int rows,
      CwdProbe.Tracking cwdTracking)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        journalPath,
        journalCapacity,
        cols,
        rows,
        4096,
        cwdTracking);
  }

  static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      Path journalPath,
      long journalCapacity,
      int cols,
      int rows,
      int queueCapacity,
      CwdProbe.Tracking cwdTracking)
      throws IOException {
    return start(
        origin,
        events,
        argv,
        env,
        cwd,
        RingJournal.open(journalPath, journalCapacity),
        SessionFiles.beside(journalPath),
        cols,
        rows,
        "",
        SdNotify.NONE,
        queueCapacity,
        cwdTracking,
        NO_OP);
  }

  private static PtySession start(
      Origin origin,
      PtyEvents events,
      List<String> argv,
      Map<String, String> env,
      Path cwd,
      Journal journal,
      SessionFiles files,
      int cols,
      int rows,
      String hostVersion,
      SdNotify notify,
      int queueCapacity,
      CwdProbe.Tracking cwdTracking,
      Runnable sameSizeWinch)
      throws IOException {
    Pty pty;
    try {
      PtyMessage.Resize.requireValid(cols, rows);
      pty = Pty.open(cols, rows);
    } catch (IOException | RuntimeException e) {
      journal.close();
      throw e;
    }
    Process child;
    try {
      child = pty.spawn(argv, env, cwd);
    } catch (IOException | RuntimeException e) {
      pty.close();
      journal.close();
      throw e;
    }
    notify.storeFd(origin.name(), pty.fd());
    var tracking = Objects.requireNonNullElse(cwdTracking, CwdProbe.Tracking.LOCAL);
    var session =
        new PtySession(
            origin,
            events,
            pty,
            new Spawned(child),
            journal,
            files,
            notify,
            cwd.toString(),
            hostVersion,
            System.currentTimeMillis(),
            queueCapacity,
            cols,
            rows,
            tracking,
            tracking.initialCwd(),
            null,
            PtyMessage.Attention.NONE,
            sameSizeWinch);
    session.persistMeta();
    session.cwdWatcher.armOnOutput();
    session.startThreads();
    emitQuietly(() -> events.sessionStarted(origin));
    return session;
  }

  /**
   * Continues a session a previous host handed off: the inherited master, the ring it was writing,
   * and the sidecar that says what it was. The child is an orphan of the old host, reached by pid;
   * the keyboard's last holder is restored (under an id no new subscriber can be given) so the same
   * FDE reclaims it on reconnect exactly as from a ghost attachment; the never-attached grace
   * starts over, since whoever was attached lost the transport with the old host. No start event:
   * the session is not new. The orphan's exit ends the gather once the terminal has drained, as
   * {@link Pty#spawn} has it for a child of this host's own, so a silent job left holding the
   * terminal never keeps the session open.
   */
  public static PtySession resume(
      SessionMeta meta,
      PtyEvents events,
      Pty pty,
      Journal journal,
      SessionFiles files,
      SdNotify notify) {
    return resume(meta, events, pty, journal, files, notify, 4096, CwdProbe.Tracking.LOCAL, NO_OP);
  }

  /**
   * As {@link #resume(SessionMeta, PtyEvents, Pty, Journal, SessionFiles, SdNotify)}, with explicit
   * folder tracking ({@link CwdProbe.Tracking}).
   */
  public static PtySession resume(
      SessionMeta meta,
      PtyEvents events,
      Pty pty,
      Journal journal,
      SessionFiles files,
      SdNotify notify,
      CwdProbe.Tracking cwdTracking) {
    return resume(meta, events, pty, journal, files, notify, 4096, cwdTracking, NO_OP);
  }

  /**
   * As {@link #resume(SessionMeta, PtyEvents, Pty, Journal, SessionFiles, SdNotify,
   * CwdProbe.Tracking)}, with an optional {@code sameSizeWinch} hook invoked outside the fanout
   * lock when the writer re-asserts the PTY's current size.
   */
  public static PtySession resume(
      SessionMeta meta,
      PtyEvents events,
      Pty pty,
      Journal journal,
      SessionFiles files,
      SdNotify notify,
      CwdProbe.Tracking cwdTracking,
      Runnable sameSizeWinch) {
    return resume(meta, events, pty, journal, files, notify, 4096, cwdTracking, sameSizeWinch);
  }

  static PtySession resume(
      SessionMeta meta,
      PtyEvents events,
      Pty pty,
      Journal journal,
      SessionFiles files,
      SdNotify notify,
      int queueCapacity) {
    return resume(
        meta, events, pty, journal, files, notify, queueCapacity, CwdProbe.Tracking.LOCAL, NO_OP);
  }

  static PtySession resume(
      SessionMeta meta,
      PtyEvents events,
      Pty pty,
      Journal journal,
      SessionFiles files,
      SdNotify notify,
      int queueCapacity,
      CwdProbe.Tracking cwdTracking) {
    return resume(meta, events, pty, journal, files, notify, queueCapacity, cwdTracking, NO_OP);
  }

  static PtySession resume(
      SessionMeta meta,
      PtyEvents events,
      Pty pty,
      Journal journal,
      SessionFiles files,
      SdNotify notify,
      int queueCapacity,
      CwdProbe.Tracking cwdTracking,
      Runnable sameSizeWinch) {
    var child =
        new Adopted(
            meta.childPid(),
            ProcessHandle.of(meta.childPid()).filter(h -> startedBy(h, meta.createdAt())),
            files.exit());
    var tracking = Objects.requireNonNullElse(cwdTracking, CwdProbe.Tracking.LOCAL);
    var initialCwd = meta.lastCwd().isEmpty() ? tracking.initialCwd() : meta.lastCwd();
    var cols = sanitizeCols(meta.cols());
    var rows = sanitizeRows(meta.rows());
    var healedGeometry = cols != meta.cols() || rows != meta.rows();
    if (healedGeometry) {
      try {
        pty.resize(cols, rows);
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
    var session =
        new PtySession(
            meta.origin(),
            events,
            pty,
            child,
            journal,
            files,
            notify,
            meta.cwd(),
            meta.hostVersion(),
            meta.createdAt(),
            queueCapacity,
            cols,
            rows,
            tracking,
            initialCwd,
            meta.lastProgram().isEmpty() ? null : meta.lastProgram(),
            meta.lastAttention(),
            sameSizeWinch);
    session.writerId = meta.writerId();
    session.writerFde = meta.writerFde();
    session.subscriberIds.set(Math.max(0, meta.writerId()));
    session.everAttached = meta.everAttached();
    if (healedGeometry) {
      session.persistMeta();
    }
    session.rebuildTrackers();
    session.cwdWatcher.armOnOutput();
    child.exited().thenRun(pty::endOnceDrained);
    session.startThreads();
    return session;
  }

  private static int sanitizeCols(int cols) {
    if (cols < PtyMessage.Resize.MIN_COLS) {
      return PtyMessage.Resize.DEFAULT_COLS;
    }
    return Math.min(cols, PtyMessage.Resize.MAX_COLS);
  }

  private static int sanitizeRows(int rows) {
    if (rows < PtyMessage.Resize.MIN_ROWS) {
      return PtyMessage.Resize.DEFAULT_ROWS;
    }
    return Math.min(rows, PtyMessage.Resize.MAX_ROWS);
  }

  /**
   * A pid can be recycled while no host is watching: the child dies in the restart gap and an
   * unrelated process takes its number. The session was created after its child started, so a
   * process that began later than that — beyond the clock slack between {@code /proc} start times
   * and wall-clock stamps — is someone else's, and must be neither waited on nor signalled. Its
   * ending then comes from the exit file, or is reported lost.
   */
  private static boolean startedBy(ProcessHandle handle, long createdAtMillis) {
    return handle
        .info()
        .startInstant()
        .map(start -> start.toEpochMilli() <= createdAtMillis + PID_REUSE_SLACK_MILLIS)
        .orElse(true);
  }

  /**
   * Rebuilds the boundary and the input modes from the ring a predecessor wrote. The modes are read
   * from all the ring holds, its oldest byte on, safe or not: a sequence cut at its start reads as
   * text, as it does to a client. Those set before the ring's oldest byte are not in it, so they
   * are taken for a fresh terminal's.
   */
  private void rebuildTrackers() {
    try {
      var window = journal.window();
      modes.feed(window.startOffset(), window.bytes(), window.bytes().length);
      var retained = journal.tail((int) Math.min(Integer.MAX_VALUE, journal.capacity()));
      boundaryKnown = retained.safe() || retained.startOffset() == 0;
      if (boundaryKnown) {
        boundary.feed(retained.bytes(), retained.bytes().length);
      }
    } catch (IOException unreadable) {
      boundaryKnown = false;
    }
  }

  private void startThreads() {
    Thread.ofPlatform().name("pty-gather-" + origin.name()).start(this::gather);
    writerThread = Thread.ofPlatform().name("pty-write-" + origin.name()).start(this::drainInput);
  }

  /** The sidecar as of now — geometry, keyboard and attachment included. */
  public synchronized SessionMeta meta() {
    return new SessionMeta(
        origin,
        cwd,
        cols,
        rows,
        writerFde,
        writerId,
        child.pid(),
        createdAtMillis,
        hostVersion,
        everAttached,
        cwdWatcher.current(),
        lastProgram(),
        lastAttention());
  }

  /** The last known shell working directory, or blank when none has been observed yet. */
  public String lastCwd() {
    return cwdWatcher.current();
  }

  /**
   * The last known foreground program, or {@link PtyMessage.Program#NONE} when the shell itself is
   * in front or no foreground program has been observed yet.
   */
  public PtyMessage.Program lastProgram() {
    return Objects.requireNonNullElse(currentProgram, PtyMessage.Program.NONE);
  }

  /**
   * The strongest unread attention raised while no shown client was watching, or {@link
   * PtyMessage.Attention#NONE} when none is pending.
   */
  public PtyMessage.Attention lastAttention() {
    return attention.current();
  }

  /**
   * Rewrites the sidecar. A failure is logged and swallowed: a sidecar the successor cannot read
   * costs the handoff of this one session, which is the loud {@code lost in handoff} at the next
   * start, never a refused resize or attach now. After a handoff the sidecar belongs to the
   * successor; a connection of this host dropping late (its detach releasing the keyboard) must not
   * overwrite what the successor is about to read. Serialized on the session: a resize and a
   * keyboard transfer persisting at once would race on the same temporary file and could leave the
   * older snapshot as the one on disk, restoring a stale holder or geometry after a restart.
   */
  private synchronized void persistMeta() {
    if (handedOff) {
      return;
    }
    writeMetaQuietly(meta());
  }

  private void writeMetaQuietly(SessionMeta snapshot) {
    try {
      snapshot.write(files.meta());
    } catch (IOException | RuntimeException e) {
      System.err.println(
          "pty-host: sidecar write failed session=" + origin.name() + " reason=" + e);
    }
  }

  /**
   * Stops serving without ending anything: the read loop lets go of the master, the keyboard queue
   * is dropped, subscribers are released (their transport dies with this host anyway) and the ring
   * is closed for the successor to reopen. Returns the master descriptor, which stays open — the
   * store already holds its duplicate, and closing it here would hang the child up. A session that
   * already ended returns the number its master had, which is closed: its host hands on the masters
   * of live sessions alone.
   */
  public int handoff() {
    cwdWatcher.stop();
    SessionMeta snapshot;
    synchronized (this) {
      snapshot = meta();
      writeMetaQuietly(snapshot);
      handedOff = true;
    }
    pty.release();
    var writer = writerThread;
    if (writer != null) {
      writer.interrupt();
    }
    var gathered = false;
    try {
      gathered = gatherDone.await(5, TimeUnit.SECONDS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
    if (gathered && live()) {
      var finalAttention = lastAttention();
      if (!finalAttention.equals(snapshot.lastAttention())) {
        synchronized (this) {
          writeMetaQuietly(
              new SessionMeta(
                  snapshot.origin(),
                  snapshot.cwd(),
                  snapshot.cols(),
                  snapshot.rows(),
                  snapshot.writerFde(),
                  snapshot.writerId(),
                  snapshot.childPid(),
                  snapshot.createdAt(),
                  snapshot.hostVersion(),
                  snapshot.everAttached(),
                  snapshot.lastCwd(),
                  snapshot.lastProgram(),
                  finalAttention));
        }
      }
    }
    synchronized (this) {
      subscribers.values().forEach(subscriber -> subscriber.queue().clearAnd(new PtyMessage.Ok()));
      subscribers.clear();
    }
    try {
      journal.close();
    } catch (IOException e) {
      System.err.println("pty-host: ring close failed session=" + origin.name() + " reason=" + e);
    }
    return pty.fd();
  }

  /**
   * Runs one event emission, swallowing anything it throws: the session facts are observational, so
   * no {@link PtyEvents} failure may end, stall, or refuse the session it describes.
   */
  private static void emitQuietly(Runnable emission) {
    try {
      emission.run();
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
  }

  /** Reused PTY read buffer; guarded strictly by {@link #fanout}. */
  private final byte[] readBuf = new byte[65536];

  private void gather() {
    String failure = null;
    try {
      while (pty.waitReadable()) {
        int n;
        OutputEffects effects = null;
        synchronized (fanout) {
          n = pty.readAvailable(readBuf);
          if (n > 0) {
            effects = recordAndBroadcastLocked(readBuf, n);
          }
        }
        if (n < 0) {
          break;
        }
        if (effects != null) {
          afterOutput(effects);
        }
      }
    } catch (IOException e) {
      failure = handedOff ? null : IO_ERROR + e.getMessage();
    } finally {
      try {
        if (!handedOff) {
          publishEnding(failure);
        }
      } finally {
        gatherDone.countDown();
      }
    }
  }

  private OutputEffects recordAndBroadcastLocked(byte[] buf, int n) throws IOException {
    var at = journal.totalWritten();
    journal.append(buf, n);
    boundary.feed(buf, n);
    modes.feed(at, buf, n);
    var beforeAttention = attention.current();
    var update = attention.feed(buf, n, hasShownSubscriber(), System.currentTimeMillis());
    var afterAttention = attention.current();
    var statusQueryReply = hasLiveWriter() ? null : update.statusQueryReply();
    if (boundaryKnown && boundary.atSafeLineStart()) {
      journal.markSafe();
    }
    var chunk = new byte[n];
    System.arraycopy(buf, 0, chunk, 0, n);
    var output = new PtyMessage.Output(lastInputSeq.get(), chunk);
    subscribers.values().forEach(subscriber -> subscriber.queue().enqueue(output));
    return new OutputEffects(beforeAttention, afterAttention, update.changed(), statusQueryReply);
  }

  private void afterOutput(OutputEffects effects) {
    if (effects.statusQueryReply() != null) {
      offerHostReply(effects.statusQueryReply());
    }
    if (effects.attentionChanged()) {
      if (attention.shouldPersist(
          effects.beforeAttention(),
          effects.afterAttention(),
          System.nanoTime(),
          ATTENTION_PERSIST_COOLDOWN_NANOS)) {
        persistMeta();
      }
      emitQuietly(() -> events.attentionChanged(origin));
    }
    cwdWatcher.noteOutput();
  }

  private void drainPreResizeLocked(java.util.List<OutputEffects> effectsOut) throws IOException {
    for (var i = 0; i < PRE_RESIZE_DRAIN_CHUNKS; i++) {
      int n;
      try {
        n = pty.readAvailable(readBuf);
      } catch (IOException ptyReadFailed) {
        return;
      }
      if (n <= 0) {
        return;
      }
      effectsOut.add(recordAndBroadcastLocked(readBuf, n));
    }
  }

  private void updateReading(CwdProbe.Reading reading) {
    var programChanged = false;
    synchronized (this) {
      var cwdChanged = false;
      synchronized (fanout) {
        if (!handedOff && endedReason == null) {
          if (CwdProbe.isValidPath(reading.path()) && cwdWatcher.update(reading.path())) {
            cwdChanged = true;
            var frame = new PtyMessage.Cwd(reading.path());
            subscribers.values().stream()
                .filter(subscriber -> subscriber.reads(PtyMessage.Attach.READ_CWD))
                .forEach(subscriber -> subscriber.queue().force(frame));
          }
          var nextProgram = reading.program();
          if (nextProgram != null) {
            var previous = Objects.requireNonNullElse(currentProgram, PtyMessage.Program.NONE);
            var valueChanged = !nextProgram.equals(previous);
            var firstObserved = currentProgram == null;
            if (valueChanged || firstObserved) {
              currentProgram = nextProgram;
              programChanged = valueChanged;
              subscribers.values().stream()
                  .filter(subscriber -> subscriber.reads(PtyMessage.Attach.READ_PROGRAM))
                  .forEach(subscriber -> subscriber.queue().force(nextProgram));
            }
          }
        }
      }
      if (cwdChanged || programChanged) {
        persistMeta();
      }
    }
    if (programChanged) {
      emitQuietly(() -> events.programChanged(origin));
    }
  }

  private void publishEnding(String failure) {
    cwdWatcher.stop();
    var reason = endReason(failure);
    notify.removeFd(origin.name());
    emitQuietly(() -> events.beforeSessionEnded(origin, reason));
    synchronized (fanout) {
      endedAtNanos = System.nanoTime();
      endedReason = reason;
      var ended = new PtyMessage.SessionEnded(reason);
      subscribers.values().forEach(subscriber -> subscriber.queue().force(ended));
    }
    emitQuietly(() -> events.sessionEnded(origin, reason));
  }

  /**
   * The reason the session ends, computed with the pty already released so nothing can wedge. On a
   * pty or journal failure the child may still be alive — close the pty and kill it outright, its
   * command first, which its shim reaps before it exits, so the command is gone before the ending
   * is published, because {@link #close()} skips its escalation once the gather is done and a child
   * that shrugs off SIGHUP and SIGTERM would otherwise outlive its session untracked; the reason is
   * the failure. Otherwise the child has exited (or a yield displaced it): close the pty, then read
   * its exit status, which returns at once because the child is already gone.
   */
  private String endReason(String failure) {
    if (failure != null) {
      pty.close();
      child.destroyForcibly(origin.name());
      var unused = child.exitReason();
      return failure;
    }
    pty.close();
    return Objects.requireNonNullElse(yieldedReason, child.exitReason());
  }

  private void drainInput() {
    try {
      while (true) {
        Keystroke keystroke = null;
        byte[] hostReply = null;
        inputLock.lock();
        try {
          while (inputQueue.isEmpty() && hostReplies.isEmpty()) {
            inputAvailable.await();
          }
          keystroke = inputQueue.pollFirst();
          if (keystroke == null) {
            hostReply = hostReplies.poll();
          }
        } finally {
          inputLock.unlock();
        }
        if (keystroke != null) {
          try {
            lastInputSeq.set(keystroke.seq());
            pty.write(keystroke.bytes());
          } finally {
            inputBudget.release(keystroke.bytes().length);
          }
        } else if (hostReply != null && !hasLiveWriterSynced()) {
          pty.write(hostReply);
        }
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    } catch (IOException failed) {
      var unused = failed;
    }
  }

  /**
   * Re-baselines a subscriber whose pause dropped part of the stream: under the fanout lock, the
   * journal tail replaces whatever accumulated in its queue (those bytes are inside the snapshot),
   * so the client hears {@code Continued}, a bracketed replay, then live traffic — exactly-once
   * against the journal, never a screen with its middle missing. The overflow that paused it
   * cleared every pending frame, geometry and writer answers included, so the snapshot is framed
   * the way an attach is — {@code Resized}, the replay, {@code WriterChanged} — and built under the
   * session monitor, so a token transfer racing it is heard once, after it, never lost behind it.
   */
  private synchronized void resync(Subscriber subscriber) {
    synchronized (fanout) {
      try {
        var snapshot = new java.util.ArrayList<PtyMessage>();
        snapshot.add(new PtyMessage.Resized(cols, rows));
        snapshot.addAll(
            replayMessages(
                RESYNC_TAIL,
                PtyMessage.Attach.NO_RESUME,
                subscriber.reads(PtyMessage.Attach.READ_CWD),
                subscriber.reads(PtyMessage.Attach.READ_PROGRAM)));
        snapshot.add(new PtyMessage.WriterChanged(writerFde, subscriber.id() == writerId));
        subscriber.queue().replaceWith(snapshot);
      } catch (IOException e) {
        subscriber.queue().force(new PtyMessage.SessionEnded("resync failed: " + e.getMessage()));
      }
    }
  }

  /**
   * At most {@code maxBytes} of history as a bracketed replay, or — when {@code resumeFrom >= 0}
   * and still inside the ring — only the exact delta bytes written after {@code resumeFrom}: {@code
   * ReplayBegin} carrying {@code safe}, {@code resumed}, and the exact monotonic {@code offset}
   * ({@link Journal#totalWritten()}) at the end of the snapshot; for a full replay, an optional
   * {@code Output} frame restoring the input modes in force where the tail starts; then the bytes
   * in {@code Output} frames of at most {@link #REPLAY_CHUNK} bytes each; then an optional {@code
   * Cwd} frame carrying the shell's authoritative current folder (placed after replayed output so
   * it overrides any stale OSC 7 in scrollback and leaves mode restoration first after {@code
   * ReplayBegin}); then {@code ReplayEnd}. Must be called under {@link #fanout} so {@code offset}
   * and the bytes align atomically with the live stream.
   */
  private List<PtyMessage> replayMessages(
      int maxBytes, long resumeFrom, boolean includeCwd, boolean includeProgram)
      throws IOException {
    var endOffset = journal.totalWritten();
    if (endOffset < 0) {
      throw new IllegalStateException("Replay offset must be non-negative: " + endOffset);
    }
    var currentCwd = includeCwd ? cwdWatcher.current() : "";
    var replayProgram = includeProgram ? currentProgram : null;
    if (resumeFrom >= 0) {
      var delta = journal.since(resumeFrom);
      if (delta.isPresent()) {
        var messages = new java.util.ArrayList<PtyMessage>();
        messages.add(new PtyMessage.ReplayBegin(true, true, endOffset));
        appendChunks(messages, delta.get());
        if (!currentCwd.isEmpty()) {
          messages.add(new PtyMessage.Cwd(currentCwd));
        }
        if (replayProgram != null) {
          messages.add(replayProgram);
        }
        messages.add(new PtyMessage.ReplayEnd());
        return List.copyOf(messages);
      }
    }
    var tail = journal.tail(maxBytes);
    var messages = new java.util.ArrayList<PtyMessage>();
    messages.add(new PtyMessage.ReplayBegin(tail.safe(), false, endOffset));
    var restore = modes.restore(tail.startOffset());
    if (restore.length > 0) {
      messages.add(new PtyMessage.Output(lastInputSeq.get(), restore));
    }
    appendChunks(messages, tail.bytes());
    if (!currentCwd.isEmpty()) {
      messages.add(new PtyMessage.Cwd(currentCwd));
    }
    if (replayProgram != null) {
      messages.add(replayProgram);
    }
    messages.add(new PtyMessage.ReplayEnd());
    return List.copyOf(messages);
  }

  private void appendChunks(List<PtyMessage> messages, byte[] bytes) {
    for (var offset = 0; offset < bytes.length; offset += REPLAY_CHUNK) {
      var chunk =
          java.util.Arrays.copyOfRange(
              bytes, offset, Math.min(bytes.length, offset + REPLAY_CHUNK));
      messages.add(new PtyMessage.Output(lastInputSeq.get(), chunk));
    }
  }

  /** Attaches a client as one that asks now ({@code takes}), on behalf of no named client. */
  public long attach(Client client, boolean wantsWrite, String fde) throws IOException {
    return attach(client, wantsWrite, fde, "", true, true, PtyMessage.Attach.NO_RESUME);
  }

  /**
   * Attaches a shown client with a full ring replay.
   *
   * @see #attach(Client, boolean, String, String, boolean, boolean, long)
   */
  public long attach(Client client, boolean wantsWrite, String fde, String asker, boolean takes)
      throws IOException {
    return attach(client, wantsWrite, fde, asker, takes, true, PtyMessage.Attach.NO_RESUME);
  }

  /**
   * Attaches a client. Its queue is seeded, in order, with the pty's live geometry, the replay
   * (delta from {@code resumeFrom} when {@code resumeFrom >= 0} and still in the ring, else the
   * full ring), and the write token's holder, then the live stream follows. A parked attachment
   * ({@code shown == false}) receives live output and exit frames normally, but never takes the
   * keyboard while parked and does not count in {@link #attachedCount()}. A shown write request
   * takes the token:
   *
   * <ul>
   *   <li>when no one holds it, if the person asked for it now ({@code takes}), or is the session's
   *       opener; anyone else (an admin's app restoring a tab) watches until it takes it;
   *   <li>when this same FDE holds it, if the person asked for it now, or the holder is this same
   *       {@code asker}'s own earlier connection (a laptop that slept left a ghost attachment
   *       holding the keyboard), or the holder's connection is gone (the host was handed over, and
   *       the holder's client name is not kept across it).
   * </ul>
   *
   * Without {@code takes}, an automatic reconnect never takes the keyboard from the person's other
   * live client: it watches, and hears so. The displaced connection hears {@code WriterChanged} and
   * its next input is refused. A different FDE's held token is never taken here — that is {@link
   * #takeWrite}, an explicit act — so the newcomer learns it is an observer.
   */
  /** Callback invoked right before a subscriber is registered and its sender starts. */
  @FunctionalInterface
  public interface Admitted {
    void run() throws IOException;
  }

  /** Parameters for attaching a subscriber, with optional atomic cap check and admit callback. */
  public record AttachRequest(
      Client client,
      boolean wantsWrite,
      String fde,
      String asker,
      boolean takes,
      boolean shown,
      long resumeFrom,
      Set<String> reads,
      int maxSubscribers,
      Admitted onAdmitted) {

    public AttachRequest {
      reads =
          reads == null || reads.isEmpty()
              ? Set.of()
              : reads.stream()
                  .filter(KNOWN_READS::contains)
                  .collect(java.util.stream.Collectors.toUnmodifiableSet());
    }

    public AttachRequest(
        Client client,
        boolean wantsWrite,
        String fde,
        String asker,
        boolean takes,
        boolean shown,
        long resumeFrom,
        int maxSubscribers,
        Admitted onAdmitted) {
      this(
          client,
          wantsWrite,
          fde,
          asker,
          takes,
          shown,
          resumeFrom,
          Set.of(),
          maxSubscribers,
          onAdmitted);
    }
  }

  public long attach(
      Client client,
      boolean wantsWrite,
      String fde,
      String asker,
      boolean takes,
      boolean shown,
      long resumeFrom)
      throws IOException {
    return attach(
        new AttachRequest(
            client, wantsWrite, fde, asker, takes, shown, resumeFrom, Set.of(), 0, null));
  }

  /**
   * Attaches a subscriber using {@code req}. Enforces {@code maxSubscribers} (when positive) and
   * invokes {@code onAdmitted} atomically with subscriber registration and sender startup under the
   * session monitor, returning {@code -1} when already at capacity. Observational {@link PtyEvents}
   * callbacks run after the session monitor is released and the sender has started.
   */
  public long attach(AttachRequest req) throws IOException {
    if (req.resumeFrom() < PtyMessage.Attach.NO_RESUME) {
      throw new IllegalArgumentException(
          "Invalid resume offset " + req.resumeFrom() + "; resume_from must be non-negative.");
    }
    Subscriber subscriber;
    synchronized (this) {
      if (released) {
        throw new IOException("Session '" + name() + "' has ended: " + endedReason + ".");
      }
      if (req.maxSubscribers() > 0 && subscriberCount() >= req.maxSubscribers()) {
        return -1L;
      }
      if (req.onAdmitted() != null) {
        req.onAdmitted().run();
      }
      if (endedReason != null) {
        return replayEnded(req.client(), req.resumeFrom());
      }
      var firstAttach = !everAttached;
      everAttached = true;
      subscriber =
          new Subscriber(
              subscriberIds.incrementAndGet(),
              req.client(),
              new SubscriberQueue(queueCapacity),
              req.asker(),
              req.fde(),
              req.wantsWrite(),
              new AtomicBoolean(req.shown()),
              req.reads());
      var willGrant =
          req.shown() && req.wantsWrite() && mayTake(req.fde(), req.asker(), req.takes());
      boolean attentionCleared;
      synchronized (fanout) {
        subscriber.queue().force(new PtyMessage.Resized(cols, rows));
        replayMessages(
                replayMax,
                req.resumeFrom(),
                subscriber.reads(PtyMessage.Attach.READ_CWD),
                subscriber.reads(PtyMessage.Attach.READ_PROGRAM))
            .forEach(subscriber.queue()::force);
        subscribers.put(subscriber.id, subscriber);
        if (willGrant) {
          writerId = subscriber.id;
          writerFde = req.fde();
          writerClient = req.asker();
        }
        attentionCleared = req.shown() && attention.clear();
        if (endedReason != null) {
          subscriber.queue().force(new PtyMessage.SessionEnded(endedReason));
        }
      }
      if (willGrant) {
        grant(subscriber.id, req.fde(), req.asker());
      } else {
        subscriber.queue().force(new PtyMessage.WriterChanged(writerFde, false));
        if (firstAttach || attentionCleared) {
          persistMeta();
        }
      }
      startSender(subscriber, () -> {});
    }
    cwdWatcher.noteAttach();
    emitQuietly(() -> events.sessionAttached(origin, req.fde()));
    if (req.shown()) {
      emitQuietly(() -> events.attachmentChanged(origin));
    }
    return subscriber.id();
  }

  /**
   * Transitions subscriber {@code subscriberId} between shown ({@code true}) and parked ({@code
   * false}). Parking releases the write token if this subscriber held it (broadcasting {@code
   * WriterChanged("", false)}); unparking automatically reclaims the free keyboard if the
   * subscriber asked to write and nobody holds it. Emits {@link PtyEvents#attachmentChanged} only
   * when {@code shown} actually changed; no-op calls return {@code false} and emit nothing.
   */
  public boolean presence(long subscriberId, boolean shown) {
    synchronized (this) {
      var subscriber = subscribers.get(subscriberId);
      if (subscriber == null) {
        return false;
      }
      var attentionCleared = false;
      var releasedWriter = false;
      var grantedWriter = false;
      synchronized (fanout) {
        var was = subscriber.shown().getAndSet(shown);
        if (was == shown) {
          return false;
        }
        if (!shown) {
          if (writerId == subscriberId) {
            writerId = -1;
            writerFde = "";
            writerClient = "";
            releasedWriter = true;
          }
        } else {
          attentionCleared = attention.clear();
          if (writerId < 0
              && subscriber.wantsWrite()
              && subscriber.fde().equals(origin.ownerFde())) {
            writerId = subscriberId;
            writerFde = subscriber.fde();
            writerClient = subscriber.asker();
            grantedWriter = true;
          }
        }
      }
      if (releasedWriter) {
        releaseWriter();
      } else if (grantedWriter) {
        grant(subscriberId, subscriber.fde(), subscriber.asker());
      } else if (attentionCleared) {
        persistMeta();
      }
    }
    emitQuietly(() -> events.attachmentChanged(origin));
    return true;
  }

  /**
   * An attach to a session that ended and still holds its ring: its geometry, what it printed and
   * how it ended, sent by a sender of its own as a live attach's are, so a client that does not
   * read holds up nothing but itself, and to no subscriber, so it takes no keyboard. It counts as
   * attached ({@link #attachedCount}) until its end is sent, so the subscriber cap bounds how many
   * are under way, as it bounds live attaches.
   */
  private long replayEnded(Client client, long resumeFrom) throws IOException {
    var replay =
        new Subscriber(
            subscriberIds.incrementAndGet(),
            client,
            new SubscriberQueue(queueCapacity),
            "",
            "",
            false,
            new AtomicBoolean(true),
            Set.of());
    replay.queue().force(new PtyMessage.Resized(cols, rows));
    replayMessages(replayMax, resumeFrom, false, false).forEach(replay.queue()::force);
    replay.queue().force(new PtyMessage.SessionEnded(endedReason));
    replaying.incrementAndGet();
    startSender(replay, replaying::decrementAndGet);
    return replay.id();
  }

  /**
   * Starts the thread that sends {@code subscriber}'s queue to its client, then runs {@code after}.
   */
  private void startSender(Subscriber subscriber, Runnable after) {
    var sender =
        Thread.ofVirtual()
            .name("pty-send-" + name() + "-" + subscriber.id())
            .unstarted(
                () -> {
                  try {
                    send(subscriber);
                  } finally {
                    senders.remove(Thread.currentThread());
                    after.run();
                  }
                });
    senders.add(sender);
    sender.start();
  }

  private void send(Subscriber subscriber) {
    try {
      while (true) {
        var message = subscriber.queue().next();
        if (message instanceof PtyMessage.Ok) {
          return;
        }
        subscriber.client().deliver(message);
        if (message instanceof PtyMessage.SessionEnded) {
          return;
        }
        if (message instanceof PtyMessage.Continued) {
          resync(subscriber);
        }
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  /**
   * Offers input on behalf of {@code subscriberId}; only the write-token holder may. Never blocks
   * and never throws: a non-writer is {@code NOT_WRITER}, and a writer whose keystrokes have backed
   * up behind a child that stopped reading is {@code BACKLOG} — both refusable outcomes, not a
   * fatal error that tears down the connection or pins its thread in a blocking foreign write.
   * Backlog is bounded in bytes as well as frames, and the bytes are reserved before the payload is
   * copied — so the budget, not the heap, is what a stalled child exhausts. Accepted keystrokes are
   * drained by the writer thread; the sequence rides future output.
   */
  public WriteOutcome input(long subscriberId, long seq, byte[] bytes) {
    if (subscriberId != writerId && !takesTheFreeKeyboard(subscriberId)) {
      return WriteOutcome.NOT_WRITER;
    }
    if (!inputBudget.tryAcquire(bytes.length)) {
      return WriteOutcome.BACKLOG;
    }
    var accepted = false;
    inputLock.lock();
    try {
      if (inputQueue.size() < MAX_INPUT_BACKLOG) {
        inputQueue.addLast(new Keystroke(seq, bytes.clone()));
        inputAvailable.signal();
        accepted = true;
      }
    } finally {
      inputLock.unlock();
    }
    if (accepted) {
      cwdWatcher.noteInput();
      return WriteOutcome.ACCEPTED;
    }
    inputBudget.release(bytes.length);
    return WriteOutcome.BACKLOG;
  }

  private boolean hasShownSubscriber() {
    for (var subscriber : subscribers.values()) {
      if (subscriber.shown().get()) {
        return true;
      }
    }
    return false;
  }

  private boolean hasLiveWriter() {
    var holder = writerId;
    return holder >= 0 && subscribers.containsKey(holder);
  }

  private boolean hasLiveWriterSynced() {
    synchronized (fanout) {
      return hasLiveWriter();
    }
  }

  private void offerHostReply(byte[] bytes) {
    if (endedReason != null || handedOff) {
      return;
    }
    var now = System.nanoTime();
    inputLock.lock();
    try {
      if (hostReplies.offer(bytes, now)) {
        inputAvailable.signal();
      }
    } finally {
      inputLock.unlock();
    }
  }

  private void clearHostReply() {
    inputLock.lock();
    try {
      hostReplies.clear();
    } finally {
      inputLock.unlock();
    }
  }

  /** Whether {@code subscriberId} holds the write token: only the writer uploads, as it types. */
  public boolean isWriter(long subscriberId) {
    return subscriberId >= 0 && subscriberId == writerId;
  }

  /**
   * Transfers the write token to {@code subscriberId}; everyone hears about it. Returns {@code
   * false} without granting while {@code subscriberId} is parked ({@code shown == false}) so a
   * hidden pane never holds the keyboard.
   */
  public synchronized boolean takeWrite(long subscriberId, String fde) {
    var subscriber = subscribers.get(subscriberId);
    if (subscriber == null) {
      throw new IllegalArgumentException("No attached subscriber " + subscriberId + ".");
    }
    if (!subscriber.shown().get()) {
      return false;
    }
    grant(subscriberId, fde, subscriber.asker());
    return true;
  }

  private boolean mayTake(String fde, String asker, boolean takes) {
    if (writerId < 0) {
      return takes || fde.equals(origin.ownerFde());
    }
    return writerFde.equals(fde)
        && (takes
            || !subscribers.containsKey(writerId)
            || !asker.isEmpty() && asker.equals(writerClient));
  }

  /**
   * A keyboard no one holds goes to the opener's client that asked to write as it types, as its
   * restore would have taken it; anyone else's keys stay refused until it takes the keyboard.
   */
  private synchronized boolean takesTheFreeKeyboard(long subscriberId) {
    var subscriber = subscribers.get(subscriberId);
    if (writerId >= 0
        || subscriber == null
        || !subscriber.shown().get()
        || !subscriber.wantsWrite()
        || !subscriber.fde().equals(origin.ownerFde())) {
      return false;
    }
    grant(subscriberId, subscriber.fde(), subscriber.asker());
    return true;
  }

  /**
   * Hands the token to a subscriber the caller vouches for and tells every subscriber. An attach
   * grants to the subscriber it just made without looking it up: a session ending in that same
   * instant has already cleared the roster and queued the ending, and the grant must not throw
   * after the host said {@code Ok} — the ending is what the newcomer hears.
   */
  private void grant(long subscriberId, String fde, String asker) {
    synchronized (fanout) {
      writerId = subscriberId;
      writerFde = fde;
      writerClient = asker;
    }
    clearHostReply();
    subscribers
        .values()
        .forEach(
            subscriber ->
                subscriber
                    .queue()
                    .force(new PtyMessage.WriterChanged(fde, subscriber.id() == subscriberId)));
    persistMeta();
  }

  /**
   * Resizes on behalf of {@code subscriberId}; only the write-token holder may, and observers hear
   * the new geometry when it changes. When the writer advertised {@link
   * PtyMessage.Attach#READ_RESIZE_MARK} in {@code Attach.reads}, the host also places {@code
   * Resized(cols, rows)} into the writer's own stream under the {@code fanout} lock (after draining
   * any already-buffered pre-resize PTY output and applying {@code TIOCSWINSZ}), marking the exact
   * point in the output stream where the PTY changed size so the writer reflows there and not
   * before. When the writer sends the PTY's current size (where {@code TIOCSWINSZ} is a kernel
   * no-op), explicitly raises {@code SIGWINCH} for the foreground process group (and invokes {@code
   * sameSizeWinch} outside the fanout lock for container sessions) without broadcasting a redundant
   * {@code Resized} or rewriting {@link SessionMeta}. Returns {@code false} — never throws — for a
   * non-writer or out-of-range size, so an observer's own window change is a silent no-op rather
   * than a fatal error: the writer's window wins.
   */
  public boolean resize(long subscriberId, int cols, int rows) throws IOException {
    if (subscriberId != writerId || !PtyMessage.Resize.isValid(cols, rows)) {
      return false;
    }
    var sameSize = false;
    var notifyContainer = false;
    var drainedEffects = new java.util.ArrayList<OutputEffects>();
    try {
      synchronized (fanout) {
        if (subscriberId != writerId) {
          return false;
        }
        sameSize = cols == this.cols && rows == this.rows;
        if (!sameSize && !handedOff && endedReason == null && !pty.isClosed()) {
          drainPreResizeLocked(drainedEffects);
        }
        pty.resize(cols, rows);
        if (sameSize) {
          pty.signalWinch();
          notifyContainer = !handedOff && endedReason == null;
        } else {
          this.cols = cols;
          this.rows = rows;
          var resized = new PtyMessage.Resized(cols, rows);
          subscribers.values().stream()
              .filter(
                  subscriber ->
                      subscriber.id() != subscriberId
                          || subscriber.reads(PtyMessage.Attach.READ_RESIZE_MARK))
              .forEach(subscriber -> subscriber.queue().force(resized));
        }
      }
    } finally {
      for (var effect : drainedEffects) {
        emitQuietly(() -> afterOutput(effect));
      }
    }
    if (sameSize) {
      if (notifyContainer) {
        emitQuietly(sameSizeWinch);
      }
    } else {
      persistMeta();
    }
    return true;
  }

  private void releaseWriter() {
    synchronized (fanout) {
      writerId = -1;
      writerFde = "";
      writerClient = "";
    }
    persistMeta();
    var free = new PtyMessage.WriterChanged("", false);
    subscribers.values().forEach(left -> left.queue().force(free));
  }

  public void detach(long subscriberId) {
    var wasShown = false;
    synchronized (this) {
      Subscriber subscriber;
      var lostWriter = false;
      synchronized (fanout) {
        subscriber = subscribers.remove(subscriberId);
        if (subscriber != null) {
          wasShown = subscriber.shown().get();
        }
        if (writerId == subscriberId) {
          writerId = -1;
          writerFde = "";
          writerClient = "";
          lostWriter = true;
        }
      }
      if (subscriber != null) {
        subscriber.queue().clearAnd(new PtyMessage.Ok());
      }
      if (lostWriter) {
        releaseWriter();
      }
    }
    if (wasShown) {
      emitQuietly(() -> events.attachmentChanged(origin));
    }
  }

  /** Bytes gathered from the pty so far — the child's progress, independent of any subscriber. */
  public long journaledBytes() {
    return journal.totalWritten();
  }

  public Origin origin() {
    return origin;
  }

  public String name() {
    return origin.name();
  }

  public boolean live() {
    return endedReason == null;
  }

  /** Whether it ended and still holds its ring, so an attach is answered with its replay. */
  public boolean replayable() {
    return endedReason != null && !released;
  }

  public String endedReason() {
    return endedReason;
  }

  /**
   * What happened to the session, once and in the past tense, for a listing: the record its yield
   * gave, or {@link #recordOf} its reason; null while it lives.
   */
  public String endedRecord() {
    var reason = endedReason;
    if (reason == null) {
      return null;
    }
    var given = yieldedRecord;
    return given == null || given.isBlank() ? recordOf(reason) : given;
  }

  /**
   * {@code reason}, a session's end as its live terminal is told it, said as what happened: a
   * program's exit with its status, a status lost across a restart, a terminal host that could no
   * longer read it, or the reason as a sentence.
   */
  public static String recordOf(String reason) {
    var exited = EXITED.matcher(reason);
    if (exited.matches()) {
      return "Its program exited with status " + exited.group(1) + ".";
    }
    if (reason.equals(STATUS_LOST)) {
      return "Its program exited while the terminal host restarted, and its status was lost.";
    }
    if (reason.startsWith(IO_ERROR)) {
      return sentence(
          "The terminal host could no longer read it: " + reason.substring(IO_ERROR.length()));
    }
    return sentence(
        reason.substring(0, 1).toUpperCase(java.util.Locale.ROOT) + reason.substring(1));
  }

  private static String sentence(String text) {
    return text.endsWith(".") ? text : text + ".";
  }

  /**
   * Its actively shown (non-parked) subscribers, plus replays of its end still being sent ({@link
   * #replayEnded}): what session listings and idle-stop attendance count. Parked subscribers still
   * receive live output but do not count here.
   */
  public int attachedCount() {
    var shown = 0;
    for (var subscriber : subscribers.values()) {
      if (subscriber.shown().get()) {
        shown++;
      }
    }
    return shown + replaying.get();
  }

  /**
   * Every connected subscriber (shown and parked alike), plus replays of its end still being sent:
   * what the per-session subscriber cap counts and what keeps an ended session from being reaped.
   */
  public int subscriberCount() {
    return subscribers.size() + replaying.get();
  }

  public String ownerFde() {
    return origin.ownerFde();
  }

  public String project() {
    return origin.project();
  }

  public String writerFde() {
    return writerFde;
  }

  public long writerId() {
    return writerId;
  }

  public boolean everAttached() {
    return everAttached;
  }

  public long endedAtNanos() {
    return endedAtNanos;
  }

  public long createdAtNanos() {
    return createdAt;
  }

  public long createdAtMillis() {
    return createdAtMillis;
  }

  /**
   * Ends the session because something displaced it: every attached client first sees {@code
   * reason} as a terminal line in the stream, then the session ends and reports that reason — not
   * the child's exit status — to its subscribers and its ended event. A session that already ended
   * keeps its own reason.
   */
  public void end(String reason) {
    end(reason, "");
  }

  /**
   * As {@link #end(String)}, its listing saying {@code record} of it: what happened, once, in the
   * past tense; blank for {@link #recordOf} to say it from {@code reason}.
   */
  public void end(String reason, String record) {
    synchronized (fanout) {
      if (endedReason == null && yieldedReason == null) {
        yieldedReason = reason;
        yieldedRecord = record;
        var notice =
            ("\r\n[sail: session ended \u2014 " + reason + "]\r\n")
                .getBytes(StandardCharsets.UTF_8);
        var output = new PtyMessage.Output(lastInputSeq.get(), notice);
        subscribers.values().forEach(subscriber -> subscriber.queue().force(output));
      }
    }
    close();
  }

  /**
   * Ends the child (if alive), waits for the gather thread, and releases the journal. The child is
   * hung up first, as a terminal that closes hangs up its session; one still running after {@link
   * #HANGUP_GRACE} is sent {@code SIGTERM}, and one still running {@value #KILL_WAIT_SECONDS} s
   * after that is killed with everything under it. The terminal is read throughout, so what the
   * child says on its way out is kept. By the time the gather thread is done it has forced {@code
   * SessionEnded} into every subscriber's queue, so the subscribers are dropped rather than
   * poisoned: their sender threads end on delivering the ending, and a detach's queue-clearing
   * poison would race that delivery and lose it. Those senders are given a moment to deliver it
   * before the caller moves on — a host stopping for good exits right after, and the ending must be
   * on the wire by then, not in a queue.
   */
  @Override
  public void close() {
    released = true;
    cwdWatcher.stop();
    child.hangUp();
    try {
      if (!gatherDone.await(HANGUP_GRACE.toMillis(), TimeUnit.MILLISECONDS)) {
        child.destroy();
        if (!gatherDone.await(KILL_WAIT_SECONDS, TimeUnit.SECONDS)) {
          child.destroyForcibly(origin.name());
          pty.close();
          gatherDone.await();
        }
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
    var writer = writerThread;
    if (writer != null) {
      writer.interrupt();
    }
    awaitSenders();
    synchronized (this) {
      subscribers.clear();
      writerId = -1;
      writerFde = "";
    }
    try {
      journal.close();
    } catch (IOException e) {
      throw new IllegalStateException("journal close failed for session '" + name() + "'", e);
    }
  }

  private void awaitSenders() {
    var deadline = System.nanoTime() + 1_000_000_000L;
    for (var sender : senders) {
      var remaining = deadline - System.nanoTime();
      if (remaining <= 0) {
        return;
      }
      try {
        sender.join(Duration.ofNanos(remaining));
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        return;
      }
    }
  }
}
