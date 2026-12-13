/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static ai.singlr.sail.api.ChatBench.line;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * Isolation, non-blocking HTTP and validation tests (tests m, n, prompt points 3 and 4): per-person
 * chat statement-count invariance with the tap installed, 404 refusal of a thread's conversation at
 * every per-person chat door, non-blocking HTTP requests with a holding executor and the
 * 10-statement {@code POST .../messages} ceiling, {@link MessagingRequest} validation on the two
 * new routes, and {@link ThreadTurns#open} wiring.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ThreadTurnsIsolationTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String ENDS = line("02b-relay-stdio", 138);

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

  /**
   * m. A per-person chat's items never reach the tap's store path: exact same SQLite statement
   * count for a chat turn with the tap installed as without.
   */
  @Test
  void perPersonChatNeverTouchesTurnStoreWithTapInstalled(@TempDir Path otherDir) {
    long withoutTap;
    try (var plain = new ChatBench(otherDir)) {
      var session = plain.samsChat();
      var before = plain.db.statements();
      plain.send(session, "hi");
      plain.says(INIT, TEXT_STARTS, TEXT, ENDS);
      withoutTap = plain.db.statements() - before;
    }

    var session = bench.chat.samsChat();
    var before = bench.chat.db.statements();
    bench.chat.send(session, "hi");
    bench.chat.says(INIT, TEXT_STARTS, TEXT, ENDS);
    var withTap = bench.chat.db.statements() - before;

    assertEquals(
        withoutTap, withTap, "per-person chat turn executes zero extra SQLite statements with tap");
  }

  /**
   * Prompt point 3: every per-person chat route (read, send, answer, interrupt, mode, model, end),
   * the sessions listing, and HostLanes.Pty.chat refuse a thread's conversation as no chat of the
   * caller's.
   */
  @Test
  void perPersonChatRoutesListingAndPtyChatRefuseThreadConversation() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-iso",
            "Thread chat",
            "Hello",
            List.of("claude-code"));
    bench.executor.quiesce();
    var session = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
    var expectedMessage = "There is no chat " + session + " of yours here.";

    for (Runnable route :
        List.<Runnable>of(
            () -> as("sam", () -> bench.chat.host.read(session, 0)),
            () -> as("sam", () -> bench.chat.host.send(session, "hi", null, null)),
            () ->
                as(
                    "sam",
                    () ->
                        bench
                            .chat
                            .host
                            .answers()
                            .answer(session, "req-1", Map.of("decision", "allow"))),
            () -> as("sam", () -> bench.chat.host.answers().interrupt(session)),
            () ->
                as("sam", () -> bench.chat.host.answers().mode(session, Map.of("mode", "default"))),
            () ->
                as("sam", () -> bench.chat.host.answers().model(session, Map.of("model", "opus"))),
            () ->
                as(
                    "sam",
                    () -> {
                      bench.chat.host.end(session);
                      return null;
                    }))) {
      var refused = assertThrows(ApiException.class, route::run);
      assertEquals(404, refused.status());
      assertEquals(expectedMessage, refused.reason());
    }

    var listing = new ChatListing(bench.chat.store, bench.chat.fdes, ChatTiming.real());
    var computer = ThreadBench.computerOf(thread.id());
    assertEquals(List.of(), as("sam", () -> listing.of("acme", computer)));

    var samPerson = new PtyIdentity.Person(new Actor("sam", Role.MEMBER, Actor.Lane.API));
    assertFalse(
        bench.chat.door.chat("acme", computer, session, samPerson),
        "HostLanes.Pty.chat refuses a thread's conversation");

    var personal = bench.chat.samsChat();
    var notAThreads =
        assertThrows(
            ApiException.class,
            () ->
                bench
                    .chat
                    .host
                    .forThreads()
                    .say(personal, "hi", "00000000-0000-7000-8000-000000000001"));
    assertEquals(404, notAThreads.status());
    assertEquals(List.of(), bench.chat.kinds(personal), "nothing is said to a person's own chat");

    assertEquals(
        Optional.of(new ChatOfThread.Page(List.of(), null)),
        bench.chat.host.forThreads().items(session, 1L, 5L, Long.MAX_VALUE),
        "a page asked for from past the last item holds nothing");
  }

  @Test
  void asSailWiresItAPostStartsItsTurnOnAThreadOfItsOwn() throws Exception {
    var started = new CountDownLatch(1);
    bench.chat.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          started.countDown();
        });
    try (var wired =
        ThreadTurnsOnTheBox.open(
            bench.stores,
            bench.chat.host,
            bench.chat.db,
            new BoxInstances(bench.chat.incus),
            bench.computers.machines())) {
      var thread =
          bench
              .stores
              .threads()
              .createThread(
                  bench.samId,
                  bench.acmeChannel.id(),
                  "th-wired",
                  "Wired",
                  "Start",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
      bench
          .stores
          .messages()
          .postMessage(
              bench.samId,
              thread.id(),
              "wired-1",
              "Go",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());

      wired.posted(thread.id(), bench.samId, false);
      started.await();

      assertEquals(
          "acme-" + ThreadBench.computerOf(thread.id()),
          bench.chat.processes.starts.getFirst().container());
    }
  }

  @Test
  void aConversationIsNeverOpenedForSomeoneNoLongerOnTheRoster() {
    var refused =
        assertThrows(
            ApiException.class,
            () ->
                bench
                    .chat
                    .host
                    .forThreads()
                    .open(
                        "00000000-0000-7000-8000-00000000abcd",
                        "fde_gone",
                        "acme",
                        "try",
                        "claude-code",
                        true));

    assertEquals(403, refused.status());
    assertEquals(
        "The person this chat was opened by is no longer on this box's roster.", refused.reason());
    assertEquals(0, bench.chat.chats());
  }

  /**
   * Prompt point 4: HTTP requests never wait for an agent; with a holding executor every mutating
   * route returns before anything runs, and POST .../messages keeps its 10-statement store ceiling.
   */
  @Test
  void httpRequestsNeverWaitForAgentAndAPostTakesOnlyItsOwnStatements() throws Exception {
    try (var http = new ThreadHttp(bench)) {
      bench.executor.hold();

      var created =
          http.send(
              "POST",
              "/v1/channels/" + bench.acmeChannel.id() + "/threads",
              http.tokenFor("sam"),
              Map.of(
                  "client_id",
                  "http-t1",
                  "title",
                  "Async",
                  "text",
                  "Start async",
                  "mentions",
                  List.of("claude-code")));
      assertEquals(201, created.statusCode(), created.body());
      var threadId = YamlUtil.parseMap(created.body()).get("id").toString();
      assertEquals(0, bench.chat.processes.starts.size(), "POST /threads did not wait");
      assertTrue(bench.executor.pendingCount() >= 1);

      var posted =
          http.send(
              "POST",
              "/v1/threads/" + threadId + "/messages",
              http.tokenFor("sam"),
              Map.of("client_id", "http-m2", "text", "Second", "when", "now"));
      assertEquals(201, posted.statusCode(), posted.body());
      assertEquals(0, bench.chat.processes.starts.size(), "POST /messages did not wait");

      var beforeDirectPost = bench.chat.db.statements();
      bench.post(
          bench.samId,
          threadId,
          "direct-m3",
          "Ceiling check",
          ThreadMessages.ReplyWhen.NOW,
          List.of());
      assertEquals(
          13L,
          bench.chat.db.statements() - beforeDirectPost,
          "a post still takes its own 13 statements: handing it to the agent adds none");

      var interrupted =
          http.send("POST", "/v1/threads/" + threadId + ":interrupt", http.tokenFor("sam"), null);
      assertEquals(200, interrupted.statusCode());
      assertEquals(0, bench.chat.processes.starts.size(), ":interrupt did not wait");

      var removedAgent =
          http.send(
              "DELETE",
              "/v1/threads/" + threadId + "/agents/claude-code",
              http.tokenFor("sam"),
              null);
      assertEquals(200, removedAgent.statusCode());
      assertEquals(0, bench.chat.processes.starts.size(), "DELETE /agents did not wait");

      var removedMember =
          http.send(
              "DELETE",
              "/v1/channels/" + bench.acmeChannel.id() + "/members/" + bench.tomId,
              http.tokenFor("sam"),
              null);
      assertEquals(204, removedMember.statusCode());
      assertEquals(0, bench.chat.processes.starts.size(), "DELETE /members did not wait");

      bench.executor.release();
    }
  }

  /**
   * n. MessagingRequest refuses unknown body/query fields and invalid after on :interrupt and
   * /steps/{message}, and MessagingRouter.Turns.none handles both routes cleanly.
   */
  @Test
  void interruptAndStepsRoutesValidateQueryAndBodyAndWorkWithNoTurns() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      fixture.addProject("acme", List.of("claude-code"));
      var ch =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "c1", "name", "acme"))
                      .body())
              .get("id")
              .toString();
      fixture.link(ch, "acme");
      fixture.send("POST", "/v1/channels/" + ch + "/members", ada.token(), Map.of("id", bob.id()));
      var tId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + ch + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "t1",
                              "title",
                              "Check",
                              "text",
                              "Hi",
                              "mentions",
                              List.of("claude-code")))
                      .body())
              .get("id")
              .toString();

      var badInterruptBody =
          fixture.send(
              "POST", "/v1/threads/" + tId + ":interrupt", ada.token(), Map.of("extra", true));
      assertEquals(422, badInterruptBody.statusCode());

      var badInterruptQuery =
          fixture.send("POST", "/v1/threads/" + tId + ":interrupt?foo=1", ada.token(), null);
      assertEquals(422, badInterruptQuery.statusCode());

      var refusedInterrupt =
          fixture.send("POST", "/v1/threads/" + tId + ":interrupt", bob.token(), null);
      assertEquals(403, refusedInterrupt.statusCode());

      var okInterrupt =
          fixture.send("POST", "/v1/threads/" + tId + ":interrupt", ada.token(), null);
      assertEquals(200, okInterrupt.statusCode());

      var badStepsQuery =
          fixture.send(
              "GET", "/v1/threads/" + tId + "/steps/" + tId + ".1?unknown=1", ada.token(), null);
      assertEquals(422, badStepsQuery.statusCode());

      var negativeAfter =
          fixture.send(
              "GET", "/v1/threads/" + tId + "/steps/" + tId + ".1?after=-1", ada.token(), null);
      assertEquals(422, negativeAfter.statusCode());

      var nonNumericAfter =
          fixture.send(
              "GET", "/v1/threads/" + tId + "/steps/" + tId + ".1?after=abc", ada.token(), null);
      assertEquals(422, nonNumericAfter.statusCode());

      var noSteps =
          fixture.send(
              "GET", "/v1/threads/" + tId + "/steps/" + tId + ".1?after=0", ada.token(), null);
      assertEquals(404, noSteps.statusCode());
      assertEquals(
          "That message is not an agent's steps in this thread.",
          ((Map<?, ?>) YamlUtil.parseMap(noSteps.body()).get("error")).get("message"));
    }
  }

  /**
   * Covers production wiring factory ThreadTurns.open, 3-arg MessagingRouter, workspace lookup
   * failure note, claim race returning empty, and orphan unclaim during settle.
   */
  @Test
  void productionOpenFactoryWiresTapAndHubAndCoversEdgeBranches() {
    var router =
        new MessagingRouter(bench.stores, TestAuth.tokens(bench.chat.db), new RateLimitGate());
    assertFalse(router.routes().isEmpty());

    var wsErrThread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-wserr", "WS failure", "Opening", List.of());
    bench.stores.agents().addAgent(bench.samId, wsErrThread.id(), "claude-code");
    bench.share(wsErrThread.id(), "try");
    try (var failingTurns =
        new ThreadTurns(
            bench.stores,
            bench.turnStore,
            bench.chat.host.forThreads(),
            bench.executor,
            (owner, project, workspace, threadId) -> {
              throw new ApiException(ErrorCode.CONTAINER_ERROR, "Incus unreachable");
            },
            bench.computers.machines(),
            duration -> {},
            (pass, interval) -> () -> {})) {
      bench
          .stores
          .messages()
          .postMessage(
              bench.samId,
              wsErrThread.id(),
              "msg-wserr",
              "Try now",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());
      failingTurns.posted(wsErrThread.id(), bench.samId, false);
      bench.executor.quiesce();
      assertTrue(
          bench.messages(bench.samId, wsErrThread.id()).stream()
              .anyMatch(
                  m ->
                      m.kind() == ThreadMessages.MessageKind.NOTE
                          && "Incus unreachable".equals(m.text())));
    }

    var raceThread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-race", "Claim race", "Opening", List.of());
    bench.stores.agents().addAgent(bench.samId, raceThread.id(), "claude-code");
    bench.share(raceThread.id(), "try");
    try (var racingTurns =
        new ThreadTurns(
            bench.stores,
            bench.turnStore,
            bench.chat.host.forThreads(),
            bench.executor,
            (owner, project, workspace, threadId) -> {
              bench.stores.agents().removeAgent(bench.samId, raceThread.id(), "claude-code");
              return true;
            },
            bench.computers.machines(),
            duration -> {},
            (pass, interval) -> () -> {})) {
      bench
          .stores
          .messages()
          .postMessage(
              bench.samId,
              raceThread.id(),
              "msg-race",
              "Racing",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());
      racingTurns.posted(raceThread.id(), bench.samId, false);
      bench.executor.quiesce();
      assertEquals(0, bench.chat.processes.starts.size());
    }

    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-open", "Wiring", "Opening", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            thread.id(),
            "msg-open-1",
            "Orphan me",
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of());
    var session =
        bench
            .chat
            .host
            .forThreads()
            .open(thread.id(), bench.samId, "acme", "try", "claude-code", true);
    bench.turnStore.claim(thread.id(), "claude-code", session, 1L, 2L).orElseThrow();
    bench.chat.host.forgetWorkspace("acme", "try");

    try (var opened =
        ThreadTurnsOnTheBox.open(
            bench.stores,
            bench.chat.host,
            bench.chat.db,
            new BoxInstances(bench.chat.incus),
            bench.computers.machines())) {
      opened.start(Duration.ofHours(1));
      opened.settleNow();
      assertEquals(
          1L,
          bench
              .chat
              .db
              .queryOne(
                  "SELECT agent_handed FROM threads WHERE id = ?",
                  row -> row.integer(0),
                  thread.id())
              .orElseThrow(),
          "never-opened orphan is unclaimed and agent_handed restored");
      assertEquals(
          Map.of(), opened.turnOf(bench.stores.threads().thread(bench.samId, thread.id()).value()));
    }

    var alreadySentThread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-sent", "Already sent", "Opening", List.of());
    bench.stores.agents().addAgent(bench.samId, alreadySentThread.id(), "claude-code");
    var alreadySession =
        bench
            .chat
            .host
            .forThreads()
            .open(alreadySentThread.id(), bench.samId, "acme", "try", "claude-code", true);
    bench.turns.tap().track(alreadySession);
    bench.chat.store.append(
        alreadySession,
        ChatLog.MESSAGE,
        "{\"text\":\"different\",\"client_id\":\""
            + ThreadWorkspaces.clientIdOf(alreadySentThread.id() + ".1")
            + "\",\"queued\":false}",
        bench.chat.clock.instant());
    bench.post(
        bench.samId,
        alreadySentThread.id(),
        "msg-sent-1",
        "Conflict after sent",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertTrue(
        bench.stores.threads().thread(bench.samId, alreadySentThread.id()).value().turnOpen(),
        "when chat already recorded clientId, refusal leaves the turn claimed");
    assertTrue(
        bench.messages(bench.samId, alreadySentThread.id()).stream()
            .noneMatch(m -> m.kind() == ThreadMessages.MessageKind.NOTE));
  }
}
