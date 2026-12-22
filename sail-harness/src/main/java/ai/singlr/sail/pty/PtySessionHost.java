/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.LaunchEnv;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.LoginStore;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.LockSupport;
import java.util.function.Function;
import java.util.function.LongSupplier;
import java.util.function.Predicate;
import java.util.stream.Stream;

/**
 * The per-container session host: owns every {@link PtySession}, serves the {@link PtyWire}
 * protocol on a unix socket, and reaps what nobody wants — a session never attached within the
 * grace window (the mosh rule), and an ended session once its corpse retention passes, a sign-in's
 * once {@link #JUST_ENDED} passes, since its ring holds what its person pasted. Each connection is
 * one attached client at most; commands answer {@code Ok}/{@code Err}; session traffic flows
 * through the subscriber queue onto the same channel, serialized per connection.
 *
 * <p>Reaping is driven by {@link #sweep(long)} with an injected clock — the production timer thread
 * merely calls it; tests call it directly with synthetic time. The same pass resolves every
 * admitted connection's credential again: a token the resolver no longer honors (a revoked FDE
 * session), or one that now stands for a principal other than the one it admitted (a demotion, a
 * changed scope), severs the connections it admitted, so a change of access ends live attachments
 * within one sweep rather than at the next reconnect.
 *
 * <p>Yielding is the one verb no FDE holds. A dispatch that reserves repos must end whichever
 * resumed conversation sits on them regardless of who opened it, so the host mints a random
 * dispatch credential at start, keeps it owner-only beside the socket ({@link
 * #dispatchCredentialOf}), and admits a {@code Hello} carrying it as {@link PtyIdentity#DISPATCH} —
 * a principal that can yield and do nothing else. Owners and admins keep create, attach, and kill;
 * a user-issued kill never masquerades as a yield.
 *
 * <p>The host is replaceable without ending a session. Every master goes into systemd's descriptor
 * store the moment it is created ({@link Handoff#store()}); a host told to step aside {@link
 * #handoff() hands off} — stops reading, closes nothing — and its successor, started with the
 * store's descriptors as {@link Handoff#inheritedFds()}, adopts each one whose ring and sidecar are
 * sound before it sweeps the directory. An adopted host keeps the previous boot id (kept in {@code
 * host.boot}), so a client comparing ids reads the handoff as a reconnect; a host that inherits
 * nothing mints a new one, as before. A descriptor that cannot be adopted is closed, which hangs
 * its child up: closing the master is the kill switch, so nothing can leak.
 *
 * <p>A host given a TCP address ({@link Network}) also listens there ({@link PtyTcpDoor}), for
 * clients that reach the box over a private network with no SSH. A TCP connection serves nothing
 * until it presents a {@link PtyMessage.Ticket} as its {@code Hello} token: one this host issued on
 * its unix socket ({@link PtyMessage.IssueTicket}) for the credential the request carried, which it
 * resolved itself, deciding it as it decides that open or attach. The ticket's credential is
 * resolved again when it is presented and at every sweep after, as a unix connection's token is,
 * and the connection may take the ticket's one action on its one target and nothing else.
 *
 * <p>Opening a terminal is one decision wherever it is asked ({@link #openRefusal}): the caller
 * operates this box, as attaching needs operating the opener's, and holds the project.
 */
public final class PtySessionHost implements AutoCloseable {

  static final Duration NEVER_ATTACHED_GRACE = Duration.ofSeconds(60);
  static final Duration CORPSE_RETENTION = Duration.ofMinutes(10);

  /**
   * How long after its end an attach to a session is still answered with its replay and its end, so
   * a session that ends before its opener's attach arrives, as a sign-in whose harness is not
   * installed does, shows its opener what it printed; and how long a sign-in's corpse, whose ring
   * holds the code its person pasted, is kept.
   */
  static final Duration JUST_ENDED = Duration.ofSeconds(30);

  static final String DISPATCH_CREDENTIAL_FILE = "pty-dispatch.token";
  static final String BOOT_ID_FILE = "host.boot";
  static final String LISTENING_FILE = "pty.listening";
  public static final Duration UNTICKETED_DEADLINE = PtyTcpDoor.UNTICKETED_DEADLINE;

  /**
   * What a request hears when the host could not serve it, the store behind its access checks
   * included: nothing was opened or changed, and asking again is the fix.
   */
  static final String UNSERVED =
      "The host could not serve that request. Nothing was opened or changed; try again, and if it"
          + " keeps failing, check the pty host's log.";

  private static final List<String> SESSION_FILE_SUFFIXES =
      List.of(
          SessionFiles.META_SUFFIX + ".tmp",
          SessionFiles.RING_SUFFIX,
          SessionFiles.META_SUFFIX,
          SessionFiles.EXIT_SUFFIX);

  /**
   * How this host outlives itself: the store it pushes masters to, the descriptors the previous
   * host left it (by store name), and the shim every child is spawned under — the {@code
   * _pty-child} wrapper that makes the child's session and records the exit status a successor
   * cannot collect. {@link #NONE} is a host on its own: no store, no inheritance, children spawned
   * under the shim run from this class path.
   */
  public record Handoff(
      SdNotify store, Map<String, Integer> inheritedFds, Function<Path, List<String>> shim) {
    public static final Handoff NONE =
        new Handoff(SdNotify.NONE, Map.of(), PtyChildShim::onClassPath);

    public Handoff {
      inheritedFds = Map.copyOf(inheritedFds);
    }

    /** What systemd gave this process, with {@code shim} wrapping every child. */
    public static Handoff fromEnvironment(Function<Path, List<String>> shim) {
      return new Handoff(
          SdNotify.fromEnvironment(),
          SdNotify.listenFds(System.getenv(), ProcessHandle.current().pid()),
          shim);
    }
  }

  /**
   * The host's resource ceilings: sessions one FDE may own at once and subscribers one session may
   * fan out to, each refused with an {@code Err} that names the cap; connections the host serves at
   * once, an excess socket being closed before a byte of it is read, so a peer that opens many and
   * never speaks holds no handler, descriptor, or frame past the cap; and sessions the host holds
   * in all, which is also how many masters its unit's descriptor store is sized for. {@link
   * #DEFAULTS} is production; tests inject smaller values.
   */
  public record Limits(
      int sessionsPerFde, int subscribersPerSession, int connections, int sessions) {
    public static final Limits DEFAULTS = new Limits(32, 16, 256, 256);
  }

  /**
   * Where the host listens beside its unix socket, if anywhere, the clock its tickets, its deadline
   * for connections that present none and its stop run on, who resolves a ticket's credential, and
   * what a ticket request hears when it listens nowhere else ({@code closed}). {@link #NONE} is a
   * box that listens nowhere else.
   */
  public record Network(
      Optional<InetSocketAddress> tcp,
      LongSupplier clock,
      PtyIdentity.Holders holders,
      PtyMessage.Err closed) {
    public static final Network NONE =
        closed(
            new PtyMessage.Err(
                "This host listens for no terminal over the network.",
                Remedy.of(
                    "Name an address with '",
                    Remedy.sail("host config set terminal-listen", "<address>:<port>"),
                    "' and restart the sail-pty-host service.")));

    /** Listening nowhere else, a ticket request hearing {@code why}. */
    public static Network closed(PtyMessage.Err why) {
      return new Network(Optional.empty(), System::nanoTime, PtyIdentity.Holders.NONE, why);
    }

    /**
     * Listening on {@code tcp} too, on the system's clock, its tickets' credentials resolved by
     * {@code holders}.
     */
    public static Network on(InetSocketAddress tcp, PtyIdentity.Holders holders) {
      return listening(tcp, System::nanoTime, holders);
    }

    /**
     * Listening on {@code tcp} too, on {@code clock}, its tickets' credentials resolved by {@code
     * holders}.
     */
    public static Network listening(
        InetSocketAddress tcp, LongSupplier clock, PtyIdentity.Holders holders) {
      return new Network(Optional.of(tcp), clock, holders, NONE.closed());
    }
  }

  private final Path socketPath;
  private final Path sessionsDir;
  private final long journalCapacity;
  private final PtyIdentity.Resolver identity;
  private final PtyAdmission admission;
  private final PtyEvents events;
  private final FileScripts files;
  private final Drops drops;
  private final Set<String> droppedInto = ConcurrentHashMap.newKeySet();
  private final String version;
  private final Limits limits;
  private final Handoff handoff;
  private final Network network;
  private final PtyTickets tickets;
  private final Optional<PtyTcpDoor> door;
  private final Map<String, PtySession> sessions = new ConcurrentHashMap<>();
  private final Map<String, ScopedTicket> scopedTickets = new ConcurrentHashMap<>();
  private final Set<Admitted> admitted = ConcurrentHashMap.newKeySet();

  private static final String SCOPED_TICKET_PREFIX = "stkt_";
  private static final int MAX_SCOPED_TICKETS = 1024;

  private record ScopedTicket(String credential, PtyTickets.Ticket bound, long expiresAtNanos) {}

  private final Set<Served> served = ConcurrentHashMap.newKeySet();

  /**
   * Who each session in a template was started for, by its name ({@link #entered}): what each sweep
   * asks the template's door of again ({@link #recheckTemplates}).
   */
  private final Map<String, Typist> typists = new ConcurrentHashMap<>();

  /**
   * When each workspace's drops are next swept, by its instance, on the network's clock: due {@link
   * #SWEEP_AFTER} once its lock was made, and run by the first {@link #tick} at or past it.
   */
  private final Map<String, Long> sweepsDue = new ConcurrentHashMap<>();

  /**
   * Each served workspace's write lock, by its instance, which every files connection to it shares
   * (F2): made with the workspace's first connection and dropped by {@link #forget} once its last
   * is gone and no save holds it, both under {@code served}'s monitor.
   */
  private final Map<String, FilesConnection.WorkspaceLock> writeLocks = new HashMap<>();

  /**
   * Each workspace's one changes run at a time, shared by its files connections (F12): made with
   * the workspace's first connection and dropped by {@link #forget} once its last is gone and no
   * run is under way, both under {@code served}'s monitor.
   */
  private final Map<String, WorkspaceChanges> changeRuns = new HashMap<>();

  /** The temporaries of every save this host runs, which no lock's stuck check takes for stuck. */
  private final Set<String> saving = ConcurrentHashMap.newKeySet();

  private volatile String bootId = "";
  private final AtomicInteger connections = new AtomicInteger();
  private volatile ServerSocketChannel server;
  private volatile byte[] dispatchCredential = new byte[0];
  private volatile boolean closed;
  private final OpenConnections connected = new OpenConnections();
  private volatile Thread accepting;

  private record Admitted(SocketChannel channel, Credential credential, PtyIdentity who) {}

  /** A session in {@code project}'s template, started for {@code who}. */
  private record Typist(PtySession session, String project, PtyIdentity.Person who) {}

  /** A files connection to workspace {@code workspace} of {@code project}, on {@code channel}. */
  private record Served(
      String project,
      String workspace,
      PtyIdentity.Person who,
      SocketChannel channel,
      FilesConnection connection) {}

  /** The most files connections one workspace holds, every person's together. */
  static final int FILES_PER_WORKSPACE = 8;

  /**
   * The most files connections one person holds in one workspace, so two are always left for
   * others: the owner is never shut out by an admin, nor an admin by the owner.
   */
  static final int FILES_PER_PERSON_IN_WORKSPACE = 6;

  /** The most files connections one person holds, every workspace's together. */
  static final int FILES_PER_PERSON = 16;

  /** Whether a pass asking each files connection's workspace again is under way. */
  private final java.util.concurrent.atomic.AtomicBoolean rechecking =
      new java.util.concurrent.atomic.AtomicBoolean();

  /** Whether a pass asking each template session's door again is under way. */
  private final java.util.concurrent.atomic.AtomicBoolean recheckingTemplates =
      new java.util.concurrent.atomic.AtomicBoolean();

  /**
   * How long a {@link #stop} waits at most, every wait in it drawing from one deadline taken as it
   * begins: long enough for the slowest ending a session can have short of a busy database, and
   * inside its unit's {@code TimeoutStopSec} of 15 s with 1 s left for the JVM's exit.
   */
  static final Duration STOPPING = Duration.ofSeconds(14);

  /** How long a files connection being ended may take to hear why before it is closed anyway. */
  static final Duration TOLD = Duration.ofSeconds(5);

  /**
   * How long after a workspace's lock is made its drops are swept ({@link #sweepDrops}): past the
   * begin of a drop that came with the lock, so the sweep's exec never runs beside its stage's,
   * which sweeps the stages itself.
   */
  static final Duration SWEEP_AFTER = Duration.ofSeconds(5);

  /**
   * What a connection's principal is resolved again from at every sweep: the token its unix {@code
   * Hello} presented, or the hash of the credential its ticket was issued for.
   */
  sealed interface Credential {
    record Hello(String token) implements Credential {}

    record Holder(String hash) implements Credential {}
  }

  /** A connection that proved who it is: what to resolve again, whom, and what it may do. */
  record Admission(Credential credential, PtyIdentity who, Bound bound) {}

  /**
   * Why a request is refused: its words, what kind of refusal a ticket request hears it as, and
   * whether a ticket request hears it only as a session it may not attach, since the network must
   * not tell a session that exists but is not the caller's from one that does not.
   */
  record Refusal(PtyMessage.TicketRefusal kind, PtyMessage.Err err, boolean concealed) {

    /** This refusal, heard by a ticket request only as a session it may not attach. */
    Refusal concealing() {
      return new Refusal(kind, err, true);
    }

    /** What a ticket request for {@code target} hears. */
    PtyMessage.TicketRefused ticketAnswer(String target) {
      return concealed
          ? new PtyMessage.TicketRefused(
              PtyMessage.TicketRefusal.NOT_FOUND,
              "There is no session '" + target + "' on this box that you may attach.")
          : new PtyMessage.TicketRefused(kind, err);
    }
  }

  public PtySessionHost(
      Path socketPath,
      Path sessionsDir,
      long journalCapacity,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events,
      String version) {
    this(
        socketPath,
        sessionsDir,
        journalCapacity,
        identity,
        admission,
        events,
        version,
        Limits.DEFAULTS,
        Handoff.NONE,
        Network.NONE);
  }

  public PtySessionHost(
      Path socketPath,
      Path sessionsDir,
      long journalCapacity,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events,
      String version,
      Handoff handoff,
      Network network) {
    this(
        socketPath,
        sessionsDir,
        journalCapacity,
        identity,
        admission,
        events,
        version,
        Limits.DEFAULTS,
        handoff,
        network);
  }

  PtySessionHost(
      Path socketPath,
      Path sessionsDir,
      long journalCapacity,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events,
      String version,
      Limits limits) {
    this(
        socketPath,
        sessionsDir,
        journalCapacity,
        identity,
        admission,
        events,
        version,
        limits,
        Handoff.NONE,
        Network.NONE);
  }

  PtySessionHost(
      Path socketPath,
      Path sessionsDir,
      long journalCapacity,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events,
      String version,
      Limits limits,
      Handoff handoff,
      Network network) {
    this(
        socketPath,
        sessionsDir,
        journalCapacity,
        identity,
        admission,
        events,
        version,
        limits,
        handoff,
        network,
        FileScripts.ofContainers());
  }

  PtySessionHost(
      Path socketPath,
      Path sessionsDir,
      long journalCapacity,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events,
      String version,
      Limits limits,
      Handoff handoff,
      Network network,
      FileScripts files) {
    this.drops =
        new Drops(
            Drops.RESUMABLE,
            Drops.IDLE,
            System::nanoTime,
            (event, person, container, counts) -> log(event, person, container, counts));
    this.files = files;
    this.socketPath = socketPath;
    this.sessionsDir = sessionsDir;
    this.journalCapacity = journalCapacity;
    this.identity = identity;
    this.admission = admission;
    this.events = new EndingEvents(events, this::ended);
    this.version = version;
    this.limits = limits;
    this.handoff = handoff;
    this.network = network;
    this.tickets = new PtyTickets(limits.connections());
    this.door =
        network
            .tcp()
            .map(
                address ->
                    new PtyTcpDoor(
                        address,
                        limits.connections(),
                        network.clock(),
                        tickets,
                        network.holders(),
                        listeningOf(socketPath),
                        this::converse));
  }

  /**
   * This run of the host: every {@code Hello} is answered with it, so a client comparing ids across
   * connections can tell "the host restarted and lost the session" from "the session ended". A host
   * that adopted at least one session from its predecessor keeps the predecessor's id — the
   * sessions are the same, so the restart is invisible — and one that inherited nothing mints a new
   * one, the one fact that explains every session the previous run held.
   */
  public String bootId() {
    return bootId;
  }

  public void start() throws IOException {
    Files.createDirectories(sessionsDir);
    if (!handoff.store().enabled()) {
      log("handoff-off", "-", "-", "no NOTIFY_SOCKET; sessions will not survive a host restart");
    }
    adoptInherited();
    bootId = bootIdFor(!sessions.isEmpty());
    try {
      Files.writeString(sessionsDir.resolve(BOOT_ID_FILE), bootId);
    } catch (IOException e) {
      log("boot-id-unsaved", "-", "-", e.toString());
    }
    sweepOrphanFiles();
    var socketDir = socketPath.getParent();
    if (socketDir != null) {
      Files.createDirectories(socketDir);
      ownerOnly(socketDir);
    }
    Files.deleteIfExists(socketPath);
    mintDispatchCredential();
    server = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
    server.bind(UnixDomainSocketAddress.of(socketPath));
    ownerOnly(socketPath);
    accepting = Thread.ofVirtual().name("pty-host-accept").start(() -> acceptLoop(server));
    tick(network.clock().getAsLong());
  }

  /**
   * One pass at {@code nowNanos}: the TCP door binds its address once it can, and closes the
   * connections that presented no ticket in time ({@link PtyTcpDoor#tick}), on a host with one;
   * each workspace's drops due a sweep are swept. The production timer drives it each second; tests
   * drive it with synthetic time.
   */
  public void tick(long nowNanos) {
    door.ifPresent(tcp -> tcp.tick(nowNanos));
    sweepsDue.forEach(
        (instance, due) -> {
          if (nowNanos - due >= 0 && sweepsDue.remove(instance, due)) {
            sweepDrops(instance);
          }
        });
  }

  /** The address the host listens on over TCP, once its door is bound. */
  public Optional<InetSocketAddress> tcpAddress() throws IOException {
    return door.isPresent() ? door.get().address() : Optional.empty();
  }

  /**
   * The dispatch credential of the host serving {@code socket}: an owner-only file beside it, so
   * exactly the processes that may open the socket may read it — the box's own API and CLI lanes.
   */
  public static Path dispatchCredentialOf(Path socket) {
    return socket.resolveSibling(DISPATCH_CREDENTIAL_FILE);
  }

  /**
   * Where the host serving {@code socket} says what its TCP door is bound to, while it is: the one
   * account of what the running host listens on, which {@code sail host status} reads.
   */
  public static Path listeningOf(Path socket) {
    return socket.resolveSibling(LISTENING_FILE);
  }

  /**
   * Adopts every inherited descriptor whose ring and sidecar are sound. Anything else — a name the
   * host does not know, a ring or sidecar missing or garbled, a descriptor that is no pty master —
   * is closed (hanging its child up, so nothing leaks), dropped from the store, and logged as lost
   * in the handoff. A number below the store's first descriptor is never a master: it is this
   * process's own stdin, stdout or stderr, and closing it would take the host's log — or, under a
   * test runner, its command channel — with it.
   */
  private void adoptInherited() {
    for (var entry : handoff.inheritedFds().entrySet()) {
      var name = entry.getKey();
      var fd = entry.getValue();
      if (fd < SdNotify.FIRST_LISTEN_FD) {
        log("lost in handoff", "-", name, "descriptor " + fd + " is this process's own stdio");
        handoff.store().removeFd(name);
        continue;
      }
      var refused = adopt(name, fd);
      if (refused == null) {
        continue;
      }
      log("lost in handoff", "-", name, refused);
      try {
        Pty.closeFd(fd);
      } catch (IOException e) {
        log("lost in handoff", "-", name, "close failed: " + e.getMessage());
      }
      handoff.store().removeFd(name);
    }
  }

  /** {@code null} once {@code name} is live again under {@code fd}; otherwise why it cannot be. */
  private String adopt(String name, int fd) {
    try {
      NameValidator.requireValidSessionName(name);
    } catch (IllegalArgumentException bad) {
      return bad.getMessage();
    }
    var files = SessionFiles.in(sessionsDir, name);
    SessionMeta meta;
    try {
      if (!Files.isRegularFile(files.ring()) || Files.size(files.ring()) == 0) {
        return "no ring on disk";
      }
      meta = SessionMeta.read(files.meta());
    } catch (IOException e) {
      return e.getMessage();
    }
    if (!meta.origin().name().equals(name)) {
      return "sidecar belongs to session '" + meta.origin().name() + "'";
    }
    Journal journal;
    try {
      journal = RingJournal.open(files.ring(), journalCapacity);
    } catch (IOException e) {
      return e.getMessage();
    }
    Pty pty;
    try {
      pty = Pty.adopt(fd);
    } catch (IOException e) {
      closeQuietly(journal, name);
      return e.getMessage();
    }
    sessions.put(
        name,
        PtySession.resume(
            meta,
            events,
            pty,
            journal,
            files,
            handoff.store(),
            cwdTracking(meta.origin()),
            sameSizeWinch(meta.origin())));
    if (!meta.origin().workspace().isBlank()) {
      droppedInto.add(meta.origin().instance() + "/" + name);
    }
    log("adopted", meta.origin().ownerFde(), name, "instance " + meta.origin().instanceId());
    return null;
  }

  private static void closeQuietly(Journal journal, String name) {
    try {
      journal.close();
    } catch (IOException e) {
      log("ring-close-failed", "-", name, e.toString());
    }
  }

  /**
   * The predecessor's boot id when this host adopted any of its sessions and the id can be read;
   * otherwise a fresh one. An unreadable file with adopted sessions is logged: the sessions are
   * still live, and a client that reconnects finds them listed under the new id.
   */
  private String bootIdFor(boolean adoptedAny) {
    if (adoptedAny) {
      try {
        var stored = Files.readString(sessionsDir.resolve(BOOT_ID_FILE)).strip();
        if (!stored.isBlank()) {
          return stored;
        }
        log("boot-id-minted", "-", "-", BOOT_ID_FILE + " is empty");
      } catch (IOException e) {
        log("boot-id-minted", "-", "-", BOOT_ID_FILE + " unreadable: " + e.getMessage());
      }
    }
    return Ids.newId().toString();
  }

  /**
   * Deletes the ring, sidecar and exit file of every session this host did not adopt. Whatever is
   * on disk at start and was not handed over is an orphan of a previous run; leaving rings would
   * leak 4 MB per distinct name forever and let a fresh create collide with a stranger's history
   * that no {@link #admitted} check guards, and a stale exit file would lend a future life of the
   * same name a status that was never its own.
   */
  private void sweepOrphanFiles() throws IOException {
    try (var entries = Files.list(sessionsDir)) {
      for (var file : entries.toList()) {
        var owner = sessionNameOf(file.getFileName().toString());
        if (owner != null && !sessions.containsKey(owner)) {
          Files.deleteIfExists(file);
        }
      }
    }
  }

  private static String sessionNameOf(String fileName) {
    for (var suffix : SESSION_FILE_SUFFIXES) {
      if (fileName.endsWith(suffix)) {
        return fileName.substring(0, fileName.length() - suffix.length());
      }
    }
    return null;
  }

  /**
   * One structured line to the host's journald unit (stderr): the principal, the session, and why.
   * The wire {@code Err} names only what the caller may see; this is where the host records the
   * rest — every attach, every refusal, every last-resort exception — so a silent close leaves a
   * trace.
   */
  static void log(String event, String principal, String session, String reason) {
    System.err.println(
        "pty-host: "
            + event
            + " principal="
            + principal
            + " session="
            + session
            + " reason="
            + reason);
  }

  private void mintDispatchCredential() throws IOException {
    var bytes = new byte[32];
    new SecureRandom().nextBytes(bytes);
    var credential = HexFormat.of().formatHex(bytes);
    var path = dispatchCredentialOf(socketPath);
    Files.deleteIfExists(path);
    try {
      Files.createFile(
          path, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")));
    } catch (UnsupportedOperationException notPosix) {
      Files.createFile(path);
    }
    Files.writeString(path, credential);
    dispatchCredential = credential.getBytes(StandardCharsets.UTF_8);
  }

  private PtyIdentity identify(String token) throws IOException {
    var presented = token.getBytes(StandardCharsets.UTF_8);
    if (presented.length > 0 && MessageDigest.isEqual(presented, dispatchCredential)) {
      return PtyIdentity.DISPATCH;
    }
    return identity.resolve(token);
  }

  /**
   * Restricts {@code path} to owner-only. The socket is the identity boundary's only door — a
   * blank-token connection resolves to the box owner — so no group or other principal may reach it,
   * and a host that cannot make it so does not start.
   */
  private static void ownerOnly(Path path) throws IOException {
    Files.setPosixFilePermissions(
        path,
        EnumSet.of(
            PosixFilePermission.OWNER_READ,
            PosixFilePermission.OWNER_WRITE,
            PosixFilePermission.OWNER_EXECUTE));
  }

  /**
   * Accepts until the host closes. An accept that fails (out of descriptors, say) is logged and
   * passed over after {@link PtyTcpDoor#ACCEPT_PAUSE}: a host that stopped accepting would be alive
   * and deaf, every terminal waiting on it for good.
   */
  void acceptLoop(ServerSocketChannel listener) {
    while (!closed) {
      try {
        connected.serve("pty-host-conn", listener.accept(), this::serveLocal);
      } catch (IOException e) {
        if (closed) {
          return;
        }
        log("accept-failed", "?", "-", String.valueOf(e.getMessage()));
        LockSupport.parkNanos(PtyTcpDoor.ACCEPT_PAUSE.toNanos());
      }
    }
  }

  /**
   * Serves one unix connection from accept to its end, counted against the unix socket's own cap,
   * whose slot it releases whatever happens to it, and before it closes the channel: a client that
   * sees its connection end may connect again at once, and finds the slot free.
   */
  private void serveLocal(SocketChannel channel) {
    var overCap = connections.incrementAndGet() > limits.connections();
    try (channel) {
      try {
        if (overCap) {
          log("refused", "?", "-", "connection cap " + limits.connections());
          return;
        }
        serveAdmitted(channel);
      } finally {
        connections.decrementAndGet();
      }
    } catch (IOException disconnected) {
      var unused = disconnected;
    }
  }

  private void serveAdmitted(SocketChannel channel) throws IOException {
    Admission admission;
    try {
      admission = admitLocal(channel);
    } catch (RuntimeException crashed) {
      log("exception", "?", "-", crashed.toString());
      reply(channel, new PtyMessage.Err(UNSERVED));
      return;
    }
    if (admission != null) {
      converse(channel, admission);
    }
  }

  /**
   * Mints a single-use scoped ticket redeemable on this host's Unix socket so an embedded
   * in-process relay (such as a remote runner's {@code RunnerPtyHost}) enforces the exact same
   * {@link PtyTickets.Ticket} bounds ({@code OPEN}, {@code ATTACH}, {@code FILES}) as {@link
   * PtyTcpDoor} without opening any TCP listener.
   */
  public String issueScopedTicket(
      String credential, PtyMessage.TicketAction action, String target, String workspace)
      throws IOException {
    if (Strings.isBlank(credential)) {
      throw new IOException("Scoped ticket requires a non-blank credential.");
    }
    var now = network.clock().getAsLong();
    scopedTickets.entrySet().removeIf(entry -> now > entry.getValue().expiresAtNanos());
    if (scopedTickets.size() >= MAX_SCOPED_TICKETS) {
      throw new IOException("Too many pending scoped PTY tickets.");
    }
    var token = SCOPED_TICKET_PREFIX + Secrets.hex(24);
    var bound =
        new PtyTickets.Ticket(
            action,
            target == null ? "" : target,
            Secrets.hash(credential),
            workspace == null ? "" : workspace);
    scopedTickets.put(
        token, new ScopedTicket(credential, bound, now + PtyMessage.TICKET_LIFE.toNanos()));
    return token;
  }

  /** Revokes an unredeemed scoped ticket (e.g. if opening the local relay socket fails). */
  public void revokeScopedTicket(String token) {
    if (token != null) {
      scopedTickets.remove(token);
    }
  }

  /**
   * The unix door: a connection the resolver admits by who made it, then a {@code Hello} whose
   * token the resolver honors, a blank one being the box's own person, admitted for everything its
   * person may do.
   */
  private Admission admitLocal(SocketChannel channel) throws IOException {
    PtyWire.handshake(channel, channel);
    try {
      identity.admit(channel);
    } catch (IOException refused) {
      log("refused", "?", "-", refused.getMessage());
      reply(channel, PtyMessage.Err.of(refused));
      return null;
    }
    if (!(PtyWire.read(channel) instanceof PtyMessage.Hello(var token))) {
      reply(channel, new PtyMessage.Err("The first frame must identify you: send Hello."));
      return null;
    }
    if (token.startsWith(SCOPED_TICKET_PREFIX)) {
      var scoped = scopedTickets.remove(token);
      if (scoped == null || network.clock().getAsLong() > scoped.expiresAtNanos()) {
        reply(channel, new PtyMessage.Err("Invalid or expired scoped terminal ticket."));
        return null;
      }
      try {
        return new Admission(
            new Credential.Hello(scoped.credential()),
            identify(scoped.credential()),
            scoped.bound());
      } catch (IOException refused) {
        reply(channel, PtyMessage.Err.of(refused));
        return null;
      }
    }
    try {
      return new Admission(new Credential.Hello(token), identify(token), Bound.NOTHING);
    } catch (IOException refused) {
      reply(channel, PtyMessage.Err.of(refused));
      return null;
    }
  }

  /**
   * Serves an admitted connection, from either door, until it ends: welcomes it, then answers each
   * frame within what it may do, and at its end releases its attachment and its place in the sweep.
   * The door that accepted it closes it and releases its slot.
   */
  void converse(SocketChannel channel, Admission admission) {
    PtySession attached = null;
    var subscriberId = -1L;
    var typedIn = Long.MIN_VALUE;
    var who = admission.who();
    var bound = admission.bound();
    var principal = who.fde();
    String opened = null;
    var me = new Admitted(channel, admission.credential(), who);
    admitted.add(me);
    Served files;
    try {
      files = filesOf(channel, admission);
    } catch (FilesFull full) {
      admitted.remove(me);
      reply(channel, new PtyMessage.Err(full.getMessage(), Remedy.NONE, "rate_limited"));
      return;
    }
    try {
      try {
        reply(channel, new PtyMessage.Welcome(bootId, PtyMessage.Welcome.HOST_READS));
        while (true) {
          var message = PtyWire.readKnown(channel);
          var uncovered = bound.refusal(message, opened, writing(attached, subscriberId));
          if (uncovered != null) {
            log("refused", principal, "-", "outside its ticket");
            reply(channel, uncovered);
            return;
          }
          if (who instanceof PtyIdentity.Dispatch
              && !(message instanceof PtyMessage.Yield)
              && !(message instanceof PtyMessage.YieldWorkspace)
              && !(message instanceof PtyMessage.ListSessions)) {
            reply(
                channel,
                new PtyMessage.Err("The dispatch authority may only yield and list sessions."));
            continue;
          }
          switch (message) {
            case PtyMessage.Create m when who instanceof PtyIdentity.Person person -> {
              var answer = create(m, person);
              if (answer instanceof PtyMessage.Ok) {
                opened = m.session();
              }
              reply(channel, answer);
            }
            case PtyMessage.IssueTicket m when who instanceof PtyIdentity.Person ->
                reply(
                    channel,
                    admission.credential() instanceof Credential.Hello(var token)
                            && Strings.isBlank(token)
                        ? issueTicket(m)
                        : ASKED_ELSEWHERE);
            case PtyMessage.Attach m when who instanceof PtyIdentity.Person person -> {
              if (attached != null) {
                reply(channel, new PtyMessage.Err("This connection is already attached."));
                break;
              }
              if (m.resumeFrom() < PtyMessage.Attach.NO_RESUME) {
                reply(
                    channel,
                    new PtyMessage.Err(
                        "Invalid resume offset "
                            + m.resumeFrom()
                            + "; resume_from must be non-negative."));
                break;
              }
              var session = sessions.get(m.session());
              var refused = attachRefusal(m.session(), session, person);
              if (refused != null) {
                reply(channel, refused.err());
                break;
              }
              // Cap check, Ok reply, registration, and sender startup happen atomically inside
              // PtySession.attach; PtyEvents callbacks fire only after the session monitor is
              // released so SQLite I/O never stalls other subscribers.
              subscriberId =
                  session.attach(
                      new PtySession.AttachRequest(
                          msg -> reply(channel, msg),
                          m.write(),
                          who.fde(),
                          m.client(),
                          m.takes(),
                          m.shown(),
                          m.resumeFrom(),
                          Set.copyOf(m.reads()),
                          limits.subscribersPerSession(),
                          () -> reply(channel, new PtyMessage.Ok())));
              if (subscriberId < 0) {
                log(
                    "refused",
                    principal,
                    m.session(),
                    "subscriber cap " + limits.subscribersPerSession());
                reply(
                    channel,
                    new PtyMessage.Err(
                        "Session '"
                            + m.session()
                            + "' is at its subscriber cap of "
                            + limits.subscribersPerSession()
                            + "."));
                break;
              }
              attached = session;
              log(
                  "attached",
                  principal,
                  m.session(),
                  (m.write() ? "write" : "observe") + (m.shown() ? "" : " (parked)"));
            }
            case PtyMessage.Presence m -> {
              if (attached == null) {
                reply(channel, new PtyMessage.Err("Attach before setting presence."));
              } else {
                attached.presence(subscriberId, m.shown());
              }
            }
            case PtyMessage.Input m -> {
              if (attached == null) {
                reply(channel, new PtyMessage.Err("Attach before writing."));
              } else {
                switch (attached.input(subscriberId, m.seq(), m.bytes())) {
                  case NOT_WRITER ->
                      reply(channel, new PtyMessage.Err("You do not hold the write token."));
                  case BACKLOG ->
                      reply(
                          channel,
                          new PtyMessage.Err("Input backlog is full; the session is not reading."));
                  case ACCEPTED -> typedIn = typed(attached, who, typedIn);
                }
              }
            }
            case PtyMessage.Resize m -> {
              if (!PtyMessage.Resize.isValid(m.cols(), m.rows())) {
                reply(
                    channel,
                    new PtyMessage.Err(PtyMessage.Resize.invalidMessage(m.cols(), m.rows())));
                break;
              }
              if (attached != null && attached.live()) {
                var unused = attached.resize(subscriberId, m.cols(), m.rows());
              }
            }
            case PtyMessage.TakeWrite m -> {
              if (attached == null) {
                reply(channel, new PtyMessage.Err("Attach before taking the write token."));
              } else if (!attached.takeWrite(subscriberId, who.fde())) {
                reply(channel, new PtyMessage.Err("Cannot take the write token while parked."));
              }
            }
            case PtyMessage.PutChunk m when files != null -> files.connection().chunk(m);
            case PtyMessage.PutEnd m when files != null -> files.connection().end(m);
            case PtyMessage.PutCancel m when files != null ->
                files.connection().cancel(new PtyMessage.FilesCancel(m.id()));
            case PtyMessage.Detach m -> {
              if (attached != null) {
                attached.detach(subscriberId);
                attached = null;
                subscriberId = -1;
              }
              reply(channel, new PtyMessage.Ok());
            }
            case PtyMessage.ListSessions m when !Strings.isBlank(m.credential()) ->
                reply(
                    channel,
                    who instanceof PtyIdentity.Person
                            && admission.credential() instanceof Credential.Hello(var token)
                            && Strings.isBlank(token)
                        ? listSessionsFor(m)
                        : ASKED_ELSEWHERE);
            case PtyMessage.ListSessions m -> reply(channel, listSessions(who, m));
            case PtyMessage.Kill m -> reply(channel, kill(m.session(), who));
            case PtyMessage.Yield m ->
                reply(
                    channel,
                    who instanceof PtyIdentity.Dispatch
                        ? yieldSession(m.session(), m.reason(), m.record())
                        : new PtyMessage.Err("Yield requires host dispatch authority."));
            case PtyMessage.YieldWorkspace m ->
                reply(
                    channel,
                    who instanceof PtyIdentity.Dispatch
                        ? yieldWorkspace(m)
                        : new PtyMessage.Err("Yield requires host dispatch authority."));
            case PtyMessage.FilesList m when files != null -> files.connection().list(m);
            case PtyMessage.FilesStat m when files != null -> files.connection().stat(m);
            case PtyMessage.FilesRead m when files != null -> files.connection().read(m);
            case PtyMessage.FilesCancel m when files != null -> files.connection().cancel(m);
            case PtyMessage.FilesWatch m when files != null -> files.connection().watch(m);
            case PtyMessage.FilesWrite m when files != null -> files.connection().write(m);
            case PtyMessage.FilesCreate m when files != null -> files.connection().create(m);
            case PtyMessage.FilesMove m when files != null -> files.connection().move(m);
            case PtyMessage.FilesRemove m when files != null -> files.connection().remove(m);
            case PtyMessage.FilesChanges m when files != null -> files.connection().changes(m);
            case PtyMessage.FilesDiff m when files != null -> files.connection().diff(m);
            case PtyMessage.FilesList m -> reply(channel, NO_FILES);
            case PtyMessage.FilesStat m -> reply(channel, NO_FILES);
            case PtyMessage.FilesRead m -> reply(channel, NO_FILES);
            case PtyMessage.FilesCancel m -> reply(channel, NO_FILES);
            case PtyMessage.FilesWatch m -> reply(channel, NO_FILES);
            case PtyMessage.FilesWrite m -> reply(channel, NO_FILES);
            case PtyMessage.FilesCreate m -> reply(channel, NO_FILES);
            case PtyMessage.FilesMove m -> reply(channel, NO_FILES);
            case PtyMessage.FilesRemove m -> reply(channel, NO_FILES);
            case PtyMessage.FilesChanges m -> reply(channel, NO_FILES);
            case PtyMessage.FilesDiff m -> reply(channel, NO_FILES);
            case PtyMessage.DropBegin m when files != null -> {
              drops.begin(channel, m, dropPlace(channel, files));
              return;
            }
            case PtyMessage.DropResume m when files != null -> {
              drops.resume(channel, m, dropPlace(channel, files));
              return;
            }
            default -> reply(channel, new PtyMessage.Err("Unexpected client frame."));
          }
        }
      } catch (PtyWire.Corrupt | RuntimeException crashed) {
        log("exception", principal, "-", crashed.toString());
        reply(channel, new PtyMessage.Err(UNSERVED));
      }
    } catch (IOException disconnected) {
      var unused = disconnected;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } finally {
      if (files != null) {
        // Closed before unserved, so a write still queued on the workspace's lock sees its
        // connection closed before the lock can be dropped.
        files.connection().close();
        unserve(files);
      }
      if (attached != null) {
        attached.detach(subscriberId);
      }
      admitted.remove(me);
    }
  }

  /**
   * Why {@code who} may not attach to {@code session}, found under {@code name}, or null when it
   * may: the session must be live, or have ended {@link #justEnded just now}, {@code who} must be
   * admitted to it as its opener's ({@link #admitted}), use the workspace it runs in as that
   * workspace is owned now ({@link #inWorkspace}), and hold the project it runs in. One decision,
   * asked by an attach, by a ticket to attach and by a drop, which hears each refusal only as a
   * session it may not attach.
   */
  private Refusal attachRefusal(String name, PtySession session, PtyIdentity.Person who) {
    if (session == null || !session.live() && !justEnded(session)) {
      return new Refusal(
          PtyMessage.TicketRefusal.NOT_FOUND,
          new PtyMessage.Err("No live session '" + name + "' to attach."),
          true);
    }
    var notTheirs = admitted(who, session) ? inWorkspace(session, who) : NOT_ADMITTED;
    if (notTheirs != null) {
      log("refused", who.fde(), name, "not admitted");
      return notTheirs.kind() == PtyMessage.TicketRefusal.UNAVAILABLE
          ? notTheirs
          : new Refusal(
              PtyMessage.TicketRefusal.FORBIDDEN,
              new PtyMessage.Err("Session '" + name + "' is not yours to attach."),
              true);
    }
    var unheld = projectRefusal(session.origin().project(), session.origin().workspace(), who);
    if (unheld == null) {
      return null;
    }
    log("refused", who.fde(), name, "project not held");
    return unheld.concealing();
  }

  /**
   * Why {@code who} may not open a terminal in {@code project} on this box, or null when it may:
   * the one open decision, asked by a create and by a ticket to open alike. The caller must operate
   * this box ({@link PtyAdmission#box}), as attaching needs operating the opener's, and hold the
   * project when the session names one ({@link #projectRefusal}).
   */
  private Refusal openRefusal(String project, String workspace, PtyIdentity.Person who) {
    if (!workspace.isBlank()) {
      var unheld = projectRefusal(project, workspace, who);
      return unheld != null ? unheld : workspaceRefusal(project, workspace, who);
    }
    try {
      admission.box(who);
    } catch (IOException refused) {
      log("refused", who.fde(), project, "not this box's person");
      return new Refusal(PtyMessage.TicketRefusal.FORBIDDEN, PtyMessage.Err.of(refused), false);
    } catch (RuntimeException unavailable) {
      log("box-check-failed", who.fde(), project, unavailable.toString());
      return new Refusal(PtyMessage.TicketRefusal.UNAVAILABLE, new PtyMessage.Err(UNSERVED), false);
    }
    return projectRefusal(project, "", who);
  }

  /**
   * A ticket for the holder of the credential {@code request} carries, to take its action on its
   * target over TCP. The host resolves the credential itself ({@link Network#holders}), for this
   * decision alone, and decides it as that open ({@link #openRefusal}, a project being required:
   * the network opens no shell on the host) or that attach ({@link #attachRefusal}) is. Refused on
   * a host with no TCP door or one not yet listening, and for a request that carries no credential:
   * the box's own person, a blank token, exists only on the unix socket.
   */
  private PtyMessage issueTicket(PtyMessage.IssueTicket request) {
    var unoffered = doorRefusal(request.credential());
    if (unoffered != null) {
      return unoffered;
    }
    var target = request.target();
    try {
      switch (request.action()) {
        case OPEN -> {
          NameValidator.requireValidProjectName(target);
          if (!request.workspace().isBlank()) {
            PtyMessage.requireValidPlace(request.workspace());
          }
        }
        case ATTACH -> NameValidator.requireValidSessionName(target);
        case FILES -> {
          NameValidator.requireValidProjectName(target);
          if (request.workspace().isBlank()) {
            throw new IllegalArgumentException(
                "A files ticket names a workspace of the project: the project's own container"
                    + " has none of a person's files to read.");
          }
          NameValidator.requireValidWorkspaceName(request.workspace());
        }
      }
    } catch (IllegalArgumentException bad) {
      return new PtyMessage.TicketRefused(PtyMessage.TicketRefusal.INVALID, PtyMessage.Err.of(bad));
    }
    var holder = Secrets.hash(request.credential());
    var resolved = holderOf(holder, target);
    if (!(resolved instanceof Holder.Of(var who))) {
      return ((Holder.Refused) resolved).answer();
    }
    var refused =
        switch (request.action()) {
          case OPEN -> openRefusal(target, request.workspace(), who);
          case ATTACH -> attachRefusal(target, sessions.get(target), who);
          case FILES -> filesRefusal(target, request.workspace(), who);
        };
    if (refused != null) {
      return refused.ticketAnswer(target);
    }
    var crowded =
        request.action() == PtyMessage.TicketAction.FILES
            ? filesFull(target, request.workspace(), who)
            : null;
    if (crowded != null) {
      return new PtyMessage.TicketRefused(PtyMessage.TicketRefusal.LIMITED, crowded);
    }
    try {
      return new PtyMessage.Ticket(
          tickets.issue(
              new PtyTickets.Ticket(request.action(), target, holder, request.workspace()),
              network.clock().getAsLong()));
    } catch (IOException full) {
      return new PtyMessage.TicketRefused(
          PtyMessage.TicketRefusal.LIMITED, PtyMessage.Err.of(full));
    }
  }

  /**
   * Why a request the API carries for its caller cannot be served here at all: no TCP door, a door
   * not yet listening, or no credential (the box's own person exists only on the unix socket).
   */
  private PtyMessage.TicketRefused doorRefusal(String credential) {
    if (door.isEmpty()) {
      return new PtyMessage.TicketRefused(PtyMessage.TicketRefusal.UNAVAILABLE, network.closed());
    }
    if (!door.get().listening()) {
      return new PtyMessage.TicketRefused(
          PtyMessage.TicketRefusal.UNAVAILABLE,
          "The terminal's private address ('terminal-listen') is not listening yet; ask again"
              + " once the private network is up.");
    }
    if (Strings.isBlank(credential)) {
      return new PtyMessage.TicketRefused(
          PtyMessage.TicketRefusal.FORBIDDEN,
          "A ticket is issued for the credential that asks for it, and this request carries none:"
              + " the box's own person exists only on the unix socket.");
    }
    return null;
  }

  /** The person a credential's hash stands for, as the network door resolves a ticket's. */
  private sealed interface Holder {
    record Of(PtyIdentity.Person who) implements Holder {}

    record Refused(PtyMessage.TicketRefused answer) implements Holder {}
  }

  private Holder holderOf(String hash, String target) {
    try {
      return new Holder.Of(network.holders().holder(hash));
    } catch (IOException refused) {
      return new Holder.Refused(
          new PtyMessage.TicketRefused(
              PtyMessage.TicketRefusal.FORBIDDEN, PtyMessage.Err.of(refused)));
    } catch (RuntimeException unavailable) {
      log("holder-check-failed", "?", target, unavailable.toString());
      return new Holder.Refused(
          new PtyMessage.TicketRefused(PtyMessage.TicketRefusal.UNAVAILABLE, UNSERVED));
    }
  }

  /**
   * The sessions the holder of the credential {@code request} carries may attach to, live or ended:
   * resolved as a ticket's holder is, refused in a ticket's words when it stands for no one, and
   * kept by the attach's own rule ({@link #admitted}, then the project read as that person), so a
   * listing shows nothing its caller could not attach to. A project that cannot be read now (the
   * store down) is the host's outage, never a shorter list.
   */
  private PtyMessage listSessionsFor(PtyMessage.ListSessions request) {
    var unoffered = doorRefusal(request.credential());
    if (unoffered != null) {
      return unoffered;
    }
    var resolved = holderOf(Secrets.hash(request.credential()), "-");
    if (!(resolved instanceof Holder.Of(var who))) {
      return ((Holder.Refused) resolved).answer();
    }
    var refusals = new HashMap<String, Optional<Refusal>>();
    Predicate<PtySession> readable =
        session ->
            refusals
                .computeIfAbsent(
                    session.origin().project() + "/" + session.origin().workspace(),
                    place ->
                        Optional.ofNullable(
                            projectRefusal(
                                session.origin().project(), session.origin().workspace(), who)))
                .isEmpty();
    var listed =
        listSessions(who, new PtyMessage.ListSessions(request.after(), request.limit()), readable);
    var unanswered =
        refusals.values().stream()
            .flatMap(Optional::stream)
            .anyMatch(refusal -> refusal.kind() == PtyMessage.TicketRefusal.UNAVAILABLE);
    return unanswered
        ? new PtyMessage.TicketRefused(PtyMessage.TicketRefusal.UNAVAILABLE, UNSERVED)
        : listed;
  }

  /**
   * What a connection may do beyond what its person may: everything on the unix socket ({@link
   * #NOTHING}), and on TCP what its ticket admits ({@link PtyTickets.Ticket#refusal}). Asked of
   * every frame before it is served, with the session the connection opened and the session whose
   * write token it holds, if any.
   */
  @FunctionalInterface
  interface Bound {
    Bound NOTHING = (message, opened, writing) -> null;

    /** Why {@code message} lies outside what this connection may do, or null when it does not. */
    PtyMessage.Err refusal(PtyMessage message, String opened, String writing);
  }

  /** The session whose write token subscriber {@code subscriberId} of {@code attached} holds. */
  private static String writing(PtySession attached, long subscriberId) {
    return attached != null && attached.writerId() == subscriberId ? attached.name() : null;
  }

  /**
   * Tells the events of {@code session} that {@code who} typed in it, once in each minute: a
   * keystroke whose minute is {@code toldIn}, the last one told, costs a clock read and a compare,
   * and the one write a minute runs on its own thread, so input never waits on it. Returns the
   * minute last told. A session bound to no room tells nothing, and nor does a writer who is no
   * person on a person's own lane ({@link Access#attendee}). A write that fails is logged by its
   * session and cause alone: no log line ties a person to a minute (M7).
   */
  private long typed(PtySession session, PtyIdentity who, long toldIn) {
    var minute = DateTimeUtils.now().getEpochSecond() / 60;
    if (minute == toldIn
        || !session.origin().roomBound()
        || !(who instanceof PtyIdentity.Person(var writer))) {
      return toldIn;
    }
    var person = Access.attendee(writer);
    if (person.isEmpty()) {
      return minute;
    }
    var origin = session.origin();
    Thread.ofVirtual()
        .name("pty-typed-" + origin.name())
        .start(
            () -> {
              try {
                events.typed(origin, person.get());
              } catch (RuntimeException failed) {
                log("typed-not-recorded", "-", origin.name(), failed.toString());
              }
            });
    return minute;
  }

  /**
   * Why {@code who} may not use workspace session {@code session} as its workspace is owned now:
   * null when the session runs in no workspace, or when the workspace's own door admits {@code who}
   * as it admits an open ({@link PtyAdmission#workspace}, Use a workspace: its owner alone, an
   * admin no more than anyone). An opener the workspace no longer admits (another person's now, or
   * one an admin opened before its terminals were its owner's alone) neither attaches, lists, kills
   * nor drops into it; its owner lists and kills every session in it.
   */
  private Refusal inWorkspace(PtySession session, PtyIdentity.Person who) {
    var origin = session.origin();
    return origin.workspace().isBlank()
        ? null
        : workspaceRefusal(origin.project(), origin.workspace(), who);
  }

  /** What {@link #attachRefusal} holds against one its opener's rule does not admit. */
  private static final Refusal NOT_ADMITTED =
      new Refusal(PtyMessage.TicketRefusal.FORBIDDEN, new PtyMessage.Err(""), true);

  /**
   * Whether {@code who} may list or kill {@code session}: a session in a workspace, when they use
   * that workspace as it is owned now ({@link #inWorkspace}), whoever opened it; any other, when
   * they operate the box of the person who opened it ({@link #admitted}). {@code decided} keeps one
   * answer per workspace for a listing's pass.
   */
  private boolean governs(PtyIdentity who, PtySession session, Map<String, Boolean> decided) {
    if (!(who instanceof PtyIdentity.Person person) || session.origin().workspace().isBlank()) {
      return admitted(who, session);
    }
    var origin = session.origin();
    return decided.computeIfAbsent(
        origin.project() + "/" + origin.workspace(), key -> inWorkspace(session, person) == null);
  }

  /**
   * Whether {@code who} is admitted to {@code session} as its opener's: operating the box of the
   * person who opened it, which that person and an admin may; in a workspace, acting for that
   * person, an admin no more than anyone.
   */
  private static boolean admitted(PtyIdentity who, PtySession session) {
    return admitted(who, session.origin());
  }

  /** {@link #admitted(PtyIdentity, PtySession)}, of a session that began as {@code origin}. */
  static boolean admitted(PtyIdentity who, PtySession.Origin origin) {
    if (!(who instanceof PtyIdentity.Person(var actor))) {
      return false;
    }
    var decision =
        origin.workspace().isBlank()
            ? Access.decide(actor, Action.OPERATE_BOX, Resources.box(origin.ownerFde()))
            : Access.decide(
                actor,
                Action.USE_WORKSPACE,
                Resources.workspace(origin.workspace(), origin.project(), origin.ownerFde()));
    return decision instanceof Decision.Allowed;
  }

  /**
   * The environment a session's child inherits: what terminal it is in ({@code TERM} stays {@code
   * xterm-256color} because containers ship no other terminfo; {@code COLORTERM}, {@code
   * TERM_PROGRAM} and {@code TERM_PROGRAM_VERSION} say truecolor, Mast, and this host's version so
   * programs stop probing), plus {@code SAIL_ROOM_ID} when the session is room-bound — the one fact
   * that lets everything the child creates ({@code spec create} above all) land in the room the
   * session serves.
   */
  static Map<String, String> childEnv(String room, String version) {
    var env = new java.util.LinkedHashMap<String, String>();
    env.put("TERM", "xterm-256color");
    env.put("COLORTERM", "truecolor");
    env.put("TERM_PROGRAM", "mast");
    env.put("TERM_PROGRAM_VERSION", version);
    if (room != null && !room.isBlank()) {
      env.put("SAIL_ROOM_ID", room);
    }
    return env;
  }

  /**
   * Resolves the process a session spawns. A non-blank project wraps {@code origin.command()} in
   * the dev-user {@code incus exec -t} lane so the session runs inside that project's container
   * with a real tty, carrying {@code env} across explicitly. The container name is validated here,
   * at the host — clients send only a name, never raw {@code incus} arguments.
   */
  static List<String> childCommand(PtySession.Origin origin, Map<String, String> env) {
    var project = origin.project();
    return project == null || project.isBlank()
        ? origin.command()
        : ai.singlr.sail.engine.ContainerExec.asDevUserTty(
            origin.instance(), env, origin.command());
  }

  /**
   * What a ticket request hears on a connection that presented a token: tickets are asked by this
   * box's own process alone, on a connection that presented none, for the credential the request
   * carries.
   */
  private static final PtyMessage.TicketRefused ASKED_ELSEWHERE =
      new PtyMessage.TicketRefused(
          PtyMessage.TicketRefusal.FORBIDDEN,
          "A ticket is asked by this box's own process alone, on a connection that presented no"
              + " token.");

  private static final PtyMessage.Err SHUTTING_DOWN =
      new PtyMessage.Err("The pty host is shutting down; reconnect and try again.");

  /**
   * Admits the open {@code m} asks for, outside the host's lock: its names and size, the open
   * decision ({@link #openRefusal}), and then, once, the instance its project would run in ({@link
   * PtyAdmission#instance}), which may wait on Incus. Refused once shutdown has begun.
   */
  private PtyMessage create(PtyMessage.Create m, PtyIdentity.Person who) {
    if (closed) {
      return SHUTTING_DOWN;
    }
    Path cwd;
    try {
      NameValidator.requireValidSessionName(m.session());
      if (m.project() != null && !m.project().isBlank()) {
        NameValidator.requireValidProjectName(m.project());
      }
      if (!m.workspace().isBlank()) {
        if (m.project() == null || m.project().isBlank()) {
          throw new IllegalArgumentException(
              "Workspace '" + m.workspace() + "' names no project; a workspace is a project's.");
        }
        PtyMessage.requireValidPlace(m.workspace());
      }
      requireValidGeometry(m.cols(), m.rows());
      cwd = requireValidCwd(m.cwd());
      requireValidAgent(m);
      if (!m.workspace().isBlank()
          && m.workspace()
              .startsWith(ai.singlr.sail.store.ChannelComputers.SIGN_IN_WORKSPACE_PREFIX)
          && !m.agent().signIn()) {
        throw new IllegalArgumentException(
            "A sign-in workspace only admits an agent sign-in session.");
      }
    } catch (IllegalArgumentException bad) {
      log("refused", who.fde(), m.session(), bad.getMessage());
      return PtyMessage.Err.of(bad);
    }
    var unopened = openRefusal(m.project(), m.workspace(), who);
    if (unopened != null) {
      log("refused", who.fde(), m.session(), "not opened");
      return unopened.err();
    }
    var busy = refusal(m, who);
    if (busy != null) {
      return busy;
    }
    Optional<LoginStore.Login> login = Optional.empty();
    if (!m.agent().none()) {
      try {
        login = admission.agent(m.project(), m.workspace(), m.agent(), who);
      } catch (IOException refused) {
        log("refused", who.fde(), m.session(), "agent not started");
        return told(refused, PtyMessage.TicketRefusal.FORBIDDEN, who, m.session()).err();
      } catch (RuntimeException unavailable) {
        log("agent-check-failed", who.fde(), m.project(), unavailable.toString());
        return new PtyMessage.Err(UNSERVED);
      }
    }
    if (!m.workspace().isBlank()) {
      try {
        admission.enter(m.project(), m.workspace(), who);
      } catch (IOException refused) {
        log("refused", who.fde(), m.session(), "workspace not entered");
        return told(refused, PtyMessage.TicketRefusal.FORBIDDEN, who, m.session()).err();
      } catch (RuntimeException unavailable) {
        log("workspace-check-failed", who.fde(), m.project(), unavailable.toString());
        return new PtyMessage.Err(UNSERVED);
      }
    } else if (m.project() != null && !m.project().isBlank()) {
      try {
        admission.instance(m.project());
      } catch (IOException refused) {
        log("refused", who.fde(), m.session(), "not the project's instance");
        return told(refused, PtyMessage.TicketRefusal.FORBIDDEN, who, m.session()).err();
      } catch (RuntimeException unavailable) {
        log("instance-check-failed", who.fde(), m.project(), unavailable.toString());
        return new PtyMessage.Err(UNSERVED);
      }
    }
    var answer = m.agent().none() ? create(m, who, cwd, null) : startAgent(m, who, cwd, login);
    return answer instanceof PtyMessage.Ok && !m.workspace().isBlank()
        ? entered(m, who, answer)
        : answer;
  }

  /**
   * Asks the workspace's door once the session {@code m} asked for runs ({@link
   * PtyAdmission#entered}): {@code started} when it is {@code who}'s to have there still, else the
   * session is ended at once and the refusal answered. A door that cannot say leaves the session,
   * which it admitted a moment ago. A session in a template is kept with whom it was started for
   * before the door is asked, so one whose door could not say is asked again by each sweep ({@link
   * #recheckTemplates}) as any other is.
   */
  private PtyMessage entered(PtyMessage.Create m, PtyIdentity.Person who, PtyMessage started) {
    var session = sessions.get(m.session());
    if (PtyMessage.TEMPLATE_PLACE.equals(m.workspace()) && session != null) {
      typists.put(m.session(), new Typist(session, m.project(), who));
    }
    try {
      admission.entered(m.project(), m.workspace(), who);
      return started;
    } catch (IOException refused) {
      typists.remove(m.session());
      log("refused", who.fde(), m.session(), "no longer entered");
      synchronized (this) {
        var running = sessions.get(m.session());
        if (running != null) {
          remove(m.session(), running);
        }
      }
      return told(refused, PtyMessage.TicketRefusal.FORBIDDEN, who, m.session()).err();
    } catch (RuntimeException unavailable) {
      log("workspace-check-failed", who.fde(), m.project(), unavailable.toString());
      return started;
    }
  }

  /**
   * A session that runs {@code m}'s harness, its command the host's own: its login, when it has
   * one, handed over to the workspace before the session starts, and withdrawn when it does not.
   */
  private PtyMessage startAgent(
      PtyMessage.Create m, PtyIdentity.Person who, Path cwd, Optional<LoginStore.Login> login) {
    var harness = Harnesses.of(m.agent().harness());
    var instanceId = Ids.newId().toString();
    var instance = m.project() + "-" + m.workspace();
    var file = SessionLogin.file(instanceId);
    if (login.isPresent()) {
      try {
        admission.handOver(
            m.project(), m.workspace(), file, LaunchEnv.loginLines(login.get()), who);
      } catch (IOException | RuntimeException failed) {
        log("login-not-handed", who.fde(), m.session(), failed.toString());
        withdraw(instance, file);
        return failed instanceof Remedied
            ? new PtyMessage.Err(
                "Could not start session '" + m.session() + "': " + Remedied.reasonOf(failed),
                Remedied.remedyOf(failed))
            : new PtyMessage.Err(
                "Could not start session '"
                    + m.session()
                    + "': its login could not be handed to workspace "
                    + m.workspace()
                    + ".",
                PtyAdmission.Unavailable.REMEDY);
      }
    }
    var start =
        m.agent().signIn()
            ? new Started(
                instanceId, SessionLogin.signInShown(harness), SessionLogin.signIn(harness))
            : new Started(
                instanceId,
                SessionLogin.shown(harness, m.agent().mode()),
                SessionLogin.command(harness, m.agent().mode(), login, file));
    var answer = create(m, who, cwd, start);
    if (login.isPresent() && !(answer instanceof PtyMessage.Ok)) {
      withdraw(instance, file);
    }
    return answer;
  }

  /** Removes a login file from {@code instance} on a thread of its own: idempotent. */
  private void withdraw(String instance, String file) {
    Thread.ofVirtual().name("pty-login-withdraw").start(() -> admission.withdraw(instance, file));
  }

  /**
   * Where a drop on files connection {@code files} is served: a session it lands in must be live
   * (one that ended just now is attached still, but gets no folder nothing would remove), in the
   * connection's workspace, and one its person may attach; or an open chat of that person's in that
   * workspace, whose end removes its folder itself.
   */
  private Drops.Place dropPlace(SocketChannel channel, Served files) {
    var container = files.connection().container();
    return new Drops.Place(
        files.who().fde(),
        files.connection(),
        name -> {
          var session = sessions.get(name);
          if (session == null) {
            return chat(name, files);
          }
          var landed =
              session.live()
                  && session.origin().project().equals(files.project())
                  && session.origin().workspace().equals(files.workspace())
                  && attachRefusal(name, session, files.who()) == null;
          if (landed) {
            droppedInto.add(container + "/" + name);
          }
          return landed && session.live() ? DropGate.OPEN : DropGate.CLOSED;
        },
        message -> reply(channel, message));
  }

  /** Whether {@code name} is an open chat of {@code files}' person in its workspace. */
  private DropGate chat(String name, Served files) {
    try {
      return admission.chat(files.project(), files.workspace(), name, files.who())
          ? DropGate.OPEN
          : DropGate.CLOSED;
    } catch (IOException unread) {
      return DropGate.UNREAD;
    }
  }

  /**
   * Sweeps workspace {@code instance}'s home of what drops left that nothing ended ({@link
   * FileScripts#DROP_SWEEP}), its live sessions' and open chats' drops folders kept, on a thread of
   * its own, once its lock was made anew ({@link #SWEEP_AFTER}): after a restart, or once it was
   * stopped, what is on disk says what is left.
   */
  private void sweepDrops(String instance) {
    var live =
        sessions.values().stream()
            .map(PtySession::origin)
            .filter(origin -> origin.instance().equals(instance))
            .map(PtySession.Origin::name)
            .toList();
    Thread.ofVirtual()
        .name("pty-drops-sweep")
        .start(
            () -> {
              List<String> kept;
              try {
                kept = Stream.concat(live.stream(), admission.chats(instance).stream()).toList();
              } catch (IOException unread) {
                log("drops-sweep-failed", "-", instance, "chats unread");
                return;
              }
              try (var sweeping = files.start(instance, FileScripts.DROP_SWEEP, kept, false)) {
                var unused = sweeping.status();
              } catch (IOException unreachable) {
                log("drops-sweep-failed", "-", instance, "unreachable");
              }
            });
  }

  /**
   * Removes session {@code origin}'s drops folder as the dev user, when a drop landed in it or may
   * have before this host adopted it: what a predecessor admitted is not remembered, so an adopted
   * session's end always asks, and a folder that was never made is no failure.
   */
  private void forgetDrops(PtySession.Origin origin) {
    var container = origin.instance();
    if (!droppedInto.remove(container + "/" + origin.name())) {
      return;
    }
    Thread.ofVirtual()
        .name("pty-drops-forget")
        .start(
            () -> {
              try (var removing =
                  files.start(
                      container,
                      FileScripts.REMOVE,
                      files.home() + "/" + DropStage.DROPS + "/" + origin.name())) {
                var status = removing.status();
                if (status != 0 && status != FileScripts.NOT_FOUND) {
                  log("drops-forget-failed", origin.ownerFde(), container, "status " + status);
                }
              } catch (IOException unreachable) {
                log("drops-forget-failed", origin.ownerFde(), container, "unreachable");
              }
            });
  }

  /**
   * What the host does as a session ends: its drops leave its container, and an agent's login file,
   * should its wrapper never have read it (a profile that never returned, a kill, a stop in that
   * window), is withdrawn.
   */
  private void ended(PtySession.Origin origin) {
    forgetDrops(origin);
    if (!origin.agent().none() && !origin.agent().inside()) {
      withdraw(origin.instance(), SessionLogin.file(origin.instanceId()));
    }
  }

  /**
   * An agent session as the host composed it: its incarnation's id, the command it shows, and what
   * its workspace runs.
   */
  private record Started(String instanceId, List<String> shown, List<String> run) {}

  /**
   * Refuses an agent {@code m} names that cannot start as asked: with a command beside it, outside
   * a workspace, of a harness Sail does not know, in a mode the harness does not take, or, for its
   * own sign-in, in any mode.
   */
  private static void requireValidAgent(PtyMessage.Create m) {
    if (m.agent().none()) {
      return;
    }
    if (!m.command().isEmpty()) {
      throw new IllegalArgumentException("A session runs a harness or a command, not both.");
    }
    if (m.workspace().isBlank()) {
      throw new IllegalArgumentException(
          "An agent starts in a workspace of your own; name the workspace to start it in.");
    }
    var harness = Harnesses.of(m.agent().harness());
    if (!m.agent().signIn()) {
      harness.interactive(m.agent().mode());
    } else if (!m.agent().mode().isEmpty()) {
      throw new IllegalArgumentException(harness.displayName() + "'s own sign-in runs in no mode.");
    }
  }

  /**
   * Serialized: the per-FDE quota check and the registration of the session it admits must be one
   * step, or concurrent creates each see the same spare slot and all spawn. Refused once shutdown
   * has begun — a handoff has snapshotted the sessions, and a create landing after it would replace
   * a handed-off session's ring and sidecar under the successor's feet.
   */
  /**
   * Why {@code m} cannot start for {@code who} whatever its workspace holds, or null: the host
   * closing, a live session of its name, either session cap, a command over the cap, a room the
   * caller may not pin it to. Each reads only the host's own state and the room's door, so a create
   * asks it before it enters a workspace or hands a login over, and again under the host's lock,
   * where the session it admits is registered.
   */
  private PtyMessage refusal(PtyMessage.Create m, PtyIdentity.Person who) {
    if (closed) {
      return SHUTTING_DOWN;
    }
    var existing = sessions.get(m.session());
    if (existing != null && existing.live() && !admitted(who, existing)) {
      log("refused", who.fde(), m.session(), "not admitted");
      return new PtyMessage.Err("Session '" + m.session() + "' is not yours.");
    }
    if (existing != null && existing.live()) {
      return new PtyMessage.Err(
          "Session '" + m.session() + "' is already running; attach or kill it.");
    }
    if (live(session -> session.ownerFde().equals(who.fde())) >= limits.sessionsPerFde()) {
      log("refused", who.fde(), m.session(), "session cap " + limits.sessionsPerFde());
      return new PtyMessage.Err(
          "You are at your session cap of " + limits.sessionsPerFde() + "; kill one first.");
    }
    if (live(session -> true) >= limits.sessions()) {
      log("refused", who.fde(), m.session(), "host session cap " + limits.sessions());
      return new PtyMessage.Err(
          "The host is at its session cap of " + limits.sessions() + "; kill one first.");
    }
    var commandBytes = PtyWire.wireSize(m.command());
    if (commandBytes > PtyMessage.MAX_COMMAND_BYTES) {
      return new PtyMessage.Err(
          "Refusing a "
              + commandBytes
              + "-byte command for session '"
              + m.session()
              + "'; the cap is "
              + PtyMessage.MAX_COMMAND_BYTES
              + " bytes. Put it in a script and run that.");
    }
    var room = java.util.Objects.toString(m.room(), "");
    if (!room.isBlank()) {
      try {
        ai.singlr.sail.engine.NameValidator.requireValidSpecId(room);
        admission.room(room, m.project(), who);
      } catch (IllegalArgumentException | IOException refused) {
        return new PtyMessage.Err(
            "Refusing room for session '" + m.session() + "': " + Remedied.reasonOf(refused),
            Remedied.remedyOf(refused));
      }
    }
    return null;
  }

  private synchronized PtyMessage create(
      PtyMessage.Create m, PtyIdentity.Person who, Path cwd, Started started) {
    var busy = refusal(m, who);
    if (busy != null) {
      return busy;
    }
    var existing = sessions.get(m.session());
    var room = java.util.Objects.toString(m.room(), "");
    PtyAdmission.Folder folder;
    try {
      folder = folderOf(m.project(), cwd, who);
    } catch (IOException refused) {
      log("refused", who.fde(), m.session(), "folder");
      return new PtyMessage.Err(
          "Refusing folder for session '" + m.session() + "': " + Remedied.reasonOf(refused),
          Remedied.remedyOf(refused));
    }
    if (existing != null) {
      remove(m.session(), existing);
    }
    var files = SessionFiles.in(sessionsDir, m.session());
    try {
      files.deleteAll();
      var origin =
          new PtySession.Origin(
              m.session(),
              started == null ? Ids.newId().toString() : started.instanceId(),
              who.fde(),
              m.project(),
              room,
              started == null ? folder.command(m.command()) : started.shown(),
              m.workspace(),
              m.agent());
      var env = childEnv(room, version);
      env.putAll(folder.env());
      if (!Strings.isBlank(origin.project()) && !origin.agent().signIn()) {
        env.put(ContainerCwdProbe.SESSION_ID_ENV, origin.instanceId());
      }
      var argv = new ArrayList<>(handoff.shim().apply(files.exit()));
      argv.addAll(
          started == null
              ? childCommand(origin, env)
              : ai.singlr.sail.engine.ContainerExec.asDevUserTty(
                  origin.instance(), env, started.run()));
      var session =
          PtySession.start(
              origin,
              events,
              argv,
              env,
              folder.path(),
              files,
              journalCapacity,
              m.cols(),
              m.rows(),
              version,
              handoff.store(),
              cwdTracking(origin),
              sameSizeWinch(origin));
      sessions.put(m.session(), session);
      return new PtyMessage.Ok();
    } catch (IOException e) {
      deleteFiles(files, who.fde(), m.session());
      return notStarted(m.session(), e, who);
    }
  }

  /**
   * Where a session of {@code project} opens, for {@code who}, asked for in {@code cwd}: in a
   * container or a workspace, always where its instance starts it ({@link
   * PtyAdmission.Folder#INSTANCE}); on this box itself, where the admission says, which refuses a
   * folder that is not one here.
   */
  PtyAdmission.Folder folderOf(String project, Path cwd, PtyIdentity.Person who)
      throws IOException {
    return Strings.isBlank(project) ? admission.folder(cwd, who) : PtyAdmission.Folder.INSTANCE;
  }

  private CwdProbe.Tracking cwdTracking(PtySession.Origin origin) {
    if (Strings.isBlank(origin.project())) {
      return CwdProbe.Tracking.LOCAL;
    }
    if (origin.agent().signIn()) {
      return CwdProbe.Tracking.NONE;
    }
    return CwdProbe.Tracking.of(
        ContainerCwdProbe.of(files, origin.instance(), origin.instanceId()),
        ai.singlr.sail.engine.ContainerExec.DEV_WORKSPACE);
  }

  private Runnable sameSizeWinch(PtySession.Origin origin) {
    if (Strings.isBlank(origin.project()) || origin.agent().signIn()) {
      return () -> {};
    }
    return ContainerWinch.of(files, origin.instance(), origin.instanceId());
  }

  /**
   * What a person reads when session {@code session} did not start: the failure's own words when
   * they were written for a person ({@link Remedied}), else that it could not start here, and what
   * the process launcher said goes to this host's log, never to the person.
   */
  private static PtyMessage.Err notStarted(
      String session, IOException failure, PtyIdentity.Person who) {
    if (failure instanceof Remedied) {
      return new PtyMessage.Err(
          "Could not start session '" + session + "': " + Remedied.reasonOf(failure),
          Remedied.remedyOf(failure));
    }
    log("start-failed", who.fde(), session, failure.toString());
    return new PtyMessage.Err(
        "Could not start session '" + session + "' on this box.", PtyAdmission.Unavailable.REMEDY);
  }

  /**
   * Why {@code who} may not enter workspace {@code workspace} of {@code project} ({@link
   * PtyAdmission#workspace}): not found when the project has no such workspace here, refused when
   * it is not theirs and they are no admin, unavailable when the store cannot answer.
   */
  private Refusal workspaceRefusal(String project, String workspace, PtyIdentity.Person who) {
    return workspaceRefusal(project, workspace, who, admission::workspace);
  }

  /**
   * Why {@code who} may not read the files of workspace {@code workspace} of {@code project}: the
   * project as an open's, then the workspace as entering it is ({@link PtyAdmission#files}), and
   * stopped when it is not running, which nothing here starts.
   */
  private Refusal filesRefusal(String project, String workspace, PtyIdentity.Person who) {
    var unheld = projectRefusal(project, workspace, who);
    return unheld != null ? unheld : workspaceRefusal(project, workspace, who, admission::files);
  }

  /** A workspace decision of {@link PtyAdmission}'s, asked of {@code who} in a workspace. */
  @FunctionalInterface
  private interface WorkspaceCheck {
    void admit(String project, String workspace, PtyIdentity.Person who) throws IOException;
  }

  private Refusal workspaceRefusal(
      String project, String workspace, PtyIdentity.Person who, WorkspaceCheck check) {
    try {
      check.admit(project, workspace, who);
      return null;
    } catch (PtyAdmission.Absent absent) {
      return new Refusal(PtyMessage.TicketRefusal.NOT_FOUND, PtyMessage.Err.of(absent), false);
    } catch (PtyAdmission.Stopped stopped) {
      return new Refusal(PtyMessage.TicketRefusal.STOPPED, PtyMessage.Err.of(stopped), false);
    } catch (IOException refused) {
      log("refused", who.fde(), project + "/" + workspace, "not their workspace");
      return told(refused, PtyMessage.TicketRefusal.FORBIDDEN, who, project + "/" + workspace);
    } catch (RuntimeException unavailable) {
      log("workspace-check-failed", who.fde(), project, unavailable.toString());
      return new Refusal(PtyMessage.TicketRefusal.UNAVAILABLE, new PtyMessage.Err(UNSERVED), false);
    }
  }

  /**
   * What a person reads of an admission's {@code failure}, as a refusal of {@code kind}: its own
   * words when they were written for a person ({@link Remedied}); else, and for {@link
   * PtyAdmission.Unavailable}, the runner could not read its workspaces, unavailable, and what the
   * tool said goes to this host's log under {@code target}, never to the person.
   */
  private Refusal told(
      IOException failure, PtyMessage.TicketRefusal kind, PtyIdentity.Person who, String target) {
    if (failure instanceof Remedied && !(failure instanceof PtyAdmission.Unavailable)) {
      return new Refusal(kind, PtyMessage.Err.of(failure), false);
    }
    var cause = java.util.Objects.requireNonNullElse(failure.getCause(), failure);
    log("unavailable", who.fde(), target, cause.toString());
    var unavailable =
        failure instanceof PtyAdmission.Unavailable said
            ? said
            : new PtyAdmission.Unavailable(failure);
    return new Refusal(PtyMessage.TicketRefusal.UNAVAILABLE, PtyMessage.Err.of(unavailable), false);
  }

  /**
   * Why {@code who} may not hold {@code project} for a session in its workspace {@code workspace}
   * (blank for the project's own), as its door decides ({@link PtyAdmission#project(String, String,
   * PtyIdentity.Person)}); null when they may.
   */
  private Refusal projectRefusal(String project, String workspace, PtyIdentity.Person who) {
    if (project == null || project.isBlank()) {
      return null;
    }
    try {
      admission.project(project, workspace, who);
      return null;
    } catch (IOException refused) {
      return new Refusal(PtyMessage.TicketRefusal.NOT_FOUND, PtyMessage.Err.of(refused), false);
    } catch (RuntimeException unavailable) {
      log("project-check-failed", who.fde(), project, unavailable.toString());
      return new Refusal(PtyMessage.TicketRefusal.UNAVAILABLE, new PtyMessage.Err(UNSERVED), false);
    }
  }

  private static void requireValidGeometry(int cols, int rows) {
    PtyMessage.Resize.requireValid(cols, rows);
  }

  private static Path requireValidCwd(String cwd) {
    try {
      return Path.of(java.util.Objects.requireNonNullElse(cwd, ""));
    } catch (java.nio.file.InvalidPathException bad) {
      throw new IllegalArgumentException("Invalid working directory: " + bad.getMessage());
    }
  }

  /**
   * How many live sessions {@code which} admits: what a cap counts. An ended entry holds no
   * process, pty or name, only the record of how it ended, so it counts toward no one's cap and
   * anyone may create over it.
   */
  private long live(Predicate<PtySession> which) {
    return sessions.values().stream().filter(PtySession::live).filter(which).count();
  }

  /**
   * One name-ordered page of the caller's sessions, or of every session for the dispatch authority:
   * a live member must not start over a conversation a terminal holds, whoever opened it. A page is
   * bounded by {@link PtyMessage#PAGE_LIMIT} entries of at most {@link
   * PtyMessage#MAX_COMMAND_BYTES} of encoded command each (names are file names, so a filesystem
   * bounds them), which keeps every page well under the wire's frame cap no matter how many
   * sessions the host holds.
   */
  private PtyMessage listSessions(PtyIdentity who, PtyMessage.ListSessions request) {
    return listSessions(who, request, session -> true);
  }

  /**
   * As {@link #listSessions(PtyIdentity, PtyMessage.ListSessions)}, kept to the sessions {@code
   * also} admits; refused while a handoff clears the map, so no page is cut short.
   */
  private PtyMessage listSessions(
      PtyIdentity who, PtyMessage.ListSessions request, Predicate<PtySession> also) {
    if (closed) {
      return SHUTTING_DOWN;
    }
    var after = java.util.Objects.toString(request.after(), "");
    var limit = Math.clamp(request.limit(), 1, PtyMessage.PAGE_LIMIT);
    var decided = new HashMap<String, Boolean>();
    var mine =
        sessions.values().stream()
            .filter(
                session -> who instanceof PtyIdentity.Dispatch || governs(who, session, decided))
            .filter(also)
            .filter(session -> session.name().compareTo(after) > 0)
            .sorted(java.util.Comparator.comparing(PtySession::name))
            .toList();
    var page = mine.stream().limit(limit).map(PtySessionHost::infoOf).toList();
    var next = mine.size() > limit ? page.getLast().name() : "";
    return new PtyMessage.Sessions(page, next);
  }

  private static PtyMessage.SessionInfo infoOf(PtySession session) {
    return new PtyMessage.SessionInfo(
            session.name(),
            session.origin().instanceId(),
            session.live(),
            session.attachedCount(),
            session.writerFde(),
            session.origin().room(),
            session.origin().command())
        .placed(session.origin().project(), session.origin().workspace(), session.ownerFde())
        .lived(
            session.createdAtMillis(),
            java.util.Objects.requireNonNullElse(session.endedRecord(), ""))
        .running(session.origin().agent())
        .inFront(session.lastProgram())
        .alerting(session.lastAttention());
  }

  /**
   * Ends session {@code name} for {@code who}, who {@link #governs} it: decided outside the host's
   * lock, since a workspace's door asks the runner, then removed under it while it is still the
   * session decided on.
   */
  private PtyMessage kill(String name, PtyIdentity who) {
    var session = sessions.get(name);
    if (session == null) {
      return closed ? SHUTTING_DOWN : new PtyMessage.Err("No session '" + name + "'.");
    }
    if (!governs(who, session, new HashMap<>())) {
      log("refused", who.fde(), name, "not admitted");
      return new PtyMessage.Err("Session '" + name + "' is not yours.");
    }
    synchronized (this) {
      if (closed) {
        return SHUTTING_DOWN;
      }
      if (sessions.get(name) != session) {
        return new PtyMessage.Err("No session '" + name + "'.");
      }
      remove(name, session);
    }
    return new PtyMessage.Ok();
  }

  /**
   * Ends a live session that a reservation displaced or its workspace's stop ends — the reason
   * lands in the stream and on the ended event. Idempotent: a session that is not live has nothing
   * to end, so the answer is {@code Ok}. Ownership is not consulted: the dispatch authority ends
   * what the claim displaced, whichever FDE opened it. Its ring and sidecar go at once, as on a
   * kill, but the session is kept ended, as one whose program exited is, so its listing says why
   * until {@link #CORPSE_RETENTION} passes.
   */
  private synchronized PtyMessage yieldSession(String name, String reason, String record) {
    if (closed) {
      return SHUTTING_DOWN;
    }
    var session = sessions.get(name);
    if (session == null || !session.live()) {
      return new PtyMessage.Ok();
    }
    session.end(reason, record);
    deleteFiles(SessionFiles.in(sessionsDir, name), session.ownerFde(), name);
    return new PtyMessage.Ok();
  }

  /**
   * Ends every live session in the workspace {@code m} names, each as {@link #yieldSession} ends
   * one, and every files connection to it, each told {@code m}'s record: one pass under the host's
   * lock, so a session that lives there when it is asked does not outlive it.
   */
  private synchronized PtyMessage yieldWorkspace(PtyMessage.YieldWorkspace m) {
    if (closed) {
      return SHUTTING_DOWN;
    }
    sessions.forEach(
        (name, session) -> {
          if (session.live()
              && session.origin().project().equals(m.project())
              && session.origin().workspace().equals(m.workspace())) {
            session.end(m.reason(), m.record());
            deleteFiles(SessionFiles.in(sessionsDir, name), session.ownerFde(), name);
          }
        });
    for (var files : served) {
      if (files.project().equals(m.project()) && files.workspace().equals(m.workspace())) {
        endFiles(files.channel(), new PtyMessage.Err(m.record()));
      }
    }
    return new PtyMessage.Ok();
  }

  /** What a files frame hears on a connection no files ticket admitted. */
  private static final PtyMessage.Err NO_FILES =
      new PtyMessage.Err(
          "Files are read on a connection a files ticket admitted, and this is not one.");

  /** A files connection refused as one more than its workspace or its person holds. */
  private static final class FilesFull extends Exception {
    FilesFull(String why) {
      super(why, null, false, false);
    }
  }

  /**
   * Why workspace {@code workspace} of {@code project} takes no more files connections of {@code
   * who}: it holds {@link #FILES_PER_WORKSPACE}, or they hold {@link #FILES_PER_PERSON}; null when
   * it does. Asked at a files ticket and again as one is presented, the count and the connection it
   * admits one step.
   */
  private String filesFull(String project, String workspace, PtyIdentity.Person who) {
    var here =
        served.stream()
            .filter(s -> s.project().equals(project) && s.workspace().equals(workspace))
            .count();
    if (here >= FILES_PER_WORKSPACE) {
      return workspace
          + " has "
          + here
          + " files connections open, the most a workspace holds; close one, then ask again.";
    }
    var mineHere =
        served.stream()
            .filter(
                s ->
                    s.project().equals(project)
                        && s.workspace().equals(workspace)
                        && s.who().fde().equals(who.fde()))
            .count();
    if (mineHere >= FILES_PER_PERSON_IN_WORKSPACE) {
      return who.fde()
          + " has "
          + mineHere
          + " files connections open in "
          + workspace
          + ", the most one person may hold there, so others can still connect; close one, then"
          + " ask again.";
    }
    var theirs = served.stream().filter(s -> s.who().fde().equals(who.fde())).count();
    return theirs >= FILES_PER_PERSON
        ? who.fde()
            + " has "
            + theirs
            + " files connections open, the most a person holds; close one, then ask again."
        : null;
  }

  /**
   * The files connection a files ticket admits on {@code channel}, kept among those {@link
   * #yieldWorkspace} ends and every sweep asks again; null for any other connection.
   */
  private Served filesOf(SocketChannel channel, Admission admission) throws FilesFull {
    if (!(admission.bound() instanceof PtyTickets.Ticket ticket
        && ticket.action() == PtyMessage.TicketAction.FILES
        && admission.who() instanceof PtyIdentity.Person who)) {
      return null;
    }
    var project = ticket.target();
    var workspace = ticket.workspace();
    var instance = project + "-" + workspace;
    synchronized (served) {
      var full = filesFull(project, workspace, who);
      if (full != null) {
        throw new FilesFull(full);
      }
      var lock =
          writeLocks.computeIfAbsent(
              instance,
              unused -> {
                sweepsDue.putIfAbsent(
                    instance, network.clock().getAsLong() + SWEEP_AFTER.toNanos());
                return new FilesConnection.WorkspaceLock(() -> forget(instance));
              });
      var changes =
          changeRuns.computeIfAbsent(
              instance,
              unused ->
                  new WorkspaceChanges(
                      files, instance, WorkspaceChanges.PATIENCE, () -> forget(instance)));
      var connection =
          new FilesConnection(
              files,
              instance,
              workspace,
              message -> reply(channel, message),
              () -> filesEnded(project, workspace, who),
              err -> endFiles(channel, err),
              new FilesConnection.Writes(
                  lock,
                  saving,
                  () -> filesDecided(project, workspace, who),
                  FilesConnection.AFTER_GO,
                  FilesConnection.HOLD_BOUND,
                  () -> writeLock(project, workspace)),
              changes);
      var kept = new Served(project, workspace, who, channel, connection);
      served.add(kept);
      return kept;
    }
  }

  /**
   * Asks every files connection's workspace again, as its ticket did ({@link #filesEnded}), on a
   * thread of its own, once for each workspace and person, since a lookup may wait on Incus: a
   * connection whose person no longer enters it (a re-own, a disown, a relabel), or whose workspace
   * went or stopped, ends in those words. One pass at a time.
   */
  private void recheckFiles() {
    if (served.isEmpty() || !rechecking.compareAndSet(false, true)) {
      return;
    }
    var now = List.copyOf(served);
    Thread.ofVirtual()
        .name("pty-files-recheck")
        .start(
            () -> {
              try {
                var asked = new HashMap<List<String>, Optional<PtyMessage.Err>>();
                for (var files : now) {
                  var why =
                      asked.computeIfAbsent(
                          List.of(files.project(), files.workspace(), files.who().fde()),
                          key ->
                              Optional.ofNullable(
                                  filesEnded(files.project(), files.workspace(), files.who())));
                  why.ifPresent(err -> endFiles(files.channel(), err));
                }
              } finally {
                rechecking.set(false);
              }
            });
  }

  /**
   * Asks the door of each live session in a template whether it is its person's still ({@link
   * PtyAdmission#typing}), on a thread of its own, once for each template and person: a session
   * whose person may no longer type there (removed from the channel, deactivated, no longer an
   * admin, the edit taken over or closed) ends in the door's words, while the server stops the
   * template besides; a save or a discard its own editor asked keeps it, as a failed one leaves the
   * edit as it was. A door that cannot say leaves it for the next sweep. One pass at a time.
   */
  private void recheckTemplates() {
    typists.entrySet().removeIf(each -> sessions.get(each.getKey()) != each.getValue().session());
    typists.values().removeIf(typist -> !typist.session().live());
    if (typists.isEmpty() || !recheckingTemplates.compareAndSet(false, true)) {
      return;
    }
    var now = List.copyOf(typists.values());
    Thread.ofVirtual()
        .name("pty-template-recheck")
        .start(
            () -> {
              try {
                var asked = new HashMap<List<String>, Optional<IOException>>();
                for (var typist : now) {
                  asked
                      .computeIfAbsent(
                          List.of(typist.project(), typist.who().fde()),
                          key -> refusedAgain(typist))
                      .ifPresent(
                          refused -> {
                            log(
                                "refused",
                                typist.who().fde(),
                                typist.session().name(),
                                "no longer types in the template");
                            typist.session().end(PtyMessage.Err.of(refused).message());
                          });
                }
              } finally {
                recheckingTemplates.set(false);
              }
            });
  }

  /** Why the template's door no longer admits {@code typist}'s person; empty while it does. */
  private Optional<IOException> refusedAgain(Typist typist) {
    try {
      admission.typing(typist.project(), PtyMessage.TEMPLATE_PLACE, typist.who());
      return Optional.empty();
    } catch (IOException refused) {
      return Optional.of(refused);
    } catch (RuntimeException unavailable) {
      log("workspace-check-failed", typist.who().fde(), typist.project(), unavailable.toString());
      return Optional.empty();
    }
  }

  /**
   * Ends every files connection, telling each {@code why} within a second: the host is handing over
   * or stopping, and no files connection outlives this run of it.
   */
  private void endEveryFiles() {
    var enders = new ArrayList<Thread>();
    for (var files : served) {
      var why =
          new PtyMessage.Err(
              "The runner's terminal host is restarting, which ends this connection to "
                  + files.workspace()
                  + "'s files; connect again.",
              Remedy.NONE,
              "terminal_unavailable");
      enders.add(
          Thread.ofVirtual()
              .start(
                  () -> {
                    reply(files.channel(), why);
                    closeQuietly(files.channel());
                  }));
    }
    var deadline = System.nanoTime() + Duration.ofSeconds(1).toNanos();
    for (var ender : enders) {
      try {
        ender.join(Duration.ofNanos(Math.max(1, deadline - System.nanoTime())));
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
      }
    }
    served.forEach(files -> closeQuietly(files.channel()));
  }

  /** The write lock workspace {@code workspace} of {@code project} has now, null when none. */
  FilesConnection.WorkspaceLock writeLock(String project, String workspace) {
    synchronized (served) {
      return writeLocks.get(project + "-" + workspace);
    }
  }

  /** Drops {@code files}, closed, from those served, and what its workspace no longer uses. */
  private void unserve(Served files) {
    synchronized (served) {
      served.remove(files);
      forget(files.project() + "-" + files.workspace());
    }
  }

  /**
   * Drops what workspace {@code instance}'s connections share once no connection to it is left and
   * each is idle: its write lock once no save holds it, its changes runs once none is under way. A
   * write waiting for the lock is a connection's, so none waits once no connection is left, and one
   * of a closed connection that takes a dropped lock is refused under it before it changes
   * anything. One rule, asked as the workspace's last connection goes, as its lock's last holder
   * lets go (a save answers before it does, so its client may already have gone), and as its last
   * run ends; meanwhile every connection to the workspace shares both. A lock dropped while a save
   * there is stuck loses nothing: the next lock asks the workspace before its first write ({@link
   * FilesConnection}), and finds the stuck save again.
   */
  private void forget(String instance) {
    synchronized (served) {
      if (served.stream().anyMatch(s -> (s.project() + "-" + s.workspace()).equals(instance))) {
        return;
      }
      var lock = writeLocks.get(instance);
      if (lock != null && !lock.isLocked()) {
        writeLocks.remove(instance);
      }
      var changes = changeRuns.get(instance);
      if (changes != null && changes.idle()) {
        changeRuns.remove(instance);
      }
    }
  }

  /** Whether workspace {@code instance}'s drops are due a sweep that has not run yet. */
  boolean sweepDue(String instance) {
    return sweepsDue.containsKey(instance);
  }

  /** How many files connections to workspace {@code workspace} of {@code project} are served. */
  int filesServed(String project, String workspace) {
    synchronized (served) {
      return (int)
          served.stream()
              .filter(s -> s.project().equals(project) && s.workspace().equals(workspace))
              .count();
    }
  }

  /** Workspace {@code workspace} of {@code project}'s changes runs now, null when none. */
  WorkspaceChanges changeRuns(String project, String workspace) {
    synchronized (served) {
      return changeRuns.get(project + "-" + workspace);
    }
  }

  /**
   * Why workspace {@code workspace} of {@code project} no longer serves {@code who}'s files, asked
   * as its ticket was: gone, stopped, or no longer theirs to enter; null when it still does, or
   * when the runner cannot say, which is an outage and no reason to end the connection.
   */
  private PtyMessage.Err filesEnded(String project, String workspace, PtyIdentity.Person who) {
    try {
      return filesDecided(project, workspace, who);
    } catch (IOException unavailable) {
      log("files-check-failed", who.fde(), project + "/" + workspace, unavailable.toString());
      return null;
    }
  }

  /**
   * Why {@code who} may no longer have workspace {@code workspace}'s files, in the decision's words
   * and code, null when they may; throws when the runner cannot say, as a write is never made on a
   * decision that could not be asked.
   */
  private PtyMessage.Err filesDecided(String project, String workspace, PtyIdentity.Person who)
      throws IOException {
    try {
      admission.files(project, workspace, who);
      return null;
    } catch (PtyAdmission.Absent absent) {
      return new PtyMessage.Err(absent.reason(), absent.remedy(), "not_found");
    } catch (PtyAdmission.Unavailable unavailable) {
      throw unavailable;
    } catch (IOException refused) {
      var err = PtyMessage.Err.of(refused);
      return err.code().isBlank()
          ? new PtyMessage.Err(err.reason(), err.remedy(), "forbidden")
          : err;
    } catch (RuntimeException unavailable) {
      throw new IOException(unavailable);
    }
  }

  /**
   * Ends the files connection on {@code channel}, telling it {@code why} first: on a thread of its
   * own, the channel closed within {@link #TOLD} whether or not its peer reads.
   */
  private static void endFiles(SocketChannel channel, PtyMessage.Err why) {
    CompletableFuture.runAsync(
        () -> closeQuietly(channel),
        CompletableFuture.delayedExecutor(TOLD.toMillis(), TimeUnit.MILLISECONDS));
    Thread.ofVirtual()
        .name("pty-files-end")
        .start(
            () -> {
              reply(channel, why);
              closeQuietly(channel);
            });
  }

  private void remove(String name, PtySession session) {
    sessions.remove(name, session);
    session.close();
    deleteFiles(SessionFiles.in(sessionsDir, name), session.ownerFde(), name);
  }

  /**
   * Whether {@code session} ended within {@link #JUST_ENDED} by this host's clock, its ring still
   * held, so an attach is answered with what it printed and how it ended.
   */
  private boolean justEnded(PtySession session) {
    return session.replayable()
        && network.clock().getAsLong() - session.endedAtNanos() <= JUST_ENDED.toNanos();
  }

  private void deleteFiles(SessionFiles files, String fde, String name) {
    try {
      files.deleteAll();
    } catch (IOException e) {
      log("ring-delete-failed", fde, name, e.toString());
    }
  }

  /**
   * One reaping pass at {@code nowNanos}: connections whose access changed severed, every files
   * connection's workspace asked again ({@link #recheckFiles}), then the mosh grace and retention
   * rules, nothing else. Nothing once shutdown has begun: the sessions belong to the successor or
   * are ending.
   */
  public synchronized void sweep(long nowNanos) {
    if (closed) {
      return;
    }
    severChanged();
    recheckFiles();
    recheckTemplates();
    sessions.forEach(
        (name, session) -> {
          if (session.live()
              && !session.everAttached()
              && nowNanos - session.createdAtNanos() > NEVER_ATTACHED_GRACE.toNanos()) {
            remove(name, session);
            return;
          }
          var kept = session.origin().agent().signIn() ? JUST_ENDED : CORPSE_RETENTION;
          if (!session.live()
              && session.subscriberCount() == 0
              && nowNanos - session.endedAtNanos() > kept.toNanos()) {
            remove(name, session);
          }
        });
  }

  public int sessionCount() {
    return sessions.size();
  }

  /** Whether the host holds no live session and serves no connection on its unix socket. */
  public boolean idle() {
    return connections.get() == 0 && live(session -> true) == 0;
  }

  /** How many clients are attached to its sessions, all of them together. */
  public int attached() {
    return sessions.values().stream().mapToInt(PtySession::attachedCount).sum();
  }

  /**
   * Closes every connection whose credential the resolver now refuses, or now resolves to a
   * principal other than the one it admitted — another role, another scope — so a demotion or a
   * scope change reaches an open connection as a revocation does; its serve loop fails on the next
   * read and drops the attachment, and a reconnect is admitted as the principal the credential now
   * stands for. Each distinct token is resolved once per pass. A resolver that cannot answer at all
   * (the store is down) severs nothing — that is an outage, not a change of access.
   */
  private void severChanged() {
    var answers = new HashMap<Credential, Answer>();
    for (var connection : admitted) {
      var reason =
          answers.computeIfAbsent(connection.credential(), this::answer).severs(connection);
      if (reason != null) {
        log("severed", connection.who().fde(), "-", reason);
        try {
          connection.channel().close();
        } catch (IOException ignored) {
          var unused = ignored;
        }
      }
    }
  }

  /**
   * What a credential stands for at a sweep: the principal it resolves to now, or {@code refused}
   * when the resolver no longer honors it; neither when the resolver could not answer.
   */
  private record Answer(PtyIdentity who, boolean refused) {
    static final Answer UNANSWERED = new Answer(null, false);

    /** Why {@code connection} is severed on this answer, or null when it stays. */
    String severs(Admitted connection) {
      if (refused) {
        return "credential revoked";
      }
      return who == null || who.equals(connection.who()) ? null : "access changed";
    }
  }

  private Answer answer(Credential credential) {
    try {
      return new Answer(
          switch (credential) {
            case Credential.Hello(var token) -> identify(token);
            case Credential.Holder(var hash) -> network.holders().holder(hash);
          },
          false);
    } catch (IOException refused) {
      return new Answer(null, true);
    } catch (RuntimeException unavailable) {
      log("revalidation-skipped", "-", "-", unavailable.toString());
      return Answer.UNANSWERED;
    }
  }

  static void reply(SocketChannel channel, PtyMessage message) {
    try {
      synchronized (channel.blockingLock()) {
        PtyWire.write(channel, message);
      }
    } catch (IOException e) {
      closeQuietly(channel);
    }
  }

  static void closeQuietly(SocketChannel channel) {
    try {
      channel.close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  /**
   * Steps aside for a successor: ends every files connection saying so (none outlives a run of the
   * host), stops serving, then hands every live session off without ending it — its master stays
   * open for the store's duplicate to be handed on, its ring and sidecar stay on disk. Returns the
   * masters of the live sessions by name, which is what the successor will be told as {@code
   * LISTEN_FDNAMES}: an ended session's master is closed, and its number may by now be another
   * session's. Corpses are released here; the successor sweeps their files. Serialized with every
   * operation that removes a session or its files, and closing the host first, so a request already
   * in flight on an open connection either completes before the snapshot or is refused.
   */
  public synchronized Map<String, Integer> handoff() {
    endEveryFiles();
    closeServer();
    var masters = new LinkedHashMap<String, Integer>();
    sessions.forEach(
        (name, session) -> {
          var fd = session.handoff();
          if (session.live()) {
            masters.put(name, fd);
          }
        });
    sessions.clear();
    return masters;
  }

  /**
   * Stops for good: every live session ends with {@code reason} in its stream and on its ending,
   * all of them at once, so the last one is told within the same seconds as the first. This is the
   * loud path a {@code systemctl stop} takes; a restart takes {@link #handoff()}.
   *
   * <p>Every wait draws from one deadline, {@link #STOPPING} (14 s) after the stop begins. Files
   * connections are told within its first second. Sessions' endings then get what is left: a
   * command ignoring its hangup is sent {@code SIGTERM} 1 s into its ending and, still ignoring
   * that, killed with everything under its shim 5 s later; the shim then has up to 5 s to exit
   * before it is killed too, 12 s into the stop; the record may wait up to 5 s on a busy database,
   * and the senders get 1 s, so the slowest ending short of a busy database ends 13 s in. An ending
   * still running at the deadline is said in the log and left.
   */
  public void stop(String reason) {
    var deadline = network.clock().getAsLong() + STOPPING.toNanos();
    endSessions(reason, deadline);
  }

  private synchronized void endSessions(String reason, long deadline) {
    endEveryFiles();
    closeServer();
    var endings =
        sessions.values().stream()
            .map(session -> Thread.ofVirtual().start(() -> session.end(reason)))
            .toList();
    var left = 0;
    for (var ending : endings) {
      try {
        if (!ending.join(Duration.ofNanos(deadline - network.clock().getAsLong()))) {
          left++;
        }
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
    if (left > 0) {
      log("stop-left", "-", "-", left + " session ending(s) still running at the stop's deadline");
    }
    sessions.clear();
  }

  /**
   * Closes the host, then, outside its lock, which the threads it waits for may need, ends the
   * connections still open.
   */
  @Override
  public void close() {
    closeSessions();
    endConnections();
  }

  private synchronized void closeSessions() {
    closeServer();
    sessions.forEach((name, session) -> session.close());
    sessions.clear();
  }

  /**
   * Ends every connection either door took, once its accept loop has stopped taking new ones, and
   * waits for the threads serving them.
   */
  private void endConnections() {
    if (accepting != null) {
      try {
        accepting.join();
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        return;
      }
    }
    connected.close();
    door.ifPresent(PtyTcpDoor::endConnections);
  }

  private void closeServer() {
    closed = true;
    try {
      if (server != null) {
        server.close();
      }
      if (door.isPresent()) {
        door.get().close();
      }
      Files.deleteIfExists(socketPath);
      Files.deleteIfExists(dispatchCredentialOf(socketPath));
    } catch (IOException e) {
      throw new IllegalStateException("pty host close failed", e);
    }
  }
}
