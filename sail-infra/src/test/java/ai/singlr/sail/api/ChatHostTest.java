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

import ai.singlr.sail.access.Action;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.engine.AgentProcess;
import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.LiveChat;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.engine.Recorded;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.StubHarness;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.OptionalInt;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * A chat as its host holds it: opened as a pty agent starts, one process a conversation started
 * only by a message, every item logged before it is read and read from where a reader left off, a
 * message held while a turn is open, a request held until its person answers it, the process ended
 * when idle, when its chat ends and when sail stops, and the turn a restart cut closed as cut. Each
 * process stands in, fed what Claude Code 2.1.332 wrote.
 */
class ChatHostTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String CONVERSATION = "32c4139c-5288-4783-b817-4f6b504f696d";
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String CALLS = line("01-baseline-live-flags", 13);
  private static final String RETURNS = line("01-baseline-live-flags", 17);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String ASKS = line("02b-relay-stdio", 16);
  private static final String REQUEST = "a871f652-0656-42bf-8cc8-860ad0a34b79";
  private static final String ACCEPTS_EDITS = line("02b-relay-stdio", 103);
  private static final String CALL = "toolu_011VvCwXcvkemp321CMEyur6";
  private static final String NOT_LOGGED_IN = line("06c-signed-in-after-start", 4);
  private static final String SIGN_IN_REFUSED = line("06c-signed-in-after-start", 9);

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

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aChatOpensInItsOpenersOwnWorkspaceAndNothingStartsUntilAMessage() {
    var session = bench.samsChat();

    var chat = bench.store.find(session).orElseThrow();
    assertEquals(
        List.of(bench.samId, "acme", "try", "claude-code", "default", false),
        List.of(
            chat.opener(), chat.project(), chat.workspace(), chat.harness(), chat.mode(), false));
    assertEquals(List.of(), bench.processes.starts, "no process until a message");
    assertEquals(List.of(), bench.kinds(session));
  }

  /** I1: the same refusals a pty agent start gets, in its order, word for word. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aChatIsRefusedAsAPtyAgentStartIsWordForWord() {
    var refused =
        List.of(
            List.of("tom", "acme", "try"),
            List.of("tom", "acme", "tom"),
            List.of("sam", "beta", "dock"));
    var codes = new java.util.ArrayList<String>();
    for (var start : refused) {
      var who = start.get(0);
      var project = start.get(1);
      var workspace = start.get(2);
      var api =
          assertThrows(
              ApiException.class,
              () ->
                  as(
                      who,
                      () ->
                          bench.host.open(
                              project, workspace, "claude-code", "default", null, false, true)));
      var pty =
          assertThrows(
              Remedied.Io.class,
              () -> {
                var person = new PtyIdentity.Person(new Actor(who, Role.MEMBER, Actor.Lane.API));
                bench.door.admitWorkspace(project, workspace, Action.ENTER_WORKSPACE, person);
                bench.door.admitAgent(
                    project,
                    workspace,
                    new PtyMessage.Agent("claude-code", "default", false, false),
                    person);
              });
      assertEquals(List.of(pty.reason(), pty.remedy()), List.of(api.reason(), api.remedy()));
      codes.add(api.code());
    }
    assertEquals(List.of("forbidden", "login_not_stored", "harness_not_installed"), codes);
    assertEquals(0, bench.chats(), "nothing is recorded of a refused chat");
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aPersonWhoSignsInInsideOpensAChatWithNoStoredLogin() {
    var session =
        as("tom", () -> bench.host.open("acme", "tom", "claude-code", "default", null, true, true))
            .session();

    assertTrue(bench.store.find(session).orElseThrow().inside());
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void onlyAHarnessWithAChatFormStartsAndOnlyInAModeItsChatOffers() {
    var plain = StubHarness.loggingInThrough("plain", OptionalInt.empty());
    var chatless = bench.restarted(ChatFormsTest.launching(bench, name -> plain));
    var formless =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                as(
                    "sam",
                    () -> chatless.open("acme", "try", "plain", "default", null, false, true)));
    var risky =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                as(
                    "sam",
                    () ->
                        bench.host.open(
                            "acme", "try", "claude-code", "bypassPermissions", null, false, true)));

    assertEquals("plain has no chat form; start it in a terminal.", formless.getMessage());
    assertEquals(
        "Claude Code takes no mode 'bypassPermissions' in a workspace; it takes default,"
            + " acceptEdits, plan.",
        risky.getMessage());
    assertEquals(0, bench.chats());
    chatless.close();
  }

  /** I2, I10: one process, signed in through the login file, its argv a list, never a shell. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aMessageStartsTheProcessSignedInAndHandsItTheMessageAsALine() {
    var session = bench.samsChat();

    var sent = bench.send(session, "hi; $(rm -rf ~)");

    var started = bench.processes.starts.getFirst();
    assertEquals(new ChatHost.Sent(1, false), sent);
    assertEquals(
        Harnesses.of("claude-code")
            .chat()
            .orElseThrow()
            .argv(
                new HarnessChat.Launch("default", null, null, AgentUnit.dropsDir(session), false)),
        started.command());
    assertEquals(
        List.of("acme-try", "/home/dev/workspace"),
        List.of(started.container(), started.workDir()));
    assertEquals(Map.of(), started.env(), "nothing of the person's message is in its environment");
    assertEquals(
        List.of(AgentUnit.chat(session).pidPath(), AgentUnit.chat(session).logPath()),
        List.of(started.pidFile(), started.logFile()),
        "one place for every process of the chat, which a later sail finds");
    var handed = bench.incus.inputs().stream().filter(in -> in.contains("fake-key-sam")).toList();
    assertEquals(1, handed.size(), "the login reaches the workspace once, as the file's input");
    assertTrue(
        bench.incus.invocations().stream()
            .noneMatch(
                command -> command.contains("fake-key-sam") || command.contains("hi; $(rm -rf ~)")),
        "no login and no message on a command line");
    assertEquals(
        List.of(LiveStream.userMessage("hi; $(rm -rf ~)")), bench.processes.latest().written);
  }

  /** I3: logged in order before it is read; one block's text is one item. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void everyLineIsLoggedInOrderAndOneBlocksTextIsOneItem() {
    var session = bench.samsChat();
    bench.send(session, "hi");

    bench.says(INIT, TEXT_STARTS, TEXT, CALLS, RETURNS, ENDS);

    var items = bench.items(session);
    assertEquals(
        List.of("message", "session", "text", "tool", "tool_done", "turn_ended"),
        items.stream().map(item -> item.get("type")).toList());
    assertEquals(
        List.of(1L, 2L, 3L, 4L, 5L, 6L),
        items.stream().map(item -> ((Number) item.get("seq")).longValue()).toList());
    assertEquals(
        Map.of(
            "seq",
            3L,
            "at",
            "2026-11-27T09:00:00.000Z",
            "type",
            "text",
            "text",
            "done",
            "new_paragraph",
            true,
            "clipped",
            false),
        longs(items.get(2)));
    assertEquals(
        Map.of(
            "seq",
            6L,
            "at",
            "2026-11-27T09:00:00.000Z",
            "type",
            "turn_ended",
            "cost_usd",
            0.000301485,
            "tokens_in",
            23708L,
            "tokens_out",
            86L,
            "duration_ms",
            940L),
        longs(items.get(5)));
    assertEquals(CONVERSATION, bench.store.find(session).orElseThrow().conversation());
    assertFalse(bench.store.find(session).orElseThrow().turnOpen());
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void textAfterTheWindowIsAnItemOfItsOwn() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(TEXT_STARTS, TEXT);

    bench.clock.advance(Gathering.DELTA_WINDOW);
    bench.says(TEXT, ENDS);

    assertEquals(List.of("message", "text", "text", "turn_ended"), bench.kinds(session));
  }

  /** I4: a reader that reconnects with where it left off sees nothing twice and nothing lost. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aReaderFromWhereItLeftOffSeesEachItemOnce() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(INIT);
    var first = bench.read(session, 0);

    bench.says(TEXT_STARTS, TEXT, ENDS);
    var next = bench.read(session, 2);

    assertEquals(List.of(1L, 2L), seqs(first));
    assertEquals(List.of(3L, 4L), seqs(next));
    assertFalse(next.ended());
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aReadHoldsUntilAnItemIsLogged() throws Exception {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.readsWait();

    var read = CompletableFuture.supplyAsync(() -> bench.read(session, 1));
    assertTrue(bench.held.tryAcquire(30, TimeUnit.SECONDS), "the read never waited");
    bench.says(INIT);

    assertEquals(List.of(2L), seqs(read.get(30, TimeUnit.SECONDS)));
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aReadWithNothingNewAnswersEmptyOnceItsBoundPasses() {
    var session = bench.samsChat();
    var asked = bench.clock.instant();

    var read = bench.read(session, 0);

    assertEquals(new ChatHost.Read(List.of(), false), read);
    assertEquals(asked.plusSeconds(25), bench.clock.instant(), "the bound is 25 s");
    assertEquals(List.of(), bench.processes.starts, "reading never starts a process");
  }

  /**
   * A turn on its person's own sign-in that finds none, or finds one the API refused, is said
   * {@code signed_out}, never in Claude Code's words, which name a command a chat cannot run; and
   * the message sent again once they sign in goes to the same process, which reads its sign-in
   * afresh each turn (2.1.327, recorded: the process that answered "Not logged in" took the store
   * written after it and tried it on its next turn), so nothing is restarted for it.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aTurnOnItsPersonsOwnSignInThatFindsNoneIsSignedOutAndTheSameProcessTakesTheNext() {
    var session =
        as("sam", () -> bench.host.open("acme", "try", "claude-code", "default", null, true, true))
            .session();
    bench.send(session, "hi");
    bench.says(INIT, NOT_LOGGED_IN);

    bench.send(session, "hi");
    var fake = bench.says(INIT, SIGN_IN_REFUSED);

    assertEquals(
        List.of(
            "message",
            "session",
            "signed_out",
            "turn_ended",
            "message",
            "signed_out",
            "turn_ended"),
        bench.kinds(session));
    assertEquals(Map.of("type", "signed_out"), withoutPlace(bench.items(session).get(2)));
    assertEquals(1, bench.processes.starts.size(), "the same process takes the message again");
    assertEquals(List.of(LiveStream.userMessage("hi"), LiveStream.userMessage("hi")), fake.written);
  }

  /**
   * A chat on its person's stored key whose harness saw no login says so as the harness failed, a
   * login Sail handed over and the harness never saw, not as a sign-in the person makes.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aTurnOnAStoredKeyTheHarnessNeverSawIsAFailedTurnSaidSo() {
    var session = bench.samsChat();
    bench.send(session, "hi");

    bench.says(INIT, NOT_LOGGED_IN);

    assertEquals(List.of("message", "session", "failed", "turn_ended"), bench.kinds(session));
    assertEquals(
        Map.of(
            "type",
            "failed",
            "words",
            "Not logged in · Please run /login",
            "login",
            Map.of("type", "undelivered"),
            "clipped",
            false),
        withoutPlace(bench.items(session).get(2)));
  }

  /** {@code item} without its seq and time. */
  private static Map<String, Object> withoutPlace(Map<String, Object> item) {
    var kept = new LinkedHashMap<>(item);
    kept.remove("seq");
    kept.remove("at");
    return kept;
  }

  /** I5: a message said mid-turn is held, logged so, and given when the turn ends. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aMessageSentWhileATurnIsOpenIsQueuedAndHandedWhenTheTurnEnds() {
    var session = bench.samsChat();
    bench.send(session, "first");
    bench.says(INIT);

    var queued = bench.send(session, "second");
    var fake = bench.says(ENDS);

    assertEquals(new ChatHost.Sent(3, true), queued);
    assertEquals(
        List.of(LiveStream.userMessage("first"), LiveStream.userMessage("second")), fake.written);
    assertEquals(
        List.of("message", "session", "message", "turn_ended", "delivered"), bench.kinds(session));
    assertEquals(3L, ((Number) bench.items(session).get(4).get("message")).longValue());
    assertEquals(true, bench.items(session).get(2).get("queued"));
  }

  /** I2: idle past max_idle, the process ends; the next message resumes by id in the mode said. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anIdleProcessEndsAndTheNextMessageResumesItsConversationInTheModeInForce() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT, ACCEPTS_EDITS, ENDS);

    bench.clock.advance(ChatLaunch.MAX_IDLE.minusMinutes(1));
    bench.host.sweep();
    assertFalse(fake.stdinClosed(), "not idle yet");
    bench.clock.advance(Duration.ofMinutes(1));
    bench.host.sweep();
    ChatBench.over(fake);
    bench.send(session, "again");

    assertTrue(fake.stdinClosed());
    assertEquals(2, bench.processes.starts.size());
    assertEquals(
        Harnesses.of("claude-code")
            .chat()
            .orElseThrow()
            .argv(
                new HarnessChat.Launch(
                    "acceptEdits", null, CONVERSATION, AgentUnit.dropsDir(session), false)),
        bench.processes.starts.getLast().command());
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aProcessWithATurnOpenIsNeverIdle() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT);

    bench.clock.advance(Duration.ofHours(1));
    bench.host.sweep();

    assertFalse(fake.stdinClosed());
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void twoMessagesAtOnceStartOneProcess() throws Exception {
    var session = bench.samsChat();

    var one = CompletableFuture.supplyAsync(() -> bench.send(session, "one"));
    var two = CompletableFuture.supplyAsync(() -> bench.send(session, "two"));

    assertEquals(
        List.of(false, true),
        List.of(one.get(), two.get()).stream()
            .sorted((a, b) -> Long.compare(a.seq(), b.seq()))
            .map(ChatHost.Sent::queued)
            .toList());
    assertEquals(1, bench.processes.starts.size());
  }

  /**
   * I7, invariants 1 and 2: a turn the agent begins itself is said so as it begins, before anything
   * of it, and only there: its end says only what it cost; a message waits for its end.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aTurnTheAgentBeginsItselfIsSaidSoAsItBeginsAndAMessageWaitsForItsEnd() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(INIT, ENDS);

    bench.says(INIT);
    var begun = bench.kinds(session);
    var sent = bench.send(session, "later");
    bench.says(line("04b-set-permission-mode-and-background-task", 159));

    assertEquals(List.of("message", "session", "turn_ended", "self_started"), begun);
    assertTrue(bench.store.find(session).orElseThrow().turnOpen());
    assertTrue(sent.queued());
    assertEquals(
        List.of(
            "message",
            "session",
            "turn_ended",
            "self_started",
            "message",
            "turn_ended",
            "delivered"),
        bench.kinds(session));
  }

  /**
   * Invariant 3: a message sent with the id its client made carries it; sent again with that id,
   * queued or not, it is answered as it was the first time, and nothing is logged or handed again.
   * With no id, each send is a message.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aMessageSentAgainWithItsClientIdIsTakenOnceAndAnsweredAsTheFirstTime() {
    var session = bench.samsChat();
    var id = Ids.newId().toString();
    var queuedId = Ids.newId().toString();

    var first = bench.send(session, "hi", id);
    var again = bench.send(session, "hi", id);
    var fake = bench.says(INIT);
    var queued = bench.send(session, "next", queuedId);
    var queuedAgain = bench.send(session, "next", queuedId);
    bench.send(session, "no id");
    bench.send(session, "no id");

    assertEquals(new ChatHost.Sent(1, false), first);
    assertEquals(first, again);
    assertEquals(new ChatHost.Sent(3, true), queued);
    assertEquals(queued, queuedAgain);
    assertEquals(
        List.of("message", "session", "message", "message", "message"), bench.kinds(session));
    var items = bench.items(session);
    assertEquals(
        List.of(id, queuedId),
        List.of(items.get(0).get("client_id"), items.get(2).get("client_id")));
    assertFalse(items.get(3).containsKey("client_id"), "a message sent with no id carries none");
    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written);
  }

  /**
   * Invariant 4: a client id is remembered from the chat's log for the chat's life: after its
   * process ended and sail restarted, and once the chat ended, it is answered as the first time,
   * starting no process; a new message to the ended chat is refused.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aClientIdIsRememberedForTheChatsLifeAcrossItsProcessARestartAndItsEnd() {
    var session = bench.samsChat();
    var id = Ids.newId().toString();
    var first = bench.send(session, "hi", id);
    var fake = bench.says(INIT, ENDS);
    fake.exits(0);
    over(fake);
    var restarted = bench.restarted();

    var again = as("sam", () -> restarted.send(session, "hi", id, null));
    as(
        "sam",
        () -> {
          restarted.end(session);
          return null;
        });
    var afterItsEnd = as("sam", () -> restarted.send(session, "hi", id, null));
    var refused =
        assertThrows(
            ApiException.class,
            () -> as("sam", () -> restarted.send(session, "hi", Ids.newId().toString(), null)));
    restarted.close();

    assertEquals(List.of(first, first), List.of(again, afterItsEnd));
    assertEquals(List.of("message", "session", "turn_ended"), bench.kinds(session));
    assertEquals(1, bench.processes.starts.size(), "a send again starts no process");
    assertEquals("conflict", refused.code());
  }

  /** Invariant 3: other words sent under an id the chat took are refused, and nothing is logged. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void otherWordsUnderAClientIdAlreadyTakenAreRefused() {
    var session = bench.samsChat();
    var id = Ids.newId().toString();
    bench.send(session, "hi", id);

    var refused = assertThrows(ApiException.class, () -> bench.send(session, "bye", id));

    assertEquals(
        List.of(
            "conflict",
            "This chat already took a message with client_id " + id + ", in other words."),
        List.of(refused.code(), refused.reason()));
    assertEquals(List.of("message"), bench.kinds(session));
  }

  /**
   * Invariant 3: a client id is a UUID as its canonical lower-case text; anything else is refused
   * before anything is logged or started.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aClientIdIsAUuidInLowerCaseAndAnythingElseIsRefused() {
    var session = bench.samsChat();
    var uuid = Ids.newId().toString();

    for (var bad :
        List.of(
            "",
            "hi",
            uuid.toUpperCase(Locale.ROOT),
            uuid + "0",
            uuid.replace("-", ""),
            "../../etc/passwd",
            "x".repeat(10_000))) {
      var refused =
          assertThrows(IllegalArgumentException.class, () -> bench.send(session, "hi", bad));
      assertEquals(
          "client_id is the id the client made for this message: a UUID in lower case.",
          refused.getMessage());
    }
    assertEquals(List.of(), bench.kinds(session));
    assertEquals(List.of(), bench.processes.starts, "a refused send starts no process");
  }

  /**
   * Invariant 3: two sends of one client id at once take the chat's one lock in turn: one is logged
   * and handed, and the other is answered as it was.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void twoSendsOfOneClientIdAtOnceLogOneMessage() throws Exception {
    var session = bench.samsChat();
    var id = Ids.newId().toString();
    var second = new AtomicReference<ChatHost.Sent>();
    var sending = new AtomicReference<Thread>();
    bench.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          sending.set(
              bench.heldInTheHost(
                  "sail-test-again", () -> second.set(bench.send(session, "hi", id))));
        });

    var first = bench.send(session, "hi", id);

    assertTrue(sending.get().join(ChatBench.PATIENCE), "the second send was done");
    assertEquals(first, second.get());
    assertEquals(List.of("message"), bench.kinds(session));
    assertEquals(List.of(LiveStream.userMessage("hi")), bench.processes.latest().written);
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void openToolRowsAreClosedWhenTheTurnEnds() {
    var session = bench.samsChat();
    bench.send(session, "hi");

    bench.says(INIT, CALLS, ENDS);

    var closed = bench.items(session).get(3);
    assertEquals(
        Map.of("type", "tool_done", "id", CALL, "output", ChatLog.UNREAD, "failed", false),
        Map.of(
            "type", closed.get("type"),
            "id", closed.get("id"),
            "output", closed.get("output"),
            "failed", closed.get("failed")));
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aProcessThatDiesMidTurnIsSaidItsTurnCutAndItsRequestWithdrawn() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT, CALLS, ASKS);

    fake.exits(1);
    fake.settle();

    var items = bench.items(session);
    assertEquals(
        List.of(
            "message",
            "session",
            "tool",
            "permission",
            "told",
            "tool_done",
            "withdrawn",
            "interrupted"),
        items.stream().map(item -> item.get("type")).toList());
    assertEquals(
        "Claude Code's process ended before its turn did (exit code 1); your next message starts"
            + " it again.",
        items.get(4).get("words"));
    assertEquals(REQUEST, items.get(6).get("id"));
    assertFalse(bench.store.find(session).orElseThrow().turnOpen());
  }

  /** I6: an end ends the process and the chat; the log stays, and takes no message. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void endingAChatEndsItsProcessKeepsItsLogAndRefusesAMessage() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT, ENDS);

    as(
        "sam",
        () -> {
          bench.host.end(session);
          return null;
        });
    fake.settle();
    var refused = assertThrows(ApiException.class, () -> bench.send(session, "more"));

    assertTrue(fake.stdinClosed());
    assertTrue(bench.read(session, 0).ended());
    assertEquals(List.of("message", "session", "turn_ended"), bench.kinds(session));
    assertEquals(
        List.of("conflict", "This chat has ended, so it takes no message."),
        List.of(refused.code(), refused.reason()));
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anEndedChatsLogIsErasedOnceItsRetentionPasses() {
    var session = bench.samsChat();
    as(
        "sam",
        () -> {
          bench.host.end(session);
          return null;
        });

    bench.clock.advance(Duration.ofDays(30).minusSeconds(1));
    bench.host.sweep();
    assertTrue(bench.store.find(session).isPresent());
    bench.clock.advance(Duration.ofSeconds(2));
    bench.host.sweep();

    assertTrue(bench.store.find(session).isEmpty());
  }

  /**
   * I8: a restart cut the open turn: it is told so, its open row closed and the request it held
   * withdrawn, since they died with its process, and the next message resumes it by id.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aRestartClosesTheTurnsItCutAndTheNextMessageResumesThem() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    bench.says(INIT, CALLS, ASKS);
    var restarted = bench.restarted();

    var cut = restarted.reclaim();
    var again = bench.restarted().reclaim();
    as("sam", () -> restarted.send(session, "again", null, null));

    assertEquals(1, cut);
    assertEquals(
        List.of(
            "message",
            "session",
            "tool",
            "permission",
            "told",
            "tool_done",
            "withdrawn",
            "interrupted",
            "message"),
        bench.kinds(session));
    var items = bench.items(session);
    assertEquals(ChatHost.RESTARTED, items.get(4).get("words"));
    assertEquals(
        List.of(CALL, ChatLog.UNREAD), List.of(items.get(5).get("id"), items.get(5).get("output")));
    assertEquals(REQUEST, items.get(6).get("id"));
    assertEquals(
        Harnesses.of("claude-code")
            .chat()
            .orElseThrow()
            .argv(
                new HarnessChat.Launch(
                    "default", null, CONVERSATION, AgentUnit.dropsDir(session), false)),
        bench.processes.starts.getLast().command());
    assertEquals(0, again, "a turn is closed once");
  }

  /** I10: a chat is its opener's alone; any other caller finds no chat at all. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aChatIsItsOpenersAloneAndAnIdSaysNothingOfAnotherPersonsChat() {
    var session = bench.samsChat();
    var none = "00000000-0000-4000-8000-000000000000";

    var tom = assertThrows(ApiException.class, () -> as("tom", () -> bench.host.read(session, 0)));
    var ada = assertThrows(ApiException.class, () -> as("ada", () -> bench.host.read(session, 0)));
    var absent = assertThrows(ApiException.class, () -> as("sam", () -> bench.host.read(none, 0)));
    var malformed = assertThrows(IllegalArgumentException.class, () -> bench.read("../../etc", 0));

    assertEquals(
        List.of("not_found", "There is no chat " + session + " of yours here."),
        List.of(tom.code(), tom.reason()));
    assertEquals(tom.reason(), ada.reason());
    assertEquals("There is no chat " + none + " of yours here.", absent.reason());
    assertTrue(malformed.getMessage().contains("../../etc"), malformed.getMessage());
  }

  /**
   * An admin's chat in a workspace that is no longer theirs is refused as any caller's, in every
   * verb: an admin overrules no owner of a workspace they do not hold, whoever it was when the chat
   * was opened.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anAdminsChatInAWorkspaceThatIsNotTheirsIsRefusedInEveryVerb() {
    var session = bench.samsChat();
    var ada = bench.fdes.byHandle("ada").orElseThrow().id();
    bench.db.execute("UPDATE chat_sessions SET opener = ? WHERE id = ?", ada, session);
    var verbs =
        Map.<String, Runnable>of(
            "read", () -> bench.host.read(session, 0),
            "send", () -> bench.host.send(session, "hi", null, null),
            "end", () -> bench.host.end(session),
            "interrupt", () -> bench.host.answers().interrupt(session),
            "mode", () -> bench.host.answers().mode(session, Map.of("mode", "default")));

    var refused = new LinkedHashMap<String, List<String>>();
    verbs.forEach(
        (verb, call) -> {
          var failure =
              assertThrows(
                  ApiException.class,
                  () ->
                      as(
                          "ada",
                          () -> {
                            call.run();
                            return null;
                          }),
                  verb);
          refused.put(verb, List.of(failure.code(), failure.reason()));
        });

    var said = List.of("forbidden", "Workspace 'try' belongs to 'sam', not you.");
    assertEquals(
        Map.of("read", said, "send", said, "end", said, "interrupt", said, "mode", said), refused);
    assertFalse(bench.store.find(session).orElseThrow().ended(), "an admin ends no one's chat");
  }

  /** Sail stopping ends every process; their chats stay open, to resume. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void sailStoppingEndsEveryProcessAndLeavesItsChatOpen() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT, ENDS);

    bench.host.close();
    fake.settle();

    assertTrue(fake.stdinClosed());
    assertFalse(bench.store.find(session).orElseThrow().ended());
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aProcessThatWillNotStartIsRefusedAndItsLoginWithdrawn() {
    var session = bench.samsChat();
    bench.processes.refusing(new IOException("no incus"));

    var refused = assertThrows(ApiException.class, () -> bench.send(session, "hi"));

    assertEquals(
        List.of("agent_launch_failed", "Claude Code did not start in workspace try."),
        List.of(refused.code(), refused.reason()));
    assertFalse(
        bench.store.find(session).orElseThrow().launched(), "nothing started, so none is left");
    assertTrue(
        bench.incus.invocations().stream()
            .anyMatch(
                command ->
                    command.contains(SessionLogin.REMOVE)
                        && command.contains(SessionLogin.DIR + "/")),
        String.valueOf(bench.incus.invocations()));
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aProcessThatEndsOnlyWhenSignalledIsInterruptedThenTerminated() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT, ENDS);
    fake.onClose(() -> {});
    fake.onSignal(
        signal -> {
          if (signal == AgentProcess.Signal.TERM) {
            fake.exits(143);
          }
        });

    bench.host.close();

    assertEquals(List.of(AgentProcess.Signal.INT, AgentProcess.Signal.TERM), fake.signals);
  }

  /** I7: a request that cannot be read whole is refused at once, by its id; the turn goes on. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aRequestThatCannotBeReadWholeIsRefusedAtOnceAndSaidSo() {
    var session = bench.samsChat();
    bench.send(session, "hi");

    var fake = bench.says(INIT, ASKS.replace("\"tool_name\":\"Bash\",", ""));

    assertEquals(
        List.of(
            LiveStream.userMessage("hi"),
            LiveChat.refuseUnreadable(new LiveStream.Step.Unreadable(REQUEST, false))),
        fake.written);
    assertEquals(List.of("message", "session", "unreadable"), bench.kinds(session));
    assertEquals(false, bench.items(session).get(2).get("too_large"));
    assertTrue(bench.store.find(session).orElseThrow().turnOpen(), "its turn goes on");
  }

  /**
   * I7: a request a person could not be shown whole is never held for them: it is refused at once,
   * the agent told to split it, and the person told why.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aRequestTooLargeToShowWholeIsRefusedAtOnceAndNeverHeld() {
    var session = bench.samsChat();
    bench.send(session, "hi");

    var fake = bench.says(INIT, ASKS.replace("date > stamp.txt", "echo " + "a".repeat(70_000)));

    assertEquals(
        LiveChat.refuseUnreadable(new LiveStream.Step.Unreadable(REQUEST, true)),
        fake.written.getLast());
    assertEquals(List.of("message", "session", "unreadable"), bench.kinds(session));
    assertEquals(true, bench.items(session).get(2).get("too_large"));
    bench.clock.advance(Duration.ofMinutes(10));
    bench.host.sweep();
    assertFalse(fake.stdinClosed(), "nothing is held, so no bound ends it");
  }

  /** I7: one naming no request to answer stops the turn, which would otherwise wait on it. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aRequestThatNamesNoIdToAnswerStopsTheTurn() {
    var session = bench.samsChat();
    bench.send(session, "hi");

    var fake =
        bench.says(INIT, ASKS.replace(REQUEST, "../x").replace("\"tool_name\":\"Bash\",", ""));

    var stop = Recorded.parsed(fake.written.getLast());
    assertEquals(
        List.of("control_request", Map.of("subtype", "interrupt")),
        List.of(stop.get("type"), stop.get("request")));
    assertEquals(
        stop.get("request_id"),
        Ids.requireUuid((String) stop.get("request_id")),
        "its own id, one Claude Code hands back");
    assertEquals(List.of("message", "session", "unreadable"), bench.kinds(session));
  }

  /**
   * I2: a mode the harness said that a launch may not pass on (cut short, or an option) resumes in
   * the chat's first mode.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aModeSaidThatALaunchMayNotPassOnResumesInTheFirstChatMode() {
    var session =
        as(
                "sam",
                () ->
                    bench.host.open("acme", "try", "claude-code", "acceptEdits", null, false, true))
            .session();
    bench.send(session, "hi");
    var fake =
        bench.says(
            INIT.replace("\"permissionMode\":\"default\"", "\"permissionMode\":\"-p\""), ENDS);
    fake.exits(0);
    fake.settle();

    bench.send(session, "again");

    assertEquals(
        Harnesses.of("claude-code")
            .chat()
            .orElseThrow()
            .argv(
                new HarnessChat.Launch(
                    "default", null, CONVERSATION, AgentUnit.dropsDir(session), false)),
        bench.processes.starts.getLast().command());
  }

  /**
   * I6: an end said as a message starts the chat's process waits for that send, which was said
   * first, and then ends the process; the chat takes no message after.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void anEndSaidAsAMessageStartsTheProcessEndsItOnceTheMessageIsSent() throws Exception {
    var session = bench.samsChat();
    var ending = new AtomicReference<Thread>();
    bench.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          ending.set(bench.endsAsItStarts(session));
        });

    var sent = bench.send(session, "hi");
    var fake = bench.processes.latest();
    fake.awaitStdinClosed();
    over(fake);
    var refused = assertThrows(ApiException.class, () -> bench.send(session, "late"));

    assertTrue(ending.get().join(ChatBench.PATIENCE), "the end was done");
    assertFalse(sent.queued());
    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written);
    assertEquals(
        List.of("conflict", "This chat has ended, so it takes no message."),
        List.of(refused.code(), refused.reason()));
    assertEquals(1, bench.processes.starts.size());
  }

  /** Sail stopping cuts a turn open, saying so; the chat stays open, to resume. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void sailStoppingMidTurnSaysItCutTheTurn() {
    var session = bench.samsChat();
    bench.send(session, "hi");
    var fake = bench.says(INIT);

    bench.host.close();
    fake.settle();

    assertEquals(List.of("message", "session", "told", "interrupted"), bench.kinds(session));
    assertEquals(ChatHost.STOPPED, bench.items(session).get(2).get("words"));
    assertFalse(bench.store.find(session).orElseThrow().turnOpen());
  }

  /**
   * An {@code inside = true} chat turn settlement triggers best-effort person auth capture, while
   * an API-key ({@code inside = false}) chat does not.
   */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void insideChatTurnSettlementCapturesPersonAuthAndApiKeyChatDoesNot() throws Exception {
    var apiSession = bench.samsChat();
    bench.send(apiSession, "hi");
    bench.says(INIT, ENDS);
    assertFalse(
        bench.incus.invocations().stream().anyMatch(c -> c.contains("sail-person-auth-capture")),
        "API-key chat should not capture subscription auth");

    bench.processes.container().holds("tom");
    var subSession =
        as("tom", () -> bench.host.open("acme", "tom", "claude-code", "default", null, true, true))
            .session();
    as("tom", () -> bench.host.send(subSession, "hello", null, null));
    bench.says(INIT, ENDS);

    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
    while (bench.incus.invocations().stream().noneMatch(c -> c.contains("sail-person-auth-capture"))
        && System.nanoTime() < deadline) {
      Thread.sleep(10);
    }
    assertTrue(
        bench.incus.invocations().stream()
            .anyMatch(
                c -> c.contains("incus exec acme-tom") && c.contains("sail-person-auth-capture")),
        String.join("\n", bench.incus.invocations()));
  }

  private static List<Long> seqs(ChatHost.Read read) {
    return read.items().stream().map(item -> ((Number) item.get("seq")).longValue()).toList();
  }

  private static Map<String, Object> longs(Map<String, Object> item) {
    var copy = new java.util.LinkedHashMap<String, Object>();
    item.forEach(
        (key, value) ->
            copy.put(key, value instanceof Integer whole ? Long.valueOf(whole) : value));
    return copy;
  }
}
