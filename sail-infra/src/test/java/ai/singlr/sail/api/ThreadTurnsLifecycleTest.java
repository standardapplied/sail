/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.line;
import static ai.singlr.sail.api.ChatBench.over;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * Lifecycle tests for agent turns in threads (test l.(1) through l.(12)): restarts mid-turn and
 * between claim and send, agent removal, owner leaving/removed/disabled (both hub and periodic
 * sweep), workspace stop and deletion, process crash, duplicate client_id, concurrent posts and
 * self-started turns.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ThreadTurnsLifecycleTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String CALLS = line("01-baseline-live-flags", 13);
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

  /** l.(1) Server restarts mid-turn: closes with words, steps and RESTARTED note, hands waiting. */
  @Test
  void serverRestartMidTurnClosesWithTextStepsAndRestartNoteAndHandsWaiting() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l1",
            "Restart mid-turn",
            "Initial",
            List.of("claude-code"));
    bench.executor.quiesce();
    bench.chat.says(INIT, TEXT_STARTS, TEXT, CALLS);
    bench.post(
        bench.samId,
        thread.id(),
        "msg-l1-wait",
        "Waiting across restart",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    bench.executor.hold();
    try (var restarted = bench.restarted()) {
      var beforeCut = bench.stores.threads().thread(bench.samId, thread.id()).value();
      assertTrue(
          restarted.turns().turnOf(beforeCut).isEmpty(),
          "fresh tap adds no words when it does not hold the store's open turn");
      var cut = restarted.host().start(Duration.ofMinutes(5));
      assertEquals(1, cut);

      var msgsBeforeRecover = bench.messages(bench.samId, thread.id());
      assertTrue(
          msgsBeforeRecover.stream()
              .anyMatch(
                  m ->
                      m.kind() == ThreadMessages.MessageKind.TEXT
                          && "claude-code".equals(m.authorId())
                          && Long.valueOf(1L).equals(m.turn())),
          "agent text before restart is kept");
      assertTrue(
          msgsBeforeRecover.stream()
              .anyMatch(
                  m ->
                      m.kind() == ThreadMessages.MessageKind.STEPS
                          && Long.valueOf(1L).equals(m.steps())),
          "tool steps before restart are kept");
      assertTrue(
          msgsBeforeRecover.stream()
              .anyMatch(
                  m ->
                      m.kind() == ThreadMessages.MessageKind.NOTE
                          && ChatHost.RESTARTED.equals(m.text())),
          "restart note carries ChatHost.RESTARTED");

      restarted.turns().recover();
      bench.executor.release();

      assertEquals(2, bench.chat.processes.starts.size());
      assertEquals(
          List.of(LiveStream.userMessage("@sam (Sam): Waiting across restart")),
          bench.chat.processes.latest().written);
    }
  }

  /** l.(2) Restart between claim and send: recover() unclaims and hands messages once. */
  @Test
  void restartBetweenClaimAndSendUnclaimsAndHandsMessagesOnce() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-l2", "Unsent claim", "Before", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            thread.id(),
            "msg-l2-1",
            "Hand me once",
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of());
    var session =
        bench
            .chat
            .host
            .forThreads()
            .open(thread.id(), bench.samId, "acme", "try", "claude-code", true);
    bench.turns.tap().track(session);
    var claimed = bench.turnStore.claim(thread.id(), "claude-code", session, 1L, 2L).orElseThrow();
    assertEquals(1L, claimed.turn());
    assertEquals(0, bench.chat.processes.starts.size());

    var sentThread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-l2-sent", "Sent claim", "Before", List.of());
    bench.stores.agents().addAgent(bench.samId, sentThread.id(), "claude-code");
    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            sentThread.id(),
            "msg-l2-2",
            "Already logged in chat",
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of());
    var sentSession =
        bench
            .chat
            .host
            .forThreads()
            .open(sentThread.id(), bench.samId, "acme", "try", "claude-code", true);
    bench.turns.tap().track(sentSession);
    var sentClaim =
        bench.turnStore.claim(sentThread.id(), "claude-code", sentSession, 1L, 2L).orElseThrow();
    bench.chat.store.append(
        sentSession,
        ChatLog.MESSAGE,
        "{\"text\":\"@sam (Sam): Already logged in chat\",\"client_id\":\""
            + ThreadWorkspaces.clientIdOf(sentClaim.turnId())
            + "\",\"queued\":false}",
        bench.chat.clock.instant());

    try (var restarted = bench.restarted()) {
      restarted.host().start(Duration.ofMinutes(5));
      bench.executor.hold();
      restarted.turns().recover();
      assertFalse(
          bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen(),
          "unsent claimed turn is unclaimed by recover");
      assertFalse(
          bench.stores.threads().thread(bench.samId, sentThread.id()).value().turnOpen(),
          "a turn whose message no process will ever take is undone too");
      assertTrue(bench.chat.store.find(sentSession).orElseThrow().ended());
      assertEquals(
          "Claude Code's process ended before it took the last message; the next message here"
              + " starts it again.",
          bench.messages(bench.samId, sentThread.id()).getFirst().text());
      bench.executor.release();

      assertEquals(2, bench.chat.processes.starts.size());
      assertEquals(
          List.of(
              LiveStream.userMessage("@sam (Sam): Already logged in chat"),
              LiveStream.userMessage("@sam (Sam): Hand me once")),
          bench.chat.processes.processes.stream()
              .flatMap(fake -> fake.written.stream())
              .sorted()
              .toList());
    }
  }

  @Test
  void aTurnWhoseMessageAProcessNotKnownGoneMayYetTakeIsLeftAsItIsAtAStart() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-held", "Held", "Before", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            thread.id(),
            "held-1",
            "Still with its process",
            ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
            List.of());
    var session =
        bench
            .chat
            .host
            .forThreads()
            .open(thread.id(), bench.samId, "acme", "try", "claude-code", true);
    var claimed = bench.turnStore.claim(thread.id(), "claude-code", session, 1L, 2L).orElseThrow();
    bench.chat.store.append(
        session,
        ChatLog.MESSAGE,
        "{\"text\":\"@sam (Sam): Still with its process\",\"client_id\":\""
            + ThreadWorkspaces.clientIdOf(claimed.turnId())
            + "\",\"queued\":true}",
        bench.chat.clock.instant());
    bench.chat.store.launched(session, true);
    bench.executor.hold();

    bench.turns.recover();

    assertTrue(bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen());
    assertFalse(bench.chat.store.find(session).orElseThrow().ended());
    assertEquals(2, bench.messages(bench.samId, thread.id()).size(), "nothing is said of it");
  }

  @Test
  void aConversationLeftOpenForAnotherAgentIsEndedAndANewOneOpenedForTheThreadsOwn() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-swap",
            "Swapped",
            "First",
            List.of("claude-code"));
    bench.executor.quiesce();
    var first = bench.chat.says(INIT, ENDS);
    bench.executor.quiesce();
    var old = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
    bench.chat.db.execute("UPDATE chat_sessions SET harness = 'codex' WHERE id = ?", old);

    bench.post(
        bench.samId,
        thread.id(),
        "swap-m2",
        "Again",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    over(first);
    assertTrue(bench.chat.store.find(old).orElseThrow().ended());
    var current = bench.chat.store.openForThread(thread.id()).orElseThrow();
    assertEquals("claude-code", current.harness());
    assertEquals(2, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("@sam (Sam): Again")),
        bench.chat.processes.latest().written);
  }

  /**
   * l.(3) Agent removed mid-turn: process ended, turn closed, nothing more handed, re-adding starts
   * a NEW conversation handed only what is posted after.
   */
  @Test
  void removingAgentMidTurnEndsProcessAndReAddingStartsNewConversation() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l3",
            "Remove agent",
            "First",
            List.of("claude-code"));
    bench.executor.quiesce();
    var firstSession = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
    var firstFake = bench.chat.says(INIT, TEXT_STARTS, TEXT);

    bench.stores.agents().removeAgent(bench.samId, thread.id(), "claude-code");
    bench.turns.settle();
    bench.executor.quiesce();
    over(firstFake);

    assertFalse(bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen());
    assertTrue(bench.chat.store.find(firstSession).orElseThrow().ended());

    bench.post(
        bench.samId,
        thread.id(),
        "msg-l3-between",
        "While no agent",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());

    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    bench.post(
        bench.samId,
        thread.id(),
        "msg-l3-after",
        "After re-add",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals(2, bench.chat.processes.starts.size());
    var secondSession = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
    assertNotEquals(firstSession, secondSession, "re-adding starts a NEW conversation");
    assertEquals(
        List.of(LiveStream.userMessage("@sam (Sam): After re-add")),
        bench.chat.processes.latest().written);
  }

  /** l.(4) Owner leaves channel mid-turn: process ended and no later message starts anything. */
  @Test
  void ownerLeavingChannelMidTurnEndsProcessAndBlocksLaterStarts() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l4",
            "Owner leaves",
            "Working",
            List.of("claude-code"));
    bench.executor.quiesce();
    var fake = bench.chat.says(INIT);

    bench.stores.channels().removeMember(bench.samId, bench.acmeChannel.id(), bench.samId);
    bench.turns.settle();
    bench.executor.quiesce();
    over(fake);

    assertFalse(bench.stores.threads().thread(bench.tomId, thread.id()).value().turnOpen());
    bench.post(
        bench.tomId,
        thread.id(),
        "msg-l4-tom",
        "Still here",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size(), "no later message starts anything");
  }

  /** l.(5a) Owner removed from roster mid-turn: hub's personEnded alone ends it. */
  @Test
  void ownerRemovedFromRosterMidTurnEndedByHubPersonEnded() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l5a",
            "Roster hub",
            "Working",
            List.of("claude-code"));
    bench.executor.quiesce();
    var fake = bench.chat.says(INIT);

    Acting.system(() -> bench.chat.fdes.remove(bench.samId));
    bench.executor.quiesce();
    over(fake);

    assertFalse(bench.stores.threads().thread(bench.tomId, thread.id()).value().turnOpen());
    bench.post(
        bench.tomId,
        thread.id(),
        "msg-l5a-tom",
        "Anyone?",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());
  }

  /** l.(5b) Owner removed from roster mid-turn: periodic pass alone ends it (no hub hook). */
  @Test
  void ownerRemovedFromRosterMidTurnEndedByPeriodicPassAlone() {
    bench.hub.onPersonEnded(() -> {});
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l5b",
            "Roster sweep",
            "Working",
            List.of("claude-code"));
    bench.executor.quiesce();
    var fake = bench.chat.says(INIT);

    Acting.system(() -> bench.chat.fdes.remove(bench.samId));
    assertFalse(fake.stdinClosed(), "hub hook disabled so process still runs before periodic pass");

    bench.turns.start(Duration.ofMinutes(5));
    var pass = bench.registeredPass();
    assertTrue(pass != null, "start registered the periodic pass");
    pass.run();
    over(fake);

    assertFalse(bench.stores.threads().thread(bench.tomId, thread.id()).value().turnOpen());
    bench.post(
        bench.tomId,
        thread.id(),
        "msg-l5b-tom",
        "After sweep",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());

    bench.turns.close();
    assertTrue(bench.passStopped(), "closing ThreadTurns stops the periodic pass");
  }

  /** l.(6) Owner disabled mid-turn: process ended and no later message starts anything. */
  @Test
  void ownerDisabledMidTurnEndsProcessAndBlocksLaterStarts() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l6",
            "Owner disabled",
            "Working",
            List.of("claude-code"));
    bench.executor.quiesce();
    var fake = bench.chat.says(INIT);

    Acting.system(() -> bench.chat.fdes.disableUnlisted(List.of("tom", "ada"), "ada"));
    bench.executor.quiesce();
    over(fake);

    assertFalse(bench.stores.threads().thread(bench.tomId, thread.id()).value().turnOpen());
    bench.post(
        bench.tomId,
        thread.id(),
        "msg-l6-tom",
        "After disable",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(1, bench.chat.processes.starts.size());
  }

  /**
   * l.(7) Workspace stops mid-turn: closed with note, next message starts the workspace's
   * conversation again through enterWorkspace.
   */
  @Test
  void workspaceStoppingMidTurnClosesWithNoteAndNextMessageReEnters() {
    var thread =
        bench.createSharedThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l7",
            "Workspace stops",
            "First",
            List.of("claude-code"),
            "try");
    bench.executor.quiesce();
    var first = bench.chat.says(INIT);

    bench.chat.processes.container().dropsInstance("acme-try");
    first.exits(137);
    over(first);
    bench.executor.quiesce();

    assertFalse(bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen());
    assertTrue(
        bench.messages(bench.samId, thread.id()).stream()
            .anyMatch(
                m ->
                    m.kind() == ThreadMessages.MessageKind.NOTE
                        && m.text().contains("process ended before its turn did")));

    var stoppedWs =
        ChatBench.workspace("try", "sam", bench.samId).replace("\"Running\"", "\"Stopped\"");
    bench.chat.incus.onOk("incus list ^acme-try$", "[" + stoppedWs + "]");
    bench.chat.incus.onOk("incus list --format json", "[" + stoppedWs + "]");
    bench.chat.incus.onOk("incus start acme-try");
    bench.chat.processes.container().holdsInstance("acme-try");
    bench.post(
        bench.samId,
        thread.id(),
        "msg-l7-next",
        "Restart workspace",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertTrue(
        bench.chat.incus.invocations().stream()
            .anyMatch(cmd -> cmd.contains("incus start acme-try")),
        "next message re-enters stopped workspace via enterWorkspace");
    assertEquals(2, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("@sam (Sam): Restart workspace")),
        bench.chat.processes.latest().written);
  }

  /**
   * The owner's workspace a thread shared is gone: the conversation is ended, never reused in a
   * workspace the thread no longer holds, and the next message makes the thread its own computer
   * and starts a new conversation there, never in another workspace of the owner's.
   */
  @Test
  void aConversationInAWorkspaceTheOwnerNoLongerHasIsEndedAndStartedAgain() {
    var thread =
        bench.createSharedThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l7b",
            "Workspace gone",
            "First",
            List.of("claude-code"),
            "try");
    bench.executor.quiesce();
    var old = bench.chat.store.openForThread(thread.id()).orElseThrow();
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    var other = ChatBench.workspace("other", "sam", bench.samId);
    bench.chat.incus.onOk("incus list ^acme-other$", "[" + other + "]");
    bench.chat.incus.onOk("incus list --format json", "[" + other + "]");
    bench.chat.processes.container().holdsInstance("acme-other");

    bench.post(
        bench.samId,
        thread.id(),
        "msg-l7b-next",
        "Elsewhere",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertFalse(bench.chat.store.find(old.id()).orElseThrow().ended(), "missed once: waits");
    bench
        .stores
        .computers()
        .moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.GONE);
    bench.post(
        bench.samId,
        thread.id(),
        "msg-l7b-gone",
        "Gone now",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals("try", old.workspace());
    assertTrue(bench.chat.store.find(old.id()).orElseThrow().ended());
    var current = bench.chat.store.openForThread(thread.id()).orElseThrow();
    assertEquals(ThreadBench.computerOf(thread.id()), current.workspace());
    assertEquals(2, bench.chat.processes.starts.size());
  }

  /** A thread whose first turn is over, its conversation open and idle in its own computer. */
  private ThreadStore.Thread idleConversation(String clientId) {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), clientId, "Idle", "First", List.of("claude-code"));
    bench.executor.quiesce();
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    return thread;
  }

  /**
   * A thread bound before V5 to sam's workspace {@code try}, which it shares (rule 9), its first
   * turn over and its conversation open and idle there.
   */
  private ThreadStore.Thread idleSharedConversation(String clientId) {
    var thread =
        bench.createSharedThread(
            bench.samId,
            bench.acmeChannel.id(),
            clientId,
            "Idle",
            "First",
            List.of("claude-code"),
            "try");
    bench.executor.quiesce();
    bench.chat.says(INIT, ENDS).settle();
    bench.executor.quiesce();
    return thread;
  }

  /**
   * Sam's next message to {@code thread}, handed to a turn runner whose shared workspaces are held
   * as {@code holder} says.
   */
  private void postsAfter(ThreadStore.Thread thread, ThreadTurns.WorkspaceHolder holder) {
    try (var turns =
        new ThreadTurns(
            bench.stores,
            bench.turnStore,
            bench.chat.host.forThreads(),
            bench.executor,
            holder,
            bench.computers.machines(),
            duration -> {},
            (pass, interval) -> () -> {})) {
      bench.chat.host.logs().setTap(turns.tap());
      bench
          .stores
          .messages()
          .postMessage(
              bench.samId,
              thread.id(),
              "msg-" + thread.id(),
              "Next",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());
      turns.posted(thread.id(), bench.samId, false);
      bench.executor.quiesce();
    }
  }

  private List<String> notes(ThreadStore.Thread thread) {
    return bench.messages(bench.samId, thread.id()).stream()
        .filter(message -> message.kind() == ThreadMessages.MessageKind.NOTE)
        .map(ThreadMessages.Message::text)
        .toList();
  }

  /**
   * A shared workspace that cannot be looked up leaves the conversation as it is: not ended,
   * nothing said to it, and the turn says why it did not start.
   */
  @Test
  void aSharedWorkspaceThatCannotBeLookedUpLeavesTheOpenConversationAloneAndSaysSo() {
    var thread = idleSharedConversation("th-find-fails");
    var open = bench.chat.store.openForThread(thread.id()).orElseThrow();
    assertEquals("try", open.workspace());
    var written = bench.chat.processes.latest().written.size();

    postsAfter(
        thread,
        (owner, project, workspace, threadId) -> {
          throw new IllegalArgumentException("Could not list workspaces for acme.");
        });

    assertFalse(bench.chat.store.find(open.id()).orElseThrow().ended());
    assertEquals(written, bench.chat.processes.latest().written.size());
    assertEquals(1, bench.chat.processes.starts.size());
    assertEquals(List.of("Could not list workspaces for acme."), notes(thread));
  }

  /** A conversation opened for another project than the computer's is ended, never reused. */
  @Test
  void aConversationOfAnotherProjectIsEndedAndStartedAgain() {
    var thread = idleConversation("th-project");
    var old = bench.chat.store.openForThread(thread.id()).orElseThrow();
    bench.chat.db.execute("UPDATE chat_sessions SET project = ? WHERE id = ?", "beta", old.id());

    postsAfter(thread, (owner, project, workspace, threadId) -> true);

    assertTrue(bench.chat.store.find(old.id()).orElseThrow().ended());
    var current = bench.chat.store.openForThread(thread.id()).orElseThrow();
    assertNotEquals(old.id(), current.id());
    assertEquals("acme", current.project());
    assertEquals(ThreadBench.computerOf(thread.id()), current.workspace());
    assertEquals(2, bench.chat.processes.starts.size());
  }

  /**
   * The workspace a thread shared with its owner is gone (rule 9): its conversation is ended, the
   * shared computer is none, and the thread's own is made, as its owner, and the turn runs there.
   */
  @Test
  void aSharedWorkspaceGoneEndsTheConversationAndTheThreadGetsItsOwn() {
    var thread = idleSharedConversation("th-none");
    var old = bench.chat.store.openForThread(thread.id()).orElseThrow();

    postsAfter(thread, (owner, project, workspace, threadId) -> false);

    assertFalse(
        bench.chat.store.find(old.id()).orElseThrow().ended(),
        "a shared workspace not found once is left for the lifecycle to say gone");
    assertEquals(List.of(), notes(thread));
    assertEquals(List.of(), bench.computers.broughtUp);
    assertTrue(bench.stores.threads().thread(bench.samId, thread.id()).value().computer().shared());

    bench
        .stores
        .computers()
        .moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.GONE);
    bench.post(
        bench.samId,
        thread.id(),
        "msg-own",
        "Own",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertTrue(bench.chat.store.find(old.id()).orElseThrow().ended());
    var current = bench.chat.store.openForThread(thread.id()).orElseThrow();
    assertEquals(ThreadBench.computerOf(thread.id()), current.workspace());
    var computer = bench.stores.threads().thread(bench.samId, thread.id()).value().computer();
    assertFalse(computer.shared());
    assertEquals(ComputerStore.State.RUNNING, computer.state());
    assertEquals(
        List.of(
            new FakeComputers.BroughtUp(
                new ComputerMaker.Place("acme", ThreadBench.computerOf(thread.id())),
                thread.id(),
                false,
                "sam")),
        bench.computers.broughtUp);
  }

  /** l.(8) Process dies mid-turn: closed with note, next message starts a fresh process. */
  @Test
  void processDyingMidTurnClosesWithNoteAndNextMessageResumes() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l8",
            "Process dies",
            "First",
            List.of("claude-code"));
    bench.executor.quiesce();
    var first = bench.chat.says(INIT);
    first.exits(1);
    over(first);
    bench.executor.quiesce();

    assertFalse(bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen());
    assertTrue(
        bench.messages(bench.samId, thread.id()).stream()
            .anyMatch(
                m ->
                    m.kind() == ThreadMessages.MessageKind.NOTE
                        && m.text().contains("exit code 1")));

    bench.post(
        bench.samId,
        thread.id(),
        "msg-l8-next",
        "Try again",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    assertEquals(2, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("@sam (Sam): Try again")),
        bench.chat.processes.latest().written);
  }

  /** l.(9) Same client_id posted twice starts one turn and hands the text once. */
  @Test
  void duplicateClientIdStartsOneTurnAndHandsTextOnce() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-l9", "Dedup", "Opening", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");

    bench.post(
        bench.samId, thread.id(), "dup-id", "Send once", ThreadMessages.ReplyWhen.NOW, List.of());
    bench.post(
        bench.samId, thread.id(), "dup-id", "Send once", ThreadMessages.ReplyWhen.NOW, List.of());
    bench.executor.quiesce();

    assertEquals(1, bench.chat.processes.starts.size());
    assertEquals(
        List.of(LiveStream.userMessage("@sam (Sam): Send once")),
        bench.chat.processes.latest().written);
  }

  @Test
  void onceSailIsStoppingAMessageStartsNothingAndWaitsForTheNextStart() {
    var thread =
        bench.createThread(
            bench.samId, bench.acmeChannel.id(), "th-stop", "Stopping", "Start", List.of());
    bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
    bench.turns.close();

    bench.post(
        bench.samId,
        thread.id(),
        "stop-m1",
        "After the stop",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();

    assertEquals(0, bench.chat.processes.starts.size());
    assertEquals(0, bench.chat.chats());
    assertEquals(List.of(thread.id()), bench.turnStore.unsettled().waitingThreads());
  }

  @Test
  void aPassAskedForOnceSailIsStoppingIsNeverStarted() {
    bench.turns.close();

    bench.turns.start(Duration.ofMinutes(5));

    assertNull(bench.registeredPass());
  }

  /**
   * The owner shuts the others out while a turn is being prepared, its workspace still being found:
   * the turn says only what is handed when it is claimed, so the member's message that waited is
   * left out.
   */
  @Test
  void aTurnSaysOnlyWhatIsStillHandedWhenItIsClaimed() throws Exception {
    var each = new EachOnItsOwnThread();
    var found = ThreadWorkspaces.holder(new BoxInstances(bench.chat.incus));
    var shutOut = new AtomicReference<String>();
    try (var racing =
        new ThreadTurns(
            bench.stores,
            bench.turnStore,
            bench.chat.host.forThreads(),
            each,
            (owner, project, workspace, threadId) -> {
              bench.stores.agents().setDirect(owner, shutOut.get(), ThreadAgents.Direct.OWNER);
              return found.holds(owner, project, workspace, threadId);
            },
            bench.computers.machines(),
            duration -> {},
            (pass, interval) -> () -> {})) {
      bench.chat.host.logs().setTap(racing.tap());
      var thread =
          bench.createThread(
              bench.samId, bench.acmeChannel.id(), "th-race", "Race", "Start", List.of());
      shutOut.set(thread.id());
      bench.share(thread.id(), "try");
      bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
      bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
      bench
          .stores
          .messages()
          .postMessage(
              bench.tomId,
              thread.id(),
              "r-1",
              "Tom directs",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());
      bench
          .stores
          .messages()
          .postMessage(
              bench.samId,
              thread.id(),
              "r-2",
              "Sam directs",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of());

      racing.posted(thread.id(), bench.samId, false);
      each.quiesce();

      assertEquals(
          List.of(LiveStream.userMessage("@sam (Sam): Sam directs")),
          bench.chat.processes.latest().written);
    }
  }

  /** l.(10) Two concurrent posts start one process and hand each message exactly once. */
  @Test
  void concurrentPostsStartOneProcessAndHandEachMessageOnce() throws Exception {
    var each = new EachOnItsOwnThread();
    try (var concurrentTurns =
        new ThreadTurns(
            bench.stores,
            bench.turnStore,
            bench.chat.host.forThreads(),
            each,
            ThreadWorkspaces.holder(new BoxInstances(bench.chat.incus)),
            bench.computers.machines(),
            duration -> {},
            (pass, interval) -> () -> {})) {
      bench.chat.host.logs().setTap(concurrentTurns.tap());
      var thread =
          bench.createThread(
              bench.samId, bench.acmeChannel.id(), "th-l10", "Concurrent", "Start", List.of());
      bench.stores.agents().addAgent(bench.samId, thread.id(), "claude-code");
      bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
      var go = new CountDownLatch(1);
      var posts =
          List.of(
              postsOnceReleased(concurrentTurns, go, thread.id(), bench.samId, "c-1", "Alpha"),
              postsOnceReleased(concurrentTurns, go, thread.id(), bench.tomId, "c-2", "Beta"));

      go.countDown();
      for (var post : posts) {
        post.join();
      }
      each.quiesce();
      var fake = bench.chat.processes.latest();
      while (bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen()) {
        fake.says(INIT, ENDS);
        fake.settle();
        each.quiesce();
      }

      assertEquals(1, bench.chat.processes.starts.size(), "only one process started");
      var allWritten = String.join("\n", fake.written);
      assertEquals(1, countOccurrences(allWritten, "@sam (Sam): Alpha"), allWritten);
      assertEquals(1, countOccurrences(allWritten, "@tom (Tom): Beta"), allWritten);
    }
  }

  private Thread postsOnceReleased(
      ThreadTurns turns,
      CountDownLatch go,
      String threadId,
      String personId,
      String clientId,
      String text) {
    return Thread.ofVirtual()
        .start(
            () -> {
              try {
                go.await();
              } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
              }
              bench
                  .stores
                  .messages()
                  .postMessage(
                      personId,
                      threadId,
                      clientId,
                      text,
                      ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                      List.of());
              turns.posted(threadId, personId, false);
            });
  }

  /** Runs each task on a thread of its own, and says when none is left running. */
  private static final class EachOnItsOwnThread implements Executor {

    private int running;

    @Override
    public synchronized void execute(Runnable task) {
      running++;
      Thread.ofVirtual()
          .start(
              () -> {
                try {
                  task.run();
                } finally {
                  done();
                }
              });
    }

    private synchronized void done() {
      running--;
      notifyAll();
    }

    synchronized void quiesce() throws InterruptedException {
      while (running > 0) {
        wait();
      }
    }
  }

  /**
   * l.(11) Workspace deleted mid-turn (forgetWorkspace): orphan closed by settle(), next message
   * opens a new conversation.
   */
  @Test
  void workspaceDeletedMidTurnClosesOrphanOnSettleAndOpensNewConversation() {
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l11",
            "Workspace deleted",
            "First",
            List.of("claude-code"));
    bench.executor.quiesce();
    var oldSession = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
    var oldFake = bench.chat.says(INIT, TEXT_STARTS, TEXT);

    bench.chat.host.forgetWorkspace("acme", ThreadBench.computerOf(thread.id()));
    bench.turns.settle();
    bench.executor.quiesce();

    assertFalse(bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen());
    bench.chat.host.sweep();
    over(oldFake);

    bench.post(
        bench.samId,
        thread.id(),
        "msg-l11-next",
        "Fresh start",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    bench.executor.quiesce();
    var newSession = bench.chat.store.openForThread(thread.id()).orElseThrow().id();
    assertNotEquals(oldSession, newSession);
    assertEquals(
        List.of(LiveStream.userMessage("@sam (Sam): Fresh start")),
        bench.chat.processes.latest().written);
  }

  /**
   * l.(12) Turn the agent begins itself: shown as open, streams words, closes with nothing handed.
   */
  @Test
  void selfStartedTurnOpensStreamsWordsAndClosesWithNothingHanded() {
    var conn = bench.openStream(bench.samId);
    var thread =
        bench.createThread(
            bench.samId,
            bench.acmeChannel.id(),
            "th-l12",
            "Self started",
            "First",
            List.of("claude-code"));
    bench.executor.quiesce();
    bench.chat.says(INIT, ENDS);
    bench.executor.quiesce();
    bench.drain(conn);

    var handedBefore =
        bench
            .chat
            .db
            .queryOne(
                "SELECT agent_handed FROM threads WHERE id = ?", row -> row.integer(0), thread.id())
            .orElseThrow();

    bench.chat.says(INIT);
    assertEquals(2L, bench.stores.threads().thread(bench.samId, thread.id()).value().turn());

    bench.chat.says(TEXT_STARTS, TEXT, ENDS);
    bench.executor.quiesce();

    assertFalse(bench.stores.threads().thread(bench.samId, thread.id()).value().turnOpen());
    var deliveries = bench.drain(conn);
    assertTrue(deliveries.stream().anyMatch(d -> d.event() == null), "streamed words frames");
    var selfMsgs =
        bench.messages(bench.samId, thread.id()).stream()
            .filter(m -> Long.valueOf(2L).equals(m.turn()))
            .toList();
    assertFalse(selfMsgs.isEmpty(), "self-started turn posted its agent message");
    var handedRange =
        bench
            .chat
            .db
            .queryOne(
                "SELECT handed_from, handed_to FROM thread_turns WHERE thread_id = ? AND turn = 2",
                row -> List.of(row.integer(0), row.integer(1)),
                thread.id())
            .orElseThrow();
    assertEquals(List.of(handedBefore, handedBefore), handedRange, "nothing handed");
    bench.hub.unregister(conn);
  }

  private static int countOccurrences(String haystack, String needle) {
    var count = 0;
    for (var idx = haystack.indexOf(needle); idx >= 0; idx = haystack.indexOf(needle, idx + 1)) {
      count++;
    }
    return count;
  }
}
