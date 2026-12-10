/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.line;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.lang.reflect.Proxy;
import java.nio.file.Path;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * Core behaviours of agent turns in threads (tests a through k): owner workspace and credentials,
 * direction rules, batching, live words and mid-turn reads, {@code when: "now"} and {@code
 * :interrupt}, {@code /steps/{message}} paging and refusals, mention joining, Codex owner-only
 * direction, and workspace/admission refusals.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ThreadTurnsTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String CALLS = line("01-baseline-live-flags", 13);
  private static final String RETURNS = line("01-baseline-live-flags", 17);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String NOT_LOGGED_IN = line("06c-signed-in-after-start", 4);
  private static final String SIGN_IN_REFUSED = line("06c-signed-in-after-start", 9);

  @TempDir Path dir;
  private ThreadBench bench;

  @BeforeEach
  void setUp() {
    bench = new ThreadBench(dir);
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  /** a. Director's message starts one process in the owner's workspace with the owner's sign-in. */
  @Test
  void aDirectorsMessageRunsInTheOwnersWorkspaceWithTheOwnersSignIn() {
    bench
        .chat
        .fdes
        .logins()
        .store(bench.tomId, Harnesses.of("claude-code"), "work", "api-key", "fake-key-tom");
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-a", "Build", "Opening note", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");

    bench.post(
        bench.tomId,
        thread.id(),
        "msg-a1",
        "Check the build",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals(1, bench.chat.processes.starts.size());
    var started = bench.chat.processes.starts.getFirst();
    assertEquals("acme-try", started.container(), "runs in owner's workspace, never poster's");
    var samKeys =
        bench.chat.incus.inputs().stream().filter(in -> in.contains("fake-key-sam")).toList();
    assertEquals(1, samKeys.size(), "owner's stored key reaches the workspace once");
    assertTrue(
        bench.chat.incus.inputs().stream().noneMatch(in -> in.contains("fake-key-tom")),
        "poster's key never reaches any workspace");
    assertEquals(
        List.of(LiveStream.userMessage("Tom: Check the build")),
        bench.chat.processes.latest().written);
  }

  /** c. Non-director message waits as context and is handed together with owner's next message. */
  @Test
  void aNonDirectorsMessageWaitsAndIsHandedAsContextWithTheOwnersNextMessage() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-c", "Owner only", "Start", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.OWNER);

    bench.post(
        bench.tomId,
        thread.id(),
        "msg-c1",
        "Build log looks red",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals(0, bench.chat.processes.starts.size());
    assertEquals(0, bench.chat.chats());

    bench.post(
        bench.samId,
        thread.id(),
        "msg-c2",
        "Please investigate",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals(1, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("Tom: Build log looks red\n\nSam: Please investigate")),
        bench.chat.processes.latest().written);
  }

  /**
   * e. Messages posted mid-turn wait and are handed together at turn end; words frames, text
   * message, steps message, thread.changed events and usage columns match the contract.
   */
  @Test
  void waitingMessagesHandTogetherAndTurnEmitsWordsMessagesStepsAndUsage() {
    var conn = bench.openStream(bench.samId);
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-e",
            "Streamed",
            "First request",
            List.of("claude-code"));
    bench.executor.quiesce();
    var openEvents = bench.drain(conn);
    assertTrue(
        openEvents.stream()
            .filter(
                d -> d.event() != null && d.event().type() == StreamLog.EventType.THREAD_CHANGED)
            .map(ThreadTurnsTest::parseEvent)
            .anyMatch(
                ev ->
                    ((Map<?, ?>) ev.get("object")).get("turn") instanceof Map<?, ?> turn
                        && (thread.id() + ".1").equals(turn.get("turn_id"))),
        "thread.changed announces open turn");

    bench.post(
        bench.tomId,
        thread.id(),
        "msg-e2",
        "While busy",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.post(
        bench.samId,
        thread.id(),
        "msg-e3",
        "Also check this",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.latest().written.size(), "waiting messages not sent yet");
    bench.drain(conn);

    bench.chat.says(INIT, TEXT_STARTS, TEXT, CALLS, RETURNS, ENDS);
    bench.executor.quiesce();

    var deliveries = bench.drain(conn);
    var wordsFrames =
        deliveries.stream().filter(d -> d.event() == null).map(TurnWordsTest::parseWords).toList();
    assertFalse(wordsFrames.isEmpty(), "words frames arrive as text is heard");
    assertEquals(0, ((Number) wordsFrames.getFirst().get("index")).intValue());
    assertEquals(thread.id() + ".1", wordsFrames.getFirst().get("turn_id"));

    var addedMessages =
        deliveries.stream()
            .filter(d -> d.event() != null && d.event().type() == StreamLog.EventType.MESSAGE_ADDED)
            .map(d -> (Map<?, ?>) parseEvent(d).get("object"))
            .toList();
    assertEquals(2, addedMessages.size(), "text message then steps message");
    assertEquals("text", addedMessages.get(0).get("kind"));
    assertEquals("claude-code", addedMessages.get(0).get("author"));
    assertEquals(thread.id() + ".1", addedMessages.get(0).get("turn_id"));
    assertEquals("steps", addedMessages.get(1).get("kind"));
    assertEquals(Map.of("count", 1, "seconds", 0), addedMessages.get(1).get("steps"));

    var closeChanged =
        deliveries.stream()
            .filter(
                d -> d.event() != null && d.event().type() == StreamLog.EventType.THREAD_CHANGED)
            .map(d -> (Map<?, ?>) parseEvent(d).get("object"))
            .toList();
    assertTrue(
        closeChanged.stream().anyMatch(obj -> !obj.containsKey("turn")),
        "thread.changed announces closed turn");

    var usageRow =
        bench
            .chat
            .db
            .queryOne(
                "SELECT steps, tokens_in, tokens_out, cost_usd, duration_ms FROM thread_turns"
                    + " WHERE thread_id = ? AND turn = 1",
                row ->
                    List.of(
                        row.integer(0),
                        row.integer(1),
                        row.integer(2),
                        row.real(3),
                        row.integer(4)),
                thread.id())
            .orElseThrow();
    assertEquals(1L, usageRow.get(0));
    assertEquals(23708L, usageRow.get(1));
    assertEquals(86L, usageRow.get(2));
    assertNotNull(usageRow.get(3));
    assertEquals(940L, usageRow.get(4));

    assertEquals(
        List.of(
            LiveStream.userMessage("Sam: First request"),
            LiveStream.userMessage("Tom: While busy\n\nSam: Also check this")),
        bench.chat.processes.latest().written);
    bench.hub.unregister(conn);
  }

  /**
   * f. GET /v1/threads/{t} mid-turn carries turn_id, since, words so far and next_index; frames
   * after that read start at next_index; after the turn there is no turn.
   */
  @Test
  @SuppressWarnings("unchecked")
  void getThreadMidTurnCarriesWordsSoFarAndNextIndexMatchingLaterFrames() throws Exception {
    try (var http = new ThreadHttp(bench)) {
      var conn = bench.openStream(bench.samId);
      var thread =
          bench.createThread(
              bench.samId,
              bench.acmeChannel.id(),
              "th-f",
              "Mid-turn read",
              "Explain",
              List.of("claude-code"));
      bench.executor.quiesce();
      bench.drain(conn);

      bench.chat.says(INIT, TEXT_STARTS, TEXT);
      var midSession = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
      bench.turns.tap().said(midSession, new ChatItem.Text("sub-1", "subagent-only", false, true));
      bench.turns.tap().ending(midSession);
      var firstWords = bench.drainWords(conn).getFirst();
      assertEquals(0, ((Number) firstWords.get("index")).intValue());

      var mid = http.send("GET", "/v1/threads/" + thread.id(), http.tokenFor("sam"), null);
      assertEquals(200, mid.statusCode(), mid.body());
      assertTrue(mid.headers().firstValue(ChangeFeed.SEQ_HEADER).isPresent());
      var midBody = YamlUtil.parseMap(mid.body());
      var midTurn = (Map<String, Object>) midBody.get("turn");
      assertNotNull(midTurn);
      assertEquals(thread.id() + ".1", midTurn.get("turn_id"));
      assertEquals("claude-code", midTurn.get("agent"));
      assertNotNull(midTurn.get("since"));
      assertEquals(firstWords.get("text"), midTurn.get("words"));
      assertFalse(midTurn.get("words").toString().contains("subagent-only"));
      var nextIndex = ((Number) midTurn.get("next_index")).intValue();
      assertEquals(1, nextIndex);

      bench.chat.clock.advance(LiveMembers.DELTA_WINDOW);
      bench.chat.says(TEXT_STARTS, TEXT, ENDS);
      bench.executor.quiesce();

      var laterWords = bench.drainWords(conn);
      assertFalse(laterWords.isEmpty());
      assertEquals(nextIndex, ((Number) laterWords.getFirst().get("index")).intValue());
      assertTrue(
          laterWords.getFirst().get("text").toString().startsWith("\n\n"),
          "new paragraph after earlier words is preceded by a blank line");

      var after = http.send("GET", "/v1/threads/" + thread.id(), http.tokenFor("sam"), null);
      assertEquals(200, after.statusCode());
      assertFalse(YamlUtil.parseMap(after.body()).containsKey("turn"));
      bench.hub.unregister(conn);
    }
  }

  /**
   * g. when: "now" from a director interrupts an open turn once; from a non-director writes no
   * interrupt; with no turn open starts one immediately.
   */
  @Test
  void whenNowFromDirectorInterruptsOpenTurnAndStartsOneWhenIdle() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-g",
            "Now interrupt",
            "Start work",
            List.of("claude-code"));
    bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.OWNER);
    bench.executor.quiesce();
    bench.chat.says(INIT);

    bench.post(
        bench.tomId,
        thread.id(),
        "msg-g-tom",
        "Non-director urgent",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.latest().written.size(), "non-director writes no stop");

    bench.post(
        bench.samId,
        thread.id(),
        "msg-g-sam",
        "Director urgent",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    bench.executor.quiesce();
    assertEquals(2, bench.chat.processes.latest().written.size());
    assertTrue(bench.chat.processes.latest().written.get(1).contains("\"interrupt\""));

    bench.chat.says(ENDS);
    bench.executor.quiesce();
    assertEquals(3, bench.chat.processes.latest().written.size());
    assertEquals(
        LiveStream.userMessage("Tom: Non-director urgent\n\nSam: Director urgent"),
        bench.chat.processes.latest().written.get(2));

    bench.chat.says(ENDS);
    bench.executor.quiesce();

    bench.post(
        bench.samId,
        thread.id(),
        "msg-g-idle",
        "Idle now",
        ThreadMessages.ReplyWhen.NOW,
        List.of());
    bench.executor.quiesce();
    assertEquals(4, bench.chat.processes.latest().written.size());
    assertEquals(
        LiveStream.userMessage("Sam: Idle now"), bench.chat.processes.latest().written.get(3));
  }

  /**
   * h. :interrupt returns 403 with exact sentence for non-director, 404 for non-member, writes
   * interrupt once for director, and is a 200 no-op with no agent or no open turn.
   */
  @Test
  void interruptRouteAuthorizesWritesOnceAndIsNoOpWithoutAgentOrTurn() throws Exception {
    try (var http = new ThreadHttp(bench)) {
      var thread =
          bench.createThread(
              bench.samId,
              bench.acmeChannel.id(),
              "th-h",
              "Stop route",
              "Work",
              List.of("claude-code"));
      bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.OWNER);
      bench.executor.quiesce();
      bench.chat.says(INIT);

      var forbidden =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("tom"), null);
      assertEquals(403, forbidden.statusCode());
      assertEquals(
          "Only someone who directs this thread's agent stops it.",
          ((Map<?, ?>) YamlUtil.parseMap(forbidden.body()).get("error")).get("message"));

      var hidden =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("ada"), null);
      assertEquals(404, hidden.statusCode());

      var ok1 =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("sam"), null);
      bench.executor.quiesce();
      assertEquals(200, ok1.statusCode());
      assertEquals(thread.id(), YamlUtil.parseMap(ok1.body()).get("id"));
      assertEquals(2, bench.chat.processes.latest().written.size());
      assertTrue(bench.chat.processes.latest().written.get(1).contains("\"interrupt\""));

      var ok2 =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("sam"), null);
      bench.executor.quiesce();
      assertEquals(200, ok2.statusCode());
      assertEquals(2, bench.chat.processes.latest().written.size(), "interrupt written once");

      bench.chat.says(ENDS);
      bench.executor.quiesce();
      var idleStop =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("sam"), null);
      bench.executor.quiesce();
      assertEquals(200, idleStop.statusCode());
      assertEquals(2, bench.chat.processes.latest().written.size(), "no turn open writes nothing");

      var plain =
          bench.createThread(
              bench.samId, bench.acmeChannel.id(), "th-h-plain", "No agent", "Hello", List.of());
      var plainStop =
          http.send("POST", "/v1/threads/" + plain.id() + ":interrupt", http.tokenFor("sam"), null);
      bench.executor.quiesce();
      assertEquals(200, plainStop.statusCode());
      assertEquals(plain.id(), YamlUtil.parseMap(plainStop.body()).get("id"));

      bench.stores.agents().addAgent(bench.samId, plain.id(), "claude-code");
      var nowBody =
          Map.<String, Object>of("client_id", "msg-now-retry", "text", "Start now", "when", "now");
      var firstNow =
          http.send(
              "POST", "/v1/threads/" + plain.id() + "/messages", http.tokenFor("sam"), nowBody);
      assertEquals(201, firstNow.statusCode());
      bench.executor.quiesce();
      var retryFake = bench.chat.says(INIT);
      assertEquals(1, retryFake.written.size());
      var retriedNow =
          http.send(
              "POST", "/v1/threads/" + plain.id() + "/messages", http.tokenFor("sam"), nowBody);
      assertEquals(200, retriedNow.statusCode());
      bench.executor.quiesce();
      assertEquals(
          1, retryFake.written.size(), "retried client_id with when=now must not interrupt");
      retryFake.says(ENDS);
      retryFake.settle();
      bench.executor.quiesce();
    }
  }

  /**
   * i. Steps route returns items of the turn, pages by after with next, returns 404 for non-steps,
   * other thread, non-reader and malformed id, and exact "no longer kept" sentence after erasure.
   */
  @Test
  @SuppressWarnings("unchecked")
  void stepsRouteReturnsItemsPagesByAfterAndRefusesInvalidOrErased() throws Exception {
    try (var http = new ThreadHttp(bench)) {
      var thread =
          bench.createThread(
              bench.samId,
              bench.acmeChannel.id(),
              "th-i",
              "Steps",
              "Run tool",
              List.of("claude-code"));
      var otherThread =
          bench.createThread(
              bench.samId,
              bench.acmeChannel.id(),
              "th-i2",
              "Other",
              "Run tool too",
              List.of("claude-code"));
      bench.executor.quiesce();
      bench.chat.processes.processes.get(0).says(INIT, CALLS, RETURNS, ENDS);
      bench.chat.processes.processes.get(0).settle();
      bench.chat.processes.processes.get(1).says(INIT, CALLS, RETURNS, ENDS);
      bench.chat.processes.processes.get(1).settle();
      bench.executor.quiesce();

      var msgs = bench.messages(bench.samId, thread.id());
      var stepsMsg =
          msgs.stream()
              .filter(m -> m.kind() == ThreadMessages.MessageKind.STEPS)
              .findFirst()
              .orElseThrow();
      var textMsg =
          msgs.stream()
              .filter(m -> m.kind() == ThreadMessages.MessageKind.TEXT)
              .findFirst()
              .orElseThrow();

      var expectedSeq = Long.toString(bench.stores.streamLog().position());
      var res =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + stepsMsg.id().format(),
              http.tokenFor("sam"),
              null);
      assertEquals(200, res.statusCode(), res.body());
      assertEquals(Optional.of(expectedSeq), res.headers().firstValue(ChangeFeed.SEQ_HEADER));
      var body = YamlUtil.parseMap(res.body());
      var items = (List<Map<String, Object>>) body.get("items");
      assertEquals(
          List.of("message", "session", "tool", "tool_done", "turn_ended"),
          items.stream().map(it -> it.get("type")).toList());
      assertFalse(body.containsKey("next"));

      var outsideNote =
          bench.stores.messages().note(thread.id(), "claude-code", "Outside note.").orElseThrow();
      var messagesRes =
          http.send("GET", "/v1/threads/" + thread.id() + "/messages", http.tokenFor("sam"), null);
      assertEquals(200, messagesRes.statusCode(), messagesRes.body());
      var listed =
          (List<Map<String, Object>>) YamlUtil.parseMap(messagesRes.body()).get("messages");
      var turnId = thread.id() + ".1";
      var seenClientIds = new HashSet<String>();
      for (var msg : listed) {
        var cid = (String) msg.get("client_id");
        assertNotNull(cid, "GET .../messages must include client_id on every message: " + msg);
        assertTrue(seenClientIds.add(cid), "every message client_id must be distinct");
        if ("claude-code".equals(msg.get("author"))) {
          assertFalse(turnId.equals(cid), "agent client_id must not equal turn_id");
          if (outsideNote.id().format().equals(msg.get("id"))) {
            assertFalse(msg.containsKey("turn_id"), "note outside a turn omits turn_id");
          } else {
            assertEquals(turnId, msg.get("turn_id"));
          }
        }
      }

      var afterTool =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + stepsMsg.id().format() + "?after=3",
              http.tokenFor("sam"),
              null);
      assertEquals(200, afterTool.statusCode());
      var afterItems = (List<Map<String, Object>>) YamlUtil.parseMap(afterTool.body()).get("items");
      assertEquals(
          List.of("tool_done", "turn_ended"),
          afterItems.stream().map(it -> it.get("type")).toList());

      var notSteps =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + textMsg.id().format(),
              http.tokenFor("sam"),
              null);
      assertEquals(404, notSteps.statusCode());
      assertEquals(
          "That message is not an agent's steps in this thread.",
          ((Map<?, ?>) YamlUtil.parseMap(notSteps.body()).get("error")).get("message"));

      var wrongThread =
          http.send(
              "GET",
              "/v1/threads/" + otherThread.id() + "/steps/" + stepsMsg.id().format(),
              http.tokenFor("sam"),
              null);
      assertEquals(404, wrongThread.statusCode());
      assertEquals(
          "That message is not an agent's steps in this thread.",
          ((Map<?, ?>) YamlUtil.parseMap(wrongThread.body()).get("error")).get("message"));

      var nonReader =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + stepsMsg.id().format(),
              http.tokenFor("ada"),
              null);
      assertEquals(404, nonReader.statusCode());
      assertEquals(
          "Thread not found.",
          ((Map<?, ?>) YamlUtil.parseMap(nonReader.body()).get("error")).get("message"));

      var malformed =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/not-a-valid-id",
              http.tokenFor("sam"),
              null);
      assertEquals(404, malformed.statusCode());
      assertEquals(
          "That message is not an agent's steps in this thread.",
          ((Map<?, ?>) YamlUtil.parseMap(malformed.body()).get("error")).get("message"));

      var session = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
      var bigPayload = "{\"text\":\"" + "x".repeat(600_000) + "\"}";
      var seqA = bench.chat.store.append(session, "text", bigPayload, bench.chat.clock.instant());
      var seqB = bench.chat.store.append(session, "text", bigPayload, bench.chat.clock.instant());
      bench.chat.db.execute(
          "UPDATE thread_turns SET first_item = ?, last_item = ? WHERE thread_id = ? AND turn = 1",
          seqA,
          seqB,
          thread.id());
      var page1 =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + stepsMsg.id().format(),
              http.tokenFor("sam"),
              null);
      assertEquals(200, page1.statusCode());
      var page1Body = YamlUtil.parseMap(page1.body());
      assertEquals(1, ((List<?>) page1Body.get("items")).size());
      assertEquals(seqA, ((Number) page1Body.get("next")).longValue());

      var page2 =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + stepsMsg.id().format() + "?after=" + seqA,
              http.tokenFor("sam"),
              null);
      assertEquals(200, page2.statusCode());
      var page2Body = YamlUtil.parseMap(page2.body());
      assertEquals(1, ((List<?>) page2Body.get("items")).size());
      assertFalse(page2Body.containsKey("next"));

      bench.chat.host.forgetWorkspace("acme", "try");
      var erased =
          http.send(
              "GET",
              "/v1/threads/" + thread.id() + "/steps/" + stepsMsg.id().format(),
              http.tokenFor("sam"),
              null);
      assertEquals(404, erased.statusCode());
      assertEquals(
          "The detail of these steps is no longer kept.",
          ((Map<?, ?>) YamlUtil.parseMap(erased.body()).get("error")).get("message"));
    }
  }

  /**
   * j. Owner with no workspace gets one exact note, no chat row, no process, agent_handed
   * unchanged; once a workspace exists the next message hands everything.
   */
  @Test
  void noWorkspacePostsExactNoteAndLaterWorkspaceHandsEverything() {
    bench.chat.incus.onOk(
        "incus list --format json", "[" + ChatBench.workspace("tom", "tom", bench.tomId) + "]");
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-j",
            "No ws",
            "Need help",
            List.of("claude-code"));
    bench.executor.quiesce();

    assertEquals(0, bench.chat.chats());
    assertEquals(0, bench.chat.processes.starts.size());
    var msgs = bench.messages(bench.samId, thread.id());
    var notes = msgs.stream().filter(m -> m.kind() == ThreadMessages.MessageKind.NOTE).toList();
    assertEquals(1, notes.size());
    assertNull(notes.getFirst().turn());
    assertEquals("claude-code", notes.getFirst().authorId());
    assertEquals(
        "Sam has no workspace in acme, so Claude Code cannot work in this thread. Sam creates one"
            + " there, and the next message here starts it.",
        notes.getFirst().text());
    var handed =
        bench
            .chat
            .db
            .queryOne(
                "SELECT agent_handed FROM threads WHERE id = ?", row -> row.integer(0), thread.id())
            .orElseThrow();
    assertEquals(0L, handed);

    bench.chat.incus.onOk(
        "incus list --format json",
        "["
            + ChatBench.workspace("try", "sam", bench.samId)
            + ", "
            + ChatBench.workspace("tom", "tom", bench.tomId)
            + "]");
    bench.post(
        bench.samId,
        thread.id(),
        "msg-j2",
        "Created it",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals(1, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("Sam: Need help\n\nSam: Created it")),
        bench.chat.processes.latest().written);
  }

  /**
   * b. Mentioning an agent to join starts the turn with that message alone; POST /agents alone
   * starts nothing and earlier messages are never handed.
   */
  @Test
  void mentionJoiningStartsTurnWhileAddAgentAloneStartsNothing() {
    var created =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-b1",
            "Mention at create",
            "First ping",
            List.of("claude-code"));
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("Sam: First ping")), bench.chat.processes.latest().written);
    bench.chat.says(INIT, ENDS);
    bench.executor.quiesce();

    var joined =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-b2", "Mention later", "Before 1", List.of());
    bench.post(
        bench.tomId,
        joined.id(),
        "msg-b2-2",
        "Before 2",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());

    bench.post(
        bench.samId,
        joined.id(),
        "msg-b2-3",
        "Join now",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of("claude-code"));
    bench.executor.quiesce();
    assertEquals(2, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("Sam: Join now")), bench.chat.processes.latest().written);
    bench.chat.says(INIT, ENDS);
    bench.executor.quiesce();

    var added =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-b3", "Add agent", "Earlier", List.of());
    bench.stores.agents().addAgent(bench.samId, added.id(), "claude-code");
    bench.executor.quiesce();
    assertEquals(2, bench.chat.processes.starts.size(), "addAgent alone starts no process");

    bench.post(
        bench.samId,
        added.id(),
        "msg-b3-2",
        "After add",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(3, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("Sam: After add")), bench.chat.processes.latest().written);
  }

  /** d. Codex (project beta) takes a participant's message only as context. */
  @Test
  void codexTakesAParticipantsMessageOnlyAsContext() {
    bench
        .chat
        .fdes
        .logins()
        .store(bench.samId, Harnesses.of("codex"), "work", "api-key", "fake-codex-key");
    var thread =
        bench.createThread(bench.samId, bench.betaChannel.id(), "th-d", "Beta", "Start", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "codex");

    bench.post(
        bench.tomId,
        thread.id(),
        "msg-d1",
        "Participant context",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(0, bench.chat.processes.starts.size());
    assertEquals(0, bench.chat.chats());

    bench.post(
        bench.samId,
        thread.id(),
        "msg-d2",
        "Owner go",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());
    assertEquals("beta-dock", bench.chat.processes.starts.getFirst().container());
  }

  /**
   * k. Workspace finder never returns another person's workspace, prefers most recent then name,
   * and turns IO/interrupt errors into ApiException; admission refusals and signed_out become notes
   * and leave messages for the next turn.
   */
  @Test
  void workspaceFinderAndAdmissionRefusalsAndSignedOutWorkAsSpecified() {
    var onlyTom =
        new ScriptedShellExecutor(new ShellExec.Result(0, "[]", ""))
            .onOk(
                "incus list --format json",
                "[" + ChatBench.workspace("tom", "tom", bench.tomId) + "]");
    assertEquals(
        Optional.empty(),
        ThreadWorkspaces.finder(new BoxInstances(onlyTom)).find(bench.samId, "acme", null));

    var multiJson =
        "["
            + workspaceAt("acme", "older", "sam", bench.samId, "2026-11-27T08:00:00Z")
            + ", "
            + workspaceAt("acme", "zeta", "sam", bench.samId, "2026-11-27T09:00:00Z")
            + ", "
            + workspaceAt("acme", "alpha", "sam", bench.samId, "2026-11-27T09:00:00Z")
            + ", "
            + workspaceAt("beta", "newest", "sam", bench.samId, "2026-11-27T10:00:00Z")
            + "]";
    var multiIncus =
        new ScriptedShellExecutor(new ShellExec.Result(0, "[]", ""))
            .onOk("incus list --format json", multiJson);
    assertEquals(
        Optional.of("alpha"),
        ThreadWorkspaces.finder(new BoxInstances(multiIncus)).find(bench.samId, "acme", null));

    var failingShell =
        new ScriptedShellExecutor().onThrow("incus list", new IOException("incus down"));
    var ioErr =
        assertThrows(
            ApiException.class,
            () ->
                ThreadWorkspaces.finder(new BoxInstances(failingShell))
                    .find(bench.samId, "acme", null));
    assertTrue(ioErr.getMessage().contains("incus down"));

    var interruptingShell =
        (ShellExec)
            Proxy.newProxyInstance(
                ShellExec.class.getClassLoader(),
                new Class<?>[] {ShellExec.class},
                (proxy, method, args) -> {
                  throw new InterruptedException("stop");
                });
    var intErr =
        assertThrows(
            ApiException.class,
            () ->
                ThreadWorkspaces.finder(new BoxInstances(interruptingShell))
                    .find(bench.samId, "acme", null));
    assertTrue(Thread.interrupted(), "interrupt flag restored");
    assertTrue(intErr.getMessage().contains("Interrupted"));

    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-k-ni", "Not installed", "Hi", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    Acting.system(
        () ->
            new ProjectStore(bench.chat.db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: acme\nagent:\n  type: codex\n  install: [codex]\n")));
    bench.post(
        bench.samId,
        thread.id(),
        "msg-k1",
        "Try run",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    var niNote =
        bench.messages(bench.samId, thread.id()).stream()
            .filter(m -> m.kind() == ThreadMessages.MessageKind.NOTE)
            .findFirst()
            .orElseThrow();
    assertTrue(niNote.text().contains("not installed"), niNote.text());
    assertEquals(0, bench.chat.chats());

    Acting.system(
        () ->
            new ProjectStore(bench.chat.db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: acme\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
    bench.chat.processes.refusing(new IOException("launch failed"));
    bench.post(
        bench.samId,
        thread.id(),
        "msg-k2",
        "Second try",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertTrue(
        bench.messages(bench.samId, thread.id()).stream()
            .filter(m -> m.kind() == ThreadMessages.MessageKind.NOTE)
            .anyMatch(m -> m.text().contains("did not start")),
        "launch refusal becomes a note and unclaims");

    bench.chat.processes.refusing(null);
    bench.post(
        bench.samId,
        thread.id(),
        "msg-k3",
        "Third try",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(
        List.of(LiveStream.userMessage("Sam: Try run\n\nSam: Second try\n\nSam: Third try")),
        bench.chat.processes.latest().written);
    bench.chat.says(INIT, ENDS);
    bench.executor.quiesce();

    var tomThread =
        bench.createThread(
            bench.tomId,
            bench.acmeChannel.id(),
            "th-k-so",
            "Signed out",
            "Run inside",
            List.of("claude-code"));
    bench.executor.quiesce();
    bench.chat.says(NOT_LOGGED_IN, SIGN_IN_REFUSED);
    bench.executor.quiesce();
    var signedOutNote =
        bench.messages(bench.tomId, tomThread.id()).stream()
            .filter(m -> m.kind() == ThreadMessages.MessageKind.NOTE)
            .findFirst()
            .orElseThrow();
    assertEquals(
        "Claude Code is not signed in in Tom's workspace. Tom signs in there in a terminal, and the"
            + " next message here starts it.",
        signedOutNote.text());
  }

  /**
   * k (continued): no stored login and a form that does not sign in inside gets login_not_stored.
   */
  @Test
  void noStoredLoginWithKeyOnlyChatFormProducesLoginNotStoredNote() {
    var keyOnlyHarness = ChatFormsTest.signingInOutside();
    var customLaunch = ChatFormsTest.launching(bench.chat, name -> keyOnlyHarness);
    try (var customHost = bench.chat.restarted(customLaunch);
        var customTurns =
            new ThreadTurns(
                bench.stores,
                bench.turnStore,
                customHost.forThreads(),
                bench.executor,
                ThreadWorkspaces.finder(new BoxInstances(bench.chat.incus)),
                duration -> {},
                (pass, interval) -> () -> {})) {
      customHost.logs().setTap(customTurns.tap());
      var thread =
          bench
              .stores
              .threads()
              .createThread(
                  bench.tomId,
                  bench.acmeChannel.id(),
                  "th-k-keyonly",
                  "Key only",
                  "Hello",
                  ThreadStore.Visibility.CHANNEL,
                  List.of("claude-code"))
              .value();
      customTurns.posted(thread.id(), bench.tomId, false);
      bench.executor.quiesce();

      var note =
          bench.messages(bench.tomId, thread.id()).stream()
              .filter(m -> m.kind() == ThreadMessages.MessageKind.NOTE)
              .findFirst()
              .orElseThrow();
      assertEquals(
          "No Claude Code login stored for tom, so a Claude Code session cannot start in tom.",
          note.text());
      assertEquals(0, bench.chat.chats());

      bench
          .chat
          .fdes
          .logins()
          .store(bench.tomId, Harnesses.of("claude-code"), "work", "api-key", "fake-tom-key");
      bench
          .stores
          .messages()
          .postMessage(
              bench.tomId,
              thread.id(),
              "msg-k-key2",
              "Stored key now",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());
      customTurns.posted(thread.id(), bench.tomId, false);
      bench.executor.quiesce();
      assertEquals(
          List.of(LiveStream.userMessage("Tom: Hello\n\nTom: Stored key now")),
          bench.chat.processes.latest().written);
    }
  }

  private static Map<String, Object> parseEvent(StreamConnection.Delivery delivery) {
    return YamlUtil.parseMap(delivery.event().payload());
  }

  private static String workspaceAt(
      String project, String name, String owner, String id, String lastUsedAt) {
    return """
        {"name": "%s-%s", "status": "Running", "type": "container",
         "last_used_at": "%s",
         "config": {"user.sail.project": "%s", "user.sail.workspace": "%s",
                    "user.sail.ready": "1762941601000",
                    "user.sail.owner": "%s", "user.sail.owner_id": "%s"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(project, name, lastUsedAt, project, name, owner, id);
  }
}
