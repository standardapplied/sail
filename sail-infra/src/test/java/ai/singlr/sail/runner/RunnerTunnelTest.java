/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.api.Holdings;
import ai.singlr.sail.commands.RunnerConnectCommand;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadStore;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.LockSupport;
import java.util.function.BooleanSupplier;
import java.util.function.Predicate;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

class RunnerTunnelTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private RunnerStore runners;
  private BlockingQueue<Map<String, Object>> turnEvents;
  private BlockingQueue<RunnerStreamFrame> serverFrames;
  private List<Runnable> onStoreEvent;
  private RunnerRegistry registry;
  private AtomicReference<Instant> now;
  private RunnerTunnelDoor door;
  private String ada;
  private String bob;
  private String admin;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    onStoreEvent = new CopyOnWriteArrayList<>();
    StreamLog.Listener listener = (event, audience) -> onStoreEvent.forEach(Runnable::run);
    var log = new StreamLog(db, listener);
    now = new AtomicReference<>(Instant.parse("2026-12-14T12:00:00Z"));
    InstantSource clock = now::get;
    runners = new RunnerStore(db, log, clock);
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    admin = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    turnEvents = new LinkedBlockingQueue<>();
    serverFrames = new LinkedBlockingQueue<>();
    registry =
        new RunnerRegistry(
            (runnerId, payload) -> turnEvents.add(payload),
            (runnerId, frame) -> serverFrames.add(frame),
            runners::markOffline);
    door =
        new RunnerTunnelDoor(
            new InetSocketAddress("127.0.0.1", 0),
            runners,
            registry,
            Duration.ofSeconds(15),
            Duration.ofSeconds(45),
            Duration.ofSeconds(5),
            16,
            clock);
    door.start();
  }

  @AfterEach
  void tearDown() {
    door.close();
    db.close();
  }

  @Test
  void realLoopbackHandshakeRpcBinaryFramesTurnEventsReconnectAndDisconnectWork() throws Exception {
    var enrolled =
        runners.enroll("hetzner-1", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var runnerId = enrolled.runner().id();
    var clientFrames = new LinkedBlockingQueue<RunnerStreamFrame>();
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);

    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of("incus", true, "zfs", true),
            Duration.ofSeconds(60),
            Duration.ofSeconds(60));
    try (var firstClient =
        new RunnerClient(
            config,
            (method, params) -> {
              if ("fail.me".equals(method)) {
                throw new IllegalStateException("boom");
              }
              return Map.of("echo", params.get("msg"), "method", method);
            },
            clientFrames::add,
            () -> 2)) {
      firstClient.startAsync();
      awaitStoreCondition(
          () ->
              registry.isOnline(runnerId)
                  && runners
                      .findById(runnerId)
                      .filter(r -> "linux".equals(r.os()) && r.activeComputers() == 2)
                      .isPresent());

      var rpcResult =
          registry
              .rpc(runnerId, "runner.echo", Map.of("msg", "hello"), Duration.ofSeconds(5))
              .get(5, TimeUnit.SECONDS);
      assertEquals("hello", rpcResult.get("echo"));

      var rpcError =
          assertThrows(
              ExecutionException.class,
              () ->
                  registry
                      .rpc(runnerId, "fail.me", Map.of(), Duration.ofSeconds(5))
                      .get(5, TimeUnit.SECONDS));
      assertEquals("boom", rpcError.getCause().getMessage());

      firstClient.sendTurnEvent(Map.of("session", "s1", "kind", "text", "text", "working"));
      var heardEvent = turnEvents.poll(5, TimeUnit.SECONDS);
      assertEquals("working", heardEvent.get("text"));

      var openFrame =
          new RunnerStreamFrame(
              RunnerStreamFrame.Op.OPEN, 7, "pty".getBytes(StandardCharsets.UTF_8));
      registry.sendBinary(runnerId, openFrame);
      var receivedOnClient = clientFrames.poll(5, TimeUnit.SECONDS);
      assertEquals(RunnerStreamFrame.Op.OPEN, receivedOnClient.op());
      assertEquals(7, receivedOnClient.streamId());
      assertArrayEquals("pty".getBytes(StandardCharsets.UTF_8), receivedOnClient.payloadCopy());

      var dataFrame =
          new RunnerStreamFrame(
              RunnerStreamFrame.Op.DATA, 7, "ls\n".getBytes(StandardCharsets.UTF_8));
      firstClient.sendBinary(dataFrame);
      var receivedOnServer = serverFrames.poll(5, TimeUnit.SECONDS);
      assertEquals(RunnerStreamFrame.Op.DATA, receivedOnServer.op());
      assertEquals(7, receivedOnServer.streamId());
      assertArrayEquals("ls\n".getBytes(StandardCharsets.UTF_8), receivedOnServer.payloadCopy());

      var firstSession = registry.get(runnerId).orElseThrow();
      try (var secondClient =
          new RunnerClient(
              config, (method, params) -> Map.of("from", "second"), frame -> {}, () -> 3)) {
        secondClient.startAsync();
        awaitStoreCondition(
            () ->
                registry.get(runnerId).map(s -> s != firstSession).orElse(false)
                    && runners.findById(runnerId).orElseThrow().activeComputers() == 3);
        assertFalse(firstSession.isOpen(), "superseded session closes cleanly");
        assertTrue(registry.isOnline(runnerId), "runner stays online after superseding reconnect");
        var secondReply =
            registry
                .rpc(runnerId, "ping", Map.of(), Duration.ofSeconds(5))
                .get(5, TimeUnit.SECONDS);
        assertEquals("second", secondReply.get("from"));

        var stuckClient = new LinkedBlockingQueue<String>();
        var releaseHang = new CountDownLatch(1);
        var hangExited = new CountDownLatch(1);
        try (var hangingClient =
            new RunnerClient(
                config,
                (method, params) -> {
                  stuckClient.add(method);
                  try {
                    releaseHang.await(10, TimeUnit.SECONDS);
                  } finally {
                    hangExited.countDown();
                  }
                  return Map.of();
                },
                frame -> {},
                () -> 1)) {
          hangingClient.startAsync();
          awaitStoreCondition(
              () ->
                  registry.get(runnerId).isPresent()
                      && runners.findById(runnerId).orElseThrow().activeComputers() == 1);
          var inFlight = registry.rpc(runnerId, "hang", Map.of(), Duration.ofSeconds(10));
          assertEquals("hang", stuckClient.poll(5, TimeUnit.SECONDS));
          registry.disconnect(runnerId, "revoked");
          assertThrows(ExecutionException.class, () -> inFlight.get(5, TimeUnit.SECONDS));
        } finally {
          releaseHang.countDown();
          assertTrue(hangExited.await(5, TimeUnit.SECONDS));
        }
      }
    }
    awaitStoreCondition(
        () -> runners.findById(runnerId).orElseThrow().status() == RunnerStore.Status.OFFLINE);
  }

  @Test
  void handshakeRejectsQueryStringTokensBadAuthAndWrongPath() throws Exception {
    var enrolled = runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 2, ada).value();

    assertTrue(
        rawUpgrade(
                "GET /v1/runner/connect?token=" + enrolled.token() + " HTTP/1.1", enrolled.token())
            .startsWith("HTTP/1.1 400 "),
        "query string tokens are forbidden");
    assertTrue(
        rawUpgrade("GET /v1/runner/connect HTTP/1.1", "invalid-token").startsWith("HTTP/1.1 401 "));
    assertTrue(rawUpgrade("GET /v1/runner/connect HTTP/1.1", null).startsWith("HTTP/1.1 401 "));
    assertTrue(rawUpgrade("GET /v1/wrong HTTP/1.1", enrolled.token()).startsWith("HTTP/1.1 404 "));
    assertTrue(
        rawUpgrade("POST /v1/runner/connect HTTP/1.1", enrolled.token())
            .startsWith("HTTP/1.1 405 "));

    runners.revoke(enrolled.runner().id());
    assertTrue(
        rawUpgrade("GET /v1/runner/connect HTTP/1.1", enrolled.token()).startsWith("HTTP/1.1 401 "),
        "revoked runner token is rejected");
  }

  @Test
  void deadPeerReaperAbortsStaleSessionsAndRunLoopCloseInterruptsBackoff() throws Exception {
    var enrolled =
        runners.enroll("node-stale", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin).value();
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of(),
            Duration.ofSeconds(60),
            Duration.ofSeconds(60));
    try (var client = new RunnerClient(config, (m, p) -> Map.of(), frame -> {}, () -> 0)) {
      client.startAsync();
      awaitStoreCondition(() -> registry.isOnline(enrolled.runner().id()));
      var session = registry.get(enrolled.runner().id()).orElseThrow();
      now.set(now.get().plusSeconds(46));
      door.reapAndPing();
      assertFalse(session.isOpen(), "stale peer past 45s timeout is reaped");
    }

    var unreachable =
        new RunnerClient.Config(
            URI.create("ws://127.0.0.1:1/v1/runner/connect"),
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of(),
            Duration.ofSeconds(30),
            Duration.ofSeconds(60));
    var exited = new CountDownLatch(1);
    var failingClient = new RunnerClient(unreachable, (m, p) -> Map.of(), frame -> {}, () -> 0);
    var runner =
        Thread.ofVirtual()
            .start(
                () -> {
                  failingClient.runLoop();
                  exited.countDown();
                });
    TimeUnit.MILLISECONDS.sleep(50);
    failingClient.close();
    assertTrue(
        exited.await(5, TimeUnit.SECONDS),
        "close() interrupts direct runLoop() backoff sleep on SIGTERM");
    runner.join(1000);
  }

  @Test
  void compositeComputerMakerSchedulesPoolHandlesEndsHoldingsAndEnforcesPersonalMacOwnerGate()
      throws Exception {
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var channels = new ChannelStore(db, log);
    var threads = new ThreadStore(db, log);
    var ch = channels.createChannel(ada, "c-comp", "eng").value();
    channels.addMember(ada, ch.id(), bob);
    channels.addMember(ada, ch.id(), admin);
    var adaThread =
        threads
            .createThread(
                ada, ch.id(), "t-ada", "Ada", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var bobThread =
        threads
            .createThread(
                bob, ch.id(), "t-bob", "Bob", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var adminThread =
        threads
            .createThread(
                admin, ch.id(), "t-adm", "Admin", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var localCount = new AtomicInteger();
    var composite =
        new CompositeComputerMaker(
            new StubComputerMaker(localCount), runners, registry, Duration.ofSeconds(5));

    assertEquals(
        "local-v1",
        composite.bringUp(
            new ComputerMaker.Place("app", "ws-local"), adaThread.id(), "Ada", false));
    assertEquals(1, localCount.get(), "falls back to local box Incus when no cloud runners exist");

    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?, 'app', 'ws-cloud', 'starting', 0, ?)",
        adaThread.id(),
        now.get());
    var busy = runners.enroll("node-busy", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin).value();
    var light = runners.enroll("node-light", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin).value();
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var deleteCalls = new AtomicInteger();
    var stopCalls = new AtomicInteger();
    var failBringUp = new AtomicReference<>(true);
    try (var busyClient = connectStub(endpoint, busy.token(), "cloud_incus", 5, "busy-v1");
        var lightClient =
            new RunnerClient(
                new RunnerClient.Config(
                    endpoint,
                    light.token(),
                    "cloud_incus",
                    "linux",
                    "amd64",
                    Map.of(),
                    Duration.ofSeconds(60),
                    Duration.ofSeconds(60)),
                (method, params) ->
                    switch (method) {
                      case "computer.bring_up" -> {
                        if (failBringUp.getAndSet(false)) {
                          throw new IllegalStateException("transient-launch-error");
                        }
                        yield Map.of("template_version", "light-v2");
                      }
                      case "computer.stop" -> {
                        stopCalls.incrementAndGet();
                        yield Map.of();
                      }
                      case "computer.holdings" ->
                          Map.of(
                              "repositories",
                              List.of(
                                  Map.of(
                                      "path",
                                      "workspace/app",
                                      "missing",
                                      false,
                                      "uncommitted",
                                      Map.of("shown", List.of("README.md"), "count", 1),
                                      "untracked",
                                      Map.of("shown", List.of(), "count", 0),
                                      "stashes",
                                      Map.of("shown", List.of(), "count", 0),
                                      "unpushed",
                                      Map.of("shown", List.of(), "count", 0),
                                      "digest",
                                      "abc")));
                      case "computer.delete" -> {
                        deleteCalls.incrementAndGet();
                        yield Map.of();
                      }
                      case "computer.rest" -> Map.of("stopped", true);
                      case "computer.retire" -> Map.of("kept_why", "UNKNOWN_REASON");
                      default -> Map.of();
                    },
                frame -> {},
                () -> 1)) {
      lightClient.startAsync();
      awaitStoreCondition(
          () ->
              registry.isOnline(busy.runner().id())
                  && registry.isOnline(light.runner().id())
                  && runners.findById(busy.runner().id()).orElseThrow().activeComputers() == 5
                  && runners.findById(light.runner().id()).orElseThrow().activeComputers() == 1);

      var place = new ComputerMaker.Place("app", "ws-cloud");
      assertThrows(IOException.class, () -> composite.bringUp(place, adaThread.id(), "Ada", false));
      assertEquals(
          Optional.empty(),
          runners.runnerOfThread(adaThread.id()),
          "failed initial bring_up does not persist a sticky runner_id");

      var version = composite.bringUp(place, adaThread.id(), "Ada", false);
      assertEquals("light-v2", version, "scheduler picks node with lowest active_computers");
      assertEquals(Optional.of(light.runner().id()), runners.runnerOfThread(adaThread.id()));

      var whose = new ComputerMaker.Whose(adaThread.id(), null);
      composite.ends().stop(place, whose);
      assertEquals(1, stopCalls.get());
      var holdings = composite.ends().holdings(place, whose);
      assertEquals(1, holdings.repositories().size());
      assertEquals("workspace/app", holdings.repositories().getFirst().path());
      assertEquals(1L, holdings.repositories().getFirst().uncommitted().count());
      assertThrows(
          ComputerMaker.Unconfirmed.class,
          () -> composite.ends().delete(place, whose, seen -> false));
      assertEquals(0, deleteCalls.get());
      composite.ends().delete(place, whose, seen -> seen.repositories().size() == 1);
      assertEquals(1, deleteCalls.get());

      assertTrue(composite.rest(place, adaThread.id()));
      var kept = composite.retire(place, adaThread.id()).orElseThrow();
      assertEquals(ComputerMaker.Why.UNREAD, kept.why());
    }

    assertTrue(
        RunnerRpc.parseHoldings(Map.of()).unread().isPresent(),
        "missing repositories fails closed as unread");
    assertTrue(
        RunnerRpc.parseHoldings(Map.of("repositories", List.of("bad"))).unread().isPresent(),
        "malformed repository fails closed as unread");

    var adaMac = runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
            + " runner_id) VALUES (?, 'app', 'ws-bob', 'running', 0, ?, ?)",
        bobThread.id(),
        now.get(),
        adaMac.runner().id());
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
            + " runner_id) VALUES (?, 'app', 'ws-adm', 'running', 0, ?, ?)",
        adminThread.id(),
        now.get(),
        adaMac.runner().id());
    try (var macClient = connectStub(endpoint, adaMac.token(), "personal_mac", 0, "mac-v1")) {
      awaitStoreCondition(() -> registry.isOnline(adaMac.runner().id()));
      assertThrows(
          MessagingRefusedException.class,
          () ->
              composite.bringUp(
                  new ComputerMaker.Place("app", "ws-bob"), bobThread.id(), "Bob", false),
          "non-owner cannot start a computer on ada's personal_mac");
      assertThrows(
          MessagingRefusedException.class,
          () ->
              composite.bringUp(
                  new ComputerMaker.Place("app", "ws-adm"), adminThread.id(), "Admin", false),
          "admin cannot start a computer on ada's personal_mac");
    }
  }

  @Test
  void hybridChatOfThreadRoutesRemoteTurnsIncludingAnswerAndBlocksNullAndNonOwnerOnPersonalMac()
      throws Exception {
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var channels = new ChannelStore(db, log);
    var threads = new ThreadStore(db, log);
    var ch = channels.createChannel(ada, "c-chat", "eng").value();
    var adaThread =
        threads
            .createThread(
                ada, ch.id(), "t-mac", "Mac", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var localCalls = new AtomicInteger();
    var localDelegate =
        new HybridChatOfThread.LocalDelegate() {
          @Override
          public String open(
              String threadId,
              String ownerId,
              String project,
              String workspace,
              String harness,
              boolean stored) {
            localCalls.incrementAndGet();
            return "local-session";
          }

          @Override
          public void say(String session, String text, String clientId) {
            localCalls.incrementAndGet();
          }

          @Override
          public void answer(String session, String requestId, ChatWire.Reply reply) {
            localCalls.incrementAndGet();
          }

          @Override
          public boolean stop(String session) {
            localCalls.incrementAndGet();
            return true;
          }

          @Override
          public void end(String session) {
            localCalls.incrementAndGet();
          }
        };
    var hybrid = new HybridChatOfThread(localDelegate, runners, registry, Duration.ofSeconds(5));
    var ownerCtx =
        new HybridChatOfThread.Context(adaThread.id(), ada, ada, ThreadAgents.Direct.OWNER);
    assertEquals("local-session", hybrid.open(ownerCtx, "app", "ws", "claude-code", true));
    assertEquals(1, localCalls.get());

    var adaMac = runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
            + " runner_id) VALUES (?, 'app', 'ws-mac', 'running', 0, ?, ?)",
        adaThread.id(),
        now.get(),
        adaMac.runner().id());

    var answered = new AtomicInteger();
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    try (var macClient =
        new RunnerClient(
            new RunnerClient.Config(
                endpoint,
                adaMac.token(),
                "personal_mac",
                "darwin",
                "aarch64",
                Map.of(),
                Duration.ofSeconds(60),
                Duration.ofSeconds(60)),
            (method, params) ->
                switch (method) {
                  case "turn.open" -> Map.of("session", "remote-sess-1");
                  case "turn.answer" -> {
                    answered.incrementAndGet();
                    yield Map.of("ok", true);
                  }
                  case "turn.stop" -> Map.of("stopping", true);
                  default -> Map.of("ok", true);
                },
            frame -> {},
            () -> 0)) {
      macClient.startAsync();
      awaitStoreCondition(() -> registry.isOnline(adaMac.runner().id()));

      var session = hybrid.open(ownerCtx, "app", "ws-mac", "claude-code", true);
      assertEquals("remote-sess-1", session);
      hybrid.say(ownerCtx, session, "hello", "cl-1");
      hybrid.answer(
          ownerCtx, session, "req-1", new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()));
      assertEquals(1, answered.get());

      var nullActorCtx =
          new HybridChatOfThread.Context(adaThread.id(), ada, null, ThreadAgents.Direct.OWNER);
      assertThrows(
          MessagingRefusedException.class,
          () -> hybrid.open(nullActorCtx, "app", "ws-mac", "claude-code", true),
          "null actor is rejected on open for personal_mac");
      assertThrows(
          MessagingRefusedException.class,
          () -> hybrid.say(nullActorCtx, session, "spoof", "cl-null"),
          "null actor is rejected on say for personal_mac");
      assertThrows(
          MessagingRefusedException.class,
          () ->
              hybrid.answer(
                  nullActorCtx,
                  session,
                  "req-2",
                  new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())),
          "null actor is rejected on answer for personal_mac");
      assertTrue(hybrid.stop(nullActorCtx, session), "system null actor may stop");
      hybrid.end(nullActorCtx, session);

      var participantsCtx =
          new HybridChatOfThread.Context(
              adaThread.id(), ada, ada, ThreadAgents.Direct.PARTICIPANTS);
      assertThrows(
          MessagingRefusedException.class,
          () -> hybrid.open(participantsCtx, "app", "ws-mac", "claude-code", true),
          "personal_mac forbids direct_effective=participants");

      var bobCtx =
          new HybridChatOfThread.Context(adaThread.id(), ada, bob, ThreadAgents.Direct.OWNER);
      assertThrows(
          MessagingRefusedException.class,
          () -> hybrid.say(bobCtx, session, "hijack", "cl-2"),
          "non-owner cannot direct agent on ada's personal_mac");

      var adminCtx =
          new HybridChatOfThread.Context(adaThread.id(), ada, admin, ThreadAgents.Direct.OWNER);
      assertThrows(
          MessagingRefusedException.class,
          () -> hybrid.say(adminCtx, session, "admin-hijack", "cl-3"),
          "admin cannot direct agent on ada's personal_mac");
      assertThrows(
          MessagingRefusedException.class,
          () -> hybrid.stop(adminCtx, session),
          "admin cannot stop session on ada's personal_mac");

      assertThrows(
          MessagingRefusedException.class,
          () -> HybridChatOfThread.enforceTerminalAccess(adaMac.runner(), ada, admin));
      assertThrows(
          MessagingRefusedException.class,
          () -> HybridChatOfThread.enforceTerminalAccess(adaMac.runner(), ada, bob));
      assertThrows(
          MessagingRefusedException.class,
          () -> HybridChatOfThread.enforceTerminalAccess(adaMac.runner(), ada, null));
      HybridChatOfThread.enforceTerminalAccess(adaMac.runner(), ada, ada);
    }
  }

  @Test
  void runnerConnectCommandDryRunValidatesTokenFile() throws Exception {
    var tokenFile = tempDir.resolve("runner.token");
    Files.writeString(tokenFile, "sail_run_secret\n");
    var code =
        new CommandLine(new RunnerConnectCommand())
            .execute(
                "--url",
                "https://sail.example.com",
                "--token-file",
                tokenFile.toString(),
                "--kind",
                "personal_mac",
                "--dry-run");
    assertEquals(0, code);
  }

  private RunnerClient connectStub(
      URI endpoint, String token, String kind, int active, String version) {
    var client =
        new RunnerClient(
            new RunnerClient.Config(
                endpoint,
                token,
                kind,
                "linux",
                "amd64",
                Map.of(),
                Duration.ofSeconds(60),
                Duration.ofSeconds(60)),
            (method, params) ->
                switch (method) {
                  case "computer.bring_up" -> Map.of("template_version", version);
                  case "computer.rest" -> Map.of("stopped", true);
                  default -> Map.of();
                },
            frame -> {},
            () -> active);
    client.startAsync();
    return client;
  }

  private String rawUpgrade(String requestLine, String bearer) throws IOException {
    try (var socket = new Socket("127.0.0.1", door.port())) {
      socket.setSoTimeout(5000);
      var sb = new StringBuilder();
      sb.append(requestLine).append("\r\n");
      sb.append("Host: 127.0.0.1\r\n");
      sb.append("Upgrade: websocket\r\n");
      sb.append("Connection: Upgrade\r\n");
      sb.append("Sec-WebSocket-Version: 13\r\n");
      sb.append("Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n");
      if (bearer != null) {
        sb.append("Authorization: Bearer ").append(bearer).append("\r\n");
      }
      sb.append("\r\n");
      socket.getOutputStream().write(sb.toString().getBytes(StandardCharsets.US_ASCII));
      socket.getOutputStream().flush();
      var buf = new byte[512];
      var read = socket.getInputStream().read(buf);
      return read < 0 ? "" : new String(buf, 0, read, StandardCharsets.US_ASCII);
    }
  }

  @Test
  void runUpgradeFlushes101BeforeAnyConcurrentPingFrame() throws Exception {
    var enrolled =
        runners.enroll("upgrade-race", RunnerStore.Kind.CLOUD_INCUS, null, 4, admin).value();
    var wire = new ByteArrayOutputStream();
    var session =
        new RunnerSession(
            enrolled.runner(), wire, () -> {}, now::get, new RunnerSession.Callbacks() {});

    assertFalse(session.runUpgrade(() -> false, "dGhlIHNhbXBsZSBub25jZQ=="));
    assertEquals(0, wire.size());

    var pingError = new AtomicReference<Throwable>();
    var pingThreadRef = new AtomicReference<Thread>();
    assertTrue(
        session.runUpgrade(
            () -> {
              var pingThread =
                  Thread.ofPlatform()
                      .start(
                          () -> {
                            try {
                              session.sendPing("hi".getBytes(StandardCharsets.UTF_8));
                            } catch (Throwable t) {
                              pingError.set(t);
                            }
                          });
              pingThreadRef.set(pingThread);
              var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
              while (pingThread.getState() != Thread.State.BLOCKED
                  && System.nanoTime() < deadline) {
                LockSupport.parkNanos(1_000_000L);
              }
              assertEquals(Thread.State.BLOCKED, pingThread.getState());
              return true;
            },
            "dGhlIHNhbXBsZSBub25jZQ=="));
    pingThreadRef.get().join(5000);
    assertNull(pingError.get());

    var raw = wire.toByteArray();
    var asLatin1 = new String(raw, StandardCharsets.ISO_8859_1);
    assertTrue(asLatin1.startsWith("HTTP/1.1 101 Switching Protocols\r\n"));
    var headerEnd = asLatin1.indexOf("\r\n\r\n");
    assertTrue(headerEnd > 0);
    var afterHeaders = new ByteArrayInputStream(raw, headerEnd + 4, raw.length - (headerEnd + 4));
    var receivedPing = new AtomicReference<WebSocketCodec.Frame>();
    var frame = WebSocketCodec.readFrame(afterHeaders, false, receivedPing::set);
    assertNull(frame);
    assertEquals(WebSocketCodec.OP_PING, receivedPing.get().opcode());
    assertArrayEquals("hi".getBytes(StandardCharsets.UTF_8), receivedPing.get().payload());
  }

  @Test
  void immediateRpcRightAfterUpgradeNeverDropsResponseBeforeConnectOnceResumes() throws Exception {
    // Deterministically verify RunnerFrameListener registers the opened socket before request(1),
    // and aborts without requesting frames when rejected (closed client).
    var events = new CopyOnWriteArrayList<String>();
    var rejectedLatch = new CountDownLatch(1);
    var rejectedListener =
        new RunnerFrameListener(ws -> false, rejectedLatch, (ws, t) -> {}, f -> {});
    var fakeWs =
        (java.net.http.WebSocket)
            java.lang.reflect.Proxy.newProxyInstance(
                java.net.http.WebSocket.class.getClassLoader(),
                new Class<?>[] {java.net.http.WebSocket.class},
                (proxy, method, args) -> {
                  events.add(method.getName());
                  return null;
                });
    rejectedListener.onOpen(fakeWs);
    assertEquals(0, rejectedLatch.getCount());
    assertEquals(List.of("abort"), events);

    events.clear();
    var acceptedListener =
        new RunnerFrameListener(
            ws -> {
              events.add("register");
              return true;
            },
            new CountDownLatch(1),
            (ws, t) -> {},
            f -> {});
    acceptedListener.onOpen(fakeWs);
    assertEquals(List.of("register", "request"), events);

    // Real loopback: spin-poll registry.isOnline() directly (without waiting for onHello store
    // events) so RPC fires immediately after HTTP 101 across 20 consecutive connects.
    var enrolled = runners.enroll("fast-rpc", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin).value();
    var runnerId = enrolled.runner().id();
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of(),
            Duration.ofSeconds(60),
            Duration.ofSeconds(60));
    for (var i = 0; i < 20; i++) {
      var seq = i;
      try (var client =
          new RunnerClient(
              config, (method, params) -> Map.of("seq", params.get("seq")), frame -> {}, () -> 0)) {
        client.startAsync();
        awaitDirectly(() -> registry.isOnline(runnerId));
        var reply =
            registry
                .rpc(runnerId, "fast.ping", Map.of("seq", seq), Duration.ofSeconds(3))
                .get(3, TimeUnit.SECONDS);
        assertEquals(seq, ((Number) reply.get("seq")).intValue());
      }
      awaitDirectly(() -> !registry.isOnline(runnerId));
    }
  }

  private static void awaitDirectly(BooleanSupplier condition) {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (!condition.getAsBoolean()) {
      if (System.nanoTime() > deadline) {
        throw new AssertionError("Timed out waiting for runner registry state.");
      }
      LockSupport.parkNanos(100_000L);
    }
  }

  private void awaitStoreCondition(BooleanSupplier condition) throws InterruptedException {
    var latch = new CountDownLatch(1);
    Runnable check =
        () -> {
          if (condition.getAsBoolean()) {
            latch.countDown();
          }
        };
    onStoreEvent.add(check);
    try {
      check.run();
      assertTrue(latch.await(5, TimeUnit.SECONDS), "Timed out waiting for runner store event.");
    } finally {
      onStoreEvent.remove(check);
    }
  }

  private static final class StubComputerMaker implements ComputerMaker {
    private final AtomicInteger calls;

    private StubComputerMaker(AtomicInteger calls) {
      this.calls = calls;
    }

    @Override
    public boolean hasProject(String project) {
      return true;
    }

    @Override
    public Readiness readiness(String project) {
      return new Ready("local-v1");
    }

    @Override
    public String bringUp(Place place, String threadId, String title, boolean shared) {
      calls.incrementAndGet();
      return "local-v1";
    }

    @Override
    public Seen seen() {
      return new Seen(Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty());
    }

    @Override
    public Ends ends() {
      return new Ends() {
        @Override
        public void stop(Place place, Whose whose) {}

        @Override
        public Holdings holdings(Place place, Whose whose) {
          return new Holdings(List.of(), Optional.empty());
        }

        @Override
        public void delete(Place place, Whose whose, Predicate<Holdings> confirmed) {}
      };
    }

    @Override
    public boolean rest(Place place, String threadId) {
      return true;
    }

    @Override
    public Optional<Kept> retire(Place place, String threadId) {
      return Optional.empty();
    }
  }
}
