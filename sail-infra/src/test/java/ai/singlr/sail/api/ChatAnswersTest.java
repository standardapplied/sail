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
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.LiveChat;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.engine.Recorded;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.SqliteException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.function.Executable;
import org.junit.jupiter.api.io.TempDir;

/**
 * What a chat's person answers its agent with, stops and switches, through the host's routes: an
 * answer reaches its request exactly once, logged before the agent is told; every other answer
 * (twice, racing, after a withdrawal, a turn's end, a process's end, a stop or a restart) is
 * refused and writes nothing; only the opener reaches a route, none starts a process, and nothing
 * but the person's explicit answer ever allows anything. Each process stands in, fed what Claude
 * Code 2.1.332 wrote (probes 1, 2 and 5).
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ChatAnswersTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ASKS = line("02b-relay-stdio", 16);
  private static final String REQUEST = "a871f652-0656-42bf-8cc8-860ad0a34b79";
  private static final String ALWAYS = line("02b-relay-stdio", 99);
  private static final String ALWAYS_REQUEST = "d3b09c29-b79d-4151-b490-d70fdf7adb18";
  private static final String TWICE = line("05-answer-twice", 16);
  private static final String TWICE_REQUEST = "bda0b4cf-c4f6-4219-bd84-0f0617292889";
  private static final String CANCELLABLE = line("04a-cancel-request-by-interrupt", 16);
  private static final String CANCELLED = "dc0b76a9-43c6-4484-a47b-1b7c1e5a4b10";
  private static final String CANCELS = line("04a-cancel-request-by-interrupt", 20);
  private static final List<String> STOPS =
      List.of(
          CANCELS,
          line("04a-cancel-request-by-interrupt", 21),
          line("04a-cancel-request-by-interrupt", 23),
          line("04a-cancel-request-by-interrupt", 24));
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String MODELS = line("17-initialize-models", 2);
  private static final String MODEL_SET = line("17a-set-model", 2);
  private static final String MODEL_REFUSED = line("17a-set-model", 4);
  private static final Map<String, Object> ALLOW = Map.of("decision", "allow");
  private static final String WITHDRAWN =
      "Claude Code no longer waits for this answer, so it was not sent.";

  @TempDir Path dir;
  private ChatBench bench;

  @BeforeEach
  void setUp() {
    bench = new ChatBench(dir);
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  private Map<String, Object> answer(String session, String request, Map<String, Object> body) {
    return as("sam", () -> bench.host.answers().answer(session, request, body)).toMap();
  }

  private Map<String, Object> interrupt(String session) {
    return as("sam", () -> bench.host.answers().interrupt(session)).toMap();
  }

  private Map<String, Object> mode(String session, String mode) {
    return as("sam", () -> bench.host.answers().mode(session, Map.of("mode", mode))).toMap();
  }

  private Map<String, Object> model(String session, Object model) {
    return as("sam", () -> bench.host.answers().model(session, Map.of("model", model))).toMap();
  }

  /** The names of the models the recorded answer to {@code initialize} lists, in its order. */
  @SuppressWarnings("unchecked")
  private static List<String> listed() {
    var answer = (Map<String, Object>) Recorded.parsed(MODELS).get("response");
    var models =
        (List<Map<String, Object>>) ((Map<String, Object>) answer.get("response")).get("models");
    return models.stream().map(model -> (String) model.get("value")).toList();
  }

  /** The recorded answer to {@code initialize}, the last of its models gone. */
  @SuppressWarnings("unchecked")
  private static String fewer() {
    var line = Recorded.parsed(MODELS);
    var answer = (Map<String, Object>) ((Map<String, Object>) line.get("response")).get("response");
    var models = new ArrayList<>((List<Object>) answer.get("models"));
    models.removeLast();
    answer.put("models", models);
    return YamlUtil.dumpJson(line);
  }

  /** {@code recorded}, an answer Claude Code gave a request, as its answer to {@code request}. */
  private static String answering(String recorded, Object request) {
    var line = Recorded.parsed(recorded);
    @SuppressWarnings("unchecked")
    var response = (Map<String, Object>) line.get("response");
    response.put("request_id", request);
    return YamlUtil.dumpJson(line);
  }

  private static ApiException refused(Executable route) {
    return assertThrows(ApiException.class, route);
  }

  private static String invalid(Executable route) {
    return assertThrows(IllegalArgumentException.class, route).getMessage();
  }

  /** Sam's chat, its process having said {@code lines}. */
  private FakeAgentProcess.Fake asked(String session, String... lines) {
    bench.send(session, "hi");
    var said = new ArrayList<String>(List.of(INIT));
    said.addAll(List.of(lines));
    return bench.says(said.toArray(String[]::new));
  }

  /** The answers {@code fake} was written. */
  private static List<Map<String, Object>> responses(FakeAgentProcess.Fake fake) {
    return fake.written.stream()
        .map(Recorded::parsed)
        .filter(line -> "control_response".equals(line.get("type")))
        .toList();
  }

  private Map<String, Object> last(String session) {
    return bench.items(session).getLast();
  }

  /** A1, I2, I3, I6: an allow is logged, then written once, with the request's own input. */
  @Test
  void anAllowIsLoggedThenWrittenWithTheRequestsOwnInput() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    var seen = new CopyOnWriteArrayList<List<String>>();
    fake.onWrite(written -> seen.add(bench.kinds(session)));

    var answered = answer(session, REQUEST, ALLOW);

    assertEquals(List.of(List.of("message", "session", "permission", "answered")), seen);
    assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 17)), responses(fake));
    var item = last(session);
    assertEquals(Map.of("seq", item.get("seq")), answered);
    assertEquals(
        Map.of(
            "seq", 4L,
            "at", "2026-11-27T09:00:00.000Z",
            "type", "answered",
            "request", REQUEST,
            "decision", "allow",
            "by", "sam"),
        item);
    assertEquals(1, bench.processes.starts.size(), "the answer started nothing");
  }

  /** A2, I7: always hands back the harness's own suggestions, and no rule of a client's. */
  @Test
  void alwaysHandsBackTheHarnessesOwnSuggestionsAndTakesNoRuleOfAClients() {
    var session = bench.samsChat();
    var fake = asked(session, ALWAYS);
    var rule =
        Map.<String, Object>of(
            "decision", "allow_always", "rules", List.of(Map.of("toolName", "Bash")));

    var extra = invalid(() -> answer(session, ALWAYS_REQUEST, rule));
    answer(session, ALWAYS_REQUEST, Map.of("decision", "allow_always"));

    assertEquals("An answer names only decision, message and answers.", extra);
    assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 100)), responses(fake));
    assertEquals("allow_always", last(session).get("decision"));
  }

  /** I7: always is taken only when the card offered it; the request stays to be answered. */
  @Test
  void anAlwaysTheCardDidNotOfferIsRefusedAndTheRequestKept() {
    var session = bench.samsChat();
    var fake = asked(session, line("01-always-rule-wrappers", 108));
    var request = (String) Recorded.parsed("01-always-rule-wrappers", 108).get("request_id");

    var refusal = invalid(() -> answer(session, request, Map.of("decision", "allow_always")));
    answer(session, request, ALLOW);

    assertEquals(
        "Sail does not offer always for this call: it cannot say whole, in plain words, what"
            + " Claude Code would keep; allow it once instead.",
        refusal);
    assertEquals(1, responses(fake).size());
    assertEquals("allow", last(session).get("decision"));
  }

  /**
   * I7: a command that writes through a redirect ({@code date > stamp.txt}, 02b:16) is offered no
   * always, since Claude Code asked again for one with its rule kept (probes 6 and 7): allow always
   * is refused, saying so, and it is allowed once.
   */
  @Test
  void aCommandThatRedirectsIsOfferedNoAlwaysAndIsAllowedOnce() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);

    var refusal = invalid(() -> answer(session, REQUEST, Map.of("decision", "allow_always")));
    answer(session, REQUEST, ALLOW);

    assertEquals(List.of(), bench.items(session).get(2).get("always"));
    assertEquals(
        "Sail does not offer always for a command that redirects with > or <: Claude Code asks"
            + " again for one that writes to a file with >, even with its rule kept; allow it once"
            + " instead.",
        refusal);
    assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 17)), responses(fake));
  }

  /** A3, I8: a denial's words reach the agent exactly, and come back as the call's result. */
  @Test
  void aDenialsWordsReachTheAgentExactly() {
    var session = bench.samsChat();
    var fake = asked(session, TWICE);

    answer(session, TWICE_REQUEST, Map.of("decision", "deny", "message", "DENIED-tamarind-4417"));
    bench.says(line("05-answer-twice", 21));

    assertEquals(List.of(Recorded.parsed("05-answer-twice", 17)), responses(fake));
    var items = bench.items(session);
    assertEquals("DENIED-tamarind-4417", items.get(3).get("message"));
    assertEquals(List.of("tool_done", "DENIED-tamarind-4417", true), done(items.getLast()));
  }

  private static List<Object> done(Map<String, Object> item) {
    return List.of(item.get("type"), item.get("output"), item.get("failed"));
  }

  /** A4, I2: two answers at once: one reaches the request; the other is refused, saying so. */
  @Test
  void twoAnswersAtOnceReachTheRequestOnce() throws Exception {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    var writing = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    fake.onWrite(
        written -> {
          writing.countDown();
          await(release);
        });
    var first = new AtomicReference<Object>();
    var firstAnswer = Thread.ofPlatform().start(() -> first.set(answer(session, REQUEST, ALLOW)));
    assertTrue(writing.await(20, TimeUnit.SECONDS), "the first answer was never written");
    var second = new AtomicReference<Throwable>();

    var racing =
        bench.heldInTheHost(
            "sail-test-second-answer",
            () -> {
              try {
                answer(session, REQUEST, Map.of("decision", "deny"));
              } catch (ApiException refused) {
                second.set(refused);
              }
            });
    release.countDown();
    firstAnswer.join(Duration.ofSeconds(20));
    racing.join(Duration.ofSeconds(20));

    assertEquals(Map.of("seq", 4L), first.get());
    var refusal = (ApiException) second.get();
    assertEquals(
        List.of("request_answered", "You answered this at 09:00:00 UTC: allow."),
        List.of(refusal.code(), refusal.reason()));
    assertEquals(1, responses(fake).size());
    assertEquals(List.of("message", "session", "permission", "answered"), bench.kinds(session));
  }

  /** I2: a second answer while the first is still being logged is refused; one reaches it. */
  @Test
  void twoAnswersAtOnceWhileTheFirstIsLoggedReachTheRequestOnce() throws Exception {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    var logging = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var inTheLog = new AtomicReference<Boolean>();
    bench.clock.onRead(
        1,
        () -> {
          inTheLog.set(
              StackWalker.getInstance()
                  .walk(
                      frames ->
                          frames.anyMatch(
                              frame ->
                                  frame.getClassName().equals(ChatLog.class.getName())
                                      && frame.getMethodName().equals("log"))));
          logging.countDown();
          await(release);
        });
    var first = new AtomicReference<Object>();
    var firstAnswer = Thread.ofPlatform().start(() -> first.set(answer(session, REQUEST, ALLOW)));
    assertTrue(logging.await(20, TimeUnit.SECONDS), "the first answer was never logged");
    var second = new AtomicReference<Throwable>();

    var racing =
        bench.heldInTheHost(
            "sail-test-second-answer",
            () -> {
              try {
                answer(session, REQUEST, Map.of("decision", "deny"));
              } catch (ApiException refused) {
                second.set(refused);
              }
            });
    var whileLogged = bench.kinds(session);
    release.countDown();
    firstAnswer.join(Duration.ofSeconds(20));
    racing.join(Duration.ofSeconds(20));

    assertEquals(true, inTheLog.get(), "the first answer was held in its log write");
    assertEquals(List.of("message", "session", "permission"), whileLogged);
    assertEquals(Map.of("seq", 4L), first.get());
    assertEquals("request_answered", ((ApiException) second.get()).code());
    assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 17)), responses(fake));
    assertEquals(List.of("message", "session", "permission", "answered"), bench.kinds(session));
  }

  /** I3: an answer whose logging fails is neither logged nor sent, and its retry reaches it. */
  @Test
  void anAnswerWhoseLogWriteFailsIsKeptSoItsRetryReachesTheAgentOnce() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    bench.db.execute(
        "CREATE TRIGGER no_answer BEFORE INSERT ON chat_items WHEN NEW.kind = 'answered'"
            + " BEGIN SELECT RAISE(ABORT, 'database is locked'); END");

    assertThrows(SqliteException.class, () -> answer(session, REQUEST, ALLOW));
    var failed = List.copyOf(responses(fake));
    var logged = bench.kinds(session);
    bench.db.execute("DROP TRIGGER no_answer");
    var retried = answer(session, REQUEST, ALLOW);

    assertEquals(List.of(), failed);
    assertEquals(List.of("message", "session", "permission"), logged);
    assertEquals(Map.of("seq", 4L), retried);
    assertEquals(List.of(Recorded.parsed("02b-relay-stdio", 17)), responses(fake));
    assertEquals(List.of("message", "session", "permission", "answered"), bench.kinds(session));
  }

  /**
   * I2, I3: once a refused write began its process's end, the other request it holds takes no
   * answer, though the process is not yet gone: one answer is logged, and the other withdrawn.
   */
  @Test
  void anAnswerWhileItsProcessEndsIsRefusedAndNeverLogged() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS, ALWAYS);
    fake.holdsItsEnd();
    fake.breaksStdin();

    var first = refused(() -> answer(session, REQUEST, ALLOW));
    var second = refused(() -> answer(session, ALWAYS_REQUEST, ALLOW));
    var logged = bench.kinds(session);
    fake.releasesItsEnd();
    over(fake);

    assertEquals(
        List.of("request_withdrawn", "request_withdrawn", WITHDRAWN),
        List.of(first.code(), second.code(), second.reason()));
    assertEquals(List.of("message", "session", "permission", "permission", "answered"), logged);
    assertEquals(
        List.of(
            "message",
            "session",
            "permission",
            "permission",
            "answered",
            "told",
            "withdrawn",
            "interrupted"),
        bench.kinds(session));
    assertEquals(List.of(), responses(fake));
  }

  /** A request no longer waited for is said in the name of the chat's own harness. */
  @Test
  void aRequestNoLongerWaitedForIsSaidInItsHarnessesName() {
    var session = Ids.newId().toString();
    var at = bench.clock.instant();
    bench.store.open(
        new ChatStore.Chat(
            session,
            bench.samId,
            "beta",
            "dock",
            "codex",
            "default",
            false,
            null,
            false,
            false,
            0,
            at,
            null,
            null));
    bench.store.append(session, "permission", "{\"id\":\"" + REQUEST + "\"}", at);

    var refusal = refused(() -> answer(session, REQUEST, ALLOW));

    assertEquals(
        List.of(
            "request_withdrawn", "Codex CLI no longer waits for this answer, so it was not sent."),
        List.of(refusal.code(), refusal.reason()));
  }

  /**
   * A request asked by the id of one asked before it, its harness's ids restarting with its
   * process, is refused for what befell it, never for what befell the earlier one.
   */
  @Test
  void aRequestAskedByAnEarlierOnesIdIsRefusedForWhatBefellIt() {
    var session = bench.samsChat();
    var at = bench.clock.instant();
    bench.store.append(session, "permission", "{\"id\":\"1\"}", at);
    bench.store.append(
        session, "answered", "{\"request\":\"1\",\"decision\":\"allow\",\"by\":\"sam\"}", at);
    bench.store.append(session, "permission", "{\"id\":\"1\"}", at);
    bench.store.append(session, "withdrawn", "{\"id\":\"1\"}", at);

    var refusal = refused(() -> answer(session, "1", ALLOW));

    assertEquals(
        List.of(
            "request_withdrawn",
            "Claude Code no longer waits for this answer, so it was not sent."),
        List.of(refusal.code(), refusal.reason()));
  }

  private static void await(CountDownLatch latch) {
    try {
      if (!latch.await(20, TimeUnit.SECONDS)) {
        throw new AssertionError("the write was never released");
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new AssertionError(interrupted);
    }
  }

  /** I2, I3: the harness withdrew the request: an answer is refused, and nothing is written. */
  @Test
  void anAnswerAfterTheHarnessWithdrewItIsRefusedAndNeverWritten() {
    var session = bench.samsChat();
    var fake = asked(session, CANCELLABLE, CANCELS);

    var refusal = refused(() -> answer(session, CANCELLED, ALLOW));

    assertEquals(
        List.of("request_withdrawn", WITHDRAWN, "Answer what it asks next, or send a message."),
        List.of(refusal.code(), refusal.reason(), refusal.remedy().plain()));
    assertEquals(List.of(), responses(fake));
  }

  /** I3: an answer that beat the harness's withdrawal is never also withdrawn. */
  @Test
  void anAnswerThatBeatsTheWithdrawalIsNeverAlsoWithdrawn() {
    var session = bench.samsChat();
    asked(session, CANCELLABLE);

    answer(session, CANCELLED, ALLOW);
    bench.says(CANCELS, ENDS);

    assertEquals(
        List.of("message", "session", "permission", "answered", "turn_ended"),
        bench.kinds(session));
  }

  /** I2, I5: once the turn ended, the request is withdrawn, and no answer reaches it. */
  @Test
  void anAnswerAfterTheTurnEndedIsRefused() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS, ENDS);

    var refusal = refused(() -> answer(session, REQUEST, ALLOW));

    assertEquals("request_withdrawn", refusal.code());
    assertEquals(List.of(), responses(fake));
    assertEquals(
        List.of("message", "session", "permission", "withdrawn", "turn_ended"),
        bench.kinds(session));
  }

  /** I2, I5: a request dies with its process: it is withdrawn, and no answer reaches it. */
  @Test
  void anAnswerAfterTheProcessEndedIsRefusedAndStartsNothing() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    fake.exits(1);
    over(fake);

    var refusal = refused(() -> answer(session, REQUEST, ALLOW));

    assertEquals("request_withdrawn", refusal.code());
    assertEquals(List.of(), responses(fake));
    assertEquals(1, bench.processes.starts.size());
    assertEquals(
        List.of("message", "session", "permission", "told", "withdrawn", "interrupted"),
        bench.kinds(session));
  }

  /** A5, I2: once the person stopped the turn, its request takes no answer. */
  @Test
  void anAnswerAfterAStopIsRefused() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);

    interrupt(session);
    var refusal = refused(() -> answer(session, REQUEST, ALLOW));

    assertEquals("request_withdrawn", refusal.code());
    assertEquals(List.of(), responses(fake));
  }

  /** A6, I5: a restart withdraws what was pending; nothing is allowed and nothing starts. */
  @Test
  void anAnswerAfterARestartIsRefusedAndNothingIsAllowed() {
    var session = bench.samsChat();
    var old = asked(session, ASKS);
    var restarted = bench.restarted();
    restarted.reclaim();

    var refusal =
        refused(() -> as("sam", () -> restarted.answers().answer(session, REQUEST, ALLOW)).toMap());

    assertEquals("request_withdrawn", refusal.code());
    assertEquals(List.of(), responses(old));
    assertEquals(1, bench.processes.starts.size(), "the answer started nothing");
    assertEquals(
        List.of("message", "session", "permission", "told", "withdrawn", "interrupted"),
        bench.kinds(session));
  }

  /** I3: an answer the process does not take is said, and its turn cut, never withdrawn. */
  @Test
  void anAnswerTheProcessDoesNotTakeIsSaidAndItsTurnCut() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    fake.breaksStdin();

    var refusal = refused(() -> answer(session, REQUEST, ALLOW));
    over(fake);

    assertEquals("request_withdrawn", refusal.code());
    assertEquals(
        List.of("message", "session", "permission", "answered", "told", "interrupted"),
        bench.kinds(session));
    assertEquals(
        "Claude Code did not get your answer: its process stopped taking what Sail wrote to it,"
            + " so Sail ended it; your next message starts it again.",
        bench.items(session).get(4).get("words"));
  }

  /** I6: a request never asked, or one not shown whole, is no request to answer. */
  @Test
  void aRequestNoneAskedOrNotShownWholeIsNotFound() {
    var session = bench.samsChat();
    var tooLarge =
        "{\"type\":\"control_request\",\"request_id\":\"big-1\",\"request\":{\"subtype\":"
            + "\"can_use_tool\",\"tool_name\":\"Bash\",\"display_name\":\"Bash\",\"input\":"
            + "{\"command\":\""
            + "a".repeat(ChatItem.CONTENT_CODE_POINTS + 1)
            + "\"},\"tool_use_id\":\"toolu_big\"}}";
    var fake = asked(session, tooLarge);

    var invented = refused(() -> answer(session, "nope", ALLOW));
    var unreadable = refused(() -> answer(session, "big-1", ALLOW));

    assertEquals(
        List.of("not_found", "There is no request nope in this chat."),
        List.of(invented.code(), invented.reason()));
    assertEquals(
        List.of("not_found", "There is no request big-1 in this chat."),
        List.of(unreadable.code(), unreadable.reason()));
    assertEquals(
        List.of(
            Recorded.parsed(
                LiveChat.refuseUnreadable(new LiveStream.Step.Unreadable("big-1", true)))),
        responses(fake),
        "only the refusal Sail wrote at once");
  }

  /** I4: only the chat's opener reaches its routes; anyone else is told there is no such chat. */
  @Test
  void onlyTheOpenerReachesTheRoutes() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ASKS);
    var none = "There is no chat " + session + " of yours here.";
    var model = Map.<String, Object>of("model", listed().getFirst());

    var routes =
        List.<Executable>of(
            () -> as("tom", () -> bench.host.answers().answer(session, REQUEST, ALLOW)),
            () -> as("tom", () -> bench.host.answers().interrupt(session)),
            () -> as("tom", () -> bench.host.answers().mode(session, Map.of("mode", "plan"))),
            () -> as("tom", () -> bench.host.answers().model(session, model)));

    for (var route : routes) {
      var refusal = refused(route);
      assertEquals(List.of("not_found", none), List.of(refusal.code(), refusal.reason()));
    }
    assertEquals(1, fake.written.size(), "nothing was written for tom");
    assertFalse(bench.kinds(session).contains("model_set"), "nothing was logged for tom");
  }

  /** I13: a body is only what its route names, of its shape; nothing else is written. */
  @Test
  void aBodyOfAnotherShapeOrAnUnsafeIdIsRefusedAndNothingWritten() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);

    assertEquals(
        "A request's id is the one its item in the chat names.",
        invalid(() -> answer(session, "a b", ALLOW)));
    assertEquals(
        "decision is allow, allow_always, deny or answer.",
        invalid(() -> answer(session, REQUEST, Map.of("decision", "bypass"))));
    assertEquals(
        "decision is allow, allow_always, deny or answer.",
        invalid(() -> answer(session, REQUEST, Map.of())));
    assertEquals(
        "message is the person's own words, as text.",
        invalid(() -> answer(session, REQUEST, Map.of("decision", "deny", "message", 7))));
    assertEquals(
        "answers name each question by its text, each with what was chosen or said.",
        invalid(() -> answer(session, REQUEST, Map.of("decision", "answer", "answers", "Blue"))));
    assertEquals(
        "An answer to a question names only chosen, its labels, and own, the person's words.",
        invalid(
            () ->
                answer(
                    session,
                    REQUEST,
                    Map.of("decision", "answer", "answers", Map.of("Q", Map.of("label", "A"))))));
    assertEquals(
        "Each label chosen is text, as its choice names it.",
        invalid(
            () ->
                answer(
                    session,
                    REQUEST,
                    Map.of(
                        "decision",
                        "answer",
                        "answers",
                        Map.of("Q", Map.of("chosen", List.of(1)))))));
    assertEquals(
        "Claude Code asks to make this call: allow it, allow it always, or deny it.",
        invalid(
            () ->
                answer(
                    session,
                    REQUEST,
                    Map.of("decision", "answer", "answers", Map.of("Q", Map.of("own", "teal"))))));
    assertEquals(
        "A change of mode names only its mode.",
        invalid(
            () ->
                as(
                    "sam",
                    () ->
                        bench
                            .host
                            .answers()
                            .mode(session, Map.of("mode", "plan", "rules", List.of())))));
    assertEquals(
        "mode is the name of one of the chat's modes.",
        invalid(() -> as("sam", () -> bench.host.answers().mode(session, Map.of("mode", 1)))));
    assertEquals(1, fake.written.size());
    answer(session, REQUEST, ALLOW);
    assertEquals(1, responses(fake).size(), "the request was kept for the person's answer");
  }

  /** An ended chat takes no answer and no change of mode. */
  @Test
  void anEndedChatTakesNoAnswerAndNoChangeOfMode() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);
    as(
        "sam",
        () -> {
          bench.host.end(session);
          return null;
        });

    var answered = refused(() -> answer(session, REQUEST, ALLOW));
    var moded = refused(() -> mode(session, "plan"));

    assertEquals(
        List.of("conflict", "This chat has ended, so it takes no answer."),
        List.of(answered.code(), answered.reason()));
    assertEquals(
        List.of("conflict", "This chat has ended, so it takes no change of mode."),
        List.of(moded.code(), moded.reason()));
    assertEquals(List.of(), responses(fake));
  }

  /** A8, A9, I10: a stop is written once while in flight; a chat with no turn has none. */
  @Test
  void aStopIsWrittenOnceAndAChatWithNoTurnHasNoneToStop() {
    var session = bench.samsChat();

    var idle = interrupt(session);
    var fake = asked(session, CANCELLABLE);
    var stopping = interrupt(session);
    var again = interrupt(session);
    bench.says(STOPS.toArray(String[]::new));
    var stopped = interrupt(session);

    assertEquals(
        List.of(false, true, true, false),
        List.of(idle, stopping, again, stopped).stream().map(m -> m.get("stopping")).toList());
    assertEquals(
        1,
        fake.written.stream().filter(written -> written.contains("\"interrupt\"")).count(),
        "one interrupt");
    assertEquals(1, bench.processes.starts.size(), "the idle stop started nothing");
    assertEquals(
        List.of("message", "session", "permission", "withdrawn", "interrupted", "turn_ended"),
        bench.kinds(session));
  }

  /** A10, I11: between turns the mode is logged, then asked of the harness, which says it. */
  @Test
  void aModeIsSetBetweenTurnsAndSaidByTheHarness() {
    var session = bench.samsChat();
    var fake = asked(session, ENDS);

    var set = mode(session, "plan");
    var written = Recorded.parsed(fake.written.getLast());
    var logged = last(session);
    bench.says(line("01-mode-plan-between-turns", 15), line("01-mode-plan-between-turns", 16));

    assertEquals(Map.of("seq", logged.get("seq")), set);
    assertEquals(
        List.of("mode_set", "plan", "sam"),
        List.of(logged.get("type"), logged.get("mode"), logged.get("by")));
    assertEquals(
        Recorded.parsed(LiveChat.setMode((String) logged.get("request"), "plan")), written);
    assertEquals("mode_changed", last(session).get("type"));
    assertEquals("plan", bench.store.find(session).orElseThrow().mode());
  }

  /** A12, I11: no change of mode mid-turn, and none to a mode a chat does not take. */
  @Test
  void aModeIsNeverChangedMidTurnNorToOneAChatDoesNotTake() {
    var session = bench.samsChat();
    var fake = asked(session, ASKS);

    var midTurn = refused(() -> mode(session, "acceptEdits"));
    var bypass = invalid(() -> mode(session, "bypassPermissions"));

    assertEquals(
        List.of(
            "turn_open",
            "Claude Code is working on a turn; change its mode when the turn ends, or stop it"
                + " first."),
        List.of(midTurn.code(), midTurn.reason()));
    assertEquals(
        "Claude Code takes no mode 'bypassPermissions' in a workspace; it takes default,"
            + " acceptEdits, plan.",
        bypass);
    assertEquals(1, fake.written.size());
    assertEquals("default", bench.store.find(session).orElseThrow().mode());
  }

  /** A11, I11, I12: with no process, the mode is kept, and the next message launches in it. */
  @Test
  void aModeSetWithNoProcessIsTheOneTheNextLaunchesIn() {
    var session = bench.samsChat();

    var set = mode(session, "acceptEdits");
    var starts = bench.processes.starts.size();
    bench.send(session, "hi");

    var logged = bench.items(session).getFirst();
    assertEquals(0, starts, "the change of mode started nothing");
    assertEquals(Map.of("seq", 1L), set);
    assertEquals(
        List.of("mode_set", "acceptEdits", "sam"),
        List.of(logged.get("type"), logged.get("mode"), logged.get("by")));
    assertFalse(logged.containsKey("request"));
    var argv = bench.processes.starts.getFirst().command();
    assertEquals(
        List.of("--permission-mode", "acceptEdits"),
        argv.subList(argv.indexOf("--permission-mode"), argv.indexOf("--permission-mode") + 2));
  }

  /** I11: a change of mode its process did not take is kept for the next process. */
  @Test
  void aModeItsProcessDidNotTakeIsKeptForTheNext() {
    var session = bench.samsChat();
    var fake = asked(session, ENDS);
    fake.breaksStdin();

    mode(session, "plan");
    over(fake);

    assertEquals("plan", bench.store.find(session).orElseThrow().mode());
  }

  /** I11: a process that is ending no longer sets the mode in force; the person's choice stays. */
  @Test
  void anEndingProcessNoLongerSetsTheModeInForce() {
    var session = bench.samsChat();
    var fake = asked(session, ENDS);
    fake.onClose(() -> {});
    bench.clock.advance(Duration.ofDays(1));
    bench.host.sweep();
    fake.awaitStdinClosed();

    mode(session, "plan");
    bench.says(line("01-mode-plan-between-turns", 42));
    fake.exits(0);
    over(fake);

    assertEquals("plan", bench.store.find(session).orElseThrow().mode());
    assertEquals(1, fake.written.size(), "nothing was written to a process that is ending");
  }

  /**
   * Between turns a model the harness listed is logged, then asked of the same process, which says
   * the chat is on it; the next process starts on it.
   */
  @Test
  void aModelIsSetBetweenTurnsOnTheSameProcessAndTheNextStartsOnIt() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ENDS);
    var model = listed().get(4);

    var set = model(session, model);
    var written = Recorded.parsed(fake.written.getLast());
    var logged = last(session);
    bench.says(answering(MODEL_SET, logged.get("request")));

    assertEquals(Map.of("seq", logged.get("seq")), set);
    assertEquals(
        List.of("model_set", model, "sam"),
        List.of(logged.get("type"), logged.get("model"), logged.get("by")));
    assertEquals(
        Recorded.parsed(LiveChat.setModel((String) logged.get("request"), model)), written);
    assertEquals(
        List.of("model_changed", model),
        List.of(last(session).get("type"), last(session).get("model")));
    assertEquals(1, bench.processes.starts.size(), "the same process: no restart");
    assertEquals(
        List.of(LiveChat.initialize("initialize")),
        fake.opening,
        "a process is asked what its sign-in may use once");
    assertEquals(0, fake.writtenBeforeItsOpening, "and before anything else");
    fake.exits(0);
    over(fake);
    assertEquals(
        1,
        Collections.frequency(bench.kinds(session), "model_changed"),
        "a model the process took is not said again at its end");
    bench.send(session, "again");
    var argv = bench.processes.starts.getLast().command();
    assertEquals(
        List.of("--model", model),
        argv.subList(argv.indexOf("--model"), argv.indexOf("--model") + 2));
  }

  /** A model the harness refuses is said in its words, and the chat stays on the one before. */
  @Test
  void aModelTheHarnessRefusesIsSaidInItsWordsAndTheOneBeforeStays() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ENDS);
    var kept = listed().get(1);
    model(session, kept);
    bench.says(answering(MODEL_SET, last(session).get("request")));

    model(session, listed().get(2));
    var asked = last(session).get("request");
    bench.says(answering(MODEL_REFUSED, asked));

    var refused = last(session);
    assertEquals(
        List.of(
            "refused",
            asked,
            Recorded.parsed(MODEL_REFUSED).get("response") instanceof Map<?, ?> said
                ? said.get("error")
                : ""),
        List.of(refused.get("type"), refused.get("id"), refused.get("words")));
    fake.exits(0);
    over(fake);
    bench.send(session, "again");
    var argv = bench.processes.starts.getLast().command();
    assertEquals(kept, argv.get(argv.indexOf("--model") + 1), "the model before the refusal");
  }

  /**
   * A model is taken only from the list the harness gave this chat: never one it did not list, one
   * that is no name, another field, a chat with no list, mid-turn, or a chat that ended.
   */
  @Test
  void aModelIsTakenOnlyFromTheListTheHarnessGaveThisChat() {
    var unlisted = bench.samsChat();
    var none = invalid(() -> model(unlisted, listed().getFirst()));
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ASKS);
    var writes = fake.written.size();

    var midTurn = refused(() -> model(session, listed().getFirst()));
    var option = invalid(() -> model(session, "--dangerously-skip-permissions"));
    var number = invalid(() -> model(session, 7));
    var other =
        invalid(
            () ->
                as(
                    "sam",
                    () ->
                        bench
                            .host
                            .answers()
                            .model(session, Map.of("model", "x", "effort", "max"))));
    as(
        "sam",
        () -> {
          bench.host.end(unlisted);
          return null;
        });
    var ended = refused(() -> model(unlisted, listed().getFirst()));

    var words = "model is the name of one of the models this chat lists.";
    assertEquals(List.of(words, words, words), List.of(none, option, number));
    assertEquals("A change of model names only its model.", other);
    assertEquals(
        List.of(
            "turn_open",
            "Claude Code is working on a turn; change its model when the turn ends, or stop it"
                + " first."),
        List.of(midTurn.code(), midTurn.reason()));
    assertEquals("This chat has ended, so it takes no change of model.", ended.getMessage());
    assertEquals(writes, fake.written.size(), "nothing refused was written to the harness");
    assertFalse(bench.kinds(session).contains("model_set"));
  }

  /** With no process, a listed model is kept, and the next message's process starts on it. */
  @Test
  void aModelSetWithNoProcessIsTheOneTheNextStartsOn() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ENDS);
    fake.exits(0);
    over(fake);
    var model = listed().get(3);

    var set = model(session, model);
    var logged = bench.items(session);
    bench.send(session, "again");

    var asked = logged.get(logged.size() - 2);
    assertEquals(Map.of("seq", asked.get("seq")), set);
    assertEquals(
        List.of("model_set", model, "sam"),
        List.of(asked.get("type"), asked.get("model"), asked.get("by")));
    assertFalse(asked.containsKey("request"));
    assertEquals(
        List.of("model_changed", model),
        List.of(logged.getLast().get("type"), logged.getLast().get("model")));
    var argv = bench.processes.starts.getLast().command();
    assertEquals(model, argv.get(argv.indexOf("--model") + 1));
  }

  /** A change of model its process did not take is the one the next process starts on. */
  @Test
  void aModelItsProcessDidNotTakeIsKeptForTheNext() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ENDS);
    var model = listed().get(2);
    fake.breaksStdin();

    model(session, model);
    over(fake);
    bench.send(session, "again");

    var argv = bench.processes.starts.getLast().command();
    assertEquals(model, argv.get(argv.indexOf("--model") + 1));
  }

  /**
   * A model its process was asked for and neither took nor refused before it ended is the chat's,
   * said so in its log, and the next process starts on it: of two asked, the last.
   */
  @Test
  void aModelItsProcessEndedWithoutAnsweringIsTheOneTheNextStartsOn() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ENDS);
    model(session, listed().get(1));
    var model = listed().get(2);
    model(session, model);

    fake.exits(0);
    over(fake);
    bench.send(session, "again");

    var logged = bench.items(session);
    var changed = logged.stream().filter(item -> "model_changed".equals(item.get("type"))).toList();
    assertEquals(List.of(model), changed.stream().map(item -> item.get("model")).toList());
    var argv = bench.processes.starts.getLast().command();
    assertEquals(model, argv.get(argv.indexOf("--model") + 1));
  }

  /**
   * A harness lists its models at every start of its process; the log says them once, again only
   * when they changed, and a model only an earlier list named is refused.
   */
  @Test
  void theModelsAreLoggedOnceUntilTheyChangeAndOnlyTheLastListIsChosenFrom() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, MODELS, ENDS);
    fake.exits(0);
    over(fake);
    bench.send(session, "again");
    var second = bench.says(INIT, MODELS, ENDS);
    var same = Collections.frequency(bench.kinds(session), "models");

    bench.says(fewer());
    var dropped = invalid(() -> model(session, listed().getLast()));
    model(session, listed().getFirst());

    assertEquals(1, same, "the same models said three times by two processes");
    assertEquals(2, Collections.frequency(bench.kinds(session), "models"));
    assertEquals("model is the name of one of the models this chat lists.", dropped);
    assertEquals(
        Recorded.parsed(
            LiveChat.setModel((String) last(session).get("request"), listed().getFirst())),
        Recorded.parsed(second.written.getLast()));
  }

  /** A process that is ending is asked nothing: the model is kept for the next. */
  @Test
  void anEndingProcessIsNotAskedForAModelWhichTheNextStartsOn() {
    var session = bench.samsChat();
    var fake = asked(session, MODELS, ENDS);
    fake.onClose(() -> {});
    bench.clock.advance(Duration.ofDays(1));
    bench.host.sweep();
    fake.awaitStdinClosed();
    var writes = fake.written.size();
    var model = listed().get(2);

    model(session, model);

    assertEquals(writes, fake.written.size(), "nothing was written to a process that is ending");
    assertEquals(
        List.of("model_set", "model_changed"),
        bench.kinds(session).subList(bench.kinds(session).size() - 2, bench.kinds(session).size()));
    fake.exits(0);
    over(fake);
  }

  /**
   * A chat opened on the model its person chose before starts its first process on it; one opened
   * on none names none, and a name no launch may pass on opens nothing.
   */
  @Test
  void aChatOpenedOnAModelStartsItsFirstProcessOnIt() {
    var model = listed().get(4);
    var session =
        as(
                "sam",
                () -> bench.host.open("acme", "try", "claude-code", "default", model, false, true))
            .session();
    var plain = bench.samsChat();
    var chats = bench.chats();

    var unsafe =
        invalid(
            () ->
                as(
                    "sam",
                    () ->
                        bench.host.open(
                            "acme", "try", "claude-code", "default", "--" + model, false, true)));
    bench.send(session, "hi");
    var chosen = bench.processes.starts.getLast().command();
    bench.send(plain, "hi");

    assertTrue(unsafe.startsWith("A chat's model is a model's name"), unsafe);
    assertEquals(chats, bench.chats(), "a chat refused is not opened");
    assertEquals(List.of("model_changed", "message"), bench.kinds(session));
    assertEquals(model, chosen.get(chosen.indexOf("--model") + 1));
    assertFalse(bench.processes.starts.getLast().command().contains("--model"));
  }
}
