/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.runner.WebSocketHandshake;
import ai.singlr.sail.store.ActiveChannelThreads;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * API-layer tests for B2-3 Multi-Host Runner Parity covering explicit {@code runner_id} targeting
 * on thread creation and computer start, additive {@code runner_id}/{@code runner_name}/{@code
 * runner_kind} wire fields, {@link RemoteChatItemParser}, {@link RemoteTurnIngest} ownership &
 * reconnect reconciliation, remote {@link ThreadWorkspaces#holder}, and remote
 * terminal/files/sign-in endpoints.
 */
class RemoteRunnerApiParityTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private MessagingRouter.Stores stores;
  private RunnerRegistry registry;
  private RunnerTunnelDoor door;
  private RemoteTerminalRelay relay;
  private String ada;
  private String bob;
  private String admin;
  private String channelId;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    InstantSource clock = () -> Instant.parse("2026-12-20T12:00:00Z");
    stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
    ada = stores.fdes().add("ada", "Ada", "ada@example.com", "member").id();
    bob = stores.fdes().add("bob", "Bob", "bob@example.com", "member").id();
    admin = stores.fdes().add("admin", "Admin", "admin@example.com", "admin").id();
    channelId = stores.channels().createChannel(ada, "ch-1", "eng").value().id();
    stores.channels().addMember(ada, channelId, bob);
    db.execute(
        "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'acme')", channelId);
    registry = RunnerRegistry.defaultSinks(stores.runners()::markOffline);
    door =
        new RunnerTunnelDoor(
            new InetSocketAddress("127.0.0.1", 0),
            stores.runners(),
            registry,
            Duration.ofSeconds(15),
            Duration.ofSeconds(45),
            Duration.ofSeconds(5),
            16,
            clock);
    door.start();
    relay = new RemoteTerminalRelay(registry, new InetSocketAddress("127.0.0.1", door.port()));
  }

  @AfterEach
  void tearDown() {
    door.close();
    db.close();
  }

  @Test
  void remoteChatItemParserHandlesAllVariantsAndNullsCleanly() {
    assertNull(RemoteChatItemParser.parse(null));
    assertNull(RemoteChatItemParser.parse(Map.of()));
    assertNull(RemoteChatItemParser.parse(Map.of("type", "unknown_kind")));

    var msg =
        assertInstanceOf(
            ChatWire.Message.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type", "message",
                    "text", "hi",
                    "queued", false,
                    "client_id", "c1",
                    "attachments", List.of("a.txt"))));
    assertEquals("hi", msg.text());
    assertEquals("c1", msg.clientId());

    assertInstanceOf(
        ChatItem.Text.class,
        RemoteChatItemParser.parse(Map.of("type", "text", "text", "hello", "new_paragraph", true)));
    var tool =
        assertInstanceOf(
            ChatItem.Tool.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type",
                    "tool",
                    "id",
                    "t1",
                    "kind",
                    "command",
                    "words",
                    "run",
                    "detail",
                    Map.of("type", "command", "line", "ls"))));
    assertInstanceOf(ChatItem.Detail.Command.class, tool.detail());
    assertInstanceOf(
        ChatItem.Tool.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "tool",
                "id",
                "t2",
                "kind",
                "edit",
                "words",
                "edit",
                "detail",
                Map.of(
                    "type",
                    "edit",
                    "changes",
                    List.of(Map.of("kind", "add", "path", "a.java", "after", "x"))))));
    assertInstanceOf(
        ChatItem.Tool.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "tool",
                "id",
                "t3",
                "kind",
                "read",
                "words",
                "read",
                "detail",
                Map.of("type", "read", "path", "a.java"))));
    assertInstanceOf(
        ChatItem.Tool.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "tool",
                "id",
                "t4",
                "kind",
                "search",
                "words",
                "search",
                "detail",
                Map.of("type", "search", "what", "foo", "where", "src"))));
    assertInstanceOf(
        ChatItem.Tool.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "tool",
                "id",
                "t5",
                "kind",
                "fetch",
                "words",
                "fetch",
                "detail",
                Map.of("type", "fetch", "address", "https://example.com"))));
    assertInstanceOf(
        ChatItem.Tool.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "tool",
                "id",
                "t6",
                "kind",
                "other",
                "words",
                "other",
                "detail",
                Map.of("type", "other", "name", "custom", "input", "{}"))));
    assertInstanceOf(
        ChatItem.ToolDone.class,
        RemoteChatItemParser.parse(
            Map.of("type", "tool_done", "id", "t1", "output", "ok", "failed", false)));
    assertInstanceOf(
        ChatItem.Permission.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "permission",
                "id",
                "p1",
                "kind",
                "command",
                "words",
                "run rm",
                "always",
                List.of(Map.of("words", List.of("Allow always"))))));
    assertInstanceOf(
        ChatItem.Question.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "question",
                "id",
                "q1",
                "questions",
                List.of(
                    Map.of(
                        "question",
                        "Pick one",
                        "choices",
                        List.of(Map.of("label", "A", "about", "first")))))));
    assertInstanceOf(
        ChatItem.Plan.class,
        RemoteChatItemParser.parse(Map.of("type", "plan", "id", "pl1", "plan", "steps")));
    assertInstanceOf(
        ChatItem.Withdrawn.class,
        RemoteChatItemParser.parse(Map.of("type", "withdrawn", "id", "p1")));
    assertInstanceOf(
        ChatWire.Answered.class,
        RemoteChatItemParser.parse(
            Map.of(
                "type",
                "answered",
                "request",
                "q1",
                "decision",
                "answer",
                "answers",
                List.of(Map.of("question", "Pick one", "chosen", List.of("A"))))));
    assertInstanceOf(
        ChatItem.TurnEnded.class,
        RemoteChatItemParser.parse(
            Map.of("type", "turn_ended", "cost_usd", 0.05, "tokens_in", 100, "tokens_out", 50)));
    assertInstanceOf(
        ChatItem.Failed.class,
        RemoteChatItemParser.parse(Map.of("type", "failed", "words", "oops")));
    assertInstanceOf(
        ChatItem.Interrupted.class, RemoteChatItemParser.parse(Map.of("type", "interrupted")));
    assertInstanceOf(
        ChatItem.SignedOut.class, RemoteChatItemParser.parse(Map.of("type", "signed_out")));
    assertInstanceOf(
        ChatWire.Told.class, RemoteChatItemParser.parse(Map.of("type", "told", "text", "note")));
    assertInstanceOf(
        ChatItem.ModelChanged.class,
        RemoteChatItemParser.parse(Map.of("type", "model_changed", "model", "sonnet")));
    assertInstanceOf(
        ChatItem.ModeChanged.class,
        RemoteChatItemParser.parse(Map.of("type", "mode_changed", "mode", "default")));
  }

  @Test
  void remoteTurnIngestEnforcesOwnershipDeduplicatesAndReconciles() throws Exception {
    var enrolled =
        stores.runners().enroll("hetzner-a", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var other =
        stores.runners().enroll("hetzner-b", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var runnerId = enrolled.runner().id();
    var thread =
        stores
            .threads()
            .createThread(ada, channelId, "t-ing", "Ingest", "hi", null, null, null)
            .value();
    stores.computers().begin(ada, thread.id(), List.of("ws-ing"), 4, true, runnerId);

    var chatStore = new ChatStore(db);
    chatStore.open(
        new ChatStore.Chat(
            "sess-ing",
            ada,
            "acme",
            "ws-ing",
            "claude-code",
            "default",
            true,
            null,
            false,
            false,
            0,
            Instant.parse("2026-12-20T12:00:00Z"),
            null,
            thread.id(),
            null));
    var chatLogs = new ChatLogs(chatStore, ChatTiming.real());
    var finishedRef = new AtomicReference<String>();
    var ingest =
        new RemoteTurnIngest(
            chatStore,
            chatLogs,
            stores.runners(),
            registry,
            (r, t) -> finishedRef.set(r + ":" + t));

    // Spoofed event from wrong runner is silently rejected
    ingest.onTurnEvent(
        other.runner().id(),
        Map.of(
            "session",
            "sess-ing",
            "seq",
            1L,
            "item",
            Map.of("type", "message", "text", "spoof", "client_id", "c-spoof")));
    assertTrue(chatStore.after("sess-ing", 0, 10).isEmpty());

    // Valid runner events open turn, append text, deduplicate replay, and end turn
    ingest.onTurnEvent(
        runnerId,
        Map.of(
            "session",
            "sess-ing",
            "seq",
            1L,
            "item",
            Map.of("type", "message", "text", "hello", "client_id", "c-1")));
    ingest.onTurnEvent(
        runnerId,
        Map.of(
            "session",
            "sess-ing",
            "seq",
            1L,
            "item",
            Map.of("type", "message", "text", "duplicate", "client_id", "c-1")));
    ingest.onTurnEvent(
        runnerId,
        Map.of(
            "session",
            "sess-ing",
            "seq",
            2L,
            "item",
            Map.of("type", "text", "text", "world", "new_paragraph", false)));
    ingest.onTurnEvent(
        runnerId,
        Map.of(
            "session",
            "sess-ing",
            "seq",
            3L,
            "item",
            Map.of("type", "turn_ended", "tokens_in", 10, "tokens_out", 20)));
    assertEquals(runnerId + ":" + thread.id(), finishedRef.get());
    assertEquals(3, chatStore.after("sess-ing", 0, 20).size());

    // Reconnect reconcile pulls missed item via turn.items RPC
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of(),
            Duration.ofSeconds(30),
            Duration.ofSeconds(30));
    try (var client =
        new RunnerClient(
            config,
            (method, params) -> {
              if ("turn.items".equals(method)) {
                return Map.of(
                    "items", List.of(Map.of("seq", 4L, "type", "told", "text", "caught up")));
              }
              return Map.of("ok", true);
            },
            frame -> {},
            () -> 0)) {
      client.startAsync();
      awaitOnline(runnerId);
      ingest.reconcile(runnerId);
      var all = chatStore.after("sess-ing", 0, 20);
      assertEquals(4, all.size());
      assertTrue(all.getLast().payload().contains("caught up"));
    }
    ingest.forgetSession("sess-ing");
  }

  @Test
  void explicitRunnerTargetingWireFieldsRemoteHolderAndTerminalEndpointsWork() throws Exception {
    var cloud =
        stores.runners().enroll("hetzner-2", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var macAda =
        stores.runners().enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value();

    // Personal Mac visibility: Ada can use it, Bob and Admin get 404
    assertEquals(
        macAda.runner().id(), stores.runners().requireUsableBy(ada, macAda.runner().id()).id());
    assertThrows(
        MessagingNotFoundException.class,
        () -> stores.runners().requireUsableBy(bob, macAda.runner().id()));
    assertThrows(
        MessagingNotFoundException.class,
        () -> stores.runners().requireUsableBy(admin, macAda.runner().id()));

    // Request parsers accept runner_id and reject blank/unknown fields
    var parsedCreate =
        MessagingRequest.createThread(
            Map.of(
                "client_id", "c1",
                "text", "hello",
                "runner_id", cloud.runner().id()));
    assertEquals(cloud.runner().id(), parsedCreate.runnerId());
    assertEquals(
        macAda.runner().id(),
        MessagingRequest.optionalString(Map.of("runner_id", macAda.runner().id()), "runner_id"));
    assertNull(MessagingRequest.optionalString(Map.of(), "runner_id"));

    // Pinning computer to cloud runner surfaces runner_id, runner_name, runner_kind on wire
    var thread =
        stores
            .threads()
            .createThread(ada, channelId, "t-pin", "Pinned", "hello", null, null, null)
            .value();
    var begun =
        stores
            .computers()
            .begin(ada, thread.id(), List.of("ws-pin"), 4, true, cloud.runner().id())
            .value();
    assertEquals(cloud.runner().id(), begun.computer().runnerId());
    assertEquals("hetzner-2", begun.computer().runnerName());
    assertEquals("cloud_incus", begun.computer().runnerKind());

    var wire = ai.singlr.sail.store.MessagingObjects.computerObject(begun.computer());
    assertEquals(cloud.runner().id(), wire.get("runner_id"));
    assertEquals("hetzner-2", wire.get("runner_name"));
    assertEquals("cloud_incus", wire.get("runner_kind"));

    // Local computer omits runner fields completely (zero breaking change to wire/ goldens)
    var localThread =
        stores
            .threads()
            .createThread(ada, channelId, "t-loc", "Local", "hi", null, null, null)
            .value();
    var localBegun =
        stores.computers().begin(ada, localThread.id(), List.of("ws-loc"), 4, true).value();
    var localWire = ai.singlr.sail.store.MessagingObjects.computerObject(localBegun.computer());
    assertFalse(localWire.containsKey("runner_id"));
    assertFalse(localWire.containsKey("runner_name"));
    assertFalse(localWire.containsKey("runner_kind"));

    // Moving existing computer to another runner is rejected 409
    stores.computers().ran(thread.id(), begun.attempt(), "v1");
    stores.computers().moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    assertThrows(
        ai.singlr.sail.store.MessagingConflictException.class,
        () ->
            stores
                .computers()
                .begin(ada, thread.id(), List.of("ws-pin"), 4, false, macAda.runner().id()));

    // Remote ThreadWorkspaces.holder checks runner online & computer.inspect
    var holder =
        ThreadWorkspaces.holder(
            new BoxInstances(new ShellExecutor(true)), stores.runners(), registry);
    assertThrows(ApiException.class, () -> holder.holds(ada, "acme", "ws-pin", thread.id()));

    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            cloud.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of(),
            Duration.ofSeconds(30),
            Duration.ofSeconds(30));
    try (var client =
        new RunnerClient(
            config,
            (method, params) -> {
              if ("computer.inspect".equals(method)) {
                return Map.of("exists", true, "running", true, "thread_id", thread.id());
              }
              if ("pty.sessions".equals(method)) {
                return Map.of(
                    "sessions",
                    List.of(
                        Map.ofEntries(
                            Map.entry("name", "app-abc12345"),
                            Map.entry("instance_id", "acme-ws-pin"),
                            Map.entry("live", true),
                            Map.entry("attached", 0),
                            Map.entry("writer_fde", ""),
                            Map.entry("room", ""),
                            Map.entry("command", List.of("bash")),
                            Map.entry("project", "acme"),
                            Map.entry("workspace", "ws-pin"),
                            Map.entry("opener", "ada"),
                            Map.entry("created_at_ms", 1_700_000_000_000L),
                            Map.entry("ended_reason", ""),
                            Map.entry(
                                "agent",
                                Map.of(
                                    "harness", "", "mode", "", "inside", false, "sign_in", false)),
                            Map.entry("program", Map.of("argv0", "", "argv1", "")),
                            Map.entry(
                                "attention",
                                Map.of(
                                    "kind",
                                    "blocked",
                                    "why",
                                    "permission",
                                    "title",
                                    "",
                                    "body",
                                    "",
                                    "at_ms",
                                    1_700_000_001_000L)))));
              }
              return Map.of("ok", true);
            },
            frame -> {},
            () -> 1)) {
      client.startAsync();
      awaitOnline(cloud.runner().id());

      assertTrue(holder.holds(ada, "acme", "ws-pin", thread.id()));

      // Mark computer running and test ThreadComputers remote terminal & files & sessions
      stores
          .computers()
          .moved(thread.id(), ComputerStore.State.STOPPED, ComputerStore.State.RUNNING);
      var turns =
          new MessagingRouter.Turns() {
            @Override
            public void posted(String tid, String personId, boolean interrupt) {}

            @Override
            public ComputerDoors computers() {
              return ComputerDoors.none(stores);
            }

            @Override
            public boolean holds(String ownerId, String project, String workspace, String tid) {
              return holder.holds(ownerId, project, workspace, tid);
            }

            @Override
            public void settle() {}

            @Override
            public ai.singlr.sail.store.Positioned<ai.singlr.sail.store.ThreadStore.Thread>
                interrupt(String personId, String tid) {
              throw new UnsupportedOperationException();
            }

            @Override
            public Map<String, Object> turnOf(ai.singlr.sail.store.ThreadStore.Thread t) {
              return Map.of();
            }

            @Override
            public ThreadTurns.Steps steps(
                String personId, String tid, String messageId, long after) {
              throw new UnsupportedOperationException();
            }

            @Override
            public ai.singlr.sail.store.ChannelStore.Flagged<
                    ai.singlr.sail.store.Created<ai.singlr.sail.store.ThreadMessages.Message>>
                answer(
                    String personId,
                    String tid,
                    String messageId,
                    String clientId,
                    ChatWire.Reply reply) {
              throw new UnsupportedOperationException();
            }
          };
      var titles =
          new ai.singlr.sail.store.TerminalSessionTitleStore(
              db, stores.streamLog(), stores.clock());
      var tc =
          new ThreadComputers(
              stores.computers(),
              titles,
              stores.fdes(),
              Optional.empty(),
              new RemoteThreadTerminals(stores.runners(), Optional.of(relay), titles, turns),
              turns);

      var sessionsResp = tc.terminalSessions(ada, "cred", thread.id()).value();
      var listed = (List<?>) sessionsResp.get("sessions");
      assertEquals(1, listed.size());

      var allTerminals =
          tc.terminals(ada, "cred", ActiveChannelThreads.terminalSandboxes(stores.threads(), ada))
              .value();
      assertEquals(2, allTerminals.size());
      var pinnedEntry =
          allTerminals.stream()
              .filter(entry -> thread.id().equals(entry.get("thread_id")))
              .findFirst()
              .orElseThrow();
      assertEquals(1, ((List<?>) pinnedEntry.get("sessions")).size());
      assertEquals(cloud.runner().id(), pinnedEntry.get("runner_id"));
      var localEntry =
          allTerminals.stream()
              .filter(entry -> localThread.id().equals(entry.get("thread_id")))
              .findFirst()
              .orElseThrow();
      assertEquals(List.of(), localEntry.get("sessions"));
      assertEquals("local", localEntry.get("runner_id"));

      var renamed = tc.renameTerminalSession(ada, "cred", thread.id(), "app-abc12345", "Build");
      assertEquals("Build", renamed.value().get("title"));

      var attachTicket = tc.terminal(ada, "cred", thread.id(), null, false);
      assertEquals("app-abc12345", attachTicket.session().orElseThrow().name());
      assertFalse(attachTicket.session().orElseThrow().opens());

      var openTicket = tc.terminal(ada, "cred", thread.id(), null, true);
      assertTrue(openTicket.session().orElseThrow().opens());

      var adaActor =
          new ai.singlr.sail.identity.Actor(
              "ada", ai.singlr.sail.identity.Role.MEMBER, ai.singlr.sail.identity.Actor.Lane.API);
      var filesTicket =
          ai.singlr.sail.identity.Actor.call(adaActor, () -> tc.files(ada, "cred", thread.id()));
      assertNotNull(filesTicket.ticket().ticket());
      assertEquals("127.0.0.1:" + door.port(), filesTicket.ticket().address());
    }
  }

  @Test
  void remoteHolderTerminalsAndSignInHandleOnlineStoppedAndRevokedRunners() throws Exception {
    try (var bench = new ThreadBench(Files.createDirectories(tempDir.resolve("surfaces")))) {
      var benchStores = bench.stores;
      var benchDb = benchStores.db();
      var sam = bench.samId;
      var benchAdmin = bench.adaId;
      var benchChannel = bench.acmeChannel.id();

      var posBefore = benchStores.streamLog().position();
      var t0 =
          benchStores
              .threads()
              .createThread(sam, benchChannel, "c-s0", "S0", "hi", null, null, null)
              .value()
              .id();
      benchStores.notifyTerminalSessionsChanged(sam, t0);
      assertTrue(benchStores.streamLog().position() > posBefore);

      var noComputers = ComputerDoors.none(benchStores);
      var samActor = new Actor("sam", Role.MEMBER, Actor.Lane.API);
      assertThrows(
          ApiException.class, () -> Actor.run(samActor, () -> noComputers.start(sam, t0, "r-1")));

      var cloud =
          benchStores
              .runners()
              .enroll("cloud-s", RunnerStore.Kind.CLOUD_INCUS, null, 8, benchAdmin)
              .value();
      var runnerId = cloud.runner().id();
      var t1 =
          benchStores
              .threads()
              .createThread(sam, benchChannel, "c-s1", "S1", "hi", null, null, null)
              .value()
              .id();
      benchDb.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
              + " attempt, runner_id) VALUES (?1, 'acme', 'ws-1', 'running', 0, ?2, 1, ?3)",
          t1,
          benchStores.clock().instant(),
          runnerId);

      var benchRegistry = RunnerRegistry.defaultSinks(benchStores.runners()::markOffline);
      var benchDoor =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              benchStores.runners(),
              benchRegistry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(60),
              Duration.ofSeconds(10),
              8,
              benchStores.clock());
      benchDoor.start();
      var benchRelay =
          new RemoteTerminalRelay(
              benchRegistry, new InetSocketAddress("127.0.0.1", benchDoor.port()));
      var inspectResponse =
          new AtomicReference<Map<String, Object>>(Map.of("exists", true, "thread_id", t1));
      var failInspect = new AtomicReference<>(false);
      var ptySessions = new AtomicReference<List<Map<String, Object>>>(List.of());
      var config =
          new RunnerClient.Config(
              URI.create("ws://127.0.0.1:" + benchDoor.port() + "/v1/runner/connect"),
              cloud.token(),
              "cloud_incus",
              "linux",
              "amd64",
              Map.of(),
              Duration.ofSeconds(30),
              Duration.ofSeconds(30));
      try (var client =
          new RunnerClient(
              config,
              (method, params) ->
                  switch (method) {
                    case "computer.inspect" -> {
                      if (failInspect.get()) {
                        throw new IllegalStateException("inspect failed");
                      }
                      yield inspectResponse.get();
                    }
                    case "pty.sessions" -> Map.of("sessions", ptySessions.get());
                    default -> Map.of("ok", true);
                  },
              frame -> {},
              () -> 0)) {
        client.startAsync();
        awaitOnline(benchRegistry, runnerId);

        ShellExec noopShell = new ShellExecutor(true);
        var holder =
            ThreadWorkspaces.holder(
                new BoxInstances(noopShell), benchStores.runners(), benchRegistry);
        assertTrue(holder.holds(sam, "acme", "ws-1", t1));
        inspectResponse.set(Map.of("exists", false));
        assertFalse(holder.holds(sam, "acme", "ws-1", t1));
        inspectResponse.set(Map.of("exists", true, "thread_id", "other-thread"));
        assertFalse(holder.holds(sam, "acme", "ws-1", t1));
        failInspect.set(true);
        assertThrows(ApiException.class, () -> holder.holds(sam, "acme", "ws-1", t1));
        failInspect.set(false);
        inspectResponse.set(Map.of("exists", true, "thread_id", t1));

        Actor.call(
            samActor,
            () ->
                bench.computers.bringUp(new ComputerMaker.Place("acme", "ws-1"), t1, "S1", false));
        var titles =
            new TerminalSessionTitleStore(benchDb, benchStores.streamLog(), benchStores.clock());
        var remoteTerms =
            new RemoteThreadTerminals(
                benchStores.runners(), Optional.of(benchRelay), titles, bench.turns);
        var tc =
            new ThreadComputers(
                benchStores.computers(),
                titles,
                benchStores.fdes(),
                Optional.empty(),
                remoteTerms,
                bench.turns);

        benchDb.execute("UPDATE thread_computers SET state = 'starting' WHERE thread_id = ?1", t1);
        assertThrows(
            MessagingConflictException.class,
            () -> Actor.call(samActor, () -> tc.terminal(sam, "c", t1, null, false)));

        benchDb.execute("UPDATE thread_computers SET state = 'failed' WHERE thread_id = ?1", t1);
        assertThrows(
            MessagingConflictException.class,
            () -> Actor.call(samActor, () -> tc.terminal(sam, "c", t1, null, false)));

        benchDb.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", t1);
        var openedFromStopped = Actor.call(samActor, () -> tc.terminal(sam, "c", t1, null, true));
        assertNotNull(openedFromStopped.ticket().ticket());

        benchDb.execute("UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", t1);
        ptySessions.set(
            List.of(
                Map.of(
                    "name", "app-s1",
                    "instance_id", "i-1",
                    "live", true,
                    "attached", 0,
                    "project", "acme",
                    "workspace", "ws-1",
                    "opener", "sam")));
        var attached = Actor.call(samActor, () -> tc.terminal(sam, "c", t1, "app-s1", false));
        assertEquals("attach", attached.toMap().get("start"));
        assertThrows(
            MessagingNotFoundException.class,
            () -> Actor.call(samActor, () -> tc.terminal(sam, "c", t1, "app-missing", false)));

        try (var http =
            new ThreadHttp(
                bench,
                new SailApiServer.PrivateNetwork(
                    Optional.empty(), Optional.empty(), Optional.of(benchRelay)))) {
          var samTok = http.tokenFor("sam");
          var res =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(201, res.statusCode(), res.body());

          benchDb.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", t1);
          var res2 =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(201, res2.statusCode(), res2.body());

          benchDb.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", t1);
          bench.computers.failure = new IllegalStateException("remote boot failed");
          var resFail =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(409, resFail.statusCode(), resFail.body());
          bench.computers.failure = null;

          benchDb.execute("UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", t1);
          var startOk =
              http.send(
                  "POST",
                  "/v1/threads/" + t1 + "/computer:start",
                  samTok,
                  Map.of("runner_id", runnerId));
          assertEquals(200, startOk.statusCode(), startOk.body());

          benchStores.runners().revoke(runnerId);
          assertTrue(holder.holds(sam, "acme", "ws-1", t1));
          var terms =
              tc.terminals(
                      sam, "c", ActiveChannelThreads.terminalSandboxes(benchStores.threads(), sam))
                  .value();
          assertEquals(1, terms.size());
          assertTrue(((List<?>) terms.getFirst().get("sessions")).isEmpty());
          var revokedSignIn =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(409, revokedSignIn.statusCode(), revokedSignIn.body());
        }

        assertThrows(
            ApiException.class,
            () ->
                RemoteThreadTerminals.issueTicket(
                    benchRelay, "offline-runner", sam, "sam", "open", "acme", "ws-1", null));
      } finally {
        benchDoor.close();
      }
    }
  }

  private void awaitOnline(String runnerId) throws InterruptedException {
    awaitOnline(registry, runnerId);
  }

  private static void awaitOnline(RunnerRegistry reg, String runnerId) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      if (reg.isOnline(runnerId)) {
        return;
      }
      Thread.sleep(20);
    }
    throw new AssertionError("Runner did not come online: " + runnerId);
  }
}
