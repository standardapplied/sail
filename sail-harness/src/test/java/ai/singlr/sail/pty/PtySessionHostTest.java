/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.engine.ClosesWhatItOpens;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.SqliteException;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.SocketException;
import java.net.StandardProtocolFamily;
import java.net.StandardSocketOptions;
import java.net.UnixDomainSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileSystemException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.LongSupplier;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

@Timeout(value = 120, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class PtySessionHostTest {

  @TempDir Path dir;

  private PtySessionHost host;

  /** Every host a test started, each closed once it has run, whether or not the test closed it. */
  private final List<PtySessionHost> hosts = new ArrayList<>();

  private final ConcurrentLinkedQueue<String> events = new ConcurrentLinkedQueue<>();

  /** Each minute of typing the host told, as {@code session:person}, in the order told. */
  private final LinkedBlockingQueue<String> typed = new LinkedBlockingQueue<>();

  private volatile CountDownLatch startGate;
  private volatile Runnable whenEnded = () -> {};
  private final CountDownLatch startGated = new CountDownLatch(1);

  private final Set<String> revoked = ConcurrentHashMap.newKeySet();

  private final Map<String, PtyIdentity.Person> reresolved = new ConcurrentHashMap<>();
  private volatile boolean storeDown;
  private PtySessionHost.Network network = PtySessionHost.Network.NONE;

  /** A ticket's credential, by its hash, resolved as the same token would be at a hello. */
  private final PtyIdentity.Holders holders =
      hash -> {
        for (var token : List.of("tok-uday", "tok-mady", "tok-root", "tok-vic")) {
          if (Secrets.hash(token).equals(hash)) {
            return this.resolver.resolve(token);
          }
        }
        throw new IOException("The credential is not valid or has expired.");
      };

  private final AtomicLong now = new AtomicLong(1_000_000_000L);

  private final PtyIdentity.Resolver resolver =
      token -> {
        if (storeDown) {
          throw new IllegalStateException("the control plane is unavailable");
        }
        if (revoked.contains(token)) {
          throw new IOException("Session token is not valid or has expired.");
        }
        if (reresolved.containsKey(token)) {
          return reresolved.get(token);
        }
        return switch (token) {
          case "", "tok-uday" ->
              new PtyIdentity.Person(new Actor("uday", Role.MEMBER, Actor.Lane.API));
          case "tok-mady" -> new PtyIdentity.Person(new Actor("mady", Role.MEMBER, Actor.Lane.API));
          case "tok-root" -> new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API));
          case "tok-vic" -> new PtyIdentity.Person(new Actor("vic", Role.VIEWER, Actor.Lane.API));
          default -> throw new IOException("Session token is not valid or has expired.");
        };
      };

  private final Set<String> unheld = ConcurrentHashMap.newKeySet();

  private final Set<String> boxless = ConcurrentHashMap.newKeySet();

  /** Projects whose read fails now, as a store that is down fails it. */
  private final Set<String> unreadable = ConcurrentHashMap.newKeySet();

  /** Each instance an open asked about, in order, and the projects whose instance is not theirs. */
  private final List<String> instancesAsked = new CopyOnWriteArrayList<>();

  private final Set<String> notTheirInstance = ConcurrentHashMap.newKeySet();

  /**
   * Whether the workspace door admits an admin to mady's workspace, as it did before a workspace's
   * terminals were its owner's alone: how a session an admin opened then is made here.
   */
  private volatile boolean adminsUseWorkspaces;

  /** Workspaces whose entry succeeds, so a session runs there (as the handoff's shim runs it). */
  private final Set<String> enterable = ConcurrentHashMap.newKeySet();

  private final PtyAdmission admission =
      new PtyAdmission() {
        @Override
        public void box(PtyIdentity.Person who) throws IOException {
          if (boxless.contains(who.fde())) {
            throw new IOException(
                "This box is uday's, so " + who.fde() + " opens no terminal on it.");
          }
        }

        @Override
        public void project(String project, PtyIdentity.Person who) throws IOException {
          if (project.equals("outage") || unreadable.contains(project)) {
            throw new SqliteException("database is locked", 5);
          }
          if (unheld.contains(project + ":" + who.fde())) {
            throw new IOException("Project '" + project + "' is not in the catalog.");
          }
        }

        @Override
        public void instance(String project) throws IOException {
          instancesAsked.add(project);
          if (notTheirInstance.contains(project)) {
            throw Remedied.io(
                "Project " + project + " cannot take instance " + project + ".", Remedy.NONE);
          }
        }

        @Override
        public void workspace(String project, String workspace, PtyIdentity.Person who)
            throws IOException {
          if (workspace.equals("gone")) {
            throw new PtyAdmission.Absent(
                "Project '" + project + "' has no workspace 'gone'.", Remedy.NONE);
          }
          if (workspace.equals("broken")) {
            throw new IOException("incus list failed: run sail host doctor");
          }
          if (!(adminsUseWorkspaces && who.actor().isAdmin()) && !who.fde().equals("mady")) {
            throw Remedied.io(
                "Workspace '" + workspace + "' belongs to 'mady', not you.", Remedy.NONE);
          }
        }

        @Override
        public void enter(String project, String workspace, PtyIdentity.Person who)
            throws IOException {
          workspace(project, workspace, who);
          if (enterable.contains(workspace)) {
            return;
          }
          throw Remedied.io(
              "entered " + project + "-" + workspace + " for " + who.fde(), Remedy.NONE);
        }

        @Override
        public void room(String room, String project, PtyIdentity.Person who) throws IOException {
          if (!room.equals("design-talk")) {
            throw new IOException("Room '" + room + "' was not found.");
          }
          if (!((PtyIdentity.Person) who).actor().isAdmin() && !who.fde().equals("uday")) {
            throw new IOException("Room 'design-talk' is assigned to 'uday', not you.");
          }
        }
      };

  private PtySessionHost startHost() throws IOException {
    return startHost(PtySessionHost.Limits.DEFAULTS);
  }

  private PtySessionHost startHost(PtySessionHost.Limits limits) throws IOException {
    return startHost(limits, PtySessionHost.Handoff.NONE);
  }

  private PtySessionHost startHost(PtySessionHost.Limits limits, PtySessionHost.Handoff handoff)
      throws IOException {
    host =
        new PtySessionHost(
            dir.resolve("host.sock"),
            dir.resolve("sessions"),
            64 * 1024,
            resolver,
            admission,
            new PtyEvents() {
              @Override
              public void sessionStarted(PtySession.Origin origin) {
                events.add("started:" + origin.name() + ":" + origin.ownerFde());
                var gate = startGate;
                if (gate != null) {
                  startGated.countDown();
                  try {
                    gate.await();
                  } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                  }
                }
              }

              @Override
              public void sessionAttached(PtySession.Origin origin, String fde) {
                events.add("attached:" + origin.name() + ":" + fde);
              }

              @Override
              public void sessionEnded(PtySession.Origin origin, String reason) {
                events.add("ended:" + origin.name());
                whenEnded.run();
              }

              @Override
              public void typed(PtySession.Origin origin, String person) {
                typed.add(origin.name() + ":" + person);
              }
            },
            "0.0.0-test",
            limits,
            handoff,
            network,
            FileScripts.ofContainers());
    hosts.add(host);
    host.start();
    return host;
  }

  @AfterEach
  void closeHosts() {
    hosts.forEach(PtySessionHost::close);
  }

  /**
   * Closing the host ends a connection it still serves, whose thread is blocked reading the
   * client's hello: the host's end of the socket closes with the host, never after it.
   */
  @Test
  void closingTheHostEndsAConnectionItStillServes() throws Exception {
    var before = ClosesWhatItOpens.baseline();
    try (var client = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      try (var started = startHost()) {
        client.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
        PtyWire.handshake(client, client);
      }

      assertEquals(
          -1,
          assertTimeoutPreemptively(Duration.ofSeconds(5), () -> endOf(client)),
          "the host ended the connection");
    }
    ClosesWhatItOpens.assertClosed("a host and the connection it served", before);
  }

  /**
   * What reading {@code client} says once its host is closed: -1 for an end. Each side of the
   * handshake writes its magic before it reads the other's, so the client's handshake can finish
   * before the host's thread has read the client's magic; a unix socket closed with bytes unread
   * resets its peer instead of ending it, and that reset, and no other failure, is the host's end
   * closed too.
   */
  private static int endOf(SocketChannel client) throws IOException {
    try {
      return client.read(ByteBuffer.allocate(1));
    } catch (SocketException failed) {
      if (!"Connection reset".equals(failed.getMessage())) {
        throw failed;
      }
      return -1;
    }
  }

  /**
   * Closing the host ends a TCP connection it still serves, as it does a unix one: the door's end
   * of the socket closes with the host, never after it.
   */
  @Test
  void closingTheHostEndsATcpConnectionItStillServes() throws Exception {
    var before = ClosesWhatItOpens.baseline();
    try (var started = startTcpHost();
        var asker = connect("");
        var tcp = admitted(started, asker)) {
      started.close();

      assertEquals(
          -1,
          assertTimeoutPreemptively(Duration.ofSeconds(5), () -> tcp.read(ByteBuffer.allocate(1))),
          "the host ended the connection");
    }
    ClosesWhatItOpens.assertClosed("a host and the TCP connection it served", before);
  }

  /**
   * A stop waits for no session's ending past its deadline: one whose record never lands, its
   * database never answering, is said in the log and left. Each read of this host's clock comes a
   * whole budget after the one before it once the stop begins.
   */
  @Test
  void aStopLeavesASessionEndingThatNeverReturnsOnceItsDeadlinePasses() throws Exception {
    var never = new CountDownLatch(1);
    whenEnded = () -> awaitQuietly(never);
    var late = new AtomicLong();
    network = clocked(() -> now.addAndGet(late.get()));
    try (var log = new LogCapture()) {
      startHost();
      try (var channel = connect()) {
        create(channel, "mine", "");
      }
      late.set(PtySessionHost.STOPPING.toNanos());

      assertTimeoutPreemptively(
          Duration.ofSeconds(5), () -> host.stop("stopping"), "it ends in time");
      assertTrue(log.awaitLine("stop-left").contains("1 session ending(s) still running"));
    } finally {
      never.countDown();
    }
    awaitClosed(SessionFiles.in(dir.resolve("sessions"), "mine").ring());
  }

  /**
   * Waits until no descriptor of this process is open on {@code file}, as once an ending a stop
   * left has run to its end: the last thing an ending does is close its ring. Linux only, where
   * {@code /proc/self/fd} names what each descriptor is open on, as the descriptor check is.
   */
  private static void awaitClosed(Path file) throws IOException {
    var fds = Path.of("/proc/self/fd");
    if (!Files.isDirectory(fds)) {
      return;
    }
    var deadline = System.nanoTime() + Duration.ofMinutes(1).toNanos();
    while (openOn(fds, file)) {
      assertTrue(System.nanoTime() < deadline, file + " is still open a minute on");
      Thread.yield();
    }
  }

  private static boolean openOn(Path fds, Path file) throws IOException {
    try (var open = Files.list(fds)) {
      for (var fd : open.toList()) {
        try {
          if (Files.readSymbolicLink(fd).toString().startsWith(file.toString())) {
            return true;
          }
        } catch (FileSystemException closedMeanwhile) {
          var unused = closedMeanwhile;
        }
      }
    }
    return false;
  }

  /**
   * A stop leaves the worst ending main lived through its whole time: files told in a second, then
   * a command ignoring its hangup and {@code SIGTERM} (1 + 5 s) and a shim not exiting in the 5 s
   * it is then given, killed 12 s into the stop. The stop's clock says those 12 s have passed once
   * the ending reaches its record, which lands only once the stop is waiting for it: the stop
   * returns with the shim gone and the record written.
   */
  @Test
  void aStopWaitsForTheRecordOfAnEndingWhoseShimWasKilledLast() throws Exception {
    var stopper = new AtomicReference<Thread>();
    var atRecord = new CountDownLatch(1);
    var recorded = new AtomicBoolean();
    whenEnded =
        () -> {
          atRecord.countDown();
          awaitWaiting(stopper);
          recorded.set(true);
        };
    var reads = new AtomicInteger();
    network =
        clocked(
            () -> {
              if (Thread.currentThread() == stopper.get() && reads.incrementAndGet() == 2) {
                awaitQuietly(atRecord);
                return now.addAndGet(Duration.ofSeconds(12).toNanos());
              }
              return now.get();
            });
    startHost();
    try (var channel = connect()) {
      create(channel, "stubborn", "");
    }
    var shim =
        ProcessHandle.current().children().filter(this::ofThisTest).findFirst().orElseThrow();

    var written =
        assertTimeoutPreemptively(
            Duration.ofSeconds(5),
            () -> {
              stopper.set(Thread.currentThread());
              host.stop("stopping");
              return recorded.get() && !shim.isAlive();
            },
            "it ends in time");

    assertTrue(written, "the shim was gone and the record written before the stop returned");
  }

  /** Whether {@code child} is one of this test's, its command naming this test's directory. */
  private boolean ofThisTest(ProcessHandle child) {
    return child.info().commandLine().orElse("").contains(dir.toString());
  }

  /** Waits until {@code stopper} waits with a timeout, as a stop waiting for an ending does. */
  private static void awaitWaiting(AtomicReference<Thread> stopper) {
    var guard = System.nanoTime() + Duration.ofSeconds(5).toNanos();
    while (System.nanoTime() < guard
        && (stopper.get() == null || stopper.get().getState() != Thread.State.TIMED_WAITING)) {
      Thread.onSpinWait();
    }
  }

  private static PtySessionHost.Network clocked(LongSupplier clock) {
    return new PtySessionHost.Network(
        Optional.empty(), clock, PtyIdentity.Holders.NONE, PtySessionHost.Network.NONE.closed());
  }

  private static void awaitQuietly(CountDownLatch latch) {
    try {
      latch.await();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    }
  }

  private SocketChannel connect() throws IOException {
    return connect("tok-uday");
  }

  private String dispatchCredential() throws IOException {
    return Files.readString(PtySessionHost.dispatchCredentialOf(dir.resolve("host.sock")));
  }

  /** The ended reasons of every session the host lists, as the dispatch authority sees them. */
  private List<String> endedReasons() throws IOException {
    try (var dispatch = connect(dispatchCredential())) {
      PtyWire.write(dispatch, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      return assertInstanceOf(PtyMessage.Sessions.class, PtyWire.read(dispatch)).sessions().stream()
          .filter(info -> !info.live())
          .map(PtyMessage.SessionInfo::endedReason)
          .toList();
    }
  }

  /** A connection welcomed for {@code token}; one turned away is closed, and says why. */
  private SocketChannel connect(String token) throws IOException {
    var channel = SocketChannel.open(StandardProtocolFamily.UNIX);
    try {
      channel.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
      if (hello(channel, token) instanceof PtyMessage.Err err) {
        throw new IOException(err.message());
      }
      return channel;
    } catch (IOException | RuntimeException refused) {
      channel.close();
      throw refused;
    }
  }

  private static PtyMessage hello(SocketChannel channel, String token) throws IOException {
    PtyWire.handshake(channel, channel);
    PtyWire.write(channel, new PtyMessage.Hello(token));
    return PtyWire.read(channel);
  }

  private String welcome() throws IOException {
    var channel = SocketChannel.open(StandardProtocolFamily.UNIX);
    channel.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
    try (channel) {
      var reply = hello(channel, "tok-uday");
      if (!(reply instanceof PtyMessage.Welcome(var hostBootId, _))) {
        throw new AssertionError("Hello was not answered with Welcome: " + reply);
      }
      return hostBootId;
    }
  }

  /**
   * The frames every attach answers with before its replay: the pty's geometry, then the bracket.
   */
  private static void assertAttachPrologue(SocketChannel channel) throws IOException {
    assertInstanceOf(PtyMessage.Resized.class, PtyWire.read(channel));
    assertInstanceOf(PtyMessage.ReplayBegin.class, PtyWire.read(channel));
  }

  private static PtyMessage awaitText(SocketChannel channel, String marker) throws IOException {
    var seen = new StringBuilder();
    while (true) {
      var message = PtyWire.read(channel);
      if (message instanceof PtyMessage.Output(var seq, var bytes)) {
        seen.append(new String(bytes, StandardCharsets.UTF_8));
        if (seen.toString().contains(marker)) {
          return message;
        }
      }
      if (message instanceof PtyMessage.SessionEnded ended) {
        throw new AssertionError("session ended before '" + marker + "': " + seen);
      }
    }
  }

  @Test
  void helloIsAnsweredWithTheHostsBootIdWhichEveryConnectionSharesAndARestartChanges()
      throws Exception {
    String first;
    try (var started = startHost()) {
      first = welcome();
      assertEquals(started.bootId(), first, "the Hello reply carries this host's boot id");
      assertEquals(first, welcome(), "every connection to one host sees the same id");
      assertTrue(!first.isBlank(), "a boot id is never blank");
    }
    try (var restarted = startHost()) {
      var second = welcome();
      assertEquals(restarted.bootId(), second);
      assertNotEquals(first, second, "a restarted host is a new boot: the id changes");
    }
  }

  @Test
  void anAcceptThatFailsIsPassedOverAndTheSocketServesOn() throws Exception {
    var other = UnixDomainSocketAddress.of(dir.resolve("other.sock"));
    try (var started = startHost();
        var real = ServerSocketChannel.open(StandardProtocolFamily.UNIX).bind(other);
        var failing = new PtyTcpDoorTest.FailingAccepts(real, 1);
        var waiting = SocketChannel.open(other)) {
      var loop = Thread.ofVirtual().start(() -> started.acceptLoop(failing));

      var reply =
          assertTimeoutPreemptively(Duration.ofSeconds(10), () -> hello(waiting, "tok-uday"));

      assertInstanceOf(PtyMessage.Welcome.class, reply, "served after a failed accept");
      started.close();
      failing.close();
      loop.join();
    }
  }

  @Test
  void identityComesFirstAndAdmissionIsOwnerOrAdmin() throws Exception {
    try (var ignored = startHost()) {
      var rude = SocketChannel.open(StandardProtocolFamily.UNIX);
      rude.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
      PtyWire.handshake(rude, rude);
      PtyWire.write(rude, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      assertInstanceOf(PtyMessage.Err.class, PtyWire.read(rude), "hello must come first");
      rude.close();

      assertThrows(IOException.class, () -> connect("tok-forged"), "unknown tokens are refused");

      try (var owner = connect("tok-uday")) {
        PtyWire.write(
            owner,
            new PtyMessage.Create("mine", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
        assertTrue(events.contains("started:mine:uday"), events.toString());
      }

      try (var foreign = connect("tok-mady")) {
        PtyWire.write(foreign, new PtyMessage.Attach("mine", false));
        assertInstanceOf(
            PtyMessage.Err.class, PtyWire.read(foreign), "a foreign member cannot observe");
        PtyWire.write(foreign, new PtyMessage.Kill("mine"));
        assertInstanceOf(PtyMessage.Err.class, PtyWire.read(foreign), "nor kill");
      }

      try (var admin = connect("tok-root")) {
        PtyWire.write(admin, new PtyMessage.Attach("mine", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(admin), "an admin observes anywhere");
        PtyWire.write(admin, new PtyMessage.TakeWrite());
        var deadline = System.nanoTime() + 5_000_000_000L;
        while (!events.contains("attached:mine:root") && System.nanoTime() < deadline) {
          Thread.onSpinWait();
        }
        assertTrue(events.contains("attached:mine:root"), events.toString());

        // TakeWrite is not acknowledged: the holder is observable only through a listing, so poll
        // the listing rather than the attach event, which fires before the token moves.
        try (var owner = connect("tok-uday")) {
          PtyWire.write(owner, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          var listed = (PtyMessage.Sessions) PtyWire.read(owner);
          var taken = System.nanoTime() + 5_000_000_000L;
          while (!"root".equals(listed.sessions().getFirst().writerFde())
              && System.nanoTime() < taken) {
            Thread.onSpinWait();
            PtyWire.write(owner, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
            listed = (PtyMessage.Sessions) PtyWire.read(owner);
          }
          assertEquals(
              "root", listed.sessions().getFirst().writerFde(), "the token names its holder");
        }
      }

      try (var owner = connect("tok-uday")) {
        PtyWire.write(owner, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) PtyWire.read(owner);
        var freed = System.nanoTime() + 5_000_000_000L;
        while (!listed.sessions().getFirst().writerFde().isEmpty() && System.nanoTime() < freed) {
          Thread.onSpinWait();
          PtyWire.write(owner, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          listed = (PtyMessage.Sessions) PtyWire.read(owner);
        }
        assertEquals(
            "", listed.sessions().getFirst().writerFde(), "a departed holder releases the token");
        PtyWire.write(owner, new PtyMessage.Kill("mine"));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner), "the owner always may");
      }
    }
  }

  @Test
  void yieldEndsALiveSessionWithTheReasonInTheStreamAndOnTheEnding() throws Exception {
    try (var ignored = startHost()) {
      try (var owner = connect()) {
        PtyWire.write(
            owner,
            new PtyMessage.Create(
                "resume-1", List.of("sh", "-c", "echo up; read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
        PtyWire.write(owner, new PtyMessage.Attach("resume-1", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
        assertAttachPrologue(owner);
        awaitText(owner, "up");

        for (var fde : List.of("tok-mady", "tok-uday", "tok-root")) {
          try (var user = connect(fde)) {
            PtyWire.write(user, new PtyMessage.Yield("resume-1", "yielded to dispatch 2"));
            var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(user));
            assertTrue(
                refused.message().contains("dispatch authority"),
                fde + " — no FDE yields, not the owner, not an admin: " + refused.message());
          }
        }
        try (var dispatch = connect(dispatchCredential())) {
          PtyWire.write(
              dispatch, new PtyMessage.Create("x", List.of("sh"), "/tmp", "", "", 80, 24));
          assertInstanceOf(
              PtyMessage.Err.class,
              PtyWire.read(dispatch),
              "the dispatch authority yields and lists, and does nothing else");
          PtyWire.write(dispatch, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          var listed = assertInstanceOf(PtyMessage.Sessions.class, PtyWire.read(dispatch));
          assertEquals(
              List.of("resume-1"),
              listed.sessions().stream().map(PtyMessage.SessionInfo::name).toList(),
              "it sees every session, whoever opened it: what a live member asks before it"
                  + " starts over a conversation");
          PtyWire.write(dispatch, new PtyMessage.Yield("ghost", "yielded to dispatch 2"));
          assertInstanceOf(
              PtyMessage.Ok.class,
              PtyWire.read(dispatch),
              "nothing live to yield is nothing to do");
          PtyWire.write(
              dispatch,
              new PtyMessage.Yield(
                  "resume-1", "yielded to dispatch 2", "Dispatch 2 took over its conversation."));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(dispatch));
        }

        awaitText(owner, "[sail: session ended \u2014 yielded to dispatch 2]");
        PtyMessage message;
        do {
          message = PtyWire.read(owner);
        } while (!(message instanceof PtyMessage.SessionEnded));
        assertEquals(
            "yielded to dispatch 2",
            ((PtyMessage.SessionEnded) message).reason(),
            "the ending carries the displacing reason, not the child's exit status");
        assertEquals(
            List.of("Dispatch 2 took over its conversation."),
            endedReasons(),
            "a yielded session is kept ended, what happened listed in the past tense, until its"
                + " retention passes");
        assertTrue(events.contains("ended:resume-1"), events.toString());
      }
    }
  }

  private static PtyMessage readControl(SocketChannel channel) throws IOException {
    while (true) {
      var m = PtyWire.read(channel);
      if (m instanceof PtyMessage.Ok
          || m instanceof PtyMessage.Err
          || m instanceof PtyMessage.Sessions
          || m instanceof PtyMessage.SessionEnded) {
        return m;
      }
    }
  }

  private static PtyMessage.Sessions awaitCorpse(SocketChannel channel, String name)
      throws IOException {
    var deadline = System.nanoTime() + 10_000_000_000L;
    while (System.nanoTime() < deadline) {
      PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      var listed = (PtyMessage.Sessions) readControl(channel);
      if (listed.sessions().stream().anyMatch(s -> s.name().equals(name) && !s.live())) {
        return listed;
      }
    }
    throw new AssertionError("session '" + name + "' never became a corpse");
  }

  @Test
  void aRoomBoundSessionExportsItsRoomToTheChildAndListsIt() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "pinned",
                List.of("sh", "-c", "echo room=$SAIL_ROOM_ID; read a"),
                "/tmp",
                "",
                "design-talk",
                80,
                24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));

        PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) PtyWire.read(channel);
        assertEquals("design-talk", listed.sessions().getFirst().room());
        assertEquals(
            List.of("sh", "-c", "echo room=$SAIL_ROOM_ID; read a"),
            listed.sessions().getFirst().command(),
            "the listing surfaces the command as requested");

        PtyWire.write(channel, new PtyMessage.Attach("pinned", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        assertAttachPrologue(channel);
        awaitText(channel, "room=design-talk");
      }
    }
  }

  private void attachAsWriter(SocketChannel channel, String session) throws IOException {
    PtyWire.write(channel, new PtyMessage.Attach(session, true));
    assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
    assertAttachPrologue(channel);
  }

  /**
   * The app's Create for a runner tab names no folder: on this box itself the session opens at the
   * host's home, and a folder that is not one here is refused naming the folder and nothing else.
   */
  @Test
  void aSessionNamingNoFolderOpensAtHomeAndOneNamingNoneHereIsRefusedInWords() throws Exception {
    try (var ignored = startHost();
        var channel = connect()) {
      PtyWire.write(
          channel,
          new PtyMessage.Create("home", List.of("sh", "-c", "pwd; read a"), "", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
      PtyWire.write(channel, new PtyMessage.Attach("home", true));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
      var shown = new StringBuilder();
      while (!shown.toString().contains(System.getProperty("user.home"))) {
        if (PtyWire.read(channel) instanceof PtyMessage.Output output) {
          shown.append(new String(output.bytes(), StandardCharsets.UTF_8));
        }
      }

      var missing = dir.resolve("no-such-dir").toString();
      PtyWire.write(
          channel, new PtyMessage.Create("nowhere", List.of("sh"), missing, "", "", 80, 24));
      var refused = assertInstanceOf(PtyMessage.Err.class, readReply(channel));
      assertEquals(
          "Refusing folder for session 'nowhere': There is no folder '"
              + missing
              + "' on this box to open the terminal in.",
          refused.reason());
      assertFalse(refused.message().contains("Exception"), refused.message());
    }
  }

  /**
   * A session in a container or a workspace is started from {@code /} on this box, its shell where
   * its instance starts it, whatever folder its Create names, none included.
   */
  @Test
  void aContainerOrWorkspaceSessionStartsFromTheRootWhateverFolderItsCreateNames()
      throws Exception {
    try (var host = startHost()) {
      var who = new PtyIdentity.Person(new Actor("uday", Role.MEMBER, Actor.Lane.API));
      for (var named : List.of("", "/no/such/folder", "/tmp")) {
        assertEquals(
            Path.of("/"), host.folderOf("harbor", Path.of(named), who).path(), "named: " + named);
      }
      assertEquals(
          Path.of(System.getProperty("user.home")), host.folderOf("", Path.of(""), who).path());
    }
  }

  private static PtyMessage readReply(SocketChannel channel) throws IOException {
    while (true) {
      var message = PtyWire.read(channel);
      if (!(message instanceof PtyMessage.Output)
          && !(message instanceof PtyMessage.ReplayBegin)
          && !(message instanceof PtyMessage.ReplayEnd)
          && !(message instanceof PtyMessage.Resized)
          && !(message instanceof PtyMessage.WriterChanged)) {
        return message;
      }
    }
  }

  private void create(SocketChannel channel, String session, String room) throws IOException {
    PtyWire.write(
        channel,
        new PtyMessage.Create(
            session, List.of("sh", "-c", "while read a; do :; done"), "/tmp", "", room, 80, 24));
    assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
  }

  private static void type(SocketChannel channel, long seq) throws IOException {
    PtyWire.write(channel, new PtyMessage.Input(seq, "x\n".getBytes(StandardCharsets.UTF_8)));
  }

  /**
   * Scenario 10 at its source (M5, M7): the writer of a room-bound session is told typing once in
   * each minute, by name alone; a session bound to no room and the container's credential are never
   * told, nor is anything typed.
   */
  @Test
  void aWritersInputInARoomBoundSessionIsToldOnceAMinuteForAPersonAlone() throws Exception {
    var clock = DateTimeUtils.clock;
    try {
      DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-11-13T09:00:10Z"), ZoneOffset.UTC);
      try (var ignored = startHost()) {
        try (var free = connect();
            var person = connect()) {
          create(free, "free", "");
          attachAsWriter(free, "free");
          type(free, 1);
          create(person, "pinned", "design-talk");
          attachAsWriter(person, "pinned");
          type(person, 1);
          type(person, 2);
          type(person, 3);
          assertEquals("pinned:uday", typed.poll(10, TimeUnit.SECONDS));

          DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-11-13T09:01:00Z"), ZoneOffset.UTC);
          type(person, 4);
          assertEquals("pinned:uday", typed.poll(10, TimeUnit.SECONDS));
          type(person, 5);
          PtyWire.write(person, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          awaitSessions(person);
        }
      }
      assertEquals(List.of(), List.copyOf(typed), "once a minute, and never for anyone else");
    } finally {
      DateTimeUtils.clock = clock;
    }
  }

  private static void awaitSessions(SocketChannel channel) throws IOException {
    while (!(PtyWire.read(channel) instanceof PtyMessage.Sessions)) {}
  }

  @Test
  void anUnboundSessionExportsNoRoomAndListsTheDefaultShell() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "free",
                List.of("sh", "-c", "echo room=[$SAIL_ROOM_ID]; read a"),
                "/tmp",
                "",
                "",
                80,
                24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        PtyWire.write(channel, new PtyMessage.Attach("free", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        assertAttachPrologue(channel);
        awaitText(channel, "room=[]");
      }
      try (var channel = connect()) {
        PtyWire.write(channel, new PtyMessage.Create("shell", List.of(), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) PtyWire.read(channel);
        var shell =
            listed.sessions().stream().filter(info -> info.name().equals("shell")).findFirst();
        assertEquals(List.of("bash", "-l"), shell.orElseThrow().command());
        assertEquals("", shell.orElseThrow().room());
      }
    }
  }

  @Test
  void listingsPageInNameOrderSoNoCountOfSessionsOutgrowsAFrame() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        for (var name : List.of("charlie", "alpha", "bravo")) {
          PtyWire.write(
              channel,
              new PtyMessage.Create(name, List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        }

        PtyWire.write(channel, new PtyMessage.ListSessions("", 2));
        var first = (PtyMessage.Sessions) PtyWire.read(channel);
        assertEquals(List.of("alpha", "bravo"), names(first));
        assertEquals("bravo", first.next(), "a full page hands back the cursor to continue from");

        PtyWire.write(channel, new PtyMessage.ListSessions(first.next(), 2));
        var second = (PtyMessage.Sessions) PtyWire.read(channel);
        assertEquals(List.of("charlie"), names(second));
        assertEquals("", second.next(), "the last page carries no cursor");

        PtyWire.write(channel, new PtyMessage.ListSessions("", 0));
        assertEquals(
            1,
            ((PtyMessage.Sessions) PtyWire.read(channel)).sessions().size(),
            "a limit below one is clamped up, never an empty page that loops forever");
        PtyWire.write(channel, new PtyMessage.ListSessions("", Integer.MAX_VALUE));
        var clamped = (PtyMessage.Sessions) PtyWire.read(channel);
        assertEquals(List.of("alpha", "bravo", "charlie"), names(clamped));
        assertEquals("", clamped.next());
      }
    }
  }

  @Test
  void anOversizedCommandIsRefusedBeforeAnythingIsSpawned() throws Exception {
    try (var host = startHost()) {
      try (var channel = connect()) {
        var padding = "x".repeat(PtyMessage.MAX_COMMAND_BYTES);
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "huge", List.of("sh", "-c", "read a", padding), "/tmp", "", "", 80, 24));
        var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
        assertTrue(refused.message().contains("cap is"), refused.message());
        PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertTrue(
            ((PtyMessage.Sessions) PtyWire.read(channel)).sessions().isEmpty(),
            "nothing was spawned");
        assertTrue(events.isEmpty(), "and no session fact was recorded");
      }
    }
  }

  private static List<String> names(PtyMessage.Sessions page) {
    return page.sessions().stream().map(PtyMessage.SessionInfo::name).toList();
  }

  @Test
  void aCommandOfManyTinyArgumentsIsCappedByItsWireSizeNotItsCharacters() throws Exception {
    try (var host = startHost()) {
      try (var channel = connect()) {
        var command = new ArrayList<>(List.of("/bin/true"));
        for (var i = 0; i < 20_000; i++) {
          command.add("x");
        }
        assertTrue(
            command.stream().mapToInt(String::length).sum() < PtyMessage.MAX_COMMAND_BYTES,
            "by characters alone this command would pass the cap");
        PtyWire.write(channel, new PtyMessage.Create("confetti", command, "/tmp", "", "", 80, 24));
        var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
        assertTrue(refused.message().contains("cap is"), refused.message());
        assertEquals(0, host.sessionCount(), "a page of such commands would outgrow a frame");
      }
    }
  }

  @Test
  void aRoomTheGateRefusesNeverReachesTheChildOrTheEvents() throws Exception {
    try (var host = startHost()) {
      try (var channel = connect("tok-mady")) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "intruder", List.of("sh", "-c", "read a"), "/tmp", "", "design-talk", 80, 24));
        var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
        assertTrue(refused.message().contains("not you"), refused.message());
      }
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "ghost", List.of("sh", "-c", "read a"), "/tmp", "", "no-such-room", 80, 24));
        var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
        assertTrue(refused.message().contains("not found"), refused.message());
      }
      assertEquals(0, host.sessionCount(), "nothing is spawned for a room the gate refuses");
      assertTrue(events.isEmpty(), "and no fact lands in anybody's room history");
      try (var channel = connect("tok-root")) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "admin", List.of("sh", "-c", "read a"), "/tmp", "", "design-talk", 80, 24));
        assertInstanceOf(
            PtyMessage.Ok.class, PtyWire.read(channel), "the gate decides, not the host");
      }
    }
  }

  @Test
  void aMalformedRoomIdIsRefusedBeforeAnythingIsSpawned() throws Exception {
    try (var host = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create("bad", List.of("sh"), "/tmp", "", "Room; rm -rf /", 80, 24));
        var reply = PtyWire.read(channel);
        assertInstanceOf(PtyMessage.Err.class, reply);
        assertTrue(((PtyMessage.Err) reply).message().contains("room"), reply.toString());
        assertEquals(0, host.sessionCount(), "nothing is spawned for a room id that cannot be");
      }
    }
  }

  /**
   * Round 2 R2-1: when the keyboard's holder's connection ends, its serve loop detaches it, and a
   * client of the same person still attached hears that no one holds the keyboard.
   */
  @Test
  @Timeout(30)
  void whenTheHoldersConnectionEndsTheOthersHearTheKeyboardIsFree() throws Exception {
    try (var ignored = startHost()) {
      try (var watcher = connect("tok-uday")) {
        PtyWire.write(
            watcher,
            new PtyMessage.Create("held", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(watcher));
        try (var holder = connect("tok-uday")) {
          PtyWire.write(holder, new PtyMessage.Attach("held", true, "mac-b", true));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(holder));
          assertEquals(new PtyMessage.WriterChanged("uday", true), writerChange(holder));
          PtyWire.write(watcher, new PtyMessage.Attach("held", true, "mac-a", false));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(watcher));
          assertEquals(
              new PtyMessage.WriterChanged("uday", false),
              writerChange(watcher),
              "the automatic attach watches the person's other client");
        }
        assertEquals(
            new PtyMessage.WriterChanged("", false),
            writerChange(watcher),
            "the holder gone, the watcher hears no one holds the keyboard");
      }
    }
  }

  /** The next writer change on {@code channel}, past the attach's other frames. */
  private static PtyMessage writerChange(SocketChannel channel) throws IOException {
    while (true) {
      var message = PtyWire.read(channel);
      if (message instanceof PtyMessage.WriterChanged) {
        return message;
      }
    }
  }

  @Test
  void attachAnswersWithTheGeometryTheReplayAndTheWriterOnTheWire() throws Exception {
    try (var ignored = startHost()) {
      try (var writer = connect("tok-uday")) {
        PtyWire.write(
            writer,
            new PtyMessage.Create(
                "sized", List.of("sh", "-c", "echo hi; read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(writer));
        PtyWire.write(writer, new PtyMessage.Attach("sized", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(writer));
        assertAttachPrologue(writer);
        awaitText(writer, "hi");
        PtyWire.write(writer, new PtyMessage.Resize(126, 40));
        PtyWire.write(writer, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertInstanceOf(
            PtyMessage.Sessions.class,
            readControl(writer),
            "the host answers a connection in order, so the resize has landed");

        try (var observer = connect("tok-root")) {
          PtyWire.write(observer, new PtyMessage.Attach("sized", true));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(observer));
          var frames = new ArrayList<PtyMessage>();
          PtyMessage frame;
          do {
            frame = PtyWire.read(observer);
            frames.add(frame);
          } while (!(frame instanceof PtyMessage.WriterChanged));
          var kinds = frames.stream().map(m -> m.getClass().getSimpleName()).toList();
          assertEquals(
              new PtyMessage.Resized(126, 40),
              frames.getFirst(),
              "the writer's geometry is the first frame: " + kinds);
          assertEquals("ReplayBegin", kinds.get(1), kinds.toString());
          assertEquals(
              List.of("ReplayEnd", "WriterChanged"),
              kinds.subList(kinds.size() - 2, kinds.size()),
              "the token holder is named right after the replay: " + kinds);
          assertEquals(
              new PtyMessage.WriterChanged("uday", false),
              frames.getLast(),
              "a different FDE asking for write is told who holds it, not given it");
        }
      }
    }
  }

  @Test
  void aRevokedCredentialIsSeveredAtTheNextSweep() throws Exception {
    try (var ignored = startHost()) {
      try (var mady = connect("tok-mady")) {
        PtyWire.write(
            mady,
            new PtyMessage.Create(
                "hers", List.of("sh", "-c", "echo up; read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));
        PtyWire.write(mady, new PtyMessage.Attach("hers", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(mady));
        awaitText(mady, "up");

        revoked.add("tok-mady");
        host.sweep(System.nanoTime());

        assertThrows(
            IOException.class,
            () -> {
              while (true) {
                PtyWire.read(mady);
              }
            },
            "the severed connection reads nothing more");
        try (var admin = connect("tok-root")) {
          var deadline = System.nanoTime() + 10_000_000_000L;
          while (true) {
            PtyWire.write(admin, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
            var listed = (PtyMessage.Sessions) readControl(admin);
            var hers = listed.sessions().stream().filter(s -> s.name().equals("hers")).findFirst();
            if (hers.isPresent() && hers.get().attached() == 0) {
              break;
            }
            if (System.nanoTime() > deadline) {
              throw new AssertionError("the attachment was never dropped: " + listed);
            }
          }
        }
        assertThrows(
            IOException.class, () -> connect("tok-mady"), "and the credential no longer admits");
      }
    }
  }

  @Test
  void aDemotionOrAScopeChangeSeversAtTheNextSweepAndAnOutageSeversNothing() throws Exception {
    try (var ignored = startHost()) {
      try (var mady = connect("tok-mady");
          var uday = connect("tok-uday");
          var root = connect("tok-root")) {
        PtyWire.write(
            uday,
            new PtyMessage.Create(
                "udays", List.of("sh", "-c", "echo up; read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(uday));
        PtyWire.write(root, new PtyMessage.Attach("udays", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(root));
        awaitText(root, "up");

        storeDown = true;
        host.sweep(System.nanoTime());
        storeDown = false;
        PtyWire.write(root, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertInstanceOf(
            PtyMessage.Sessions.class, readControl(root), "a store outage severs nothing");

        reresolved.put(
            "tok-root", new PtyIdentity.Person(new Actor("root", Role.MEMBER, Actor.Lane.API)));
        reresolved.put(
            "tok-mady",
            new PtyIdentity.Person(
                new Actor("mady", Role.MEMBER, Actor.Lane.API)
                    .withScope(ProjectScope.of(List.of("acme")))));
        host.sweep(System.nanoTime());

        for (var severed : List.of(root, mady)) {
          assertTimeoutPreemptively(
              java.time.Duration.ofSeconds(10),
              () ->
                  assertThrows(
                      IOException.class,
                      () -> {
                        while (true) {
                          PtyWire.read(severed);
                        }
                      },
                      "a demoted or rescoped connection reads nothing more"));
        }
        PtyWire.write(uday, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertInstanceOf(
            PtyMessage.Sessions.class, readControl(uday), "an unchanged principal stays");
        try (var demoted = connect("tok-root")) {
          PtyWire.write(demoted, new PtyMessage.Attach("udays", false));
          assertEquals(
              "Session 'udays' is not yours to attach.",
              assertInstanceOf(PtyMessage.Err.class, readControl(demoted)).message(),
              "a reconnect is admitted as the principal the credential now stands for");
        }
      }
    }
  }

  @Test
  void aTerminalOpensAndAttachesOnlyInAProjectItsPersonHolds() throws Exception {
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "echo up; read a", "--"));
    try (var ignored = startHost(PtySessionHost.Limits.DEFAULTS, shim)) {
      unheld.add("beta:mady");
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.Create("hers", List.of(), "/tmp", "beta", "", 80, 24));
        assertEquals(
            "Project 'beta' is not in the catalog.",
            assertInstanceOf(PtyMessage.Err.class, readControl(mady)).message());
        assertEquals(0, host.sessionCount(), "nothing is spawned for a project not held");

        PtyWire.write(mady, new PtyMessage.Create("acmes", List.of(), "/tmp", "acme", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));
      }
      unheld.add("acme:mady");
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.Attach("acmes", true));
        assertEquals(
            "Project 'acme' is not in the catalog.",
            assertInstanceOf(PtyMessage.Err.class, readControl(mady)).message(),
            "a session in a project its person no longer holds is not reattached");
      }
      try (var root = connect("tok-root")) {
        PtyWire.write(root, new PtyMessage.Attach("acmes", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(root));
        awaitText(root, "up");
      }
    }
  }

  @Test
  void anOpenAsksAboutItsInstanceOnceAndAnAttachOrATicketNever() throws Exception {
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "echo up; read a", "--"));
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    try (var ignored = startHost(PtySessionHost.Limits.DEFAULTS, shim)) {
      notTheirInstance.add("acme-fix");
      unheld.add("beta:mady");
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.Create("hers", List.of(), "/tmp", "acme", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));
        PtyWire.write(
            mady, new PtyMessage.Create("fix", List.of(), "/tmp", "acme-fix", "", 80, 24));
        assertEquals(
            "Project acme-fix cannot take instance acme-fix.",
            assertInstanceOf(PtyMessage.Err.class, readControl(mady)).message());
        PtyWire.write(mady, new PtyMessage.Create("nope", List.of(), "/tmp", "beta", "", 80, 24));
        assertInstanceOf(PtyMessage.Err.class, readControl(mady));
        PtyWire.write(mady, new PtyMessage.Create("plain", List.of(), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));
      }
      assertEquals(List.of("acme", "acme-fix"), instancesAsked, "one ask per open in a project");
      assertEquals(2, host.sessionCount(), "nothing is spawned for a refused instance");

      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.Attach("hers", true));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));
      }
      assertInstanceOf(
          PtyMessage.Ticket.class, askTicket("tok-mady", PtyMessage.TicketAction.OPEN, "acme"));
      assertInstanceOf(
          PtyMessage.Ticket.class, askTicket("tok-mady", PtyMessage.TicketAction.ATTACH, "hers"));
      assertEquals(List.of("acme", "acme-fix"), instancesAsked, "an attach and a ticket ask none");
    }
  }

  @Test
  @Timeout(30)
  void aNonWritersInputIsRefusedWithoutKillingTheConnection() throws Exception {
    try (var ignored = startHost()) {
      try (var owner = connect("tok-uday")) {
        PtyWire.write(
            owner,
            new PtyMessage.Create(
                "shared", List.of("sh", "-c", "read a; read b"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(owner));
      }
      try (var observer = connect("tok-uday")) {
        PtyWire.write(observer, new PtyMessage.Attach("shared", false));
        assertInstanceOf(PtyMessage.Ok.class, readControl(observer));

        PtyWire.write(observer, new PtyMessage.Input(1, "nope\n".getBytes(StandardCharsets.UTF_8)));
        assertInstanceOf(
            PtyMessage.Err.class, readControl(observer), "a non-writer's input is refused");

        PtyWire.write(observer, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertInstanceOf(
            PtyMessage.Sessions.class,
            readControl(observer),
            "the connection survives the refusal and still answers");
      }
    }
  }

  @Test
  void listSessionsShowsOnlyYourOwnUnlessAdmin() throws Exception {
    try (var ignored = startHost()) {
      try (var uday = connect("tok-uday")) {
        PtyWire.write(
            uday,
            new PtyMessage.Create("udays", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(uday));
      }
      try (var mady = connect("tok-mady")) {
        PtyWire.write(
            mady,
            new PtyMessage.Create("madys", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));

        PtyWire.write(mady, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) readControl(mady);
        assertEquals(
            List.of("madys"),
            listed.sessions().stream().map(PtyMessage.SessionInfo::name).toList(),
            "a member sees only their own sessions, never another owner's");
      }
      try (var admin = connect("tok-root")) {
        PtyWire.write(admin, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) readControl(admin);
        assertEquals(2, listed.sessions().size(), "an admin sees every owner's sessions");
      }
    }
  }

  @Test
  void aViewerOperatesTheirOwnSessionsAndNoOneElses() throws Exception {
    try (var ignored = startHost()) {
      try (var uday = connect("tok-uday")) {
        PtyWire.write(
            uday,
            new PtyMessage.Create("udays", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(uday));
      }
      try (var vic = connect("tok-vic")) {
        PtyWire.write(
            vic,
            new PtyMessage.Create("vics", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(vic));
        PtyWire.write(vic, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertEquals(
            List.of("vics"),
            ((PtyMessage.Sessions) readControl(vic))
                .sessions().stream().map(PtyMessage.SessionInfo::name).toList());
        PtyWire.write(vic, new PtyMessage.Kill("udays"));
        assertInstanceOf(PtyMessage.Err.class, readControl(vic), "not another person's");
        PtyWire.write(vic, new PtyMessage.Kill("vics"));
        assertInstanceOf(PtyMessage.Ok.class, readControl(vic), "a viewer's own box is theirs");
      }
    }
  }

  /**
   * A session that ended before its opener's attach arrived, as a sign-in whose harness is not
   * installed does within milliseconds, is replayed with its end: what it printed, then how it
   * ended, never a refusal that hides both. Only for {@link PtySessionHost#JUST_ENDED} by the
   * host's clock, and only while its ring is kept: one ended longer ago, or one a yield ended and
   * whose ring went with it, is refused as before.
   */
  @Test
  void aSessionThatEndedJustBeforeItsAttachIsReplayedWithItsEnd() throws Exception {
    var skew = new AtomicLong();
    network = clocked(() -> System.nanoTime() + skew.get());
    try (var ignored = startHost()) {
      try (var uday = connect("tok-uday")) {
        PtyWire.write(
            uday,
            new PtyMessage.Create(
                "quick",
                List.of("sh", "-c", "echo Claude Code is not installed; exit 127"),
                "/tmp",
                "",
                "",
                80,
                24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(uday));
        create(uday, "yielded", "");
        awaitCorpse(uday, "quick");
      }
      try (var dispatch = connect(dispatchCredential())) {
        PtyWire.write(dispatch, new PtyMessage.Yield("yielded", "yielded to run 7"));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(dispatch));
      }
      try (var uday = connect("tok-uday")) {
        PtyWire.write(uday, new PtyMessage.Attach("quick", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(uday));
        assertAttachPrologue(uday);
        var printed = new StringBuilder();
        PtyMessage frame;
        while ((frame = PtyWire.read(uday)) instanceof PtyMessage.Output(var seq, var bytes)) {
          printed.append(new String(bytes, StandardCharsets.UTF_8));
        }
        assertTrue(printed.toString().contains("Claude Code is not installed"), printed.toString());
        assertInstanceOf(PtyMessage.ReplayEnd.class, frame);
        assertEquals(new PtyMessage.SessionEnded("exited(127)"), PtyWire.read(uday));
      }
      try (var uday = connect("tok-uday")) {
        PtyWire.write(uday, new PtyMessage.Attach("yielded", true));
        assertEquals(
            new PtyMessage.Err("No live session 'yielded' to attach."),
            PtyWire.read(uday),
            "a yield's ring went with it");
        skew.set(PtySessionHost.JUST_ENDED.toNanos() + 1);
        PtyWire.write(uday, new PtyMessage.Attach("quick", true));
        assertEquals(
            new PtyMessage.Err("No live session 'quick' to attach."),
            PtyWire.read(uday),
            "an end longer ago is refused");
      }
    }
  }

  /**
   * An ended entry is a record of how a session ended, not a session: anyone may open one of its
   * name, which replaces the record, as the owner's own reuse does.
   */
  @Test
  void anyoneMayOpenASessionOverAnothersEndedEntry() throws Exception {
    try (var ignored = startHost()) {
      try (var uday = connect("tok-uday")) {
        PtyWire.write(
            uday,
            new PtyMessage.Create("keep", List.of("sh", "-c", "exit 0"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(uday));
        awaitCorpse(uday, "keep");
      }
      try (var mady = connect("tok-mady")) {
        PtyWire.write(
            mady,
            new PtyMessage.Create("keep", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(
            PtyMessage.Ok.class, readControl(mady), "an ended entry holds its name for no one");
      }
      try (var uday = connect("tok-uday")) {
        PtyWire.write(uday, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) readControl(uday);
        assertEquals(List.of(), listed.sessions(), "the record is replaced by mady's live session");
      }
    }
  }

  @Test
  void createAttachConverseDetachReattachRepays() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "s1",
                List.of("sh", "-c", "echo hi; read a; echo bye:$a; read b"),
                "/tmp",
                "",
                "",
                80,
                24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));

        PtyWire.write(channel, new PtyMessage.Attach("s1", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        assertAttachPrologue(channel);
        awaitText(channel, "hi");

        PtyWire.write(channel, new PtyMessage.Input(1, "world\n".getBytes(StandardCharsets.UTF_8)));
        awaitText(channel, "bye:world");
      }

      try (var again = connect()) {
        PtyWire.write(again, new PtyMessage.Attach("s1", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(again));
        assertAttachPrologue(again);
        awaitText(again, "bye:world");
      }
    }
  }

  @Test
  void duplicateLiveCreateRefusedAndKillMakesRoomWithFreshHistory() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "dup", List.of("sh", "-c", "echo old-life; read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        PtyWire.write(channel, new PtyMessage.Create("dup", List.of("sh"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));

        PtyWire.write(channel, new PtyMessage.Kill("dup"));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        PtyWire.write(
            channel,
            new PtyMessage.Create(
                "dup", List.of("sh", "-c", "echo new-life; read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));

        PtyWire.write(channel, new PtyMessage.Attach("dup", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        assertAttachPrologue(channel);
        var replayed = new StringBuilder();
        PtyMessage message;
        while (!((message = PtyWire.read(channel)) instanceof PtyMessage.ReplayEnd)) {
          if (message instanceof PtyMessage.Output(var seq, var bytes)) {
            replayed.append(new String(bytes, StandardCharsets.UTF_8));
          }
        }
        assertTrue(
            !replayed.toString().contains("old-life"),
            "a recreated session never replays its predecessor: " + replayed);
      }
    }
  }

  @Test
  void listShowsLivenessAndAttachment() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create("a", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) PtyWire.read(channel);
        assertEquals(1, listed.sessions().size());
        assertEquals("a", listed.sessions().getFirst().name());
        assertTrue(listed.sessions().getFirst().live());
        assertEquals(0, listed.sessions().getFirst().attached());
      }
    }
  }

  @Test
  void sweepReapsTheUnwantedAndOnlyTheUnwanted() throws Exception {
    try (var ignored = startHost()) {
      try (var channel = connect()) {
        PtyWire.write(
            channel,
            new PtyMessage.Create("lonely", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        PtyWire.write(
            channel,
            new PtyMessage.Create("corpse", List.of("sh", "-c", "exit 0"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));

        var deadline = System.nanoTime() + 10_000_000_000L;
        PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) PtyWire.read(channel);
        while (listed.sessions().stream().anyMatch(s -> s.name().equals("corpse") && s.live())) {
          if (System.nanoTime() > deadline) {
            throw new AssertionError("corpse never exited");
          }
          PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          listed = (PtyMessage.Sessions) PtyWire.read(channel);
        }

        host.sweep(System.nanoTime());
        assertEquals(2, host.sessionCount(), "young sessions survive a sweep");

        var later = System.nanoTime() + PtySessionHost.CORPSE_RETENTION.toNanos() * 2;
        host.sweep(later);
        assertEquals(0, host.sessionCount(), "grace elapsed: both reaped");
      }
    }
  }

  @Test
  void aRecreatedNameIsANewIncarnationTheListingTellsApartByItsInstanceId() throws Exception {
    try (var ignored = startHost();
        var owner = connect()) {
      PtyWire.write(
          owner,
          new PtyMessage.Create("again", List.of("sh", "-c", "exit 0"), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
      var first = listed(owner, "again");
      assertFalse(first.instanceId().isBlank(), "an incarnation is minted an id at create");

      var deadline = System.nanoTime() + 5_000_000_000L;
      while (!events.contains("ended:again") && System.nanoTime() < deadline) {
        Thread.onSpinWait();
      }
      var corpse = listed(owner, "again");
      assertFalse(corpse.live(), "the child exited: " + events);
      assertEquals(first.instanceId(), corpse.instanceId(), "a corpse keeps the id it lived under");

      PtyWire.write(
          owner,
          new PtyMessage.Create("again", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner), "a corpse's name may be reused");
      var second = listed(owner, "again");
      assertTrue(second.live());
      assertNotEquals(
          first.instanceId(),
          second.instanceId(),
          "the reused name is a new incarnation — a client that only saw the corpse of one"
              + " and the corpse of the other can still tell them apart");
      PtyWire.write(owner, new PtyMessage.Kill("again"));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
    }
  }

  @Test
  void aPathIshSessionNameIsRefusedBeforeAnythingIsSpawned() throws Exception {
    try (var ignored = startHost();
        var channel = connect()) {
      PtyWire.write(
          channel, new PtyMessage.Create("../escape", List.of("sh"), "/tmp", "", "", 80, 24));
      var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
      assertTrue(refused.message().contains("Invalid session name"), refused.message());
      assertFalse(
          Files.exists(dir.resolve("sessions").resolve("../escape.ring").normalize()),
          "a traversing name never touched the filesystem");
      assertEquals(0, host.sessionCount());
    }
  }

  @Test
  void anInvalidProjectYieldsErrNotAConnectionDrop() throws Exception {
    try (var ignored = startHost();
        var channel = connect()) {
      PtyWire.write(
          channel, new PtyMessage.Create("s", List.of("sh"), "/tmp", "Bad Project", "", 80, 24));
      assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel), "an Err, never a silent EOF");
      PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      assertInstanceOf(
          PtyMessage.Sessions.class, PtyWire.read(channel), "the connection survives the refusal");
    }
  }

  @Test
  void aStoreThatCannotAnswerTheProjectCheckOpensNothingAndKeepsTheConnection() throws Exception {
    try (var ignored = startHost();
        var channel = connect()) {
      PtyWire.write(
          channel, new PtyMessage.Create("s", List.of("sh"), "/tmp", "outage", "", 80, 24));
      assertEquals(
          PtySessionHost.UNSERVED,
          assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel)).message());
      assertEquals(0, host.sessionCount());
      PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      assertInstanceOf(
          PtyMessage.Sessions.class, PtyWire.read(channel), "the connection survives the outage");
    }
  }

  /**
   * A session whose process cannot start says so in a sentence for a person; what the process
   * launcher said (a program's path, an errno) goes to the log, and no ring is left behind.
   */
  @Test
  void aCreateThatFailsToSpawnLeavesNoRingBehind() throws Exception {
    var shut = Files.createDirectory(dir.resolve("shut"));
    Files.setPosixFilePermissions(shut, PosixFilePermissions.fromString("---------"));
    try (var ignored = startHost(new PtySessionHost.Limits(1, 16, 256, 64));
        var channel = connect()) {
      for (var i = 0; i < 5; i++) {
        PtyWire.write(
            channel,
            new PtyMessage.Create("doomed" + i, List.of("sh"), shut.toString(), "", "", 80, 24));
        var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
        assertEquals("Could not start session 'doomed" + i + "' on this box.", refused.reason());
      }
      try (var rings = Files.list(dir.resolve("sessions"))) {
        assertEquals(
            List.of(),
            rings.map(p -> p.getFileName().toString()).filter(n -> n.endsWith(".ring")).toList(),
            "a failed create owns no session, so it must own no ring either");
      }
      assertEquals(0, host.sessionCount());
    }
  }

  @Test
  void aSessionsRingIsDeletedWhenItIsKilledAndNoOrphanSurvivesAHostRestart() throws Exception {
    var ring = dir.resolve("sessions").resolve("ringed.ring");
    try (var ignored = startHost();
        var channel = connect()) {
      PtyWire.write(
          channel,
          new PtyMessage.Create("ringed", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
      assertTrue(Files.exists(ring), "a live session has a ring on disk");

      PtyWire.write(channel, new PtyMessage.Kill("ringed"));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
      assertFalse(Files.exists(ring), "killing the session deletes its ring");
    }

    var orphan = dir.resolve("sessions").resolve("orphan.ring");
    Files.write(orphan, "stale".getBytes(StandardCharsets.UTF_8));
    try (var ignored = startHost()) {
      assertFalse(Files.exists(orphan), "a restart sweeps every orphan ring — no rehydration");
    }
  }

  @Test
  void aStoppedChildWithAFloodingWriterDoesNotStallOtherConnections() throws Exception {
    try (var ignored = startHost()) {
      try (var flooder = connect()) {
        PtyWire.write(
            flooder,
            new PtyMessage.Create(
                "stuck", List.of("sh", "-c", "sleep 30"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(flooder));
        PtyWire.write(flooder, new PtyMessage.Attach("stuck", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(flooder));

        var drain =
            Thread.ofVirtual()
                .start(
                    () -> {
                      try {
                        while (true) {
                          PtyWire.read(flooder);
                        }
                      } catch (IOException done) {
                        var unused = done;
                      }
                    });
        var big = new byte[16384];
        for (var i = 0; i < 700; i++) {
          PtyWire.write(flooder, new PtyMessage.Input(i, big));
        }

        try (var other = connect("tok-mady")) {
          PtyWire.write(other, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          var reply =
              assertTimeoutPreemptively(
                  java.time.Duration.ofSeconds(10),
                  () -> PtyWire.read(other),
                  "a stuck writer must never pin the accept lane or a second connection");
          assertInstanceOf(PtyMessage.Sessions.class, reply);
        }
        drain.interrupt();
      }
    }
  }

  @Test
  void aYieldedSessionsRingIsDeletedLikeAKilledOnesAndItsEndListed() throws Exception {
    var ring = dir.resolve("sessions").resolve("resume-y.ring");
    try (var ignored = startHost();
        var owner = connect()) {
      PtyWire.write(
          owner,
          new PtyMessage.Create("resume-y", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
      assertTrue(Files.exists(ring), "a live session has a ring on disk");

      try (var dispatch = connect(dispatchCredential())) {
        PtyWire.write(dispatch, new PtyMessage.Yield("resume-y", "yielded to dispatch 2"));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(dispatch));
      }
      assertFalse(Files.exists(ring), "a yield leaves no ring behind, exactly like a kill");
      assertEquals(
          List.of("Yielded to dispatch 2."),
          endedReasons(),
          "a yield that gave no record is said from its reason, as a sentence");
      host.sweep(System.nanoTime() + PtySessionHost.CORPSE_RETENTION.toNanos() + 1);
      assertEquals(0, host.sessionCount(), "the ended session goes once its retention passes");
    }
  }

  @Test
  void recreatingAnotherOwnersCorpseCountsAgainstTheRecreatorsSessionCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(1, 8, 8, 64))) {
      try (var uday = connect("tok-uday")) {
        PtyWire.write(
            uday,
            new PtyMessage.Create("keep", List.of("sh", "-c", "exit 0"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(uday));
        awaitCorpse(uday, "keep");
      }
      try (var admin = connect("tok-root")) {
        PtyWire.write(
            admin,
            new PtyMessage.Create("own", List.of("sh", "-c", "exit 0"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(admin));
        awaitCorpse(admin, "own");
        PtyWire.write(
            admin,
            new PtyMessage.Create("own", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertInstanceOf(
            PtyMessage.Ok.class,
            readControl(admin),
            "recreating your own corpse replaces it and takes no extra slot");
        PtyWire.write(
            admin,
            new PtyMessage.Create("keep", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        var refused = assertInstanceOf(PtyMessage.Err.class, readControl(admin));
        assertTrue(
            refused.message().contains("session cap of 1"),
            "another owner's corpse is a new session for the admin: " + refused.message());
      }
      try (var uday = connect("tok-uday")) {
        PtyWire.write(uday, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listed = (PtyMessage.Sessions) readControl(uday);
        assertEquals(
            "keep",
            listed.sessions().getFirst().name(),
            "the refused recreate left the corpse intact");
      }
    }
  }

  @Test
  void createRefusesBeyondThePerFdeSessionCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(2, 8, 8, 64));
        var channel = connect()) {
      for (var i = 0; i < 2; i++) {
        PtyWire.write(
            channel,
            new PtyMessage.Create("s" + i, List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
      }
      PtyWire.write(
          channel,
          new PtyMessage.Create("s2", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
      var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
      assertTrue(refused.message().contains("session cap of 2"), refused.message());
    }
  }

  @Test
  void attachRefusesBeyondThePerSessionSubscriberCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(8, 2, 8, 64))) {
      try (var owner = connect()) {
        PtyWire.write(
            owner,
            new PtyMessage.Create("shared", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
      }
      var held = new ArrayList<SocketChannel>();
      try {
        for (var i = 0; i < 2; i++) {
          var observer = connect();
          held.add(observer);
          PtyWire.write(observer, new PtyMessage.Attach("shared", false));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(observer));
        }
        try (var third = connect()) {
          PtyWire.write(third, new PtyMessage.Attach("shared", false));
          var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(third));
          assertTrue(refused.message().contains("subscriber cap of 2"), refused.message());
        }
      } finally {
        for (var channel : held) {
          channel.close();
        }
      }
    }
  }

  @Test
  void theHostRefusesConnectionsBeyondItsCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(8, 8, 1, 64));
        var first = connect()) {
      assertThrows(IOException.class, this::connect);
    }
  }

  @Test
  void aSocketOverTheConnectionCapIsClosedBeforeItSpeaks() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(8, 8, 1, 64));
        var first = connect();
        var silent = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      silent.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
      var read =
          assertTimeoutPreemptively(
              java.time.Duration.ofSeconds(10),
              () -> silent.read(java.nio.ByteBuffer.allocate(PtyWire.MAGIC.length)),
              "an over-cap socket must not be held waiting for its handshake");
      assertEquals(-1, read, "the host closes an excess socket without reading or greeting it");
    }
  }

  @Test
  void concurrentCreatesCannotExceedThePerFdeSessionCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(1, 8, 8, 64));
        var first = connect();
        var second = connect()) {
      startGate = new CountDownLatch(1);
      try {
        PtyWire.write(
            first,
            new PtyMessage.Create("s0", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertTrue(startGated.await(10, TimeUnit.SECONDS), "the first create is mid-admission");
        PtyWire.write(second, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        PtyWire.write(
            second,
            new PtyMessage.Create("s1", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Sessions.class, PtyWire.read(second));
        try (var fence = connect()) {
          PtyWire.write(fence, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          assertInstanceOf(
              PtyMessage.Sessions.class,
              PtyWire.read(fence),
              "the second create has had a whole round trip to reach admission before the gate opens");
        }
      } finally {
        startGate.countDown();
      }

      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(first));
      var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(second));
      assertTrue(refused.message().contains("session cap of 1"), refused.message());
      assertEquals(1, host.sessionCount(), "a create racing an admitted one spawns nothing");
    }
  }

  @Test
  void concurrentAttachesCannotExceedTheSubscriberCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(8, 1, 16, 64))) {
      try (var owner = connect()) {
        PtyWire.write(
            owner,
            new PtyMessage.Create("shared", List.of("sh", "-c", "read x"), "/tmp", "", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(owner));
      }
      var contenders = new ArrayList<SocketChannel>();
      try {
        for (var i = 0; i < 8; i++) {
          contenders.add(connect());
        }
        var go = new CountDownLatch(1);
        var replies = new ConcurrentLinkedQueue<PtyMessage>();
        var threads =
            contenders.stream()
                .map(
                    channel ->
                        Thread.ofVirtual()
                            .start(
                                () -> {
                                  try {
                                    go.await();
                                    PtyWire.write(channel, new PtyMessage.Attach("shared", false));
                                    replies.add(PtyWire.read(channel));
                                  } catch (IOException | InterruptedException e) {
                                    throw new AssertionError(e);
                                  }
                                }))
                .toList();
        go.countDown();
        for (var thread : threads) {
          thread.join();
        }
        assertEquals(
            1,
            replies.stream().filter(PtyMessage.Ok.class::isInstance).count(),
            "exactly one contender takes the last slot: " + replies);
        assertEquals(
            7, replies.stream().filter(PtyMessage.Err.class::isInstance).count(), "" + replies);
        try (var lister = connect()) {
          assertEquals(1, listed(lister, "shared").attached());
        }
      } finally {
        for (var channel : contenders) {
          channel.close();
        }
      }
    }
  }

  @Test
  void aMalformedFrameIsAnsweredWithErrBeforeTheConnectionCloses() throws Exception {
    try (var ignored = startHost();
        var channel = connect()) {
      var truncatedInput = java.nio.ByteBuffer.allocate(5).putInt(1).put((byte) 3).flip();
      while (truncatedInput.hasRemaining()) {
        channel.write(truncatedInput);
      }
      var refused = assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel));
      assertTrue(refused.message().contains("could not serve"), refused.message());
      assertThrows(IOException.class, () -> PtyWire.read(channel), "then the host hangs up");
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aHostListeningOnNoTcpAddressIssuesNoTicket() throws Exception {
    try (var ignored = startHost()) {
      assertEquals(
          "unavailable This host listens for no terminal over the network. Name an address with"
              + " 'sail host config set terminal-listen <address>:<port>' and restart the"
              + " sail-pty-host service.",
          said(askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "acme")));
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aTicketIsDecidedAsTheOpenOrAttachItNamesForTheCredentialItCarries() throws Exception {
    unheld.add("acme:uday");
    boxless.add("mady");
    try (var ignored = startTcpHost()) {
      assertEquals(
          List.of(
              "not_found Project 'acme' is not in the catalog.",
              "invalid Invalid project name: 'Acme'. Must match [a-z0-9][a-z0-9-]*, max 63"
                  + " characters.",
              "not_found There is no session 'ghost' on this box that you may attach.",
              "forbidden A ticket is issued for the credential that asks for it, and this request"
                  + " carries none: the box's own person exists only on the unix socket.",
              "forbidden The credential is not valid or has expired.",
              "forbidden This box is uday's, so mady opens no terminal on it."),
          List.of(
              said(askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "acme")),
              said(askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "Acme")),
              said(askTicket("tok-uday", PtyMessage.TicketAction.ATTACH, "ghost")),
              said(askTicket("", PtyMessage.TicketAction.OPEN, "beta")),
              said(askTicket("tok-nobody", PtyMessage.TicketAction.OPEN, "beta")),
              said(askTicket("tok-mady", PtyMessage.TicketAction.OPEN, "beta"))));
      assertEquals(
          "unavailable " + PtySessionHost.UNSERVED,
          said(askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "outage")));
      try (var dispatch = connect(dispatchCredential())) {
        PtyWire.write(
            dispatch, new PtyMessage.IssueTicket(PtyMessage.TicketAction.OPEN, "beta", "tok-uday"));
        assertEquals(
            "The dispatch authority may only yield and list sessions.",
            ((PtyMessage.Err) PtyWire.read(dispatch)).message());
      }
      assertInstanceOf(
          PtyMessage.Ticket.class, askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "beta"));
    }
  }

  /**
   * The API's listing for its caller is that caller's attach: the box's own process carries the
   * caller's credential, the host resolves it as a ticket's, and keeps what that person could
   * attach to (their own or an admin's every one, in a project they may read), live or ended. A
   * credential that stands for no one is refused in a ticket's words, and only the box's own
   * process may carry one.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aListingForACredentialIsWhatItsHolderMayAttachTo() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    unheld.add("beta:root");
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "read a", "--"));
    try (var ignored = startHost(PtySessionHost.Limits.DEFAULTS, shim);
        var uday = connect("tok-uday")) {
      for (var place : List.of("acme", "beta")) {
        PtyWire.write(
            uday, new PtyMessage.Create("in-" + place, List.of(), "/tmp", place, "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(uday));
      }
      create(uday, "done", "");
      try (var dispatch = connect(dispatchCredential())) {
        PtyWire.write(dispatch, new PtyMessage.Yield("done", "yielded to run 7"));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(dispatch));
      }

      assertEquals(List.of("done ended", "in-acme live", "in-beta live"), listedFor("tok-uday"));
      assertEquals(List.of(), listedFor("tok-mady"), "a member lists nothing of another's");
      assertEquals(
          List.of("done ended", "in-acme live"),
          listedFor("tok-root"),
          "an admin lists every one in a project it may read, and none outside it");
      assertEquals(
          "forbidden The credential is not valid or has expired.", said(listFor("tok-nobody")));
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT, "tok-uday"));
        assertEquals(
            "forbidden A ticket is asked by this box's own process alone, on a connection that"
                + " presented no token.",
            said(PtyWire.read(mady)),
            "only the box's own process carries a caller's credential");
      }
    }
  }

  /**
   * A listing for a credential whose sessions' project cannot be read now is the host's outage,
   * never a shorter list; and a listing asked on a connection still open while the host hands its
   * sessions over is refused, never cut short.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aListingIsTheHostsOutageWhenAProjectCannotBeReadAndRefusedDuringAHandoff() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "read a", "--"));
    try (var ignored = startHost(PtySessionHost.Limits.DEFAULTS, shim);
        var uday = connect("tok-uday")) {
      PtyWire.write(uday, new PtyMessage.Create("in-acme", List.of(), "/tmp", "acme", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(uday));
      create(uday, "here", "");
      unreadable.add("acme");
      assertEquals(
          "unavailable " + PtySessionHost.UNSERVED,
          said(listFor("tok-uday")),
          "not a list without in-acme");
      unreadable.clear();
      assertEquals(List.of("here live", "in-acme live"), listedFor("tok-uday"));

      try (var box = connect("")) {
        var masters = host.handoff();
        try {
          PtyWire.write(box, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
          assertEquals(
              "The pty host is shutting down; reconnect and try again.",
              assertInstanceOf(PtyMessage.Err.class, PtyWire.read(box)).message(),
              "a listing during a handoff is refused, not a short page");
        } finally {
          var shims = ProcessHandle.current().children().filter(this::ofThisTest).toList();
          for (var master : masters.values()) {
            Pty.closeFd(master);
          }
          for (var child : shims) {
            child.onExit().get(1, TimeUnit.MINUTES);
          }
        }
      }
    }
  }

  private PtyMessage listFor(String credential) throws IOException {
    try (var channel = connect("")) {
      PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT, credential));
      return PtyWire.read(channel);
    }
  }

  private List<String> listedFor(String credential) throws IOException {
    return ((PtyMessage.Sessions) listFor(credential))
        .sessions().stream().map(info -> info.name() + (info.live() ? " live" : " ended")).toList();
  }

  /**
   * An ended entry holds nothing but how it ended: it counts toward no cap, and anyone may open a
   * session of its name, though while it lived only its opener and an admin could.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void anEndedEntryHoldsNoNameAndCountsTowardNoCap() throws Exception {
    try (var ignored = startHost(new PtySessionHost.Limits(1, 8, 64, 2))) {
      try (var uday = connect("tok-uday")) {
        create(uday, "resume-7", "");
        try (var mady = connect("tok-mady")) {
          PtyWire.write(
              mady,
              new PtyMessage.Create(
                  "resume-7", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
          assertEquals(
              "Session 'resume-7' is not yours.",
              assertInstanceOf(PtyMessage.Err.class, PtyWire.read(mady)).message(),
              "a live one is its opener's");
        }
        try (var dispatch = connect(dispatchCredential())) {
          PtyWire.write(dispatch, new PtyMessage.Yield("resume-7", "yielded to run 7"));
          assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(dispatch));
        }
        create(uday, "again", "");
      }
      try (var mady = connect("tok-mady")) {
        create(mady, "resume-7", "");
      }
      try (var root = connect("tok-root")) {
        PtyWire.write(
            root,
            new PtyMessage.Create("third", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
        assertEquals(
            "The host is at its session cap of 2; kill one first.",
            assertInstanceOf(PtyMessage.Err.class, PtyWire.read(root)).message(),
            "the host's cap counts the two live sessions alone");
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aTicketIsAskedOnlyOnAConnectionThatPresentedNoToken() throws Exception {
    try (var ignored = startTcpHost();
        var mady = connect("tok-mady")) {
      PtyWire.write(
          mady, new PtyMessage.IssueTicket(PtyMessage.TicketAction.OPEN, "beta", "tok-uday"));

      assertEquals(
          "forbidden A ticket is asked by this box's own process alone, on a connection that"
              + " presented no token.",
          said(PtyWire.read(mady)));
      assertInstanceOf(
          PtyMessage.Ticket.class, askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "beta"));
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void anAttachTicketIsRefusedAsNotFoundWhetherTheSessionIsAbsentOrNotTheCallers()
      throws Exception {
    try (var host = startTcpHost();
        var channel = connect("tok-uday")) {
      PtyWire.write(
          channel,
          new PtyMessage.Create("lounge", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
      assertEquals(
          List.of(
              "not_found There is no session 'lounge' on this box that you may attach.",
              "not_found There is no session 'ghost' on this box that you may attach."),
          List.of(
              said(askTicket("tok-mady", PtyMessage.TicketAction.ATTACH, "lounge")),
              said(askTicket("tok-mady", PtyMessage.TicketAction.ATTACH, "ghost"))));
      assertInstanceOf(
          PtyMessage.Ticket.class, askTicket("tok-uday", PtyMessage.TicketAction.ATTACH, "lounge"));
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aPresentedTicketIsWelcomedAsItsCredentialResolvesNowAndAdmitsItsActionAlone()
      throws Exception {
    try (var host = startTcpHost()) {
      var ticket = (PtyMessage.Ticket) askTicket("tok-mady", PtyMessage.TicketAction.OPEN, "beta");
      try (var tcp = presentTcp(host, ticket.ticket())) {
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(tcp));
        PtyWire.write(tcp, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertEquals(
            "This connection's ticket is to open a session in project 'beta', and it admits"
                + " nothing else; ask the API for a ticket for that.",
            ((PtyMessage.Err) PtyWire.read(tcp)).message());
        assertThrows(IOException.class, () -> PtyWire.read(tcp), "then the host hangs up");
      }

      var revokedSince =
          (PtyMessage.Ticket) askTicket("tok-mady", PtyMessage.TicketAction.OPEN, "beta");
      revoked.add("tok-mady");
      try (var tcp = presentTcp(host, revokedSince.ticket())) {
        assertEquals(
            "Session token is not valid or has expired.",
            ((PtyMessage.Err) PtyWire.read(tcp)).message());
      }

      var unanswered =
          (PtyMessage.Ticket) askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "beta");
      storeDown = true;
      try (var tcp = presentTcp(host, unanswered.ticket())) {
        assertEquals(PtySessionHost.UNSERVED, ((PtyMessage.Err) PtyWire.read(tcp)).message());
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aTicketedConnectionEndsOnlyItsOwnSessionAndOnlyWhileItHoldsTheWriteToken() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "echo up; read a", "--"));
    try (var host = startHost(PtySessionHost.Limits.DEFAULTS, shim)) {
      var open = (PtyMessage.Ticket) askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "beta");
      try (var observer = presentTcp(host, open.ticket())) {
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(observer));
        PtyWire.write(
            observer, new PtyMessage.Create("lounge", List.of(), "/tmp", "beta", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(observer));
        PtyWire.write(observer, new PtyMessage.Attach("lounge", false));
        assertInstanceOf(PtyMessage.Ok.class, readControl(observer));
        PtyWire.write(observer, new PtyMessage.Kill("lounge"));
        assertEquals(
            PtyTickets.NOT_THE_WRITER,
            assertInstanceOf(PtyMessage.Err.class, readControl(observer)).message(),
            "an observer never ends a session, even the one it opened");
      }
      try (var unix = connect("tok-uday")) {
        PtyWire.write(unix, new PtyMessage.Create("study", List.of(), "/tmp", "beta", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, readControl(unix));
      }

      var attach =
          (PtyMessage.Ticket) askTicket("tok-uday", PtyMessage.TicketAction.ATTACH, "lounge");
      try (var writer = presentTcp(host, attach.ticket())) {
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(writer));
        PtyWire.write(writer, new PtyMessage.Attach("lounge", true));
        assertInstanceOf(PtyMessage.Ok.class, readControl(writer));
        PtyWire.write(writer, new PtyMessage.Kill("study"));
        assertEquals(
            "This connection's ticket is to attach to session 'lounge', and it admits nothing"
                + " else; ask the API for a ticket for that.",
            assertInstanceOf(PtyMessage.Err.class, readControl(writer)).message(),
            "a writer ends no session but its own");
      }

      var again =
          (PtyMessage.Ticket) askTicket("tok-uday", PtyMessage.TicketAction.ATTACH, "lounge");
      try (var writer = presentTcp(host, again.ticket())) {
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(writer));
        PtyWire.write(writer, new PtyMessage.Attach("lounge", true));
        assertInstanceOf(PtyMessage.Ok.class, readControl(writer));
        PtyWire.write(writer, new PtyMessage.Kill("lounge"));
        assertInstanceOf(PtyMessage.Ok.class, answerAfterItsEnd(writer), "its writer ends it");
        PtyWire.write(writer, new PtyMessage.Kill("lounge"));
        assertEquals(
            PtyTickets.NOT_THE_WRITER,
            assertInstanceOf(PtyMessage.Err.class, readControl(writer)).message(),
            "an ended session leaves its connection no token to end anything with");
      }
      assertEquals(
          "not_found There is no session 'lounge' on this box that you may attach.",
          said(askTicket("tok-uday", PtyMessage.TicketAction.ATTACH, "lounge")),
          "nor is a ticket issued to end it again");
      try (var unix = connect("tok-uday")) {
        PtyWire.write(unix, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertEquals(
            List.of("study"),
            ((PtyMessage.Sessions) PtyWire.read(unix))
                .sessions().stream().map(PtyMessage.SessionInfo::name).toList(),
            "only the ticket's own session ended");
      }
    }
  }

  /** The answer to a frame that ended this connection's session, past the news of its end. */
  private static PtyMessage answerAfterItsEnd(SocketChannel channel) throws IOException {
    while (true) {
      var answer = readControl(channel);
      if (!(answer instanceof PtyMessage.SessionEnded)) {
        return answer;
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aTcpConnectionThatPresentsNoTicketIsClosedAtTheDeadlineAndAnyOtherFrameAtOnce()
      throws Exception {
    try (var host = startTcpHost();
        var silent = served(host);
        var early = SocketChannel.open(host.tcpAddress().orElseThrow())) {
      PtyWire.handshake(early, early);
      PtyWire.write(early, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      assertEquals(-1, early.read(ByteBuffer.allocate(1)));

      host.tick(now.get() + PtySessionHost.UNTICKETED_DEADLINE.toNanos());
      assertTrue(silent.isOpen());
      host.tick(now.get() + PtySessionHost.UNTICKETED_DEADLINE.toNanos() + 1);

      assertEquals(-1, silent.read(ByteBuffer.allocate(1)));
    }
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void everyTcpConnectionReleasesItsSlotSoTheDoorServesForAsLongAsItRuns() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    try (var host = startHost(new PtySessionHost.Limits(32, 16, 4, 256))) {
      for (var i = 0; i < 300; i++) {
        try (var tcp = presentTcp(host, "tkt_" + "0".repeat(64))) {
          assertInstanceOf(PtyMessage.Err.class, PtyWire.read(tcp), "connection " + i);
        }
      }
      var ticket = (PtyMessage.Ticket) askTicket("tok-uday", PtyMessage.TicketAction.OPEN, "beta");
      try (var tcp = presentTcp(host, ticket.ticket())) {
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(tcp));
      }
    }
  }

  @Test
  @Timeout(value = 120, unit = TimeUnit.SECONDS)
  void aTcpConnectionReleasesItsSlotExactlyOnceWhateverStageItEndsAt() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    try (var host = startHost(new PtySessionHost.Limits(32, 16, 4, 256));
        var asker = connect("")) {
      var address = host.tcpAddress().orElseThrow();
      for (var i = 0; i < 301; i++) {
        endAtStage(host, asker, address, i % 7);
      }
      var held = new ArrayList<SocketChannel>();
      try {
        for (var i = 0; i < 4; i++) {
          held.add(admitted(host, asker));
        }
        try (var fifth = SocketChannel.open(address)) {
          assertEquals(-1, fifth.read(ByteBuffer.allocate(8)), "exactly the cap, never lifted");
        }
      } finally {
        for (var channel : held) {
          channel.close();
        }
      }
      var unix = new ArrayList<SocketChannel>();
      try {
        for (var i = 0; i < 3; i++) {
          unix.add(connect());
        }
        assertThrows(
            IOException.class,
            () -> connect().close(),
            "the unix cap is exactly 4, the asker's one");
      } finally {
        for (var channel : unix) {
          channel.close();
        }
      }
    }
  }

  /**
   * One TCP connection ended at {@code stage}: closed before the magic, after it, mid-length, on an
   * oversized length, on a forged ticket, after a welcome, or reset after a frame once welcomed.
   * Each but the first is shaken hands on again when the cap turns it away, since a slot is
   * released only once the host has seen the connection that held it end.
   */
  private void endAtStage(
      PtySessionHost host, SocketChannel asker, InetSocketAddress address, int stage)
      throws IOException {
    if (stage >= 5) {
      try (var tcp = admitted(host, asker)) {
        if (stage == 6) {
          PtyWire.write(tcp, new PtyMessage.Resize(10, 10));
          tcp.setOption(StandardSocketOptions.SO_LINGER, 0);
        }
      }
      return;
    }
    if (stage == 0) {
      SocketChannel.open(address).close();
      return;
    }
    try (var tcp = PtyTcpDoorTest.handshaken(address)) {
      switch (stage) {
        case 2 -> tcp.write(ByteBuffer.wrap(new byte[] {0, 0}));
        case 3 -> {
          tcp.write(ByteBuffer.allocate(4).putInt(1 << 20).flip());
          assertEquals(-1, tcp.read(ByteBuffer.allocate(1)));
        }
        case 4 -> {
          PtyWire.write(tcp, new PtyMessage.Hello("tkt_" + "0".repeat(64)));
          assertInstanceOf(PtyMessage.Err.class, PtyWire.read(tcp));
        }
        default -> {}
      }
    }
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void connectionsFromTheNetworkNeverLiftOrCrowdOutTheUnixSocketsCap() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    try (var host = startHost(new PtySessionHost.Limits(32, 16, 2, 256))) {
      for (var i = 0; i < 10; i++) {
        try (var tcp = presentTcp(host, "tkt_" + "0".repeat(64))) {
          assertInstanceOf(PtyMessage.Err.class, PtyWire.read(tcp));
          assertEquals(
              -1,
              tcp.read(ByteBuffer.allocate(1)),
              "the host ends a refused connection, its slot released first, before the next");
        }
      }
      try (var unixFirst = connect("");
          var first = admitted(host, unixFirst);
          var second = admitted(host, unixFirst);
          var third = SocketChannel.open(host.tcpAddress().orElseThrow());
          var unixSecond = connect()) {
        assertEquals(-1, third.read(ByteBuffer.allocate(8)), "past the TCP cap: closed unread");
        assertInstanceOf(PtyMessage.Sessions.class, listing(unixSecond));
        assertThrows(IOException.class, () -> connect().close(), "past the unix cap: refused");
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aUnixConnectionTheHostEndsHasGivenBackItsSlotBeforeItsClientSeesItEnd() throws Exception {
    try (var host = startHost(new PtySessionHost.Limits(32, 16, 1, 256))) {
      for (var i = 0; i < 200; i++) {
        var channel = SocketChannel.open(StandardProtocolFamily.UNIX);
        channel.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
        try (channel) {
          PtyWire.handshake(channel, channel);
          PtyWire.write(channel, new PtyMessage.Detach());
          assertInstanceOf(PtyMessage.Err.class, PtyWire.read(channel), "connection " + i);
          assertEquals(-1, channel.read(ByteBuffer.allocate(1)), "connection " + i + " ended");
        }
      }
      try (var unix = connect()) {
        assertInstanceOf(PtyMessage.Sessions.class, listing(unix));
      }
    }
  }

  /** A TCP connection the host is serving: it has written the magic, so it counted it. */
  private static SocketChannel served(PtySessionHost host) throws IOException {
    var channel = SocketChannel.open(host.tcpAddress().orElseThrow());
    var magic = ByteBuffer.allocate(8);
    while (magic.hasRemaining()) {
      assertTrue(channel.read(magic) >= 0, "a connection under the cap is served");
    }
    return channel;
  }

  /**
   * A TCP connection welcomed on a fresh ticket that {@code asker}, a unix connection that
   * presented no token, asked for; tried again while slots that ended connections held are still
   * being released. Asking on one held connection keeps the unix socket's count fixed, since a
   * closed one releases its slot only once the host has seen it close.
   */
  private SocketChannel admitted(PtySessionHost host, SocketChannel asker) throws IOException {
    PtyWire.write(
        asker, new PtyMessage.IssueTicket(PtyMessage.TicketAction.OPEN, "beta", "tok-uday"));
    var ticket = (PtyMessage.Ticket) PtyWire.read(asker);
    while (true) {
      var channel = SocketChannel.open(host.tcpAddress().orElseThrow());
      try {
        PtyWire.handshake(channel, channel);
        PtyWire.write(channel, new PtyMessage.Hello(ticket.ticket()));
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(channel));
        return channel;
      } catch (IOException turnedAway) {
        channel.close();
      }
    }
  }

  private static PtyMessage listing(SocketChannel channel) throws IOException {
    PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
    return PtyWire.read(channel);
  }

  private PtySessionHost startTcpHost() throws IOException {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    return startHost();
  }

  /** What the host answers a ticket for the holder of {@code credential}, asked as the box. */
  private PtyMessage askTicket(String credential, PtyMessage.TicketAction action, String target)
      throws IOException {
    try (var channel = connect("")) {
      PtyWire.write(channel, new PtyMessage.IssueTicket(action, target, credential));
      return PtyWire.read(channel);
    }
  }

  /** A ticket refusal as its kind and words. */
  private static String said(PtyMessage answer) {
    var refused = (PtyMessage.TicketRefused) answer;
    return refused.kind().wire() + " " + Remedied.message(refused.reason(), refused.remedy());
  }

  private static SocketChannel presentTcp(PtySessionHost host, String ticket) throws IOException {
    var channel = SocketChannel.open(host.tcpAddress().orElseThrow());
    PtyWire.handshake(channel, channel);
    PtyWire.write(channel, new PtyMessage.Hello(ticket));
    return channel;
  }

  private static PtyMessage.SessionInfo listed(SocketChannel channel, String name)
      throws IOException {
    PtyWire.write(channel, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
    var listed = (PtyMessage.Sessions) PtyWire.read(channel);
    return listed.sessions().stream().filter(s -> s.name().equals(name)).findFirst().orElseThrow();
  }

  /**
   * R10 at the pty host: a session in a workspace is decided as entering it, not as operating the
   * box, so its owner opens one on a box that is not theirs; another member is refused naming the
   * owner; one the project does not have is said not found; and its process runs in the workspace's
   * own instance.
   */
  @Test
  void aWorkspaceSessionIsDecidedByItsOwnerNotByTheBoxAndRunsInItsInstance() throws IOException {
    boxless.add("mady");
    startHost();

    var answers = new ArrayList<String>();
    for (var token : List.of("tok-mady", "tok-uday", "tok-mady")) {
      try (var channel = connect(token)) {
        var workspace = answers.size() == 2 ? "gone" : "try";
        PtyWire.write(
            channel,
            new PtyMessage.Create("w", List.of("sh"), "/tmp", "acme", "", 80, 24, workspace));
        answers.add(((PtyMessage.Err) PtyWire.read(channel)).message());
      }
    }

    assertEquals(
        List.of(
            "entered acme-try for mady",
            "Workspace 'try' belongs to 'mady', not you.",
            "Project 'acme' has no workspace 'gone'."),
        answers);
    assertEquals(
        List.of("incus", "exec", "acme-try"),
        PtySessionHost.childCommand(
                new PtySession.Origin("w", "i", "mady", "acme", "", List.of("sh"), "try"), Map.of())
            .subList(0, 3));
  }

  /**
   * The ruling at the host (MODEL.md threads rules 1 and 5): a session an admin opened in mady's
   * workspace while the door still let admins in is, once the workspace is its owner's alone,
   * neither attached, listed, killed nor ticketed by that admin; mady, its owner now, lists and
   * kills it, and is not let into a shell she did not open.
   */
  @Test
  void anAdminsSessionInAnothersWorkspaceIsTheirsNoMoreAndItsOwnerListsAndEndsIt()
      throws Exception {
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "echo up; read a", "--"));
    try (var ignored = startHost(PtySessionHost.Limits.DEFAULTS, shim)) {
      enterable.add("try");
      adminsUseWorkspaces = true;
      try (var root = connect("tok-root")) {
        PtyWire.write(
            root, new PtyMessage.Create("roots", List.of("sh"), "/tmp", "acme", "", 80, 24, "try"));
        assertInstanceOf(PtyMessage.Ok.class, readControl(root));
      }
      adminsUseWorkspaces = false;

      var answers = new ArrayList<Object>();
      try (var root = connect("tok-root")) {
        PtyWire.write(root, new PtyMessage.Attach("roots", false));
        answers.add(((PtyMessage.Err) readControl(root)).message());
      }
      try (var root = connect("tok-root")) {
        PtyWire.write(root, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        answers.add(names(readControl(root)));
      }
      try (var root = connect("tok-root")) {
        PtyWire.write(root, new PtyMessage.Kill("roots"));
        answers.add(((PtyMessage.Err) readControl(root)).message());
      }
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.Attach("roots", false));
        answers.add(((PtyMessage.Err) readControl(mady)).message());
      }
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        answers.add(names(readControl(mady)));
      }
      try (var mady = connect("tok-mady")) {
        PtyWire.write(mady, new PtyMessage.Kill("roots"));
        answers.add(readControl(mady).getClass().getSimpleName());
      }

      assertEquals(
          List.of(
              "Session 'roots' is not yours to attach.",
              List.of(),
              "Session 'roots' is not yours.",
              "Session 'roots' is not yours to attach.",
              List.of("roots"),
              "Ok"),
          answers);
    }
  }

  /**
   * The ruling through every step a ticket takes (MODEL.md threads rules 1 and 5): an admin is
   * refused a ticket to open a terminal in, or read the files of, a workspace not theirs; one
   * issued while the door still let admins in opens nothing when it is presented; and a ticket to
   * attach to a session its owner opened there is none.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void anAdminIsRefusedAnotherPersonsWorkspaceAtEveryStepOfATicket() throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit -> PtyChildShimTest.shim(exit, "sh", "-c", "echo up; read a", "--"));
    try (var host = startHost(PtySessionHost.Limits.DEFAULTS, shim)) {
      enterable.add("try");
      try (var mady = connect("tok-mady")) {
        PtyWire.write(
            mady, new PtyMessage.Create("hers", List.of("sh"), "/tmp", "acme", "", 80, 24, "try"));
        assertInstanceOf(PtyMessage.Ok.class, readControl(mady));
      }
      adminsUseWorkspaces = true;
      var early =
          (PtyMessage.Ticket) askTicket("tok-root", PtyMessage.TicketAction.OPEN, "acme", "try");
      adminsUseWorkspaces = false;

      var answers = new ArrayList<String>();
      for (var action : List.of(PtyMessage.TicketAction.OPEN, PtyMessage.TicketAction.FILES)) {
        answers.add(said(askTicket("tok-root", action, "acme", "try")));
      }
      answers.add(said(askTicket("tok-root", PtyMessage.TicketAction.ATTACH, "hers", "")));
      try (var tcp = presentTcp(host, early.ticket())) {
        assertEquals(
            new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
            PtyWire.read(tcp));
        PtyWire.write(
            tcp, new PtyMessage.Create("roots", List.of("sh"), "/tmp", "acme", "", 80, 24, "try"));
        answers.add(((PtyMessage.Err) readControl(tcp)).message());
      }

      assertEquals(
          List.of(
              "forbidden Workspace 'try' belongs to 'mady', not you.",
              "forbidden Workspace 'try' belongs to 'mady', not you.",
              "not_found There is no session 'hers' on this box that you may attach.",
              "Workspace 'try' belongs to 'mady', not you."),
          answers);
    }
  }

  /** {@link #askTicket}, naming the workspace the ticket is for. */
  private PtyMessage askTicket(
      String credential, PtyMessage.TicketAction action, String target, String workspace)
      throws IOException {
    try (var channel = connect("")) {
      PtyWire.write(channel, new PtyMessage.IssueTicket(action, target, credential, workspace));
      return PtyWire.read(channel);
    }
  }

  private static List<String> names(PtyMessage listed) {
    return ((PtyMessage.Sessions) listed)
        .sessions().stream().map(PtyMessage.SessionInfo::name).toList();
  }

  /**
   * A session in a workspace is attached by its opener alone, an admin no more than anyone (its
   * terminals are its owner's, MODEL.md threads rules 1 and 5); one in a project's own container is
   * attached by its opener and an admin, who operate the opener's box.
   */
  @Test
  void aWorkspacesSessionIsAttachedByItsOpenerAloneAndAnAdminAttachesNoOneElses() {
    var inWorkspace = new PtySession.Origin("w", "i", "mady", "acme", "", List.of("sh"), "try");
    var inContainer = new PtySession.Origin("c", "j", "mady", "acme", "", List.of("sh"), "");
    var mady = new PtyIdentity.Person(new Actor("mady", Role.MEMBER, Actor.Lane.API));
    var root = new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API));
    var uday = new PtyIdentity.Person(new Actor("uday", Role.MEMBER, Actor.Lane.API));

    assertEquals(
        List.of(true, false, false, true, true, false),
        List.of(
            PtySessionHost.admitted(mady, inWorkspace),
            PtySessionHost.admitted(root, inWorkspace),
            PtySessionHost.admitted(uday, inWorkspace),
            PtySessionHost.admitted(mady, inContainer),
            PtySessionHost.admitted(root, inContainer),
            PtySessionHost.admitted(uday, inContainer)));
  }

  /**
   * A tool's failure in an admission never reaches a person: written for no one, it is said as the
   * runner unable to read its workspaces, unavailable, and its own words go to the host's log.
   */
  @Test
  void aToolsFailureReachesAPersonOnlyAsTheRunnerUnableToReadItsWorkspaces() throws IOException {
    boxless.add("mady");
    startHost();

    try (var channel = connect("tok-mady")) {
      PtyWire.write(
          channel, new PtyMessage.Create("w", List.of("sh"), "/tmp", "acme", "", 80, 24, "broken"));
      var refused = (PtyMessage.Err) PtyWire.read(channel);

      assertEquals(PtyAdmission.Unavailable.UNREAD, refused.reason());
      assertEquals(PtyAdmission.Unavailable.REMEDY, refused.remedy());
      assertFalse(refused.message().contains("incus"), refused.message());
      assertFalse(refused.message().contains("sail host"), refused.message());
    }
  }

  /**
   * I17: attaching parked ({@code shown=false}) and toggling {@link PtyMessage.Presence} updates
   * {@code attached} on session listings, still counts parked subscribers toward the per-session
   * cap, refuses {@code Presence} before attach, and admits {@code Presence} on terminal tickets
   * alone.
   */
  @Test
  void parkedAttachAndPresenceUpdateListingCountAndRespectSubscriberCap() throws Exception {
    startHost(new PtySessionHost.Limits(32, 2, 256, 256));
    try (var control = connect("tok-mady")) {
      PtyWire.write(
          control,
          new PtyMessage.Create(
              "warm",
              List.of("sh", "-c", "printf UP; read a; printf TWO; read b"),
              "/tmp",
              "",
              "",
              80,
              24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(control));

      // Presence before Attach is refused.
      PtyWire.write(control, new PtyMessage.Presence(false));
      assertEquals(
          "Attach before setting presence.",
          assertInstanceOf(PtyMessage.Err.class, readControl(control)).message());

      // Two parked clients attach -> attached=0 on LIST, yet cap of 2 is full!
      try (var p1 = connect("tok-mady");
          var p2 = connect("tok-mady");
          var p3 = connect("tok-mady")) {
        PtyWire.write(
            p1,
            new PtyMessage.Attach(
                "warm", true, "pane-1", true, false, PtyMessage.Attach.NO_RESUME));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(p1));
        awaitText(p1, "UP");

        PtyWire.write(
            p2,
            new PtyMessage.Attach(
                "warm", false, "pane-2", false, false, PtyMessage.Attach.NO_RESUME));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(p2));
        awaitText(p2, "UP");

        PtyWire.write(control, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listedParked = ((PtyMessage.Sessions) readControl(control)).sessions().getFirst();
        assertEquals(0, listedParked.attached(), "parked clients are excluded from attached count");
        assertEquals("", listedParked.writerFde(), "parked clients do not hold writerFde");

        // Parked client cannot take the write token via TakeWrite.
        PtyWire.write(p1, new PtyMessage.TakeWrite());
        assertEquals(
            "Cannot take the write token while parked.",
            assertInstanceOf(PtyMessage.Err.class, readControl(p1)).message());
        PtyWire.write(control, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var stillParked = ((PtyMessage.Sessions) readControl(control)).sessions().getFirst();
        assertEquals(0, stillParked.attached());
        assertEquals("", stillParked.writerFde());

        // Third client hits the subscriber cap of 2 even though both existing ones are parked.
        PtyWire.write(p3, new PtyMessage.Attach("warm", false));
        assertTrue(
            assertInstanceOf(PtyMessage.Err.class, readControl(p3))
                .message()
                .contains("subscriber cap of 2"));

        // Unpark p1 -> attached becomes 1, p1 gets keyboard.
        PtyWire.write(p1, new PtyMessage.Presence(true));
        var granted = awaitWriterChanged(p1);
        assertTrue(granted.yours(), "unparking reclaims the free keyboard");

        PtyWire.write(control, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listedShown = ((PtyMessage.Sessions) readControl(control)).sessions().getFirst();
        assertEquals(1, listedShown.attached());
        assertEquals("mady", listedShown.writerFde());

        // Re-park p1 -> attached returns to 0 and keyboard is released.
        PtyWire.write(p1, new PtyMessage.Presence(false));
        var released = awaitWriterChanged(p1);
        assertFalse(released.yours());
        assertEquals("", released.fde());

        PtyWire.write(control, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        var listedAgain = ((PtyMessage.Sessions) readControl(control)).sessions().getFirst();
        assertEquals(0, listedAgain.attached());
        assertEquals("", listedAgain.writerFde());
      }
    }
  }

  /**
   * I18: negative {@code resume_from < -1} is refused cleanly with {@code Err}; valid {@code
   * resume_from} over the socket replays only the delta with {@code ReplayBegin.resumed() == true}.
   */
  @Test
  void deltaResumeOverSocketServesExactDeltaAndRejectsInvalidNegativeOffset() throws Exception {
    startHost();
    try (var writer = connect("tok-mady")) {
      PtyWire.write(
          writer,
          new PtyMessage.Create(
              "resume",
              List.of("sh", "-c", "printf FIRST; read a; printf SECOND; read b"),
              "/tmp",
              "",
              "",
              80,
              24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(writer));

      PtyWire.write(writer, new PtyMessage.Attach("resume", true));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(writer));
      awaitText(writer, "FIRST");

      try (var client = connect("tok-mady")) {
        PtyWire.write(client, new PtyMessage.Attach("resume", false, "", false, true, -2L));
        assertTrue(
            assertInstanceOf(PtyMessage.Err.class, readControl(client))
                .message()
                .contains("Invalid resume offset"));

        // Cold attach to learn exact offset after FIRST.
        PtyWire.write(client, new PtyMessage.Attach("resume", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(client));
        var coldReplay = readReplay(client);
        assertFalse(coldReplay.begin().resumed());
        var offsetAfterFirst = coldReplay.begin().offset();
        assertTrue(coldReplay.text().contains("FIRST"));

        PtyWire.write(client, new PtyMessage.Detach());
        assertInstanceOf(PtyMessage.Ok.class, readControl(client));

        // Drive child to print SECOND, then reconnect with resumeFrom = offsetAfterFirst.
        PtyWire.write(writer, new PtyMessage.Input(1, "\n".getBytes(StandardCharsets.UTF_8)));
        awaitText(writer, "SECOND");

        PtyWire.write(
            client, new PtyMessage.Attach("resume", false, "", false, true, offsetAfterFirst));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(client));
        var deltaReplay = readReplay(client);
        assertTrue(deltaReplay.begin().resumed(), "resumed delta replay");
        assertTrue(deltaReplay.begin().offset() > offsetAfterFirst);
        assertTrue(
            deltaReplay.text().contains("SECOND"), "delta has new output: " + deltaReplay.text());
        assertFalse(
            deltaReplay.text().contains("FIRST"),
            "delta skips prior output: " + deltaReplay.text());
      }
    }
  }

  /**
   * I24: over the socket, {@link PtyMessage.Cwd} frames are sent only to clients that advertised
   * {@link PtyMessage.Attach#READ_CWD} in {@link PtyMessage.Attach#reads()}; legacy clients (no
   * reads, empty reads, or unknown reads) attached to the same session receive zero {@code Cwd}
   * frames on replay and on live directory changes.
   */
  @Test
  void cwdFramesOverSocketReachOnlyClientsAdvertisingCwdCapability() throws Exception {
    org.junit.jupiter.api.Assumptions.assumeTrue(
        Native.PLATFORM == Native.LINUX, "local /proc/<pgrp>/cwd probe runs on Linux");
    var subA = Files.createDirectory(dir.resolve("host-cwd-a")).toRealPath();
    var subB = Files.createDirectory(dir.resolve("host-cwd-b")).toRealPath();
    startHost();
    try (var capable = connect("tok-mady");
        var legacy = connect("tok-mady");
        var unknown = connect("tok-mady")) {
      PtyWire.write(
          capable,
          new PtyMessage.Create(
              "cwd-cap", List.of("sh"), dir.toRealPath().toString(), "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(capable));

      // Attach capable writer with reads=["cwd"], and legacy + unknown-reads observers on the same
      // session.
      PtyWire.write(
          capable,
          new PtyMessage.Attach(
              "cwd-cap",
              true,
              "new-client",
              true,
              true,
              PtyMessage.Attach.NO_RESUME,
              List.of(PtyMessage.Attach.READ_CWD)));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(capable));
      awaitWriterChanged(capable);

      PtyWire.write(legacy, new PtyMessage.Attach("cwd-cap", false));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(legacy));
      var legacyInitial = readUntilWriterChanged(legacy);
      assertTrue(
          legacyInitial.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "legacy attach must receive no Cwd: " + legacyInitial);

      PtyWire.write(
          unknown,
          new PtyMessage.Attach(
              "cwd-cap",
              false,
              "unknown-cap",
              false,
              true,
              PtyMessage.Attach.NO_RESUME,
              List.of("other")));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(unknown));
      var unknownInitial = readUntilWriterChanged(unknown);
      assertTrue(
          unknownInitial.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "unknown-reads attach must receive no Cwd: " + unknownInitial);

      // Drive cd to subA -> capable receives live Cwd(subA); legacy & unknown do NOT.
      PtyWire.write(
          capable,
          new PtyMessage.Input(
              1, ("cd '" + subA + "' && echo MARK_A\n").getBytes(StandardCharsets.UTF_8)));
      awaitCwd(capable, subA.toString());

      // Late legacy attach vs late cwd-capable attach once CWD is known.
      try (var lateLegacy = connect("tok-mady");
          var lateCapable = connect("tok-mady")) {
        PtyWire.write(lateLegacy, new PtyMessage.Attach("cwd-cap", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(lateLegacy));
        var lateLegacyFrames = readUntilWriterChanged(lateLegacy);
        assertTrue(
            lateLegacyFrames.stream().noneMatch(PtyMessage.Cwd.class::isInstance),
            "late legacy attach must receive ZERO Cwd frames even when CWD is known: "
                + lateLegacyFrames);

        PtyWire.write(
            lateCapable,
            new PtyMessage.Attach(
                "cwd-cap",
                false,
                "late-new",
                false,
                true,
                PtyMessage.Attach.NO_RESUME,
                List.of(PtyMessage.Attach.READ_CWD)));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(lateCapable));
        var lateCapableFrames = readUntilWriterChanged(lateCapable);
        assertTrue(
            lateCapableFrames.contains(new PtyMessage.Cwd(subA.toString())),
            "late cwd-capable attach receives Cwd in replay: " + lateCapableFrames);
      }

      // Drive a second cd to subB and an ending sentinel so we drain every frame queued to legacy &
      // unknown and prove neither ever received a Cwd frame.
      PtyWire.write(
          capable,
          new PtyMessage.Input(
              2, ("cd '" + subB + "' && echo MARK_B\n").getBytes(StandardCharsets.UTF_8)));
      awaitCwd(capable, subB.toString());
      PtyWire.write(capable, new PtyMessage.Input(3, "exit 0\n".getBytes(StandardCharsets.UTF_8)));

      assertTrue(
          drainUntilEnded(legacy).stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "legacy client received a Cwd frame");
      assertTrue(
          drainUntilEnded(unknown).stream().noneMatch(PtyMessage.Cwd.class::isInstance),
          "unknown-reads client received a Cwd frame");
    }
  }

  /**
   * I25: host refuses out-of-range {@link PtyMessage.Create} and {@link PtyMessage.Resize} frames
   * outside {@code 1..1000} cols by {@code 1..500} rows with {@link PtyMessage.Err}, keeping the
   * session's geometry untouched, and accepts the exact {@code 1x1} and {@code 1000x500}
   * boundaries.
   */
  @Test
  void hostRefusesOutOfRangeCreateAndResizeWhileAcceptingBoundaries() throws Exception {
    startHost();
    try (var writer = connect("tok-mady");
        var observer = connect("tok-mady")) {
      // Out-of-range Resize before Attach is refused.
      PtyWire.write(writer, new PtyMessage.Resize(0, 0));
      assertEquals(
          "Invalid terminal size 0x0; cols must be 1..1000 and rows must be 1..500.",
          assertInstanceOf(PtyMessage.Err.class, readControl(writer)).message());

      // Out-of-range Create dimensions are refused with the same 1..1000 x 1..500 bounds.
      for (var bad :
          List.of(
              new int[] {0, 24},
              new int[] {80, 0},
              new int[] {-1, 24},
              new int[] {1001, 24},
              new int[] {80, 501})) {
        PtyWire.write(
            writer,
            new PtyMessage.Create(
                "bad-" + bad[0] + "-" + bad[1], List.of("sh"), "/tmp", "", "", bad[0], bad[1]));
        assertEquals(
            PtyMessage.Resize.invalidMessage(bad[0], bad[1]),
            assertInstanceOf(PtyMessage.Err.class, readControl(writer)).message());
      }

      // Create valid 80x24 session and attach writer + observer.
      PtyWire.write(
          writer,
          new PtyMessage.Create(
              "sized", List.of("sh", "-c", "printf READY; read a"), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(writer));

      PtyWire.write(writer, new PtyMessage.Attach("sized", true));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(writer));
      awaitWriterChanged(writer);

      PtyWire.write(observer, new PtyMessage.Attach("sized", false));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(observer));
      assertEquals(new PtyMessage.Resized(80, 24), PtyWire.read(observer));
      awaitWriterChanged(observer);

      // Every out-of-range Resize replies Err and leaves geometry unchanged.
      for (var bad :
          List.of(
              new int[] {0, 0},
              new int[] {-1, 24},
              new int[] {80, 0},
              new int[] {1001, 24},
              new int[] {80, 501})) {
        PtyWire.write(writer, new PtyMessage.Resize(bad[0], bad[1]));
        assertEquals(
            PtyMessage.Resize.invalidMessage(bad[0], bad[1]),
            assertInstanceOf(PtyMessage.Err.class, readControl(writer)).message());
      }

      // A fresh attach still sees the original 80x24 geometry.
      try (var check = connect("tok-mady")) {
        PtyWire.write(check, new PtyMessage.Attach("sized", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(check));
        assertEquals(new PtyMessage.Resized(80, 24), PtyWire.read(check));
      }

      // Boundary values 1x1 and 1000x500 are accepted and broadcast as Resized.
      PtyWire.write(writer, new PtyMessage.Resize(1, 1));
      assertEquals(new PtyMessage.Resized(1, 1), awaitResized(observer));

      PtyWire.write(writer, new PtyMessage.Resize(1000, 500));
      assertEquals(new PtyMessage.Resized(1000, 500), awaitResized(observer));

      try (var check = connect("tok-mady")) {
        PtyWire.write(check, new PtyMessage.Attach("sized", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(check));
        assertEquals(new PtyMessage.Resized(1000, 500), PtyWire.read(check));
      }
    }
  }

  /**
   * I26: over the live socket, a valid {@link PtyMessage.Resize} from a non-writer produces neither
   * {@link PtyMessage.Err} nor {@link PtyMessage.Resized} and leaves geometry unchanged; {@link
   * PtyMessage.TakeWrite} produces only {@link PtyMessage.WriterChanged}; and the new writer's
   * {@link PtyMessage.Resize} broadcasts {@link PtyMessage.Resized} to the displaced writer only.
   */
  @Test
  void nonWriterResizeIsSilentlyIgnoredAndTakeWritePlusResizeFollowsSocketContract()
      throws Exception {
    startHost();
    try (var writerA = connect("tok-uday");
        var clientB = connect("tok-uday")) {
      PtyWire.write(
          writerA,
          new PtyMessage.Create(
              "sized",
              List.of("sh", "-c", "printf READY; exec sleep 60"),
              "/tmp",
              "",
              "",
              110,
              32));
      assertInstanceOf(PtyMessage.Ok.class, readControl(writerA));

      PtyWire.write(writerA, new PtyMessage.Attach("sized", true, "client-a", true));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(writerA));
      var sawWriter = false;
      var ready = new StringBuilder();
      while (!sawWriter || !ready.toString().equals("READY")) {
        var msg = PtyWire.read(writerA);
        if (msg instanceof PtyMessage.WriterChanged changed) {
          assertEquals(new PtyMessage.WriterChanged("uday", true), changed);
          sawWriter = true;
        } else if (msg instanceof PtyMessage.Output out) {
          ready.append(new String(out.bytes(), StandardCharsets.UTF_8));
        }
      }

      // Client B attaches as observer (write=true, takes=false) and gets the full attach sequence.
      PtyWire.write(clientB, new PtyMessage.Attach("sized", true, "client-b", false));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(clientB));
      var attachFrames = readUntilWriterChanged(clientB);
      assertEquals(5, attachFrames.size(), "unexpected observer attach frames: " + attachFrames);
      assertEquals(new PtyMessage.Resized(110, 32), attachFrames.get(0));
      assertEquals(new PtyMessage.ReplayBegin(true, false, 5L), attachFrames.get(1));
      var replayed = assertInstanceOf(PtyMessage.Output.class, attachFrames.get(2));
      assertEquals(-1L, replayed.lastInputSeq());
      assertEquals("READY", new String(replayed.bytes(), StandardCharsets.UTF_8));
      assertInstanceOf(PtyMessage.ReplayEnd.class, attachFrames.get(3));
      assertEquals(new PtyMessage.WriterChanged("uday", false), attachFrames.get(4));

      // Valid non-writer Resize produces no response frame (neither Err nor Resized).
      PtyWire.write(clientB, new PtyMessage.Resize(56, 20));
      PtyWire.write(clientB, new PtyMessage.ListSessions("", 1));
      assertInstanceOf(
          PtyMessage.Sessions.class,
          PtyWire.read(clientB),
          "non-writer Resize must produce neither Err nor Resized before the next reply");
      try (var check = connect("tok-uday")) {
        PtyWire.write(check, new PtyMessage.Attach("sized", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(check));
        assertEquals(new PtyMessage.Resized(110, 32), PtyWire.read(check));
      }

      // TakeWrite sends only WriterChanged (never Resized) to both sockets.
      PtyWire.write(clientB, new PtyMessage.TakeWrite());
      assertEquals(new PtyMessage.WriterChanged("uday", true), PtyWire.read(clientB));
      assertEquals(new PtyMessage.WriterChanged("uday", false), PtyWire.read(writerA));

      // New writer's Resize broadcasts Resized to the displaced writer only, never echoed back.
      PtyWire.write(clientB, new PtyMessage.Resize(56, 20));
      PtyWire.write(clientB, new PtyMessage.ListSessions("", 1));
      assertInstanceOf(
          PtyMessage.Sessions.class,
          PtyWire.read(clientB),
          "writer's Resize must not echo Resized or Err back to the writer");
      assertEquals(new PtyMessage.Resized(56, 20), PtyWire.read(writerA));
      try (var check = connect("tok-uday")) {
        PtyWire.write(check, new PtyMessage.Attach("sized", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(check));
        assertEquals(new PtyMessage.Resized(56, 20), PtyWire.read(check));
      }
    }
  }

  /**
   * I27: over the live socket, a client that takes the keyboard at the PTY's existing size and
   * sends {@code Resize(80, 24)} delivers {@code SIGWINCH} to the foreground child without sending
   * {@link PtyMessage.Err} or a redundant {@link PtyMessage.Resized} to either client.
   */
  @Test
  void takeWriteAtPtysExistingSizeAndSameSizeResizeDeliversSigwinchWithoutErrOrResized()
      throws Exception {
    startHost();
    var script =
        "pid=''; n=0;"
            + " trap 'kill \"$pid\" 2>/dev/null || :' EXIT;"
            + " trap 'kill \"$pid\" 2>/dev/null || :; exit 0' HUP TERM;"
            + " trap 'n=$((n+1)); printf \"WINCH:%d\\n\" \"$n\"' WINCH;"
            + " sleep 30 & pid=$!;"
            + " printf 'READY\\n';"
            + " while :; do wait \"$pid\" || :; kill \"$pid\" 2>/dev/null || :; sleep 30 & pid=$!; done";
    try (var writerA = connect("tok-uday");
        var clientB = connect("tok-uday")) {
      PtyWire.write(
          writerA,
          new PtyMessage.Create("same-size", List.of("sh", "-c", script), "/tmp", "", "", 80, 24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(writerA));

      PtyWire.write(writerA, new PtyMessage.Attach("same-size", true, "client-a", true));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(writerA));
      var sawWriter = false;
      var ready = new StringBuilder();
      while (!sawWriter
          || ready.indexOf("READY") < 0
          || ready.indexOf("\n", ready.indexOf("READY")) < 0) {
        var msg = PtyWire.read(writerA);
        if (msg instanceof PtyMessage.WriterChanged changed) {
          assertEquals(new PtyMessage.WriterChanged("uday", true), changed);
          sawWriter = true;
        } else if (msg instanceof PtyMessage.Output out) {
          ready.append(new String(out.bytes(), StandardCharsets.UTF_8));
        }
      }

      PtyWire.write(clientB, new PtyMessage.Attach("same-size", true, "client-b", false));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(clientB));
      var attachFrames = readUntilWriterChanged(clientB);
      assertEquals(new PtyMessage.Resized(80, 24), attachFrames.getFirst());
      assertEquals(new PtyMessage.WriterChanged("uday", false), attachFrames.getLast());

      // Client B takes the keyboard at the PTY's existing size (80x24) and sends Resize(80, 24).
      PtyWire.write(clientB, new PtyMessage.TakeWrite());
      assertEquals(new PtyMessage.WriterChanged("uday", true), PtyWire.read(clientB));
      assertEquals(new PtyMessage.WriterChanged("uday", false), PtyWire.read(writerA));

      PtyWire.write(clientB, new PtyMessage.Resize(80, 24));
      PtyWire.write(clientB, new PtyMessage.ListSessions("", 1));

      var sawWinchOnB = false;
      var sawSessionsOnB = false;
      var bOut = new StringBuilder();
      while (!sawWinchOnB || !sawSessionsOnB) {
        var msg = PtyWire.read(clientB);
        if (msg instanceof PtyMessage.Output out) {
          bOut.append(new String(out.bytes(), StandardCharsets.UTF_8));
          if (bOut.toString().contains("WINCH:1")) {
            sawWinchOnB = true;
          }
        } else if (msg instanceof PtyMessage.Sessions) {
          sawSessionsOnB = true;
        } else {
          throw new AssertionError("unexpected frame on writer B after same-size Resize: " + msg);
        }
      }

      // Displaced writer A receives the WINCH output and never a redundant Resized frame.
      PtyWire.write(writerA, new PtyMessage.ListSessions("", 1));
      var sawWinchOnA = false;
      var sawSessionsOnA = false;
      var aOut = new StringBuilder();
      while (!sawWinchOnA || !sawSessionsOnA) {
        var msg = PtyWire.read(writerA);
        if (msg instanceof PtyMessage.Output out) {
          aOut.append(new String(out.bytes(), StandardCharsets.UTF_8));
          if (aOut.toString().contains("WINCH:1")) {
            sawWinchOnA = true;
          }
        } else if (msg instanceof PtyMessage.Sessions) {
          sawSessionsOnA = true;
        } else {
          throw new AssertionError(
              "observer A must receive neither Err nor redundant Resized: " + msg);
        }
      }
    }
  }

  /**
   * M3 over the live socket: a writer attached with {@link PtyMessage.Attach#READ_RESIZE_MARK}
   * receives {@link PtyMessage.Resized} in its own stream when its {@link PtyMessage.Resize}
   * changes size, and repeating {@link PtyMessage.Presence} equal to its current state is a pure
   * no-op (zero extra frames).
   */
  @Test
  void writerWithResizeMarkReceivesResizedInStreamAndSameStatePresenceIsNoOp() throws Exception {
    startHost();
    try (var writer = connect("tok-uday")) {
      PtyWire.write(
          writer,
          new PtyMessage.Create(
              "m3-live",
              List.of("sh", "-c", "printf READY; exec sleep 60"),
              "/tmp",
              "",
              "",
              110,
              32));
      assertInstanceOf(PtyMessage.Ok.class, readControl(writer));

      PtyWire.write(
          writer,
          new PtyMessage.Attach(
              "m3-live",
              true,
              "phone-1",
              true,
              true,
              PtyMessage.Attach.NO_RESUME,
              List.of(PtyMessage.Attach.READ_RESIZE_MARK)));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(writer));
      var sawWriter = false;
      var ready = new StringBuilder();
      while (!sawWriter || ready.indexOf("READY") < 0) {
        var msg = PtyWire.read(writer);
        if (msg instanceof PtyMessage.WriterChanged changed) {
          assertEquals(new PtyMessage.WriterChanged("uday", true), changed);
          sawWriter = true;
        } else if (msg instanceof PtyMessage.Output out) {
          ready.append(new String(out.bytes(), StandardCharsets.UTF_8));
        }
      }

      // Repeating Presence(true) while already shown produces no frame before the next reply.
      PtyWire.write(writer, new PtyMessage.Presence(true));
      PtyWire.write(writer, new PtyMessage.ListSessions("", 1));
      assertInstanceOf(
          PtyMessage.Sessions.class,
          PtyWire.read(writer),
          "no-op Presence(true) must emit no frame");

      // Size-changing Resize(56, 20) delivers Resized(56, 20) back to the writer itself.
      PtyWire.write(writer, new PtyMessage.Resize(56, 20));
      assertEquals(new PtyMessage.Resized(56, 20), awaitResized(writer));
    }
  }

  private static List<PtyMessage> readUntilWriterChanged(SocketChannel channel) throws IOException {
    var frames = new ArrayList<PtyMessage>();
    while (true) {
      var msg = PtyWire.read(channel);
      frames.add(msg);
      if (msg instanceof PtyMessage.WriterChanged) {
        return frames;
      }
    }
  }

  /**
   * L1 over the host socket: {@link PtyMessage.ListSessions} carries unread {@link
   * PtyMessage.Attention} for an unattached session, preserves it across a parked attach, and
   * clears it once a client attaches shown.
   */
  @Test
  void listSessionsReportsUnreadAttentionAndClearsOnShownAttach() throws Exception {
    startHost();
    try (var control = connect("tok-mady")) {
      PtyWire.write(
          control,
          new PtyMessage.Create(
              "alerting",
              List.of(
                  "sh",
                  "-c",
                  "printf '\\033]7501;state=blocked:kind=question:msg=UmVhZHk/\\007UP\\n'; read a"),
              "/tmp",
              "",
              "",
              80,
              24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(control));

      // Wait for unattached session's OSC 7501 attention to appear in ListSessions.
      var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
      PtyMessage.Attention observed = PtyMessage.Attention.NONE;
      while (observed.isEmpty()) {
        if (System.nanoTime() > deadline) {
          throw new AssertionError("timed out waiting for unread attention in ListSessions");
        }
        observed = listed(control, "alerting").attention();
        if (observed.isEmpty()) {
          Thread.sleep(25);
        }
      }
      assertEquals("blocked", observed.kind());
      assertEquals("question", observed.why());
      assertEquals("Ready?", observed.body());
      assertTrue(observed.atMillis() > 0L);

      // Parked attach does NOT clear attention in ListSessions.
      try (var parked = connect("tok-mady")) {
        PtyWire.write(
            parked,
            new PtyMessage.Attach(
                "alerting", true, "pane-p", true, false, PtyMessage.Attach.NO_RESUME));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(parked));
        awaitText(parked, "UP");
        assertFalse(awaitWriterChanged(parked).yours(), "parked attach does not hold keyboard");
        assertEquals("blocked", listed(control, "alerting").attention().kind());

        // Presence(shown=true) clears it!
        PtyWire.write(parked, new PtyMessage.Presence(true));
        assertTrue(awaitWriterChanged(parked).yours(), "unparking reclaims free keyboard");
        assertEquals(PtyMessage.Attention.NONE, listed(control, "alerting").attention());
      }

      // Direct Attach(shown=true) also clears unread attention immediately.
      PtyWire.write(
          control,
          new PtyMessage.Create(
              "alerting-direct",
              List.of("sh", "-c", "printf '\\007UP2\\n'; read a"),
              "/tmp",
              "",
              "",
              80,
              24));
      assertInstanceOf(PtyMessage.Ok.class, readControl(control));
      var directDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
      while (listed(control, "alerting-direct").attention().isEmpty()) {
        if (System.nanoTime() > directDeadline) {
          throw new AssertionError("timed out waiting for bell on alerting-direct");
        }
        Thread.sleep(25);
      }
      assertEquals("bell", listed(control, "alerting-direct").attention().kind());
      try (var shown = connect("tok-mady")) {
        PtyWire.write(shown, new PtyMessage.Attach("alerting-direct", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(shown));
        awaitWriterChanged(shown);
        assertEquals(PtyMessage.Attention.NONE, listed(control, "alerting-direct").attention());
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void hostAdvertisesReadsOnWelcomeIgnoresUnknownFramesAfterAuthAndEmitsNonNegativeOffsets()
      throws Exception {
    network =
        PtySessionHost.Network.listening(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), now::get, holders);
    var shim =
        new PtySessionHost.Handoff(
            SdNotify.NONE,
            Map.of(),
            exit ->
                PtyChildShimTest.shim(
                    exit, "sh", "-c", "printf 'READY\\n'; read _; printf 'DONE\\n'", "--"));
    try (var host = startHost(PtySessionHost.Limits.DEFAULTS, shim)) {
      // 1. Pre-auth: an unknown frame type instead of Hello is still refused on Unix and TCP.
      try (var unauth = SocketChannel.open(StandardProtocolFamily.UNIX)) {
        unauth.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
        PtyWire.handshake(unauth, unauth);
        unauth.write(ByteBuffer.allocate(5).putInt(1).put((byte) 99).flip());
        assertThrows(IOException.class, () -> PtyWire.read(unauth));
      }
      try (var unauthTcp = SocketChannel.open(host.tcpAddress().orElseThrow())) {
        PtyWire.handshake(unauthTcp, unauthTcp);
        unauthTcp.write(ByteBuffer.allocate(5).putInt(1).put((byte) 99).flip());
        assertThrows(IOException.class, () -> PtyWire.read(unauthTcp));
      }

      // 2. Unix connection: Welcome advertises HOST_READS; unknown frames (before & after attach,
      // including unsigned type >= 128) are silently ignored without dropping the connection.
      try (var unix = SocketChannel.open(StandardProtocolFamily.UNIX)) {
        unix.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
        var welcomed = assertInstanceOf(PtyMessage.Welcome.class, hello(unix, "tok-uday"));
        assertEquals(host.bootId(), welcomed.hostBootId());
        assertEquals(PtyMessage.Welcome.HOST_READS, welcomed.reads());

        // Send unknown frame types 99 and 200 before Create.
        unix.write(ByteBuffer.allocate(5).putInt(1).put((byte) 99).flip());
        unix.write(ByteBuffer.allocate(9).putInt(5).put((byte) 200).putInt(0xCAFEBABE).flip());
        PtyWire.write(unix, new PtyMessage.Create("m7", List.of(), "/tmp", "beta", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(unix));

        PtyWire.write(unix, new PtyMessage.Attach("m7", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(unix));
        var liveReplay = readReplay(unix);
        assertTrue(liveReplay.begin().offset() >= 0, "live attach offset >= 0: " + liveReplay);
        var seen = new StringBuilder(liveReplay.text());
        var gotInitialWriter = false;
        while (!gotInitialWriter || !seen.toString().contains("READY")) {
          var msg = PtyWire.read(unix);
          if (msg instanceof PtyMessage.WriterChanged wc) {
            assertEquals(new PtyMessage.WriterChanged("uday", true), wc);
            gotInitialWriter = true;
          } else if (msg instanceof PtyMessage.Output o) {
            seen.append(new String(o.bytes(), StandardCharsets.UTF_8));
          } else if (msg instanceof PtyMessage.SessionEnded) {
            throw new AssertionError("session ended before READY and initial writer: " + seen);
          }
        }

        // Send unknown frame type 201 while attached, then toggle Presence and send Input.
        unix.write(ByteBuffer.allocate(7).putInt(3).put((byte) 201).putShort((short) 7).flip());
        PtyWire.write(unix, new PtyMessage.Presence(false));
        assertEquals(new PtyMessage.WriterChanged("", false), awaitWriterChanged(unix));
        PtyWire.write(unix, new PtyMessage.Presence(true));
        assertEquals(new PtyMessage.WriterChanged("uday", true), awaitWriterChanged(unix));
        PtyWire.write(unix, new PtyMessage.Input(1, "go\n".getBytes(StandardCharsets.UTF_8)));
        var frames = drainUntilEnded(unix);
        assertTrue(
            frames.stream().noneMatch(PtyMessage.Err.class::isInstance),
            "unknown frame while attached must not produce Err: " + frames);
        assertTrue(
            frames.stream()
                .filter(PtyMessage.Output.class::isInstance)
                .map(PtyMessage.Output.class::cast)
                .map(o -> new String(o.bytes(), StandardCharsets.UTF_8))
                .anyMatch(s -> s.contains("DONE")),
            "child received input after unknown frame and printed DONE: " + frames);
      }

      // 3. Ended-session attach still emits ReplayBegin.offset >= 0.
      try (var ended = connect("tok-uday")) {
        PtyWire.write(ended, new PtyMessage.Attach("m7", false));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(ended));
        assertInstanceOf(PtyMessage.Resized.class, PtyWire.read(ended));
        var endedBegin = assertInstanceOf(PtyMessage.ReplayBegin.class, PtyWire.read(ended));
        assertTrue(endedBegin.offset() > 0, "ended attach offset > 0: " + endedBegin);
        drainUntilEnded(ended);
      }

      // 4. Ticketed TCP ATTACH connection and Dispatch connection both advertise HOST_READS and
      // ignore unknown frames without tripping ticket bounds or dispatch restrictions.
      try (var unix = connect("tok-uday")) {
        PtyWire.write(unix, new PtyMessage.Create("m7-tcp", List.of(), "/tmp", "beta", "", 80, 24));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(unix));
      }
      var ticket =
          (PtyMessage.Ticket) askTicket("tok-uday", PtyMessage.TicketAction.ATTACH, "m7-tcp");
      try (var tcp = presentTcp(host, ticket.ticket())) {
        var welcomed = assertInstanceOf(PtyMessage.Welcome.class, PtyWire.read(tcp));
        assertEquals(PtyMessage.Welcome.HOST_READS, welcomed.reads());
        tcp.write(ByteBuffer.allocate(6).putInt(2).put((byte) 210).put((byte) 1).flip());
        PtyWire.write(tcp, new PtyMessage.Attach("m7-tcp", true));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(tcp));
        var replay = readReplay(tcp);
        assertTrue(replay.begin().offset() >= 0);
        awaitWriterChanged(tcp);
        tcp.write(ByteBuffer.allocate(5).putInt(1).put((byte) 211).flip());
        PtyWire.write(tcp, new PtyMessage.Detach());
        assertInstanceOf(PtyMessage.Ok.class, readControl(tcp));
      }
      var dispatchToken =
          Files.readString(PtySessionHost.dispatchCredentialOf(dir.resolve("host.sock")));
      try (var dispatch = SocketChannel.open(StandardProtocolFamily.UNIX)) {
        dispatch.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
        var welcomed = assertInstanceOf(PtyMessage.Welcome.class, hello(dispatch, dispatchToken));
        assertEquals(PtyMessage.Welcome.HOST_READS, welcomed.reads());
        dispatch.write(ByteBuffer.allocate(5).putInt(1).put((byte) 255).flip());
        PtyWire.write(dispatch, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
        assertInstanceOf(PtyMessage.Sessions.class, PtyWire.read(dispatch));
      }

      // 5. Malformed frame of a KNOWN type after auth still replies UNSERVED and closes.
      try (var bad = connect("tok-uday")) {
        bad.write(ByteBuffer.allocate(5).putInt(1).put((byte) 3).flip()); // truncated Input
        assertEquals(
            PtySessionHost.UNSERVED,
            assertInstanceOf(PtyMessage.Err.class, PtyWire.read(bad)).message());
        assertThrows(IOException.class, () -> PtyWire.read(bad));
      }
    }
  }

  private static void awaitCwd(SocketChannel channel, String expectedPath) throws IOException {
    while (true) {
      var msg = PtyWire.read(channel);
      if (msg instanceof PtyMessage.Cwd(var path) && path.equals(expectedPath)) {
        return;
      }
    }
  }

  private static List<PtyMessage> drainUntilEnded(SocketChannel channel) throws IOException {
    var frames = new ArrayList<PtyMessage>();
    while (true) {
      var msg = PtyWire.read(channel);
      frames.add(msg);
      if (msg instanceof PtyMessage.SessionEnded) {
        return frames;
      }
    }
  }

  private static PtyMessage.Resized awaitResized(SocketChannel channel) throws IOException {
    while (true) {
      var msg = PtyWire.read(channel);
      if (msg instanceof PtyMessage.Resized resized) {
        return resized;
      }
    }
  }

  private record ReplayCapture(PtyMessage.ReplayBegin begin, String text) {}

  private static ReplayCapture readReplay(SocketChannel channel) throws IOException {
    PtyMessage.ReplayBegin begin = null;
    var out = new java.io.ByteArrayOutputStream();
    while (true) {
      var msg = PtyWire.read(channel);
      if (msg instanceof PtyMessage.ReplayBegin b) {
        begin = b;
      } else if (msg instanceof PtyMessage.Output o && begin != null) {
        out.writeBytes(o.bytes());
      } else if (msg instanceof PtyMessage.ReplayEnd) {
        return new ReplayCapture(begin, out.toString(StandardCharsets.UTF_8));
      }
    }
  }

  private static PtyMessage.WriterChanged awaitWriterChanged(SocketChannel channel)
      throws IOException {
    while (true) {
      var msg = PtyWire.read(channel);
      if (msg instanceof PtyMessage.WriterChanged changed) {
        return changed;
      }
    }
  }
}
