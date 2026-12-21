/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.RunnerStore;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Exhaustive unit coverage for remote turn ingest, item parsing, remote capability materialization,
 * and AUTH-2 seed/capture across {@link RemoteTurnIngest}, {@link RemoteChatItemParser}, {@link
 * ChannelTurnPolicy}, {@link ThreadTurnsOnTheBox}, and {@link ChatOfThread}.
 */
class RemoteApiTurnsCoverageTest {

  @TempDir Path tempDir;

  @Test
  void remoteChatItemParserCoversEdgeCasesAndMalformedElements() {
    var edit =
        assertInstanceOf(
            ChatItem.Tool.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type",
                    "tool",
                    "id",
                    "s1",
                    "kind",
                    "edit",
                    "words",
                    "Edit",
                    "detail",
                    Map.of(
                        "type",
                        "edit",
                        "changes",
                        List.of(
                            "not-a-map",
                            Map.of(
                                "kind", "bogus", "path", "a.txt", "before", "x", "after", "y"))))));
    var editDetail = assertInstanceOf(ChatItem.Detail.Edit.class, edit.detail());
    assertEquals(ChatItem.ChangeKind.CHANGE, editDetail.changes().getFirst().kind());

    var emptyDetailStep =
        assertInstanceOf(
            ChatItem.Tool.class,
            RemoteChatItemParser.parse(
                Map.of("type", "tool", "id", "s2", "words", "Unknown", "detail", Map.of())));
    assertNull(emptyDetailStep.detail());
    var unknownDetailStep =
        assertInstanceOf(
            ChatItem.Tool.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type",
                    "tool",
                    "id",
                    "s3",
                    "words",
                    "Unknown2",
                    "detail",
                    Map.of("type", "mystery"))));
    assertNull(unknownDetailStep.detail());

    var ask =
        assertInstanceOf(
            ChatItem.Question.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type",
                    "question",
                    "id",
                    "r1",
                    "questions",
                    List.of("not-a-map", Map.of("question", "Q?", "choices", List.of())))));
    assertEquals(1, ask.questions().size());

    var answered =
        assertInstanceOf(
            ChatWire.Answered.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type",
                    "answered",
                    "request",
                    "r1",
                    "answers",
                    List.of("not-a-map", Map.of("question", "Q?", "own", "yes")))));
    assertEquals(1, answered.answers().size());
    assertEquals(ChatWire.Decision.ALLOW, answered.decision());

    // Non-list / absent optional collections fall back to empty lists
    assertInstanceOf(
        ChatItem.Tool.class,
        RemoteChatItemParser.parse(
            Map.of("type", "tool", "id", "s4", "words", "E", "detail", Map.of("type", "edit"))));
    assertInstanceOf(
        ChatItem.Permission.class,
        RemoteChatItemParser.parse(Map.of("type", "permission", "id", "p1", "words", "P")));
    assertInstanceOf(
        ChatItem.Question.class,
        RemoteChatItemParser.parse(Map.of("type", "question", "id", "q1")));
    assertInstanceOf(
        ChatWire.Answered.class,
        RemoteChatItemParser.parse(Map.of("type", "answered", "request", "r2")));
  }

  @Test
  void remoteTurnIngestReconcileDedupLoginEnvAndCaptureWorkEndToEnd() throws Exception {
    try (var bench = new ThreadBench(Files.createDirectories(tempDir.resolve("ingest")))) {
      var stores = bench.stores;
      var db = stores.db();
      var sam = bench.samId;
      var admin = bench.adaId;
      var channelId = bench.acmeChannel.id();
      var threadId =
          stores
              .threads()
              .createThread(sam, channelId, "c-ing", "Ingest", "hi", null, null, null)
              .value()
              .id();
      var cloud =
          stores.runners().enroll("cloud-1", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin).value();
      var runnerId = cloud.runner().id();
      db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since, attempt, runner_id)"
              + " VALUES (?1, 'acme', 'ws-1', 'running', 0, ?2, 1, ?3)",
          threadId,
          stores.clock().instant(),
          runnerId);

      var registry = RunnerRegistry.defaultSinks(stores.runners()::markOffline);
      var door =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              stores.runners(),
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(60),
              Duration.ofSeconds(10),
              8,
              stores.clock());
      door.start();

      var reconcileItems = new AtomicReference<List<Map<String, Object>>>(List.of());
      var failReconcile = new AtomicReference<>(false);
      var authCaptureFiles = new AtomicReference<Map<String, Object>>(Map.of());
      var failCapture = new AtomicReference<>(false);
      var seedCalls = new AtomicInteger();
      var failSeed = new AtomicReference<>(false);
      var prepareCalls = new AtomicInteger();
      var failPrepare = new AtomicReference<>(false);
      var slowRpc = new AtomicReference<>(false);

      var config =
          new RunnerClient.Config(
              URI.create("ws://127.0.0.1:" + door.port() + "/v1/runner/connect"),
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
                return switch (method) {
                  case "turn.items" -> {
                    if (failReconcile.get()) {
                      throw new IllegalStateException("boom");
                    }
                    yield Map.of("items", reconcileItems.get());
                  }
                  case "turn.prepare" -> {
                    prepareCalls.incrementAndGet();
                    if (slowRpc.get()) {
                      Thread.sleep(500);
                    }
                    if (failPrepare.get()) {
                      throw new IllegalStateException("prepare failed");
                    }
                    yield Map.of("ok", true);
                  }
                  case "auth.seed" -> {
                    seedCalls.incrementAndGet();
                    if (slowRpc.get()) {
                      Thread.sleep(500);
                    }
                    if (failSeed.get()) {
                      throw new IllegalStateException("seed failed");
                    }
                    yield Map.of("ok", true);
                  }
                  case "auth.capture" -> {
                    if (failCapture.get()) {
                      throw new IllegalStateException("capture failed");
                    }
                    yield Map.of("files", authCaptureFiles.get());
                  }
                  case "turn.say" -> Map.of("ok", true, "seq", 1);
                  default -> Map.of("ok", true);
                };
              },
              frame -> {},
              () -> 0)) {
        client.startAsync();
        awaitOnline(registry, runnerId);

        var chatStore = new ChatStore(db);
        var chatLogs = new ChatLogs(chatStore, ChatTiming.real());
        var ingest = new RemoteTurnIngest(chatStore, chatLogs, stores.runners(), registry, null);

        // Guard clauses on onTurnEvent & forgetSession & resolveLoginEnv
        ingest.onTurnEvent(null, Map.of());
        ingest.onTurnEvent(runnerId, Map.of("session", " "));
        ingest.onTurnEvent(runnerId, Map.of("session", "s-missing"));
        ingest.onTurnEvent(
            runnerId,
            Map.of("session", "s-missing", "seq", 1, "item", Map.of("type", "text", "text", "x")));
        ingest.forgetSession(null);
        assertTrue(RemoteTurnIngest.resolveLoginEnv(null, sam, "claude-code").isEmpty());
        assertTrue(
            RemoteTurnIngest.resolveLoginEnv(
                    stores.fdes().logins(), "no-such-person", "claude-code")
                .isEmpty());
        var claude = ai.singlr.sail.harness.Harnesses.of("claude-code");
        stores
            .fdes()
            .logins()
            .store(sam, claude, "k-default", claude.loginKinds().getFirst().kind(), "sk-ant-test");
        assertFalse(
            RemoteTurnIngest.resolveLoginEnv(stores.fdes().logins(), sam, "claude-code").isEmpty());

        var sessionId = "sess-remote-1";
        chatStore.open(
            new ChatStore.Chat(
                sessionId,
                sam,
                "acme",
                "ws-1",
                "claude-code",
                "default",
                false,
                null,
                false,
                false,
                0,
                stores.clock().instant(),
                null,
                threadId,
                null));

        // Message + duplicate client_id dedup + unknown item + Interrupted + TurnEnded
        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                1,
                "item",
                Map.of("type", "message", "text", "hello", "client_id", "cid-1")));
        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                2,
                "item",
                Map.of("type", "message", "text", "hello", "client_id", "cid-1")));
        ingest.onTurnEvent(
            runnerId,
            Map.of("session", sessionId, "seq", 3, "item", Map.of("type", "unknown_kind")));
        ingest.onTurnEvent(
            runnerId,
            Map.of("session", sessionId, "seq", 4, "item", Map.of("type", "interrupted")));
        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                5,
                "item",
                Map.of("type", "turn_ended", "ok", true, "input_tokens", 1, "output_tokens", 2)));

        // Reconcile paths: null/offline, normal items, RPC error, ended session cleanup
        ingest.reconcile(null);
        reconcileItems.set(List.of(Map.of("seq", 6, "type", "text", "text", "reconciled text")));
        ingest.reconcile(runnerId);
        failReconcile.set(true);
        ingest.reconcile(runnerId);
        failReconcile.set(false);
        var macRunner =
            stores
                .runners()
                .enroll("mac-cap", RunnerStore.Kind.PERSONAL_MAC, sam, 4, sam)
                .value()
                .runner();
        // Reassign thread to another runner -> reconcile skips session not owned by runnerId
        db.execute(
            "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
            macRunner.id(),
            threadId);
        ingest.reconcile(runnerId);
        db.execute(
            "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2", runnerId, threadId);
        chatStore.ended(sessionId, stores.clock().instant());
        ingest.reconcile(runnerId);

        // ChatOfThread.say with ChatLogs on remote session records message locally
        var remoteChat =
            bench
                .chat
                .host
                .forThreads()
                .withRemote(stores.runners(), registry, stores.fdes().logins(), chatLogs, true);
        var session2 = "sess-remote-2";
        chatStore.open(
            new ChatStore.Chat(
                session2,
                sam,
                "acme",
                "ws-1",
                "claude-code",
                "default",
                false,
                null,
                false,
                false,
                0,
                stores.clock().instant(),
                null,
                threadId,
                null));
        remoteChat.say(session2, "remote hello", "cid-say-1");
        assertTrue(remoteChat.sent(session2, "cid-say-1"));

        // ChannelTurnPolicy remote prepareTurn + MCP fingerprint diff + AUTH-2 seed + RPC failure
        var automation = SailApiServer.Automation.open(stores);
        var skills = automation.skills();
        var integrations = automation.integrations();
        var skill =
            skills.create(
                admin,
                new CapabilityTypes.CreateSkill("deploy", "Deploy", "Desc", "# Deploy", false));
        var mcp =
            integrations.create(
                admin,
                new CapabilityTypes.CreateIntegration(
                    "docs",
                    "Docs",
                    CapabilityTypes.IntegrationKind.MCP_STDIO,
                    true,
                    Map.of("command", "npx", "args", List.of("docs")),
                    Map.of(),
                    Map.of(),
                    false));
        skills.attachToChannel(sam, channelId, skill.id());
        integrations.attachToChannel(sam, channelId, mcp.id(), Map.of(), true);
        var materializer = new CapabilityMaterializer(skills, integrations);

        var authRoot = Files.createDirectories(tempDir.resolve("person-auth"));
        var authStore = new PersonAuthStore(authRoot);
        var samAuthDir = authStore.personDir(sam);
        Files.createDirectories(samAuthDir.resolve(".claude"));
        Files.writeString(samAuthDir.resolve(".claude/.credentials.json"), "{\"tok\":\"seed\"}");

        var policy =
            new ChannelTurnPolicy(
                db,
                automation.routines(),
                integrations,
                stores.messages(),
                stores.clock(),
                materializer,
                null,
                ai.singlr.sail.mainloop.TurnLifecycle.NOOP,
                stores.runners(),
                registry,
                authStore);
        assertFalse(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false));
        assertEquals(1, prepareCalls.get());
        assertEquals(1, seedCalls.get());
        // Cache hit skips turn.prepare but still seeds auth
        assertFalse(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false));
        assertEquals(1, prepareCalls.get());
        assertEquals(2, seedCalls.get());
        // Changing MCP triggers mcpChanged = true
        integrations.detachFromChannel(sam, channelId, mcp.id(), true);
        assertTrue(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false));
        assertEquals(2, prepareCalls.get());
        // Prepare RPC error throws CONTAINER_ERROR
        failPrepare.set(true);
        assertThrows(
            ApiException.class,
            () -> policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", true));
        failPrepare.set(false);
        // auth.seed failure + empty auth dir + missing thread owner
        failSeed.set(true);
        policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false);
        failSeed.set(false);
        var emptyAuthPolicy =
            new ChannelTurnPolicy(
                db,
                automation.routines(),
                integrations,
                stores.messages(),
                stores.clock(),
                null,
                null,
                ai.singlr.sail.mainloop.TurnLifecycle.NOOP,
                stores.runners(),
                registry,
                new PersonAuthStore(Files.createDirectories(tempDir.resolve("empty-auth"))));
        emptyAuthPolicy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false);
        var ghostThread = ai.singlr.sail.common.Ids.newId().toString();
        emptyAuthPolicy.seedRemotePersonAuth(cloud.runner(), ghostThread, "acme", "ws-ghost");
        ThreadTurnsOnTheBox.captureRemoteAuth(stores, registry, runnerId, ghostThread, authStore);

        // ThreadTurnsOnTheBox.authCapturer + captureRemoteAuthAsync + captureRemoteAuth
        ThreadTurnsOnTheBox.authCapturer(stores, registry).accept(macRunner.id(), threadId);
        Thread.sleep(50);
        var capPayload = new LinkedHashMap<String, Object>();
        capPayload.put(
            ".claude/.credentials.json",
            Map.of(
                "b64",
                Base64.getEncoder().encodeToString("{\"tok\":\"captured\"}".getBytes()),
                "mtime",
                Instant.now().plusSeconds(3600).getEpochSecond()));
        authCaptureFiles.set(capPayload);
        ThreadTurnsOnTheBox.captureRemoteAuth(stores, registry, runnerId, threadId, authStore);
        assertEquals(
            "{\"tok\":\"captured\"}",
            Files.readString(samAuthDir.resolve(".claude/.credentials.json")));
        failCapture.set(true);
        ThreadTurnsOnTheBox.captureRemoteAuth(stores, registry, runnerId, threadId, authStore);
        failCapture.set(false);

        // InterruptedException during RPC future.get() (interrupt caller while worker sleeps)
        slowRpc.set(true);
        var caller1 = Thread.currentThread();
        Thread.ofVirtual()
            .start(
                () -> {
                  try {
                    Thread.sleep(60);
                  } catch (InterruptedException ignored) {
                    var unused = ignored;
                  }
                  caller1.interrupt();
                });
        try {
          assertThrows(
              ApiException.class,
              () -> policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", true));
        } finally {
          Thread.interrupted();
        }
        Thread.ofVirtual()
            .start(
                () -> {
                  try {
                    Thread.sleep(60);
                  } catch (InterruptedException ignored) {
                    var unused = ignored;
                  }
                  caller1.interrupt();
                });
        try {
          policy.seedRemotePersonAuth(cloud.runner(), threadId, "acme", "ws-1");
        } finally {
          Thread.interrupted();
          slowRpc.set(false);
        }
        db.execute("DELETE FROM thread_computers WHERE thread_id = ?1", threadId);
        ThreadTurnsOnTheBox.captureRemoteAuth(stores, registry, runnerId, threadId, authStore);
      } finally {
        door.close();
      }
    }
  }

  private static void awaitOnline(RunnerRegistry registry, String runnerId)
      throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      if (registry.isOnline(runnerId)) {
        return;
      }
      Thread.sleep(20);
    }
    throw new AssertionError("Runner did not come online: " + runnerId);
  }
}
