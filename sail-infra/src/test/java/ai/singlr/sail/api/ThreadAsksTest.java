/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static ai.singlr.sail.api.ChatBench.line;
import static ai.singlr.sail.api.ChatBench.over;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.Recorded;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end tests of agent asks in threads through the HTTP route, SSE stream and scripted harness
 * lines: permissions, questions, plans, Antigravity permissions, owner answers, non-owner and
 * validation refusals, idempotent retries, withdrawals across every lifecycle edge (including
 * restart), and per-person chat isolation.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ThreadAsksTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ASKS = line("02b-relay-stdio", 16);
  private static final String ALWAYS = line("02b-relay-stdio", 99);
  private static final String TWICE = line("05-answer-twice", 16);
  private static final String QUESTION = line("02-question-multi-select-and-own-words", 32);
  private static final String PLAN_REJECT = line("03b-plan-exit-plan-mode", 28);
  private static final String PLAN_APPROVE = line("03b-plan-exit-plan-mode", 58);
  private static final String CANCELLABLE = line("04a-cancel-request-by-interrupt", 16);
  private static final String CANCELS = line("04a-cancel-request-by-interrupt", 20);
  private static final String[] STOPS = {
    CANCELS,
    line("04a-cancel-request-by-interrupt", 21),
    line("04a-cancel-request-by-interrupt", 23),
    line("04a-cancel-request-by-interrupt", 24)
  };
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String WITHDRAWN = AskStore.withdrawnSentence("claude-code");
  private static final Duration WAIT = Duration.ofSeconds(10);

  @TempDir Path dir;
  private ThreadBench bench;
  private ThreadHttp http;

  @BeforeEach
  void setUp() throws IOException {
    bench = new ThreadBench(dir);
    http = new ThreadHttp(bench);
  }

  @AfterEach
  void tearDown() {
    http.close();
    bench.close();
  }

  @Test
  void permissionAskCreatesOneAskMessageMatchingChatFieldsEmitsToReadersAndHoldsLaterPosts()
      throws Exception {
    try (var samStream = http.openStream("/v1/stream", http.tokenFor("sam"));
        var tomStream = http.openStream("/v1/stream", http.tokenFor("tom"))) {
      drainLive(samStream);
      drainLive(tomStream);

      var threadId = startAgentThread("t-perm");
      drainEvents(samStream, 4);
      drainEvents(tomStream, 5);

      var fake = bench.chat.says(INIT, ASKS);
      var session = ThreadChatSessions.openOf(bench, threadId).id();

      var samFrame = samStream.nextFrame(WAIT);
      var tomFrame = tomStream.nextFrame(WAIT);
      assertEquals("message.added", samFrame.json().get("type"));
      assertEquals(samFrame.json(), tomFrame.json());

      var askMsg = objectOf(samFrame);
      assertEquals("claude-code", askMsg.get("author"));
      assertEquals("ask", askMsg.get("kind"));
      assertEquals(threadId + ".1", askMsg.get("turn_id"));
      var ask = mapOf(askMsg, "ask");
      assertEquals(bench.samId, ask.get("to"));
      assertEquals("a871f652-0656-42bf-8cc8-860ad0a34b79", ask.get("request_id"));
      assertEquals(List.of("allow", "deny"), ask.get("options"));
      assertEquals(chatItemFields(session, "permission"), ask.get("request"));
      assertEquals(mapOf(ask, "request").get("words"), ask.get("question"));
      assertTrue(bench.stores.threads().thread(bench.samId, threadId).value().turnOpen());

      var writtenBefore = fake.written.size();
      bench.post(
          bench.tomId,
          threadId,
          "m-wait",
          "hold on",
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of());
      bench.executor.quiesce();
      assertEquals(writtenBefore, fake.written.size());

      var alwaysThread = startAgentThread("t-always");
      bench.chat.says(INIT, ALWAYS);
      var alwaysSession = ThreadChatSessions.openOf(bench, alwaysThread).id();
      var alwaysMsg = latestMessage(alwaysThread, "sam");
      var alwaysAsk = mapOf(alwaysMsg, "ask");
      assertEquals(List.of("allow", "allow_always", "deny"), alwaysAsk.get("options"));
      assertEquals(chatItemFields(alwaysSession, "permission"), alwaysAsk.get("request"));
    }
  }

  @Test
  void questionPlanAndAntigravityPermissionProduceAskMessagesWithExactOptionsAndRequestFields()
      throws Exception {
    var qThread = startAgentThread("t-q");
    bench.chat.says(INIT, QUESTION);
    var qSession = ThreadChatSessions.openOf(bench, qThread).id();
    var qAsk = mapOf(latestMessage(qThread, "sam"), "ask");
    assertEquals(List.of("answer"), qAsk.get("options"));
    assertEquals("Which colors?\nWhich size?", qAsk.get("question"));
    assertEquals(chatItemFields(qSession, "question"), qAsk.get("request"));

    var pThread = startAgentThread("t-plan");
    bench.chat.says(INIT, PLAN_REJECT);
    var pSession = ThreadChatSessions.openOf(bench, pThread).id();
    var pAsk = mapOf(latestMessage(pThread, "sam"), "ask");
    assertEquals(List.of("allow", "deny"), pAsk.get("options"));
    assertEquals(chatItemFields(pSession, "plan"), pAsk.get("request"));

    enableAntigravity();
    var agyTool = antigravityLine(11);
    var agyPending = antigravityLine(12);
    var agyPerm = antigravityLine(13);
    var agyAsked = new CountDownLatch(1);
    var agyPromptId = new AtomicReference<Object>();
    bench.chat.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          fake.onWrite(
              raw -> {
                var msg = YamlUtil.parseJsonLine(raw, 1 << 20);
                var id = msg.get("id");
                var method = String.valueOf(msg.get("method"));
                if ("initialize".equals(method)) {
                  fake.says(
                      "{\"jsonrpc\":\"2.0\",\"id\":\""
                          + id
                          + "\",\"result\":{\"protocolVersion\":1}}");
                } else if ("session/new".equals(method)) {
                  fake.says(
                      "{\"jsonrpc\":\"2.0\",\"id\":\""
                          + id
                          + "\",\"result\":{\"sessionId\":\"5ba51188-8034-4666-ad22-cb14a245f646\","
                          + "\"modes\":{\"currentModeId\":\"default\"}}}");
                } else if ("session/prompt".equals(method)) {
                  agyPromptId.set(id);
                  fake.says(agyTool, agyPending, agyPerm);
                  agyAsked.countDown();
                }
              });
        });

    var agyThread =
        bench
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "t-agy",
                "Agy",
                "Run echo",
                List.of("antigravity"))
            .id();
    bench.executor.quiesce();
    assertTrue(agyAsked.await(10, TimeUnit.SECONDS));
    var agyFake = bench.chat.processes.latest();
    agyFake.settle();

    var agySession = ThreadChatSessions.openOf(bench, agyThread).id();
    var agyAskMsg = latestMessage(agyThread, "sam");
    assertEquals("antigravity", agyAskMsg.get("author"));
    var agyAsk = mapOf(agyAskMsg, "ask");
    assertEquals(List.of("allow", "deny"), agyAsk.get("options"));
    assertEquals(chatItemFields(agySession, "permission"), agyAsk.get("request"));

    var agyAllowed =
        answerAsk(
            agyThread,
            agyAskMsg.get("id").toString(),
            "sam",
            Map.of("client_id", "c-agy-allow", "decision", "allow"));
    assertEquals(201, agyAllowed.statusCode());
    var writtenAgy =
        agyFake.written.stream()
            .map(l -> YamlUtil.parseJsonLine(l, 1 << 20))
            .filter(m -> "1".equals(String.valueOf(m.get("id"))) && m.containsKey("result"))
            .toList();
    assertEquals(1, writtenAgy.size());
    assertEquals(
        Map.of("outcome", Map.of("outcome", "selected", "optionId", "allow")),
        writtenAgy.getFirst().get("result"));
    agyFake.says(
        "{\"jsonrpc\":\"2.0\",\"id\":\""
            + agyPromptId.get()
            + "\",\"result\":{\"stopReason\":\"end_turn\"}}");
    agyFake.settle();
  }

  @Test
  void ownerAnswersEveryAskKindWritingExactHarnessLineAdvancingReadMarkAndContinuingTurn()
      throws Exception {
    try (var samDev1 = http.openStream("/v1/stream", http.tokenFor("sam"));
        var samDev2 = http.openStream("/v1/stream", http.tokenFor("sam"));
        var tomDev = http.openStream("/v1/stream", http.tokenFor("tom"))) {
      drainLive(samDev1);
      drainLive(samDev2);
      drainLive(tomDev);

      var tAllow = startAgentThread("t-ans-allow");
      drainEvents(samDev1, 4);
      drainEvents(samDev2, 4);
      drainEvents(tomDev, 5);

      var fakeAllow = bench.chat.says(INIT, ASKS);
      var askFrame = samDev1.nextFrame(WAIT);
      samDev2.nextFrame(WAIT);
      tomDev.nextFrame(WAIT);
      var askId = objectOf(askFrame).get("id").toString();
      var opened = samDev1.nextFrame(WAIT);
      assertEquals("thread.changed", opened.json().get("type"));
      assertEquals(
          Map.of(
              "message",
              askId,
              "to",
              bench.samId,
              "by",
              "claude-code",
              "summary",
              "Write current date into stamp.txt"),
          mapOf(objectOf(opened), "ask"));
      assertEquals(opened.json(), samDev2.nextFrame(WAIT).json());
      assertEquals(opened.json(), tomDev.nextFrame(WAIT).json());
      var asked = samDev1.nextFrame(WAIT);
      assertEquals("inbox.added", asked.json().get("type"));
      assertEquals("approval", objectOf(asked).get("kind"));
      assertEquals(askId, objectOf(asked).get("message"));
      assertEquals(asked.json(), samDev2.nextFrame(WAIT).json());
      var needsYouOn = samDev1.nextFrame(WAIT);
      assertEquals("channel.changed", needsYouOn.json().get("type"));
      assertEquals(Boolean.TRUE, objectOf(needsYouOn).get("needs_you"));
      assertEquals(needsYouOn.json(), samDev2.nextFrame(WAIT).json());
      var unreadOn = samDev1.nextFrame(WAIT);
      assertEquals("counts.changed", unreadOn.json().get("type"));
      assertEquals(1, objectOf(unreadOn).get("unread_threads"));
      assertEquals(unreadOn.json(), samDev2.nextFrame(WAIT).json());

      var res =
          answerAsk(tAllow, askId, "sam", Map.of("client_id", "c-allow", "decision", "allow"));
      assertEquals(201, res.statusCode());
      assertEquals(
          Long.toString(bench.stores.streamLog().position()),
          res.headers().firstValue(MessagingViews.SEQ_HEADER).orElseThrow());
      assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 17)), controlResponses(fakeAllow));

      var s1Added = samDev1.nextFrame(WAIT);
      var s1Changed = samDev1.nextFrame(WAIT);
      var s1Settled = samDev1.nextFrame(WAIT);
      var s2Added = samDev2.nextFrame(WAIT);
      var s2Changed = samDev2.nextFrame(WAIT);
      var s2Settled = samDev2.nextFrame(WAIT);
      var tAdded = tomDev.nextFrame(WAIT);
      var tChanged = tomDev.nextFrame(WAIT);
      var tSettled = tomDev.nextFrame(WAIT);

      assertEquals("thread.changed", s1Settled.json().get("type"));
      assertFalse(objectOf(s1Settled).containsKey("ask"));
      assertEquals("thread.read", samDev1.nextFrame(WAIT).json().get("type"));
      var gone = samDev1.nextFrame(WAIT);
      assertEquals("inbox.removed", gone.json().get("type"));
      assertEquals(
          Map.of("id", objectOf(asked).get("id"), "inbox_open", 0, "inbox_needs_you", 0),
          objectOf(gone));
      var needsYouOff = samDev1.nextFrame(WAIT);
      assertEquals("channel.changed", needsYouOff.json().get("type"));
      assertEquals(Boolean.FALSE, objectOf(needsYouOff).get("needs_you"));
      assertEquals(s1Settled.json(), s2Settled.json());
      assertEquals(s1Settled.json(), tSettled.json());

      assertEquals("message.added", s1Added.json().get("type"));
      assertEquals("message.changed", s1Changed.json().get("type"));
      assertEquals(s1Added.json(), s2Added.json());
      assertEquals(s1Added.json(), tAdded.json());
      assertEquals(s1Changed.json(), s2Changed.json());
      assertEquals(s1Changed.json(), tChanged.json());

      var answerObj = objectOf(s1Added);
      assertEquals("answer", answerObj.get("kind"));
      assertEquals(bench.samId, answerObj.get("author"));
      assertEquals("c-allow", answerObj.get("client_id"));
      assertEquals(Map.of("ask", askId, "decision", "allow"), answerObj.get("answer"));

      var changedAsk = mapOf(objectOf(s1Changed), "ask");
      assertEquals(
          Map.of("by", bench.samId, "decision", "allow", "answer", answerObj.get("id")),
          changedAsk.get("answered"));
      assertEquals(3L, bench.stores.threads().thread(bench.samId, tAllow).value().lastReadSeq());

      bench.chat.says(TEXT_STARTS, TEXT, ENDS);
      bench.executor.quiesce();
      assertFalse(bench.stores.threads().thread(bench.samId, tAllow).value().turnOpen());
      assertEquals("text", latestMessage(tAllow, "sam").get("kind"));
    }

    var tAlways = startAgentThread("t-ans-always");
    var fakeAlways = bench.chat.says(INIT, ALWAYS);
    var alwaysId = latestMessage(tAlways, "sam").get("id").toString();
    assertEquals(
        201,
        answerAsk(
                tAlways,
                alwaysId,
                "sam",
                Map.of("client_id", "c-always", "decision", "allow_always"))
            .statusCode());
    assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 100)), controlResponses(fakeAlways));

    var tDeny = startAgentThread("t-ans-deny");
    var fakeDeny = bench.chat.says(INIT, TWICE);
    var denyId = latestMessage(tDeny, "sam").get("id").toString();
    assertEquals(
        201,
        answerAsk(
                tDeny,
                denyId,
                "sam",
                Map.of(
                    "client_id", "c-deny", "decision", "deny", "message", "DENIED-tamarind-4417"))
            .statusCode());
    assertEquals(List.of(Recorded.parsed("05-answer-twice", 17)), controlResponses(fakeDeny));

    var tQuestion = startAgentThread("t-ans-q");
    var fakeQ = bench.chat.says(INIT, QUESTION);
    var qId = latestMessage(tQuestion, "sam").get("id").toString();
    var qAnswers = new LinkedHashMap<String, Object>();
    qAnswers.put("Which colors?", Map.of("chosen", List.of("Red", "Blue")));
    qAnswers.put("Which size?", Map.of("own", "teal, but only on weekends"));
    assertEquals(
        201,
        answerAsk(
                tQuestion,
                qId,
                "sam",
                Map.of("client_id", "c-q", "decision", "answer", "answers", qAnswers))
            .statusCode());
    assertEquals(
        List.of(Recorded.parsed("02-question-multi-select-and-own-words", 34)),
        controlResponses(fakeQ));

    var tPlanRej = startAgentThread("t-ans-plan-rej");
    var fakePlanRej = bench.chat.says(INIT, PLAN_REJECT);
    var planRejId = latestMessage(tPlanRej, "sam").get("id").toString();
    assertEquals(
        201,
        answerAsk(
                tPlanRej,
                planRejId,
                "sam",
                Map.of(
                    "client_id",
                    "c-plan-rej",
                    "decision",
                    "deny",
                    "message",
                    "Change the plan: write the word bye instead."))
            .statusCode());
    assertEquals(
        List.of(Recorded.parsed("03b-plan-exit-plan-mode", 29)), controlResponses(fakePlanRej));

    var tPlanApp = startAgentThread("t-ans-plan-app");
    var fakePlanApp = bench.chat.says(INIT, PLAN_APPROVE);
    var planAppId = latestMessage(tPlanApp, "sam").get("id").toString();
    assertEquals(
        201,
        answerAsk(
                tPlanApp, planAppId, "sam", Map.of("client_id", "c-plan-app", "decision", "allow"))
            .statusCode());
    assertEquals(
        List.of(Recorded.parsed("03b-plan-exit-plan-mode", 59)), controlResponses(fakePlanApp));
  }

  @Test
  void nonOwnerGets403WithoutWritingAnythingAndInvisibleOrNonAskGets404() throws Exception {
    bench.stores.channels().addMember(bench.samId, bench.acmeChannel.id(), bench.adaId);
    var openThread = startAgentThread("t-auth-open");
    var fake = bench.chat.says(INIT, ASKS);
    var askId = latestMessage(openThread, "sam").get("id").toString();
    var writtenBefore = fake.written.size();
    var posBefore = bench.stores.streamLog().position();

    for (var handle : List.of("tom", "ada")) {
      var refused =
          answerAsk(
              openThread, askId, handle, Map.of("client_id", "c-" + handle, "decision", "allow"));
      assertEquals(403, refused.statusCode());
      assertEquals("Only Sam answers this.", errorMessage(refused));
    }
    bench.stores.agents().setDirect(bench.samId, openThread, ThreadAgents.Direct.PARTICIPANTS);
    var memberRefused =
        answerAsk(openThread, askId, "tom", Map.of("client_id", "c-tom-mem", "decision", "allow"));
    assertEquals(403, memberRefused.statusCode());
    assertEquals("Only Sam answers this.", errorMessage(memberRefused));
    assertEquals(writtenBefore, fake.written.size());
    assertEquals(posBefore + 1, bench.stores.streamLog().position());

    var secretThread =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "t-auth-sec",
                "Secret",
                "Run",
                ThreadStore.Visibility.RESTRICTED,
                List.of("claude-code"))
            .value()
            .id();
    bench.turns.posted(secretThread, bench.samId, false);
    bench.executor.quiesce();
    bench.chat.says(INIT, ASKS);
    var secAskId = latestMessage(secretThread, "sam").get("id").toString();

    var invisible =
        answerAsk(secretThread, secAskId, "ada", Map.of("client_id", "c-inv", "decision", "allow"));
    assertEquals(404, invisible.statusCode());
    assertEquals("Thread not found.", errorMessage(invisible));

    var invisibleMalformed =
        answerAsk(
            secretThread, "not-an-id", "ada", Map.of("client_id", "c-im", "decision", "allow"));
    assertEquals(404, invisibleMalformed.statusCode());
    assertEquals("Thread not found.", errorMessage(invisibleMalformed));

    for (var badMsg : List.of(openThread + ".1", secretThread + ".2", "not-an-id")) {
      var notFound =
          answerAsk(
              openThread,
              badMsg,
              "sam",
              Map.of("client_id", "c-bad-" + badMsg, "decision", "allow"));
      assertEquals(404, notFound.statusCode());
      assertEquals("That message is not an agent's ask in this thread.", errorMessage(notFound));
    }
  }

  @Test
  void answeringTwiceHandlesIdempotentRetryClientIdConflictAndAlreadyAnswered() throws Exception {
    var threadId = startAgentThread("t-twice");
    var fake = bench.chat.says(INIT, ASKS);
    var askId = latestMessage(threadId, "sam").get("id").toString();

    var first =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-same", "decision", "allow"));
    assertEquals(201, first.statusCode());
    assertEquals(1, controlResponses(fake).size());

    var retry =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-same", "decision", "allow"));
    assertEquals(200, retry.statusCode());
    assertEquals(first.body(), retry.body());
    assertEquals(1, controlResponses(fake).size());

    var diffBody =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-same", "decision", "deny"));
    assertEquals(409, diffBody.statusCode());

    var already =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-other", "decision", "allow"));
    assertEquals(409, already.statusCode());
    assertEquals("Sam answered this already.", errorMessage(already));
    assertEquals(1, controlResponses(fake).size());
  }

  @Test
  void withdrawnAcrossEveryLifecyclePathEmitsOneMessageChangedAndRefusesLaterAnswer()
      throws Exception {
    assertWithdrawnPath(
        "t-wd-harness",
        CANCELLABLE,
        (threadId, fake) -> {
          fake.says(CANCELS);
          fake.settle();
        });

    assertWithdrawnPath(
        "t-wd-end",
        ASKS,
        (threadId, fake) -> {
          fake.says(ENDS);
          fake.settle();
          bench.executor.quiesce();
        });

    assertWithdrawnPath(
        "t-wd-interrupt",
        CANCELLABLE,
        (threadId, fake) -> {
          assertEquals(
              200,
              http.send(
                      "POST", "/v1/threads/" + threadId + ":interrupt", http.tokenFor("sam"), null)
                  .statusCode());
          bench.executor.quiesce();
          fake.says(STOPS);
          fake.settle();
          bench.executor.quiesce();
        });

    assertWithdrawnPath(
        "t-wd-now",
        CANCELLABLE,
        (threadId, fake) -> {
          bench.post(
              bench.tomId,
              threadId,
              "m-now",
              "stop and pivot",
              ThreadMessages.ReplyWhen.NOW,
              List.of());
          bench.executor.quiesce();
          fake.says(STOPS);
          fake.settle();
          bench.executor.quiesce();
        });

    assertWithdrawnPath(
        "t-wd-remove-agent",
        ASKS,
        (threadId, fake) -> {
          assertEquals(
              200,
              http.send(
                      "DELETE",
                      "/v1/threads/" + threadId + "/agents/claude-code",
                      http.tokenFor("sam"),
                      null)
                  .statusCode());
          bench.executor.quiesce();
          over(fake);
        });

    assertWithdrawnPath(
        "t-wd-die",
        ASKS,
        (threadId, fake) -> {
          fake.exits(1);
          over(fake);
          bench.executor.quiesce();
        });

    var brokenThread = startAgentThread("t-wd-stdin");
    var brokenFake = bench.chat.says(INIT, ASKS);
    var brokenAskId = latestMessage(brokenThread, "sam").get("id").toString();
    brokenFake.breaksStdin();
    var stdinAccepted =
        answerAsk(
            brokenThread, brokenAskId, "sam", Map.of("client_id", "c-brk", "decision", "allow"));
    over(brokenFake);
    bench.executor.quiesce();
    assertEquals(201, stdinAccepted.statusCode());
    var brokenAsk = mapOf(findMessage(brokenThread, brokenAskId, "sam"), "ask");
    assertEquals(
        bench.samId,
        mapOf(brokenAsk, "answered").get("by"),
        "the thread keeps the answer its owner gave, as the chat's log does");
    assertNull(brokenAsk.get("withdrawn"));
    var brokenLatest = latestMessage(brokenThread, "sam");
    assertEquals("note", brokenLatest.get("kind"));
    assertTrue(
        brokenLatest.get("text").toString().contains("did not get your answer"),
        "expected turn-cut note on broken stdin, got: " + brokenLatest);

    var restartThread = startAgentThread("t-wd-restart");
    var restartConn = bench.openStream(bench.samId);
    bench.drain(restartConn);
    bench.chat.says(INIT, ASKS);
    var restartAskId = latestMessage(restartThread, "sam").get("id").toString();
    bench.drain(restartConn);

    try (var restarted = bench.restarted()) {
      restarted.host().reclaim();
      restarted.turns().recover();
      bench.executor.quiesce();
      var changed =
          bench.drain(restartConn).stream()
              .map(StreamConnection.Delivery::event)
              .filter(e -> e != null && e.type() == StreamLog.EventType.MESSAGE_CHANGED)
              .toList();
      assertEquals(1, changed.size());
      assertEquals(
          WITHDRAWN,
          mapOf(findMessage(restartThread, restartAskId, "sam"), "ask").get("withdrawn"));
      var afterRestart =
          answerAsk(
              restartThread,
              restartAskId,
              "sam",
              Map.of("client_id", "c-rst", "decision", "allow"));
      assertEquals(409, afterRestart.statusCode());
      assertEquals(WITHDRAWN, errorMessage(afterRestart));
    }

    var leaveThread = startAgentThread("t-wd-owner-left");
    var leaveConn = bench.openStream(bench.tomId);
    bench.drain(leaveConn);
    var leaveFake = bench.chat.says(INIT, ASKS);
    var leaveAskId = latestMessage(leaveThread, "sam").get("id").toString();
    bench.drain(leaveConn);
    assertEquals(
        204,
        http.send(
                "DELETE",
                "/v1/channels/" + bench.acmeChannel.id() + "/members/" + bench.samId,
                http.tokenFor("sam"),
                null)
            .statusCode());
    bench.executor.quiesce();
    over(leaveFake);
    var leaveChanged =
        bench.drain(leaveConn).stream()
            .map(StreamConnection.Delivery::event)
            .filter(e -> e != null && e.type() == StreamLog.EventType.MESSAGE_CHANGED)
            .toList();
    assertEquals(1, leaveChanged.size());
    assertEquals(
        WITHDRAWN, mapOf(findMessage(leaveThread, leaveAskId, "tom"), "ask").get("withdrawn"));
  }

  @Test
  void invalidBodiesAndUnsupportedDecisionsReturnExactChat422RefusalsWithoutWriting()
      throws Exception {
    var threadId = startAgentThread("t-bad");
    var fake = bench.chat.says(INIT, ASKS);
    var askId = latestMessage(threadId, "sam").get("id").toString();
    var writtenBefore = fake.written.size();

    var badQuery =
        http.send(
            "POST",
            "/v1/threads/" + threadId + "/messages/" + askId + ":answer?extra=1",
            http.tokenFor("sam"),
            Map.of("client_id", "c-q", "decision", "allow"));
    assertEquals(422, badQuery.statusCode());
    assertEquals("Unknown query parameter 'extra'.", errorMessage(badQuery));

    var unknownField =
        answerAsk(
            threadId, askId, "sam", Map.of("client_id", "c-f", "decision", "allow", "extra", "no"));
    assertEquals(422, unknownField.statusCode());
    assertEquals("Unknown field 'extra'.", errorMessage(unknownField));

    var missingClientId = answerAsk(threadId, askId, "sam", Map.of("decision", "allow"));
    assertEquals(422, missingClientId.statusCode());
    assertEquals("client_id is required.", errorMessage(missingClientId));

    var nonStringClientId =
        answerAsk(threadId, askId, "sam", Map.of("client_id", 123, "decision", "allow"));
    assertEquals(422, nonStringClientId.statusCode());
    assertEquals("client_id must be a string.", errorMessage(nonStringClientId));

    for (var body :
        List.of(
            Map.<String, Object>of("client_id", "c1", "decision", "maybe"),
            Map.<String, Object>of("client_id", "c2", "decision", "allow", "message", "why"),
            Map.<String, Object>of(
                "client_id",
                "c3",
                "decision",
                "allow",
                "answers",
                Map.of("Q?", Map.of("own", "x"))),
            Map.<String, Object>of(
                "client_id", "c4", "decision", "answer", "answers", Map.of("Q?", Map.of())))) {
      var chatBody = new LinkedHashMap<>(body);
      chatBody.remove("client_id");
      var expected =
          assertThrows(IllegalArgumentException.class, () -> ChatAnswers.reply(chatBody))
              .getMessage();
      var refused = answerAsk(threadId, askId, "sam", body);
      assertEquals(422, refused.statusCode());
      assertEquals(expected, errorMessage(refused));
    }

    var personal = bench.chat.samsChat();
    bench.chat.send(personal, "Run date");
    bench.chat.says(INIT, ASKS);
    var reqId = "a871f652-0656-42bf-8cc8-860ad0a34b79";

    for (var badDecision :
        List.of(
            Map.<String, Object>of("decision", "allow_always"),
            Map.<String, Object>of(
                "decision", "answer", "answers", Map.of("Q?", Map.of("own", "yes"))))) {
      var personalError =
          assertThrows(
                  IllegalArgumentException.class,
                  () ->
                      as(
                          "sam",
                          () -> bench.chat.host.answers().answer(personal, reqId, badDecision)))
              .getMessage();
      var threadBody = new LinkedHashMap<>(badDecision);
      threadBody.put("client_id", "c-unsup-" + badDecision.get("decision"));
      var threadRefused = answerAsk(threadId, askId, "sam", threadBody);
      assertEquals(422, threadRefused.statusCode());
      assertEquals(personalError, errorMessage(threadRefused));
    }
    assertEquals(writtenBefore, fake.written.size());

    assertEquals(
        201,
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-still-open", "decision", "allow"))
            .statusCode());
  }

  @Test
  void perPersonChatNeverTouchesAskStoreAndItsOwnAnswerRouteRefusesThreadConversations()
      throws Exception {
    var withTap = measurePersonalRequestTurn();
    bench.chat.host.logs().setTap(ChatLog.Tap.NONE);
    var withoutTap = measurePersonalRequestTurn();
    assertEquals(withoutTap, withTap);

    var threadId = startAgentThread("t-iso");
    bench.chat.says(INIT, ASKS);
    var threadSession = ThreadChatSessions.openOf(bench, threadId).id();
    var threadOnChatRoute =
        http.send(
            "POST",
            "/v1/sessions/" + threadSession + "/chat/requests/a871f652-0656-42bf-8cc8-860ad0a34b79",
            http.tokenFor("sam"),
            Map.of("decision", "allow"));
    assertEquals(404, threadOnChatRoute.statusCode());

    var personal = bench.chat.samsChat();
    bench.chat.send(personal, "Run date");
    bench.chat.says(INIT, ASKS);
    var personalOnChatRoute =
        http.send(
            "POST",
            "/v1/sessions/" + personal + "/chat/requests/a871f652-0656-42bf-8cc8-860ad0a34b79",
            http.tokenFor("sam"),
            Map.of("decision", "allow"));
    assertEquals(200, personalOnChatRoute.statusCode());

    var restricted =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "t-noturns-sec",
                "Secret",
                "Only Sam",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    var noTurns = MessagingRouter.Turns.none(bench.stores);
    var visibleNotFound =
        assertThrows(
            MessagingNotFoundException.class,
            () ->
                noTurns.answer(
                    bench.samId,
                    restricted.id(),
                    restricted.id() + ".1",
                    "c-nt-1",
                    new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
    assertEquals(
        "That message is not an agent's ask in this thread.", visibleNotFound.getMessage());
    var invisibleNotFound =
        assertThrows(
            MessagingNotFoundException.class,
            () ->
                noTurns.answer(
                    bench.adaId,
                    restricted.id(),
                    restricted.id() + ".1",
                    "c-nt-2",
                    new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
    assertEquals("Thread not found.", invisibleNotFound.getMessage());
  }

  @FunctionalInterface
  private interface WithdrawAction {
    void trigger(String threadId, FakeAgentProcess.Fake fake) throws Exception;
  }

  private void assertWithdrawnPath(String clientId, String askLine, WithdrawAction action)
      throws Exception {
    var threadId = startAgentThread(clientId);
    var conn = bench.openStream(bench.samId);
    bench.drain(conn);
    var fake = bench.chat.says(INIT, askLine);
    var askId = latestMessage(threadId, "sam").get("id").toString();
    bench.drain(conn);

    action.trigger(threadId, fake);

    var changed =
        bench.drain(conn).stream()
            .map(StreamConnection.Delivery::event)
            .filter(e -> e != null && e.type() == StreamLog.EventType.MESSAGE_CHANGED)
            .toList();
    assertEquals(1, changed.size(), clientId);
    var storedAsk = mapOf(findMessage(threadId, askId, "sam"), "ask");
    assertEquals(WITHDRAWN, storedAsk.get("withdrawn"), clientId);

    var late =
        answerAsk(
            threadId, askId, "sam", Map.of("client_id", "c-late-" + clientId, "decision", "allow"));
    assertEquals(409, late.statusCode(), clientId);
    assertEquals(WITHDRAWN, errorMessage(late), clientId);
  }

  private long measurePersonalRequestTurn() {
    var session = bench.chat.samsChat();
    bench.chat.send(session, "Run date");
    var before = bench.chat.db.statements();
    bench.chat.says(INIT, ASKS);
    as(
        "sam",
        () ->
            bench
                .chat
                .host
                .answers()
                .answer(
                    session, "a871f652-0656-42bf-8cc8-860ad0a34b79", Map.of("decision", "allow")));
    bench.chat.says(CANCELLABLE, CANCELS, ENDS);
    return bench.chat.db.statements() - before;
  }

  @Test
  void anAnswerTheHarnessActsOnAtOnceIsStillItsAsksAnswerWhenTheTurnEnds() throws Exception {
    var threadId = startAgentThread("t-fast");
    var fake = bench.chat.says(INIT, ASKS);
    var askId = latestMessage(threadId, "sam").get("id").toString();
    fake.onWrite(line -> fake.says(ENDS));

    var answered =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-fast", "decision", "allow"));
    fake.settle();
    bench.executor.quiesce();

    assertEquals(201, answered.statusCode(), answered.body());
    var ask = mapOf(findMessage(threadId, askId, "sam"), "ask");
    assertEquals(bench.samId, mapOf(ask, "answered").get("by"));
    assertNull(ask.get("withdrawn"));
    assertFalse(bench.stores.threads().thread(bench.samId, threadId).value().turnOpen());
  }

  @Test
  void someoneNotAskedIsToldOnlyThatOnceItWasAnsweredToo() throws Exception {
    var threadId = startAgentThread("t-told");
    bench.chat.says(INIT, ASKS);
    var askId = latestMessage(threadId, "sam").get("id").toString();
    assertEquals(
        201,
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-own", "decision", "allow"))
            .statusCode());

    var refused =
        answerAsk(threadId, askId, "tom", Map.of("client_id", "c-tom", "decision", "allow"));

    assertEquals(403, refused.statusCode());
    assertEquals("Only Sam answers this.", errorMessage(refused));
  }

  @Test
  void aQuestionNamedByAnythingButItsTextIsRefusedInTheChatsWords() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ChatAnswers.reply(
                    Map.of("decision", "answer", "answers", Map.of(1, Map.of("own", "yes")))));

    assertEquals(
        "An answer to a question names only chosen, its labels, and own, the person's words.",
        refused.getMessage());
  }

  @Test
  void stalledHarnessStdinReturnsPromptlyAndConcurrentSameClientIdRetryReturns200()
      throws Exception {
    var threadId = startAgentThread("t-stalled-v1");
    var fake = bench.chat.says(INIT, ASKS);
    var askId = latestMessage(threadId, "sam").get("id").toString();
    fake.stopsReading();

    var started = System.nanoTime();
    var response =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-stalled", "decision", "allow"));
    var elapsedMs = (System.nanoTime() - started) / 1_000_000L;

    assertEquals(201, response.statusCode());
    assertTrue(
        elapsedMs < 3_000L,
        "Expected :answer to return promptly even with stalled stdin, took " + elapsedMs + "ms");
    var ask = mapOf(findMessage(threadId, askId, "sam"), "ask");
    assertEquals(bench.samId, mapOf(ask, "answered").get("by"));

    // Retry with the same client_id returns 200 idempotently even while stdin is still stalled.
    var retry =
        answerAsk(threadId, askId, "sam", Map.of("client_id", "c-stalled", "decision", "allow"));
    assertEquals(200, retry.statusCode());
    assertEquals(response.body(), retry.body());

    // Release stalled stdin cleanly for teardown.
    fake.exits(0);
    over(fake);
    bench.executor.quiesce();

    // Concurrent same-client_id retry race: multiple simultaneous callers with identical client_id
    // must receive one 201 and the rest 200, never 409.
    var raceThread = startAgentThread("t-race-v1");
    var raceFake = bench.chat.says(INIT, ASKS);
    var raceAskId = latestMessage(raceThread, "sam").get("id").toString();
    var startGate = new java.util.concurrent.CountDownLatch(1);
    var statuses = new java.util.concurrent.CopyOnWriteArrayList<Integer>();
    try (var pool = java.util.concurrent.Executors.newVirtualThreadPerTaskExecutor()) {
      for (var i = 0; i < 6; i++) {
        pool.submit(
            () -> {
              startGate.await();
              var res =
                  answerAsk(
                      raceThread,
                      raceAskId,
                      "sam",
                      Map.of("client_id", "c-race-same", "decision", "allow"));
              statuses.add(res.statusCode());
              return null;
            });
      }
      startGate.countDown();
    }
    assertEquals(6, statuses.size());
    assertEquals(1L, statuses.stream().filter(s -> s == 201).count());
    assertEquals(5L, statuses.stream().filter(s -> s == 200).count());
    var deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(5);
    while (controlResponses(raceFake).isEmpty() && System.nanoTime() < deadline) {
      Thread.sleep(10);
    }
    assertEquals(1, controlResponses(raceFake).size());
  }

  /**
   * A thread of sam's whose agent's first turn is open, in the workspace it shares with his other
   * threads (rule 9), so the many this suite starts are held to no cap of computers.
   */
  private String startAgentThread(String clientId) {
    var thread =
        bench.createSharedThread(
            bench.samId,
            bench.acmeChannel.id(),
            clientId,
            "Ask " + clientId,
            "Run the check",
            List.of("claude-code"),
            "try");
    bench.executor.quiesce();
    return thread.id();
  }

  @Test
  void answeringFileWriteAndEditAsksUnderArtifactsSucceedsAndResumesTurn() throws Exception {
    var writeAskLine =
        """
        {"type":"control_request","request_id":"req-write-artifact","request":{"subtype":"can_use_tool","tool_name":"Write","display_name":"Write","description":"Write /home/dev/workspace/artifacts/hello-world.md","input":{"file_path":"/home/dev/workspace/artifacts/hello-world.md","content":"# Hello World\\n"},"tool_use_id":"toolu_write_artifact"}}""";
    var editAskLine =
        """
        {"type":"control_request","request_id":"req-edit-artifact","request":{"subtype":"can_use_tool","tool_name":"Edit","display_name":"Edit","description":"Edit /home/dev/workspace/artifacts/hello-world.md","input":{"file_path":"/home/dev/workspace/artifacts/hello-world.md","old_string":"","new_string":"# Hello World\\n"},"tool_use_id":"toolu_edit_artifact"}}""";

    var threadId = startAgentThread("t-artifact-write");
    var fake = bench.chat.says(INIT, writeAskLine);

    var writeAskMsg = latestMessage(threadId, "sam");
    assertEquals("ask", writeAskMsg.get("kind"));
    var writeAsk = mapOf(writeAskMsg, "ask");
    assertEquals("req-write-artifact", writeAsk.get("request_id"));
    assertEquals(List.of("allow", "deny"), writeAsk.get("options"));
    var writeReq = mapOf(writeAsk, "request");
    assertEquals("edit", writeReq.get("kind"));

    var writeAnswerRes =
        answerAsk(
            threadId,
            writeAskMsg.get("id").toString(),
            "sam",
            Map.of("client_id", "c-write-allow", "decision", "allow"));
    assertEquals(201, writeAnswerRes.statusCode(), writeAnswerRes.body());
    var writeAnsweredAsk =
        mapOf(findMessage(threadId, writeAskMsg.get("id").toString(), "sam"), "ask");
    assertEquals("allow", mapOf(writeAnsweredAsk, "answered").get("decision"));

    var writeResponses = controlResponses(fake);
    assertEquals(1, writeResponses.size());
    var writePayload = mapOf(mapOf(writeResponses.getFirst(), "response"), "response");
    assertEquals("allow", writePayload.get("behavior"));
    assertEquals(
        Map.of(
            "file_path",
            "/home/dev/workspace/artifacts/hello-world.md",
            "content",
            "# Hello World\n"),
        writePayload.get("updatedInput"));

    fake.says(editAskLine);
    fake.settle();
    var editAskMsg = latestMessage(threadId, "sam");
    assertEquals("ask", editAskMsg.get("kind"));
    assertEquals("req-edit-artifact", mapOf(editAskMsg, "ask").get("request_id"));

    var editAnswerRes =
        answerAsk(
            threadId,
            editAskMsg.get("id").toString(),
            "sam",
            Map.of("client_id", "c-edit-allow", "decision", "allow"));
    assertEquals(201, editAnswerRes.statusCode(), editAnswerRes.body());
    assertEquals(2, controlResponses(fake).size());

    fake.says(TEXT_STARTS, TEXT, ENDS);
    fake.settle();
    assertFalse(bench.stores.threads().thread(bench.samId, threadId).value().turnOpen());
  }

  private HttpResponse<String> answerAsk(
      String threadId, String messageId, String handle, Map<String, Object> body) throws Exception {
    return http.send(
        "POST",
        "/v1/threads/" + threadId + "/messages/" + messageId + ":answer",
        http.tokenFor(handle),
        body);
  }

  private void enableAntigravity() {
    Acting.system(
        () ->
            new ProjectStore(bench.chat.db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: acme
                        agent:
                          type: claude-code
                          install: [claude-code, antigravity]
                        """)));
  }

  private Map<String, Object> chatItemFields(String session, String kind) {
    var item =
        bench.chat.store.items().between(session, 1L, 100L, 100).stream()
            .map(ChatLog::wire)
            .filter(it -> kind.equals(it.get("type")))
            .findFirst()
            .orElseThrow();
    var copy = new LinkedHashMap<>(item);
    copy.remove("seq");
    copy.remove("at");
    return copy;
  }

  @SuppressWarnings("unchecked")
  private Map<String, Object> latestMessage(String threadId, String handle) throws Exception {
    var res =
        http.send("GET", "/v1/threads/" + threadId + "/messages", http.tokenFor(handle), null);
    assertEquals(200, res.statusCode());
    var messages = (List<Map<String, Object>>) YamlUtil.parseMap(res.body()).get("messages");
    return messages.getFirst();
  }

  @SuppressWarnings("unchecked")
  private Map<String, Object> findMessage(String threadId, String messageId, String handle)
      throws Exception {
    var res =
        http.send("GET", "/v1/threads/" + threadId + "/messages", http.tokenFor(handle), null);
    assertEquals(200, res.statusCode());
    var messages = (List<Map<String, Object>>) YamlUtil.parseMap(res.body()).get("messages");
    return messages.stream().filter(m -> messageId.equals(m.get("id"))).findFirst().orElseThrow();
  }

  private static List<Map<String, Object>> controlResponses(FakeAgentProcess.Fake fake) {
    return fake.written.stream()
        .map(l -> YamlUtil.parseJsonLine(l, 1 << 20))
        .filter(m -> "control_response".equals(m.get("type")))
        .toList();
  }

  private static void drainLive(MessagingServerFixture.SseStream stream) throws Exception {
    assertEquals("hello", stream.nextFrame(WAIT).event());
    assertEquals("live", stream.nextFrame(WAIT).event());
  }

  private static void drainEvents(MessagingServerFixture.SseStream stream, int count)
      throws Exception {
    for (var i = 0; i < count; i++) {
      stream.nextFrame(WAIT);
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(MessagingServerFixture.SseFrame frame) {
    return (Map<String, Object>) frame.json().get("object");
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> mapOf(Map<String, Object> map, String key) {
    return (Map<String, Object>) map.get(key);
  }

  @SuppressWarnings("unchecked")
  private static String errorMessage(HttpResponse<String> response) {
    var error = (Map<String, Object>) YamlUtil.parseMap(response.body()).get("error");
    return error.get("message").toString();
  }

  private static String antigravityLine(int lineNumber) throws IOException {
    var resource = "/ai/singlr/sail/harness/antigravity-chat/turn.jsonl";
    try (var in = ThreadAsksTest.class.getResourceAsStream(resource)) {
      var lines = new String(in.readAllBytes(), StandardCharsets.UTF_8).split("\n");
      return lines[lineNumber - 1];
    }
  }
}
