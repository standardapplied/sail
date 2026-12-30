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
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.mainloop.TurnLifecycle;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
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
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Behavioral tests for remote turn ingest, remote chat item parsing, remote capability
 * materialization, AUTH-2 seed/capture, and concurrent remote ask-answer dispatch across {@link
 * RemoteTurnIngest}, {@link RemoteChatItemParser}, {@link ChannelTurnPolicy}, {@link
 * ThreadTurnsOnTheBox}, and {@link ChatOfThread}.
 */
class RemoteTurnIngestTest {

  @TempDir Path tempDir;

  @Test
  void remoteChatItemParserNormalizesMalformedFieldsAndFailsClosedOnUnknownDecisions() {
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
    assertEquals("s1", edit.id());
    assertEquals("Edit", edit.words());
    assertEquals(1, editDetail.changes().size());
    assertEquals(ChatItem.ChangeKind.CHANGE, editDetail.changes().getFirst().kind());
    assertEquals("a.txt", editDetail.changes().getFirst().path());
    assertEquals("x", editDetail.changes().getFirst().before());
    assertEquals("y", editDetail.changes().getFirst().after());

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
    assertEquals("r1", ask.id());
    assertEquals(1, ask.questions().size());
    assertEquals("Q?", ask.questions().getFirst().question());
    assertTrue(ask.questions().getFirst().choices().isEmpty());

    var answered =
        assertInstanceOf(
            ChatWire.Answered.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type",
                    "answered",
                    "request",
                    "r1",
                    "by",
                    "sam",
                    "answers",
                    List.of("not-a-map", Map.of("question", "Q?", "own", "yes")))));
    assertEquals("r1", answered.request());
    assertEquals(1, answered.answers().size());
    assertEquals("Q?", answered.answers().getFirst().question());
    assertEquals("yes", answered.answers().getFirst().own());
    assertEquals(ChatWire.Decision.ALLOW, answered.decision());
    assertEquals("sam", answered.by());

    var invalidDecision =
        assertInstanceOf(
            ChatWire.Answered.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type", "answered", "request", "req-1", "decision", "not-a-valid-decision")));
    assertEquals(ChatWire.Decision.DENY, invalidDecision.decision());

    var toolWithoutChanges =
        assertInstanceOf(
            ChatItem.Tool.class,
            RemoteChatItemParser.parse(
                Map.of(
                    "type", "tool", "id", "s4", "words", "E", "detail", Map.of("type", "edit"))));
    var emptyEdit = assertInstanceOf(ChatItem.Detail.Edit.class, toolWithoutChanges.detail());
    assertTrue(emptyEdit.changes().isEmpty());

    var permWithoutFields =
        assertInstanceOf(
            ChatItem.Permission.class,
            RemoteChatItemParser.parse(Map.of("type", "permission", "id", "p1", "words", "P")));
    assertEquals("p1", permWithoutFields.id());
    assertEquals("P", permWithoutFields.words());
    assertNull(permWithoutFields.detail());
    assertTrue(permWithoutFields.always().isEmpty());

    var emptyQuestion =
        assertInstanceOf(
            ChatItem.Question.class,
            RemoteChatItemParser.parse(Map.of("type", "question", "id", "q1")));
    assertEquals("q1", emptyQuestion.id());
    assertTrue(emptyQuestion.questions().isEmpty());

    var minimalAnswered =
        assertInstanceOf(
            ChatWire.Answered.class,
            RemoteChatItemParser.parse(Map.of("type", "answered", "request", "r2")));
    assertEquals("r2", minimalAnswered.request());
    assertNull(minimalAnswered.answers());
  }

  @Test
  void remoteTurnIngestReconcilesDedupsAndSeedsAndCapturesPersonAuth() throws Exception {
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
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
              + " attempt, runner_id) VALUES (?1, 'acme', 'ws-1', 'running', 0, ?2, 1, ?3)",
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
      var authCaptureFiles = new AtomicReference<Map<String, Object>>(Map.of());
      var seedCalls = new AtomicInteger();
      var prepareCalls = new AtomicInteger();
      var failPrepare = new AtomicReference<>(false);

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
              (method, params) ->
                  switch (method) {
                    case "turn.items" -> Map.of("items", reconcileItems.get());
                    case "turn.prepare" -> {
                      prepareCalls.incrementAndGet();
                      if (failPrepare.get()) {
                        throw new IllegalStateException("prepare failed");
                      }
                      yield Map.of("ok", true);
                    }
                    case "auth.seed" -> {
                      seedCalls.incrementAndGet();
                      yield Map.of("ok", true);
                    }
                    case "auth.capture" -> Map.of("files", authCaptureFiles.get());
                    case "turn.say" -> Map.of("ok", true, "seq", 1);
                    default -> Map.of("ok", true);
                  },
              frame -> {},
              () -> 0)) {
        client.startAsync();
        awaitOnline(registry, runnerId);

        var chatStore = new ChatStore(db);
        var chatLogs = new ChatLogs(chatStore, ChatTiming.real());
        var ingest = new RemoteTurnIngest(chatStore, chatLogs, stores.runners(), registry, null);

        assertTrue(RemoteTurnIngest.resolveLoginEnv(null, sam, "claude-code").isEmpty());
        assertTrue(
            RemoteTurnIngest.resolveLoginEnv(
                    stores.fdes().logins(), "no-such-person", "claude-code")
                .isEmpty());
        var claude = Harnesses.of("claude-code");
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
        assertEquals(1, chatStore.after(sessionId, 0L, 20).size());

        reconcileItems.set(
            List.of(
                Map.of("seq", 6, "type", "text", "text", "reconciled text"),
                Map.of(
                    "seq",
                    7,
                    "type",
                    "turn_ended",
                    "ok",
                    true,
                    "input_tokens",
                    1,
                    "output_tokens",
                    2)));
        ingest.reconcile(runnerId);
        assertTrue(
            chatStore.after(sessionId, 0L, 20).stream()
                .anyMatch(e -> e.payload().contains("reconciled text")));
        chatStore.ended(sessionId, stores.clock().instant());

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

        var automation = SailApiServer.Automation.open(stores);
        var skills = automation.skills();
        var skill =
            skills.create(
                admin,
                new CapabilityTypes.CreateSkill("deploy", "Deploy", "Desc", "# Deploy", false));
        skills.attachToChannel(sam, channelId, skill.id());
        var materializer = new CapabilityMaterializer(skills);

        var authRoot = Files.createDirectories(tempDir.resolve("person-auth"));
        var authStore = new PersonAuthStore(authRoot);
        var samAuthDir = authStore.personDir(sam);
        Files.createDirectories(samAuthDir.resolve(".claude"));
        Files.writeString(samAuthDir.resolve(".claude/.credentials.json"), "{\"tok\":\"seed\"}");

        var policy =
            new ChannelTurnPolicy(
                db,
                automation.routines(),
                stores.messages(),
                stores.clock(),
                materializer,
                null,
                TurnLifecycle.NOOP,
                stores.runners(),
                registry,
                authStore);
        assertFalse(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false));
        assertEquals(1, prepareCalls.get());
        assertEquals(1, seedCalls.get());
        assertFalse(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false));
        assertEquals(1, prepareCalls.get());
        assertEquals(2, seedCalls.get());
        skills.detachFromChannel(sam, channelId, skill.id());
        assertFalse(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", false));
        assertEquals(2, prepareCalls.get());

        db.execute("UPDATE thread_computers SET shared = 1 WHERE thread_id = ?1", threadId);
        assertFalse(policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", true));
        db.execute("UPDATE thread_computers SET shared = 0 WHERE thread_id = ?1", threadId);

        failPrepare.set(true);
        assertThrows(
            ApiException.class,
            () -> policy.prepareTurn(threadId, channelId, "acme", "ws-1", "claude-code", true));
        failPrepare.set(false);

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
      } finally {
        door.close();
      }
    }
  }

  @Test
  void remoteAskAnswerRecordsLocallyEmitsStreamAndDispatchesAsync() throws Exception {
    try (var bench = new ThreadBench(Files.createDirectories(tempDir.resolve("rem-ans")))) {
      var stores = bench.stores;
      var db = stores.db();
      var sam = bench.samId;
      var admin = bench.adaId;
      var channelId = bench.acmeChannel.id();
      var threadId =
          stores
              .threads()
              .createThread(
                  sam,
                  channelId,
                  "c-rem-ans",
                  "Remote Ask",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of("claude-code"))
              .value()
              .id();
      var cloud =
          stores
              .runners()
              .enroll("cloud-ans", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin)
              .value();
      var runnerId = cloud.runner().id();
      db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
              + " attempt, runner_id) VALUES (?1, 'acme', 'ws-ans', 'running', 0, ?2, 1, ?3)",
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

      var releaseRpc = new CountDownLatch(1);
      var answerDelivered = new CountDownLatch(1);
      var rpcCount = new AtomicInteger();
      var failNextAnswer = new AtomicReference<>(false);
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
                if ("turn.answer".equals(method)) {
                  rpcCount.incrementAndGet();
                  if (failNextAnswer.get()) {
                    throw new IllegalStateException((String) null);
                  }
                  releaseRpc.await(5, TimeUnit.SECONDS);
                  answerDelivered.countDown();
                  return Map.of("ok", true);
                }
                return Map.of("ok", true);
              },
              frame -> {},
              () -> 0)) {
        client.startAsync();
        awaitOnline(registry, runnerId);

        var chatStore = bench.chat.store;
        var chatLogs = bench.chat.host.logs();
        var remoteSeam =
            bench
                .chat
                .host
                .forThreads()
                .withRemote(stores.runners(), registry, stores.fdes().logins(), chatLogs, true);
        var turnStore = new TurnStore(db, stores.streamLog());
        var remoteAsks = new ThreadAsks(stores, turnStore.asks(), remoteSeam);
        var tap =
            new ThreadTurnTap(
                stores,
                turnStore,
                ignored -> {},
                stores.clock()::instant,
                ChatTiming.real().delay(),
                remoteAsks,
                Runnable::run,
                (s, t) -> {});
        chatLogs.setTap(tap);

        var sessionId = "sess-rem-ans-1";
        chatStore.open(
            new ChatStore.Chat(
                sessionId,
                sam,
                "acme",
                "ws-ans",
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
        tap.track(sessionId);
        turnStore.claim(threadId, "claude-code", sessionId, 0L, 1L);
        var ingest = new RemoteTurnIngest(chatStore, chatLogs, stores.runners(), registry, null);
        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                1,
                "item",
                Map.of(
                    "type",
                    "permission",
                    "id",
                    "req-rem-1",
                    "kind",
                    "command",
                    "words",
                    "List workspace")));

        var badPermReply =
            new ChatWire.Reply(
                ChatWire.Decision.ANSWER,
                null,
                List.of(new ChatWire.Answer("Q?", List.of(), "yes")));
        assertThrows(
            IllegalArgumentException.class,
            () -> remoteAsks.answer(sam, threadId, threadId + ".2", "cid-bad-perm", badPermReply));

        var reply = new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());
        var notFoundEx =
            assertThrows(
                ApiException.class, () -> remoteSeam.answer(sessionId, "req-missing", reply));
        assertEquals(ErrorCode.NOT_FOUND.code(), notFoundEx.code());

        var stream = bench.openStream(sam);
        bench.drain(stream);
        var askId = threadId + ".2";
        var staleOpenAsk = turnStore.asks().ask(sam, threadId, 2L);

        var raceGate = new CountDownLatch(1);
        var createdFlags = new CopyOnWriteArrayList<Boolean>();
        try (var pool = Executors.newVirtualThreadPerTaskExecutor()) {
          for (var i = 0; i < 4; i++) {
            pool.submit(
                () -> {
                  raceGate.await();
                  var ans = remoteAsks.answer(sam, threadId, askId, "cid-rem-1", reply);
                  createdFlags.add(ans.answer().created());
                  return null;
                });
          }
          raceGate.countDown();
        }
        assertEquals(4, createdFlags.size());
        assertEquals(1L, createdFlags.stream().filter(Boolean::booleanValue).count());
        assertEquals(3L, createdFlags.stream().filter(v -> !v).count());
        assertEquals(1L, answerDelivered.getCount());
        releaseRpc.countDown();
        assertTrue(answerDelivered.await(5, TimeUnit.SECONDS));
        assertEquals(1, rpcCount.get());

        var events =
            bench.drain(stream).stream()
                .map(StreamConnection.Delivery::event)
                .filter(e -> e != null)
                .map(StreamLog.Event::type)
                .toList();
        assertTrue(events.contains(StreamLog.EventType.MESSAGE_ADDED));
        assertTrue(events.contains(StreamLog.EventType.MESSAGE_CHANGED));
        assertTrue(events.contains(StreamLog.EventType.THREAD_CHANGED));
        assertTrue(events.contains(StreamLog.EventType.INBOX_REMOVED));

        var beforeCount = chatLogs.of(sessionId).about("req-rem-1").size();
        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                2,
                "item",
                Map.of("type", "answered", "request", "req-rem-1", "decision", "allow")));
        assertEquals(beforeCount, chatLogs.of(sessionId).about("req-rem-1").size());

        var dup =
            assertThrows(
                ApiException.class, () -> remoteSeam.answer(sessionId, "req-rem-1", reply));
        assertEquals(ErrorCode.REQUEST_ANSWERED.code(), dup.code());

        var staleReplay = remoteAsks.tell(staleOpenAsk, sam, "cid-rem-1", reply);
        assertFalse(staleReplay.created());
        var answeredSnap = turnStore.asks().ask(sam, threadId, 2L);
        var answeredReplay = remoteAsks.tell(answeredSnap, sam, "cid-rem-1", reply);
        assertFalse(answeredReplay.created());

        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                3,
                "item",
                Map.of("type", "answered", "request", "req-other", "decision", "deny")));
        assertTrue(chatLogs.of(sessionId).about("req-other").stream().anyMatch(ChatLog::answers));

        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                4,
                "item",
                Map.of(
                    "type",
                    "question",
                    "id",
                    "req-rem-q",
                    "questions",
                    List.of(Map.of("question", "Pick?", "choices", List.of())))));
        assertThrows(
            IllegalArgumentException.class, () -> remoteSeam.answer(sessionId, "req-rem-q", reply));
        assertThrows(
            IllegalArgumentException.class,
            () ->
                remoteSeam.answer(
                    sessionId,
                    "req-rem-q",
                    new ChatWire.Reply(ChatWire.Decision.ALLOW_ALWAYS, null, List.of())));
        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                5,
                "item",
                Map.of("type", "withdrawn", "id", "req-rem-q")));
        var wdEx =
            assertThrows(
                ApiException.class,
                () ->
                    remoteSeam.answer(
                        sessionId,
                        "req-rem-q",
                        new ChatWire.Reply(ChatWire.Decision.DENY, null, List.of())));
        assertEquals(ErrorCode.REQUEST_WITHDRAWN.code(), wdEx.code());

        ingest.onTurnEvent(
            runnerId,
            Map.of(
                "session",
                sessionId,
                "seq",
                6,
                "item",
                Map.of(
                    "type",
                    "permission",
                    "id",
                    "req-rem-fail",
                    "kind",
                    "command",
                    "words",
                    "Run failing command")));
        var failAskSeq =
            stores.messages().messages(sam, threadId, null, 20).value().messages().getFirst().seq();
        bench.drain(stream);
        failNextAnswer.set(true);
        var acceptedFail =
            remoteAsks.answer(sam, threadId, threadId + "." + failAskSeq, "cid-rem-fail", reply);
        assertTrue(acceptedFail.answer().created());
        var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        var foundNote = false;
        while (System.nanoTime() < deadline) {
          var latest =
              stores.messages().messages(sam, threadId, null, 5).value().messages().getFirst();
          if (latest.kind() == ThreadMessages.MessageKind.NOTE
              && latest.text().contains("did not get your answer on the remote runner")) {
            assertFalse(latest.text().contains("null"));
            foundNote = true;
            break;
          }
          Thread.sleep(20);
        }
        assertTrue(foundNote, "Expected async remote answer failure to post a thread NOTE");

        chatStore.ended(sessionId, stores.clock().instant());
        var endedEx =
            assertThrows(
                ApiException.class, () -> remoteSeam.answer(sessionId, "req-ended", reply));
        assertEquals(ErrorCode.CONFLICT.code(), endedEx.code());

        var session3 = "sess-rem-offline";
        chatStore.open(
            new ChatStore.Chat(
                session3,
                sam,
                "acme",
                "ws-ans",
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
        client.close();
        var offDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
        while (registry.isOnline(runnerId) && System.nanoTime() < offDeadline) {
          Thread.sleep(20);
        }
        assertThrows(
            MessagingConflictException.class, () -> remoteSeam.answer(session3, "req-off", reply));

        turnStore.closed(sessionId, 10L, null, stores.clock().instant(), ignored -> {});
        tap.track(session3);
        turnStore.claimProactive(threadId, "claude-code", session3, "wake-off", null);
        var offAsk =
            turnStore
                .asks()
                .asked(
                    session3,
                    "req-off-ask",
                    "Run offline",
                    List.of("Allow", "Deny"),
                    Map.of("kind", "command"),
                    stores.clock().instant())
                .orElseThrow();
        assertThrows(
            MessagingConflictException.class,
            () ->
                remoteAsks.answer(
                    sam, threadId, threadId + "." + offAsk.seq(), "cid-off-ask", reply));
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
