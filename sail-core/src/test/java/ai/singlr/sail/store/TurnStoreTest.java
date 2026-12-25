/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class TurnStoreTest {

  private static final Instant AT = Instant.parse("2026-12-08T12:00:00Z");

  private Sqlite db;
  private FdeStore fdes;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private ThreadAgents threadAgents;
  private ChatStore chats;
  private TurnStore turns;
  private List<StreamLog.Event> published;
  private String ada;
  private String bob;
  private String channelId;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    published = new ArrayList<>();
    log = new StreamLog(db, (event, audience) -> published.add(event));
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    threadAgents = new ThreadAgents(db, log);
    chats = new ChatStore(db);
    turns = new TurnStore(db, log);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        agent:
                          type: claude-code
                          install: [claude-code, codex]
                        """)));
    channelId = channels.createChannel(ada, "ch-1", "app").value().id();
    EnvironmentStoreTest.link(db, channelId, "app");
    channels.addMember(ada, channelId, bob);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  private ThreadStore.Thread createAgentThread(
      String clientId, String agent, ThreadStore.Visibility visibility) {
    return threads
        .createThread(ada, channelId, clientId, "Work", "start", visibility, List.of(agent))
        .value();
  }

  private String openThreadChat(String sessionId, String threadId, String harness) {
    chats.open(
        new ChatStore.Chat(
            sessionId, ada, "app", "main", harness, "default", false, null, false, false, 0, AT,
            null, threadId));
    return sessionId;
  }

  /**
   * The agent is handed the messages of who directs it and no one else's: a member's reply is a
   * comment for people. Let in by the owner, a member is handed what they say from then on, never
   * what they had said as a comment; shut out again, nothing of theirs still waiting.
   */
  @Test
  void waitingHoldsTheMessagesOfWhoDirectsTheAgentAndNoComment() {
    var thread = createAgentThread("t1", "claude-code", ThreadStore.Visibility.CHANNEL);
    threadMessages.postMessage(
        bob, thread.id(), "m2", "bob context", ThreadMessages.ReplyWhen.NOW, List.of());

    var waiting = turns.waiting(thread.id()).orElseThrow();
    assertEquals(thread.id(), waiting.threadId());
    assertEquals(channelId, waiting.channelId());
    assertEquals(ada, waiting.ownerId());
    assertEquals("claude-code", waiting.agent());
    assertEquals(0L, waiting.agentHanded());
    assertNull(waiting.computer(), "no computer was made yet, so the thread has none");
    assertEquals(
        List.of(new TurnStore.WaitingMessage(1L, ada, "ada", "Ada", "start")), waiting.messages());

    threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
    assertEquals(
        List.of(new TurnStore.WaitingMessage(1L, ada, "ada", "Ada", "start")),
        turns.waiting(thread.id()).orElseThrow().messages(),
        "what was posted as a comment stays one");
    threadMessages.postMessage(
        bob, thread.id(), "m3", "bob directs", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(
        List.of(
            new TurnStore.WaitingMessage(1L, ada, "ada", "Ada", "start"),
            new TurnStore.WaitingMessage(3L, bob, "bob", "Bob", "bob directs")),
        turns.waiting(thread.id()).orElseThrow().messages());

    threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.OWNER);
    assertEquals(
        List.of(new TurnStore.WaitingMessage(1L, ada, "ada", "Ada", "start")),
        turns.waiting(thread.id()).orElseThrow().messages());
    db.execute("UPDATE threads SET agent_handed = 1 WHERE id = ?", thread.id());
    db.execute("UPDATE thread_agents SET handed = 1 WHERE thread_id = ?", thread.id());
    assertEquals(
        Optional.empty(), turns.waiting(thread.id()), "comments alone are nothing to hand");
  }

  @Test
  void waitingIsEmptyWhenThreadHasNoAgentIsUnknownOrHasAnOpenTurn() {
    assertEquals(Optional.empty(), turns.waiting(Ids.newId().toString()));
    var plain =
        threads
            .createThread(
                ada, channelId, "t-plain", "Plain", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    assertEquals(Optional.empty(), turns.waiting(plain.id()));

    var withAgent = createAgentThread("t-agent", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s1", withAgent.id(), "claude-code");
    assertTrue(turns.claim(withAgent.id(), "claude-code", session, 0L, 1L).isPresent());
    assertEquals(Optional.empty(), turns.waiting(withAgent.id()));
  }

  @Test
  void waitingBatchesWithinTurnTextMaxAndAlwaysTakesAtLeastOneMessage() {
    var thread = createAgentThread("t-batch", "claude-code", ThreadStore.Visibility.CHANNEL);
    var chunk = "x".repeat(16_000);
    for (var i = 2; i <= 15; i++) {
      threadMessages.postMessage(
          ada, thread.id(), "m-" + i, chunk, ThreadMessages.ReplyWhen.AFTER_THIS_STEP, List.of());
    }

    var waiting = turns.waiting(thread.id()).orElseThrow();
    assertEquals(12, waiting.messages().size(), "the newest that fit, the oldest left out");
    assertEquals(4L, waiting.messages().getFirst().seq());
    assertEquals(15L, waiting.messages().getLast().seq());

    var oversized = createAgentThread("t-big", "claude-code", ThreadStore.Visibility.CHANNEL);
    db.execute(
        "UPDATE messages SET text = ? WHERE thread_id = ? AND seq = 1",
        "y".repeat(MessagingLimits.TURN_TEXT_MAX + 50),
        oversized.id());
    var oneBig = turns.waiting(oversized.id()).orElseThrow();
    assertEquals(1, oneBig.messages().size());
    assertEquals(MessagingLimits.TURN_TEXT_MAX + 50, oneBig.messages().getFirst().text().length());
  }

  @Test
  void claimOpensTurnAdvancesHandedEmitsOneThreadChangedWithoutMovingActivityAndReadsOnThread() {
    var thread = createAgentThread("t-claim", "claude-code", ThreadStore.Visibility.CHANNEL);
    var activityBefore = threads.thread(ada, thread.id()).value().activity();
    var session = openThreadChat("s1", thread.id(), "claude-code");
    published.clear();

    var claimed = turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    assertEquals(thread.id(), claimed.threadId());
    assertEquals(1L, claimed.turn());
    assertEquals(thread.id() + ".1", claimed.turnId());
    assertEquals("claude-code", claimed.agent());
    assertEquals(session, claimed.session());
    assertEquals(0L, claimed.handedFrom());
    assertEquals(1L, claimed.handedTo());
    assertEquals(AT, claimed.since());

    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());
    assertNull(published.getFirst().personId());
    var payloadObj = objectOf(published.getFirst());
    assertEquals(
        Map.of(
            "turn_id",
            thread.id() + ".1",
            "agent",
            "claude-code",
            "since",
            DateTimeUtils.format(AT)),
        payloadObj.get("turn"));
    assertEquals(
        Map.of("kind", "none", "state", "none"),
        payloadObj.get("computer"),
        "a claim gives the thread no computer: its own is made apart, as its owner");

    var read = threads.thread(ada, thread.id()).value();
    assertEquals(activityBefore, read.activity(), "claim does not move activity");
    assertEquals(List.of(1L, "claude-code", AT), openTurnOf(read));
    assertNull(read.computer());
    var paged = threads.threads(ada, channelId, null, null).value().threads().getFirst();
    assertEquals(List.of(1L, "claude-code", AT), openTurnOf(paged));
    assertNull(paged.computer());
  }

  /** What waits for a thread's agent names the thread's computer as it stands. */
  @Test
  void waitingNamesTheThreadsComputer() {
    var thread = createAgentThread("t-bound", "claude-code", ThreadStore.Visibility.CHANNEL);
    var computers =
        new ComputerStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system());
    var attempt = computers.begin(ada, thread.id(), List.of("t-bound"), 4, true).value().attempt();
    assertTrue(computers.ran(thread.id(), attempt, "v2"));

    var computer = turns.waiting(thread.id()).orElseThrow().computer();
    assertEquals("app", computer.project());
    assertEquals("t-bound", computer.workspace());
    assertEquals(ComputerStore.State.RUNNING, computer.state());
    assertEquals("v2", computer.templateVersion());
    assertFalse(computer.shared());
  }

  @Test
  void claimRefusesWhenAgentChangedOrRemoved() {
    var thread = createAgentThread("t-chg", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s1", thread.id(), "claude-code");
    published.clear();
    assertEquals(Optional.empty(), turns.claim(thread.id(), "codex", "s1", 0L, 1L));
    assertTrue(published.isEmpty());

    chats.ended("s1", AT);
    var codexSession = openThreadChat("s-codex-chg", thread.id(), "codex");
    assertEquals(Optional.empty(), turns.claim(thread.id(), "codex", codexSession, 0L, 1L));
    assertTrue(published.isEmpty());

    threadAgents.removeAgent(ada, thread.id(), "claude-code");
    published.clear();
    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", "s1", 0L, 1L));
    assertTrue(published.isEmpty());
  }

  @Test
  void claimRefusesAConversationThatIsNotTheThreadsOpenOneWithThatAgent() {
    var thread = createAgentThread("t-conv", "claude-code", ThreadStore.Visibility.CHANNEL);
    var other = createAgentThread("t-conv-other", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-other", other.id(), "claude-code");
    published.clear();

    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", "s-none", 0L, 1L));
    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", "s-other", 0L, 1L));
    var codex = openThreadChat("s-codex", thread.id(), "codex");
    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", codex, 0L, 1L));
    chats.ended(codex, AT);
    var ended = openThreadChat("s-ended", thread.id(), "claude-code");
    chats.ended(ended, AT);
    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", ended, 0L, 1L));
    assertTrue(published.isEmpty());

    var open = openThreadChat("s-open", thread.id(), "claude-code");
    assertTrue(turns.claim(thread.id(), "claude-code", open, 0L, 1L).isPresent());
  }

  /**
   * Comments posted after what the owner said, however many, never push it out of what the agent is
   * handed: only messages that may be handed count toward the most a turn reads.
   */
  @Test
  void aFloodOfCommentsAfterTheOwnersMessageNeverBuriesIt() {
    var thread = createAgentThread("t-buried", "claude-code", ThreadStore.Visibility.CHANNEL);
    for (var i = 0; i < MessagingLimits.TURN_WAITING_MAX; i++) {
      threadMessages.postMessage(
          bob,
          thread.id(),
          "comment-" + i,
          "noise",
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of());
    }

    assertEquals(
        List.of(1L),
        turns.waiting(thread.id()).orElseThrow().messages().stream()
            .map(TurnStore.WaitingMessage::seq)
            .toList());
  }

  @Test
  void aFloodOfCommentsIsNeverHandedAndNeverKeepsALaterDirectorsMessageFromItsTurn() {
    var thread = createAgentThread("t-flood", "claude-code", ThreadStore.Visibility.CHANNEL);
    var chunk = "x".repeat(16_000);
    for (var i = 2; i <= 15; i++) {
      threadMessages.postMessage(
          bob,
          thread.id(),
          "flood-" + i,
          chunk,
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of());
    }
    threadMessages.postMessage(
        ada,
        thread.id(),
        "ask",
        "Fix the build",
        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
        List.of());
    var session = openThreadChat("s-flood", thread.id(), "claude-code");

    var waiting = turns.waiting(thread.id()).orElseThrow();

    assertEquals(
        List.of(
            new TurnStore.WaitingMessage(1L, ada, "ada", "Ada", "start"),
            new TurnStore.WaitingMessage(16L, ada, "ada", "Ada", "Fix the build")),
        waiting.messages());
    assertTrue(turns.claim(thread.id(), "claude-code", session, 0L, 16L).isPresent());
    assertEquals(Optional.empty(), turns.waiting(thread.id()));
  }

  @Test
  void undoingAClaimNeverHandsAnAgentThatLeftAndCameBackWhatWasSaidWhileItWasAway() {
    var thread = createAgentThread("t-rewind", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s-rewind", thread.id(), "claude-code");
    var claimed = turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    threadAgents.removeAgent(ada, thread.id(), "claude-code");
    threadMessages.postMessage(
        ada, thread.id(), "away", "While it was away", ThreadMessages.ReplyWhen.NOW, List.of());
    threadAgents.addAgent(ada, thread.id(), "claude-code");

    assertFalse(turns.unclaim(thread.id(), claimed.turn()));

    assertEquals(
        Optional.of(2L),
        db.queryOne(
            "SELECT agent_handed FROM threads WHERE id = ?", row -> row.integer(0), thread.id()));
    assertFalse(threads.thread(ada, thread.id()).value().turnOpen());
  }

  @Test
  void aConversationThatEndedBeginsNoTurnOfItsOwn() {
    var thread = createAgentThread("t-gone", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s-gone", thread.id(), "claude-code");
    chats.ended(session, AT);
    published.clear();

    assertEquals(Optional.empty(), turns.opened(session, 3L, AT.plusSeconds(1)));

    assertTrue(published.isEmpty());
    assertFalse(threads.thread(ada, thread.id()).value().turnOpen());
  }

  @Test
  void aParagraphMarkSaidOnAnEmptyFragmentSetsOffTheWordsThatFollow() {
    var thread = createAgentThread("t-para", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s-para", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var start = chats.append(session, "message", "{\"text\":\"go\"}", AT);
    turns.opened(session, start, AT);
    chats.append(session, "text", "{\"text\":\"First\",\"new_paragraph\":true}", AT);
    chats.append(session, "text", "{\"text\":\"\",\"new_paragraph\":true}", AT);
    chats.append(session, "text", "{\"text\":\"Second\",\"new_paragraph\":false}", AT);
    var end = chats.append(session, "turn_ended", "{}", AT.plusSeconds(1));

    turns.closed(session, end, new TurnStore.Usage(1L, 1L, null, 1_000L), AT.plusSeconds(1), null);

    assertEquals(
        "First\n\nSecond",
        threadMessages.messages(ada, thread.id(), null, 10).value().messages().getFirst().text());
  }

  @Test
  void claimRefusesWhenAgentHandedMovedOrRangeEmpty() {
    var thread = createAgentThread("t-mv", "claude-code", ThreadStore.Visibility.CHANNEL);
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    openThreadChat("s1", thread.id(), "claude-code");
    published.clear();

    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", "s1", 1L, 2L));
    var beforeEmptyClaim = db.statements();
    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", "s1", 0L, 0L));
    assertEquals(beforeEmptyClaim, db.statements(), "empty range returns before opening tx");
    assertTrue(published.isEmpty());
  }

  @Test
  void claimRefusesWhenTurnAlreadyOpenAndUniqueIndexEnforcesSingleOpenTurnInDatabase() {
    var thread = createAgentThread("t-open", "claude-code", ThreadStore.Visibility.CHANNEL);
    threadMessages.postMessage(
        ada, thread.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    var session = openThreadChat("s1", thread.id(), "claude-code");
    assertTrue(turns.claim(thread.id(), "claude-code", session, 0L, 1L).isPresent());
    published.clear();

    assertEquals(Optional.empty(), turns.claim(thread.id(), "claude-code", session, 1L, 2L));
    assertTrue(published.isEmpty());

    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO thread_turns"
                    + " (thread_id, turn, agent, session, handed_from, handed_to, since)"
                    + " VALUES (?, 2, 'claude-code', 's1', 1, 2, ?)",
                thread.id(),
                AT));
  }

  @Test
  void claimRefusesParticipantWhenOwnerOnlyDirectionOrCodex() {
    var claude = createAgentThread("t-owner-only", "claude-code", ThreadStore.Visibility.CHANNEL);
    db.execute("UPDATE threads SET agent_handed = 1 WHERE id = ?", claude.id());
    db.execute("UPDATE thread_agents SET handed = 1 WHERE thread_id = ?", claude.id());
    threadMessages.postMessage(
        bob, claude.id(), "m2", "bob asks", ThreadMessages.ReplyWhen.NOW, List.of());
    openThreadChat("s1", claude.id(), "claude-code");
    published.clear();

    assertEquals(Optional.empty(), turns.claim(claude.id(), "claude-code", "s1", 1L, 2L));
    assertTrue(published.isEmpty());

    var codex = createAgentThread("t-codex", "codex", ThreadStore.Visibility.CHANNEL);
    db.execute("UPDATE threads SET agent_handed = 1 WHERE id = ?", codex.id());
    db.execute("UPDATE thread_agents SET handed = 1 WHERE thread_id = ?", codex.id());
    threadMessages.postMessage(
        bob, codex.id(), "m2", "bob asks codex", ThreadMessages.ReplyWhen.NOW, List.of());
    openThreadChat("s2", codex.id(), "codex");
    published.clear();

    assertEquals(Optional.empty(), turns.claim(codex.id(), "codex", "s2", 1L, 2L));
    assertTrue(published.isEmpty());
  }

  @Test
  void claimRefusesWhenOwnerLeftChannelDisabledOrRemovedFromRoster() {
    var leftOwner = createAgentThread("t-left", "claude-code", ThreadStore.Visibility.CHANNEL);
    threadMessages.postMessage(
        bob, leftOwner.id(), "m2", "go", ThreadMessages.ReplyWhen.NOW, List.of());
    openThreadChat("s1", leftOwner.id(), "claude-code");
    channels.removeMember(ada, channelId, ada);
    published.clear();
    assertEquals(Optional.empty(), turns.claim(leftOwner.id(), "claude-code", "s1", 0L, 2L));
    assertTrue(published.isEmpty());

    channels.addMember(bob, channelId, ada);
    var disabledOwner = createAgentThread("t-dis", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s2", disabledOwner.id(), "claude-code");
    Acting.system(() -> fdes.disableUnlisted(List.of("bob"), "bob"));
    published.clear();
    assertEquals(Optional.empty(), turns.claim(disabledOwner.id(), "claude-code", "s2", 0L, 1L));
    assertTrue(published.isEmpty());

    Acting.system(() -> fdes.remove(ada));
    published.clear();
    assertEquals(Optional.empty(), turns.claim(disabledOwner.id(), "claude-code", "s2", 0L, 1L));
    assertTrue(published.isEmpty());
  }

  @Test
  void claimRefusesAndUnownedFindsRestrictedThreadWhoseOwnerLeftAndRejoinedChannel() {
    var secret =
        createAgentThread("t-sec-rejoin", "claude-code", ThreadStore.Visibility.RESTRICTED);
    threads.addParticipant(ada, secret.id(), bob);
    openThreadChat("s-sec", secret.id(), "claude-code");
    channels.removeMember(ada, channelId, ada);
    channels.addMember(bob, channelId, ada);
    threadMessages.postMessage(
        bob, secret.id(), "m2", "bob asks", ThreadMessages.ReplyWhen.NOW, List.of());
    published.clear();

    assertEquals(Optional.empty(), turns.claim(secret.id(), "claude-code", "s-sec", 0L, 2L));
    assertTrue(published.isEmpty());
    assertEquals(
        List.of(new UnsettledTurns.Unowned("s-sec", secret.id())), turns.unsettled().unowned());
  }

  /**
   * A claim says what the turn is handed as the rule stands when it is made, not as it stood when
   * the turn was prepared: a comment in its range is left out, and so is the message of a member
   * the owner has shut out since.
   */
  @Test
  void aClaimHandsOnlyWhatIsStillHandedWhenItIsMade() {
    var thread = createAgentThread("t-mix", "claude-code", ThreadStore.Visibility.CHANNEL);
    db.execute("UPDATE threads SET agent_handed = 1 WHERE id = ?", thread.id());
    db.execute("UPDATE thread_agents SET handed = 1 WHERE thread_id = ?", thread.id());
    threadMessages.postMessage(
        bob, thread.id(), "m2", "a comment", ThreadMessages.ReplyWhen.NOW, List.of());
    threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
    threadMessages.postMessage(
        bob, thread.id(), "m3", "bob directs", ThreadMessages.ReplyWhen.NOW, List.of());
    threadMessages.postMessage(
        ada, thread.id(), "m4", "go", ThreadMessages.ReplyWhen.NOW, List.of());
    openThreadChat("s1", thread.id(), "claude-code");
    assertEquals(
        List.of(3L, 4L),
        turns.waiting(thread.id()).orElseThrow().messages().stream()
            .map(TurnStore.WaitingMessage::seq)
            .toList());

    threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.OWNER);
    var claimed = turns.claim(thread.id(), "claude-code", "s1", 1L, 4L).orElseThrow();

    assertEquals(1L, claimed.handedFrom());
    assertEquals(4L, claimed.handedTo());
    assertEquals(
        List.of(new TurnStore.WaitingMessage(4L, ada, "ada", "Ada", "go")), claimed.handed());
  }

  /**
   * The query that bounds what a turn reads and the rule that decides what is handed are one rule:
   * whoever owns the thread, whatever the owner set and when, and whichever agent takes part, the
   * query drops no message the rule hands.
   */
  @Test
  void theQueryThatBoundsATurnDropsNothingTheRuleHands() {
    var access = new MessagingAccess(db);
    for (var agent : List.of("claude-code", "codex")) {
      var thread = createAgentThread("t-one-" + agent, agent, ThreadStore.Visibility.CHANNEL);
      for (var setting :
          List.of(
              ThreadAgents.Direct.PARTICIPANTS,
              ThreadAgents.Direct.OWNER,
              ThreadAgents.Direct.PARTICIPANTS)) {
        for (var author : List.of(bob, ada)) {
          threadMessages.postMessage(
              author,
              thread.id(),
              "m-" + setting + author + ChannelStoreTest.eventCount(db),
              "said",
              ThreadMessages.ReplyWhen.NOW,
              List.of());
        }
        threadAgents.setDirect(ada, thread.id(), setting);
        var all = threadMessages.messages(ada, thread.id(), null, null).value().messages();
        var ruled =
            db.read(
                () ->
                    all.stream()
                        .filter(
                            msg ->
                                access
                                    .threadDirect(msg.authorId(), thread.id())
                                    .orElseThrow()
                                    .handsFor(agent, msg.seq()))
                        .map(ThreadMessages.Message::seq)
                        .sorted()
                        .toList());

        assertEquals(
            ruled,
            turns.waiting(thread.id()).orElseThrow().messages().stream()
                .map(TurnStore.WaitingMessage::seq)
                .toList(),
            agent + " " + setting);
      }
    }
  }

  @Test
  void unclaimRevertsUnopenedTurnAndDoesNothingOnceOpenedClosedOrMissing() {
    var thread = createAgentThread("t-unclaim", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s1", thread.id(), "claude-code");
    var claimed = turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    published.clear();

    turns.unclaim(thread.id(), claimed.turn());

    assertFalse(threads.thread(ada, thread.id()).value().turnOpen());
    assertEquals(
        0L,
        db.queryOne(
                "SELECT agent_handed FROM threads WHERE id = ?", row -> row.integer(0), thread.id())
            .orElseThrow());
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());

    published.clear();
    turns.unclaim(thread.id(), 99L);
    assertTrue(published.isEmpty());

    var second = turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    turns.opened(session, 1L, AT);
    published.clear();
    turns.unclaim(thread.id(), second.turn());
    assertEquals(
        List.of(1L, "claude-code", AT), openTurnOf(threads.thread(ada, thread.id()).value()));
    assertTrue(published.isEmpty());
  }

  @Test
  void anEndedConversationThatStillSpeaksNeverOpensTheTurnOfTheOneAfterIt() {
    var thread = createAgentThread("t-two", "claude-code", ThreadStore.Visibility.CHANNEL);
    var ended = openThreadChat("s-ended", thread.id(), "claude-code");
    chats.ended(ended, AT);
    var current = openThreadChat("s-current", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", current, 0L, 1L).orElseThrow();
    published.clear();

    assertEquals(Optional.empty(), turns.opened(ended, 7L, AT.plusSeconds(1)));

    assertTrue(published.isEmpty());
    assertEquals(
        Optional.of(true),
        db.queryOne(
            "SELECT first_item IS NULL FROM thread_turns WHERE thread_id = ? AND turn = 1",
            row -> row.integer(0) != 0,
            thread.id()));
    assertEquals(
        new TurnStore.Open(thread.id(), 1L, "claude-code"),
        turns.opened(current, 3L, AT.plusSeconds(2)).orElseThrow());
    assertEquals(3L, firstItemOf(thread.id(), 1L));
  }

  @Test
  void aTurnAConversationBeginsItselfIsItsOwnHarnesssWhileParticipatingAndRefusedOnceRemoved() {
    var thread = createAgentThread("t-swap", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s-swap", thread.id(), "claude-code");
    threadAgents.addAgent(ada, thread.id(), "codex");
    assertEquals("codex", threads.thread(ada, thread.id()).value().agent());

    assertEquals(
        new TurnStore.Open(thread.id(), 1L, "claude-code"),
        turns.opened(session, 2L, AT.plusSeconds(1)).orElseThrow());
    var end = chats.append(session, "turn_ended", "{}", AT.plusSeconds(2));
    turns.closed(session, end, null, AT.plusSeconds(2), null);

    threadAgents.removeAgent(ada, thread.id(), "claude-code");
    assertEquals(
        Optional.empty(),
        turns.opened(session, 4L, AT.plusSeconds(3)),
        "a removed agent's stale session must not insert a self-started turn");
  }

  @Test
  void hugePriorAgentReplyNeverDropsHumanDirectingPromptFromSecondAgentBatch() {
    var thread =
        threads
            .createThread(
                ada,
                channelId,
                "t-huge-ctx",
                "Huge context",
                "Human prompt that must survive",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code", "codex"))
            .value();
    var claudeSession = openThreadChat("s-huge-claude", thread.id(), "claude-code");
    var claim = turns.claim(thread.id(), "claude-code", claudeSession, 0L, 1L);
    assertTrue(claim.isPresent());
    var item = chats.append(claudeSession, "message", "{\"text\":\"go\"}", AT.plusSeconds(1));
    turns.opened(claudeSession, item, AT.plusSeconds(1));
    var hugeReply = "x".repeat(MessagingLimits.TURN_TEXT_MAX);
    chats.append(
        claudeSession,
        "text",
        "{\"text\":\"" + hugeReply + "\",\"new_paragraph\":false}",
        AT.plusSeconds(2));
    var end = chats.append(claudeSession, "turn_ended", "{}", AT.plusSeconds(3));
    turns.closed(claudeSession, end, null, AT.plusSeconds(3), null);

    var waiting = turns.waiting(thread.id()).orElseThrow();
    assertEquals("codex", waiting.agent());
    assertEquals(
        List.of(1L),
        waiting.messages().stream().map(TurnStore.WaitingMessage::seq).toList(),
        "directing human prompt must be preserved even when prior agent reply exceeds TURN_TEXT_MAX");
    assertEquals("Human prompt that must survive", waiting.messages().getFirst().text());
  }

  @Test
  void openedHandlesClaimedAlreadyOpenedSelfStartedNonPositiveItemAndNonThreadSession() {
    chats.open(
        new ChatStore.Chat(
            "personal",
            ada,
            "app",
            "main",
            "claude-code",
            "default",
            false,
            null,
            false,
            false,
            0,
            AT,
            null,
            null));
    assertEquals(Optional.empty(), turns.opened("personal", 1L, AT));
    assertEquals(Optional.empty(), turns.opened("unknown", 1L, AT));

    var thread = createAgentThread("t-opened", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s1", thread.id(), "claude-code");
    assertEquals(Optional.empty(), turns.opened(session, 0L, AT));
    assertEquals(Optional.empty(), turns.opened(session, -5L, AT));

    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    published.clear();
    var first = turns.opened(session, 4L, AT.plusSeconds(1)).orElseThrow();
    assertEquals(new TurnStore.Open(thread.id(), 1L, "claude-code"), first);
    assertTrue(published.isEmpty(), "setting first_item on a claimed turn emits no extra event");
    assertEquals(4L, firstItemOf(thread.id(), 1L));

    var repeated = turns.opened(session, 9L, AT.plusSeconds(2)).orElseThrow();
    assertEquals(first, repeated);
    assertEquals(4L, firstItemOf(thread.id(), 1L), "already-opened turn keeps its first_item");
    assertTrue(published.isEmpty());

    turns.closed(session, 10L, new TurnStore.Usage(10L, 5L, 0.01, 2_000L), AT.plusSeconds(3), null);
    published.clear();

    var selfStarted = turns.opened(session, 11L, AT.plusSeconds(5)).orElseThrow();
    assertEquals(new TurnStore.Open(thread.id(), 2L, "claude-code"), selfStarted);
    assertEquals(11L, firstItemOf(thread.id(), 2L));
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());
    var bounds =
        db.queryOne(
                "SELECT handed_from, handed_to FROM thread_turns WHERE thread_id = ? AND turn = 2",
                row -> List.of(row.integer(0), row.integer(1)),
                thread.id())
            .orElseThrow();
    assertEquals(List.of(1L, 1L), bounds);
  }

  @Test
  void closedFoldsTextParagraphsExcludesSubagentCountsStepsWritesNotesInOrderAndPreservesReads() {
    var thread = createAgentThread("t-close", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s1", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();

    chats.append(session, "text", "{\"text\":\"outside before\",\"new_paragraph\":true}", AT);
    var start = chats.append(session, "message", "{\"text\":\"Ada: start\"}", AT);
    turns.opened(session, start, AT);
    chats.append(session, "text", "{\"text\":\"First\",\"new_paragraph\":true}", AT);
    chats.append(session, "text", "{\"text\":\" sentence.\",\"new_paragraph\":false}", AT);
    chats.append(session, "text", "{\"under\":\"sub-1\",\"text\":\"subagent words\"}", AT);
    chats.append(session, "tool", "{\"id\":\"t1\"}", AT);
    chats.append(session, "tool", "{\"under\":\"sub-1\",\"id\":\"t2\"}", AT);
    chats.append(session, "text", "{\"text\":\"Second para.\",\"new_paragraph\":true}", AT);
    chats.append(session, "told", "{\"words\":\"First notice.\"}", AT);
    chats.append(session, "told", "{\"words\":\"   \"}", AT);
    chats.append(session, "failed", "{\"words\":\"Model errored.\"}", AT);
    chats.append(session, "signed_out", "{}", AT);
    var endItem = chats.append(session, "turn_ended", "{}", AT.plusSeconds(9));

    var committed = new ArrayList<TurnStore.Closed>();
    published.clear();
    var endAt = AT.plusSeconds(9);
    var closed =
        turns
            .closed(
                session,
                endItem,
                new TurnStore.Usage(120L, 45L, 0.025, 8_900L),
                endAt,
                committed::add)
            .orElseThrow();

    assertEquals(new TurnStore.Closed(thread.id(), 1L, true, true), closed);
    assertEquals(List.of(closed), committed);

    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.AGENT_AUTH_CHANGED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());

    var msgs = threadMessages.messages(ada, thread.id(), null, 10).value().messages().reversed();
    assertEquals(6, msgs.size());
    var textMsg = msgs.get(1);
    assertEquals(ThreadMessages.MessageKind.TEXT, textMsg.kind());
    assertEquals("claude-code", textMsg.authorId());
    assertEquals(1L, textMsg.turn());
    assertEquals("First sentence.\n\nSecond para.", textMsg.text());

    var stepsMsg = msgs.get(2);
    assertEquals(ThreadMessages.MessageKind.STEPS, stepsMsg.kind());
    assertNull(stepsMsg.text());
    assertEquals(1L, stepsMsg.turn());
    assertEquals(2L, stepsMsg.steps());
    assertEquals(8L, stepsMsg.seconds());

    assertEquals(ThreadMessages.MessageKind.NOTE, msgs.get(3).kind());
    assertEquals("First notice.", msgs.get(3).text());
    assertEquals(1L, msgs.get(3).turn());

    assertEquals("Model errored.", msgs.get(4).text());
    assertEquals(
        "Claude Code is not signed in. Sign in, then send your next message.", msgs.get(5).text());
    var signedOutDetail = ai.singlr.sail.config.YamlUtil.parseMap(msgs.get(5).detail());
    assertEquals("agent_signed_out", signedOutDetail.get("reason"));
    assertEquals("claude-code", signedOutDetail.get("agent"));
    assertEquals(ada, signedOutDetail.get("for_person"));
    assertTrue(committed.getFirst().signedOut());
    assertEquals(
        "custom-term is not signed in in Ada's workspace. Ada signs in there in a terminal,"
            + " and the next message here starts it.",
        TurnItems.signedOutSentence("custom-term", "Ada"));

    var turnId = thread.id() + ".1";
    var clientIds = new HashSet<String>();
    for (var i = 1; i < msgs.size(); i++) {
      var msg = msgs.get(i);
      assertNotNull(msg.clientId(), "every turn message carries a server-minted client_id");
      assertNotEquals(turnId, msg.clientId(), "client_id must never equal turn_id");
      assertTrue(clientIds.add(msg.clientId()), "each turn message has a distinct client_id");
      var wire = objectOf(published.get(i - 1));
      assertEquals(msg.clientId(), wire.get("client_id"));
      assertEquals(turnId, wire.get("turn_id"));
    }

    var after = threads.thread(ada, thread.id()).value();
    assertFalse(after.turnOpen());
    assertEquals(
        Optional.empty(),
        turns.waiting(thread.id()),
        "agent turn messages above agent_handed are never returned as waiting");
    assertEquals(6L, after.last().seq());
    assertEquals("claude-code", after.last().authorId());
    assertEquals(published.get(4).seq(), after.activity());
    assertEquals(1L, after.lastReadSeq(), "agent messages never advance any person's read mark");
    assertEquals(
        0L,
        db.queryOne(
                "SELECT COUNT(*) FROM thread_reads WHERE person_id = 'claude-code'",
                row -> row.integer(0))
            .orElseThrow());

    var usageCols =
        db.queryOne(
                "SELECT first_item, last_item, ended_at, steps, tokens_in, tokens_out,"
                    + " cost_usd, duration_ms FROM thread_turns WHERE thread_id = ? AND turn = 1",
                row ->
                    List.<Object>of(
                        row.integer(0),
                        row.integer(1),
                        row.instant(2),
                        row.integer(3),
                        row.integer(4),
                        row.integer(5),
                        row.real(6),
                        row.integer(7)),
                thread.id())
            .orElseThrow();
    assertEquals(List.of(start, endItem, endAt, 2L, 120L, 45L, 0.025, 8_900L), usageCols);

    published.clear();
    assertEquals(
        Optional.empty(),
        turns.closed(session, endItem, new TurnStore.Usage(1L, 1L, 0.0, 1L), endAt, null),
        "a second closed for the same session does nothing");
    assertTrue(published.isEmpty());
    assertEquals(Optional.empty(), turns.closed("not-a-thread-chat", 1L, null, endAt, null));
  }

  @Test
  void aTurnOfExactlyAsManyTextRowsAsAreReadIsWhole() {
    var text = textOfATurnOf("t-rows-all", MessagingLimits.TURN_ITEMS_MAX);

    assertEquals(MessagingLimits.TURN_ITEMS_MAX, text.text().length());
    assertNull(text.detail());
  }

  @Test
  void aTurnOfMoreTextRowsThanAreReadIsSaidToBeCut() {
    var text = textOfATurnOf("t-rows", MessagingLimits.TURN_ITEMS_MAX + 1);

    assertEquals(MessagingLimits.TURN_ITEMS_MAX, text.text().length());
    assertEquals(TurnItems.CLIPPED_DETAIL, text.detail());
  }

  /** The text a turn leaves whose agent said {@code rows} one-letter fragments, a row each. */
  private ThreadMessages.Message textOfATurnOf(String clientId, int rows) {
    var thread = createAgentThread(clientId, "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s-" + clientId, thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var start = chats.append(session, "message", "{\"text\":\"go\"}", AT);
    turns.opened(session, start, AT);
    db.transaction(
        () -> {
          for (var row = 0; row < rows; row++) {
            chats.append(session, "text", "{\"text\":\"x\"}", AT);
          }
        });
    var end = chats.append(session, "turn_ended", "{}", AT.plusSeconds(1));
    turns.closed(session, end, new TurnStore.Usage(1L, 1L, null, 1_000L), AT.plusSeconds(1), null);
    return threadMessages.messages(ada, thread.id(), null, 10).value().messages().getFirst();
  }

  @Test
  void
      closedSkipsBlankTextAndZeroStepsComputesCutSecondsFromSinceAndTruncatesSafelyAtAgentTextMax() {
    var thread = createAgentThread("t-cut", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s1", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var start = chats.append(session, "message", "{\"text\":\"go\"}", AT);
    turns.opened(session, start, AT);
    chats.append(session, "text", "{\"text\":\"   \\n\\t  \"}", AT);
    chats.append(session, "tool", "{\"id\":\"t1\"}", AT);
    var endCut = chats.append(session, "interrupted", "{}", AT.plusSeconds(14));

    turns.closed(session, endCut, null, AT.plusSeconds(14), null).orElseThrow();

    var msgs = threadMessages.messages(ada, thread.id(), null, 10).value().messages().reversed();
    assertEquals(2, msgs.size(), "blank text creates no text message; only steps message added");
    assertEquals(ThreadMessages.MessageKind.STEPS, msgs.get(1).kind());
    assertEquals(1L, msgs.get(1).steps());
    assertEquals(14L, msgs.get(1).seconds(), "cut turn uses whole seconds from since to at");
    assertEquals(
        "start",
        threads.thread(ada, thread.id()).value().last().text(),
        "steps message keeps previous non-null preview text");

    var t2 = createAgentThread("t-surr", "claude-code", ThreadStore.Visibility.CHANNEL);
    var s2 = openThreadChat("s2", t2.id(), "claude-code");
    turns.claim(t2.id(), "claude-code", s2, 0L, 1L).orElseThrow();
    var start2 = chats.append(s2, "message", "{\"text\":\"go\"}", AT);
    turns.opened(s2, start2, AT);
    var half = "a".repeat(99_999);
    chats.append(s2, "text", "{\"text\":\"" + half + "\"}", AT);
    chats.append(s2, "text", "{\"text\":\"" + "b".repeat(100_000) + "\"}", AT);
    chats.append(s2, "text", "{\"text\":\"\\uD83D\\uDE00tail\"}", AT);
    var end2 = chats.append(s2, "turn_ended", "{}", AT.plusSeconds(2));

    turns.closed(s2, end2, new TurnStore.Usage(1L, 1L, null, 2_000L), AT.plusSeconds(2), null);

    var msgs2 = threadMessages.messages(ada, t2.id(), null, 10).value().messages().reversed();
    assertEquals(2, msgs2.size(), "zero tools writes no steps message");
    assertEquals(
        199_999, msgs2.get(1).text().length(), "never splits the surrogate pair at 200000");
    assertEquals(half + "b".repeat(100_000), msgs2.get(1).text());
  }

  @Test
  void closedTreatsNullFirstItemAsItemAndAfterCommitDoesNotRunOnRollback() {
    var thread = createAgentThread("t-unopen-cut", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s1", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var cutItem = chats.append(session, "told", "{\"words\":\"Restarted.\"}", AT.plusSeconds(3));

    var callbacks = new ArrayList<TurnStore.Closed>();
    assertThrows(
        IllegalStateException.class,
        () ->
            db.transaction(
                () -> {
                  turns.closed(session, cutItem, null, AT.plusSeconds(3), callbacks::add);
                  throw new IllegalStateException("boom");
                }));
    assertTrue(callbacks.isEmpty(), "rolled-back transaction never runs afterCommit");

    turns.closed(session, cutItem, null, AT.plusSeconds(3), callbacks::add).orElseThrow();
    assertEquals(1, callbacks.size());
    assertEquals(cutItem, firstItemOf(thread.id(), 1L));
    var msgs = threadMessages.messages(ada, thread.id(), null, 10).value().messages().reversed();
    assertEquals("Restarted.", msgs.get(1).text());
  }

  @Test
  void stepsOfEnforcesVisibilityAndReturnsRangeOnlyForStepsMessages() {
    var secret = createAgentThread("t-secret", "claude-code", ThreadStore.Visibility.RESTRICTED);
    var session = openThreadChat("s-sec", secret.id(), "claude-code");
    turns.claim(secret.id(), "claude-code", session, 0L, 1L);
    var first = chats.append(session, "message", "{\"text\":\"start\"}", AT);
    turns.opened(session, first, AT);
    chats.append(session, "text", "{\"text\":\"done\"}", AT);
    chats.append(session, "tool", "{\"id\":\"t1\"}", AT);
    var last = chats.append(session, "turn_ended", "{}", AT.plusSeconds(2));
    turns.closed(session, last, new TurnStore.Usage(5L, 5L, null, 2_000L), AT.plusSeconds(2), null);

    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> turns.stepsOf(bob, secret.id(), 3L))
            .getMessage());
    assertEquals(Optional.empty(), turns.stepsOf(ada, secret.id(), 1L));
    assertEquals(Optional.empty(), turns.stepsOf(ada, secret.id(), 2L));
    assertEquals(Optional.empty(), turns.stepsOf(ada, secret.id(), 99L));
    var expectedSeq = log.position();
    assertEquals(
        Optional.of(new TurnStore.StepsOf(session, first, last, expectedSeq)),
        turns.stepsOf(ada, secret.id(), 3L));
  }

  @Test
  void closedMarksTextClippedOnlyWhenCutBeyondAgentTextMaxOnStoredMessageStreamAndPage() {
    var exact = createAgentThread("t-exact", "claude-code", ThreadStore.Visibility.CHANNEL);
    var sExact = openThreadChat("s-exact", exact.id(), "claude-code");
    turns.claim(exact.id(), "claude-code", sExact, 0L, 1L).orElseThrow();
    var startExact = chats.append(sExact, "message", "{\"text\":\"go\"}", AT);
    turns.opened(sExact, startExact, AT);
    var exactText = "a".repeat(MessagingLimits.AGENT_TEXT_MAX);
    chats.append(sExact, "text", "{\"text\":\"" + exactText + "\"}", AT);
    var endExact = chats.append(sExact, "turn_ended", "{}", AT.plusSeconds(1));
    published.clear();

    turns.closed(
        sExact, endExact, new TurnStore.Usage(1L, 1L, null, 1_000L), AT.plusSeconds(1), null);

    var exactMsg = threadMessages.messages(ada, exact.id(), null, 10).value().messages().getFirst();
    assertEquals(exactText, exactMsg.text());
    assertNull(exactMsg.detail());
    var exactStreamObj = objectOf(published.getFirst());
    assertFalse(exactStreamObj.containsKey("clipped"));
    assertFalse(MessagingObjects.messageObject(exactMsg).containsKey("clipped"));

    var over = createAgentThread("t-over", "claude-code", ThreadStore.Visibility.CHANNEL);
    var sOver = openThreadChat("s-over", over.id(), "claude-code");
    turns.claim(over.id(), "claude-code", sOver, 0L, 1L).orElseThrow();
    var startOver = chats.append(sOver, "message", "{\"text\":\"go\"}", AT);
    turns.opened(sOver, startOver, AT);
    chats.append(sOver, "text", "{\"text\":\"" + exactText + "z\"}", AT);
    var endOver = chats.append(sOver, "turn_ended", "{}", AT.plusSeconds(2));
    published.clear();

    turns.closed(
        sOver, endOver, new TurnStore.Usage(1L, 1L, null, 2_000L), AT.plusSeconds(2), null);

    var overMsg = threadMessages.messages(ada, over.id(), null, 10).value().messages().getFirst();
    assertEquals(exactText, overMsg.text());
    assertEquals(TurnItems.CLIPPED_DETAIL, overMsg.detail());
    var overStreamObj = objectOf(published.getFirst());
    assertEquals(Boolean.TRUE, overStreamObj.get("clipped"));
    assertEquals(Boolean.TRUE, MessagingObjects.messageObject(overMsg).get("clipped"));
  }

  @Test
  void closedAndAbandonWithdrawEveryOpenAskOfTheTurn() {
    var closedThread = createAgentThread("t-wclose", "claude-code", ThreadStore.Visibility.CHANNEL);
    var sClose = openThreadChat("s-wclose", closedThread.id(), "claude-code");
    turns.claim(closedThread.id(), "claude-code", sClose, 0L, 1L).orElseThrow();
    var start = chats.append(sClose, "message", "{\"text\":\"go\"}", AT);
    turns.opened(sClose, start, AT);
    var ask =
        turns
            .asks()
            .asked(
                sClose,
                "req-1",
                "Run echo?",
                List.of("allow", "deny"),
                Map.of("type", "permission", "id", "req-1"),
                AT)
            .orElseThrow();
    var end = chats.append(sClose, "turn_ended", "{}", AT.plusSeconds(3));
    published.clear();

    turns.closed(sClose, end, new TurnStore.Usage(1L, 1L, null, 3_000L), AT.plusSeconds(3), null);

    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.CHANNEL_CHANGED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());
    assertEquals(
        AskStore.withdrawnSentence("claude-code"),
        turns.asks().ask(ada, closedThread.id(), ask.seq()).withdrawn());

    var abThread = createAgentThread("t-wabandon", "claude-code", ThreadStore.Visibility.CHANNEL);
    var sAb = openThreadChat("s-wabandon", abThread.id(), "claude-code");
    turns.claim(abThread.id(), "claude-code", sAb, 0L, 1L).orElseThrow();
    turns.opened(sAb, 1L, AT);
    var abAsk =
        turns
            .asks()
            .asked(
                sAb,
                "req-2",
                "Run echo?",
                List.of("allow", "deny"),
                Map.of("type", "permission", "id", "req-2"),
                AT)
            .orElseThrow();
    chats.eraseWorkspace("app", "main");
    published.clear();

    turns.abandon(abThread.id(), 1L, AT.plusSeconds(5));

    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.CHANNEL_CHANGED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());
    assertEquals(
        AskStore.withdrawnSentence("claude-code"),
        turns.asks().ask(ada, abThread.id(), abAsk.seq()).withdrawn());
  }

  @Test
  void claimProactiveOpensTurnWithoutHumanMessageOrChatItemsAndEnforcesMutualExclusion() {
    var thread = createAgentThread("t-proactive", "claude-code", ThreadStore.Visibility.CHANNEL);
    var session = openThreadChat("s-proactive", thread.id(), "claude-code");

    // Claim and settle the initial human message so nothing is waiting
    var initial = turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    assertFalse(initial.proactive());
    assertNull(initial.wakeId());
    turns.opened(session, 1L, AT);
    turns.closed(session, 2L, new TurnStore.Usage(10L, 5L, 0.01, 100L), AT.plusSeconds(1), null);
    assertEquals(Optional.empty(), turns.waiting(thread.id()));

    var messagesBefore =
        db.queryOne(
                "SELECT COUNT(*) FROM messages WHERE thread_id = ?",
                row -> row.integer(0),
                thread.id())
            .orElseThrow();
    var chatItemsBefore =
        db.queryOne(
                "SELECT COUNT(*) FROM chat_items WHERE session = ?", row -> row.integer(0), session)
            .orElseThrow();
    published.clear();

    // Proactive wake claims a real active turn with handedFrom == handedTo == 1 and wake_id
    var claimed =
        turns
            .claimProactive(thread.id(), "claude-code", session, "wake-cron-001", null)
            .orElseThrow();
    assertTrue(claimed.proactive());
    assertEquals("wake-cron-001", claimed.wakeId());
    assertEquals(2L, claimed.turn());
    assertEquals(1L, claimed.handedFrom());
    assertEquals(1L, claimed.handedTo());
    assertEquals(List.of(), claimed.handed());

    // Zero synthetic human messages and zero chat_items rows written
    assertEquals(
        messagesBefore,
        db.queryOne(
                "SELECT COUNT(*) FROM messages WHERE thread_id = ?",
                row -> row.integer(0),
                thread.id())
            .orElseThrow());
    assertEquals(
        chatItemsBefore,
        db.queryOne(
                "SELECT COUNT(*) FROM chat_items WHERE session = ?", row -> row.integer(0), session)
            .orElseThrow());
    assertEquals(
        "wake-cron-001",
        db.queryOne(
                "SELECT wake_id FROM thread_turns WHERE thread_id = ? AND turn = ?",
                row -> row.text(0),
                thread.id(),
                2L)
            .orElseThrow());
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());
    assertTrue(threads.thread(ada, thread.id()).value().turnOpen());

    // UnsettledTurns.unsent() carries the proactive wakeId while first_item is NULL
    var unsent = turns.unsettled().unsent();
    assertEquals(1, unsent.size());
    assertEquals("wake-cron-001", unsent.getFirst().wakeId());
    assertTrue(unsent.getFirst().proactive());

    // Concurrency invariant: a second proactive wake and an interactive claim both refuse
    assertEquals(
        Optional.empty(),
        turns.claimProactive(thread.id(), "claude-code", session, "wake-cron-002", null));
    var humanMsg =
        threadMessages
            .postMessage(
                ada,
                thread.id(),
                "m-during-proactive",
                "Hey!",
                ThreadMessages.ReplyWhen.NOW,
                List.of())
            .value();
    assertEquals(
        Optional.empty(), turns.claim(thread.id(), "claude-code", session, 1L, humanMsg.seq()));

    // AskStore approval attaches cleanly to the proactive turn and answers cleanly
    var ask =
        turns
            .asks()
            .asked(
                session,
                "req-proactive-1",
                "Deploy nightly build?",
                List.of("allow", "deny"),
                Map.of("type", "permission", "id", "req-proactive-1"),
                AT.plusSeconds(2))
            .orElseThrow();
    assertEquals(2L, ask.turn());
    turns
        .asks()
        .answered(
            ada,
            thread.id(),
            ask.seq(),
            "ans-proactive-1",
            new ai.singlr.sail.engine.ChatWire.Reply(
                ai.singlr.sail.engine.ChatWire.Decision.ALLOW, null, List.of()),
            AT.plusSeconds(3));
    assertTrue(turns.asks().ask(ada, thread.id(), ask.seq()).answered());

    // Closing the proactive turn settles cleanly and leaves the human message waiting for an
    // interactive turn
    var closed =
        turns
            .closed(session, 0L, new TurnStore.Usage(20L, 10L, 0.02, 500L), AT.plusSeconds(4), null)
            .orElseThrow();
    assertEquals(2L, closed.turn());
    assertFalse(threads.thread(ada, thread.id()).value().turnOpen());

    // Now interactive claim picks up the human message that arrived during the proactive turn
    var interactive =
        turns.claim(thread.id(), "claude-code", session, 1L, humanMsg.seq()).orElseThrow();
    assertEquals(3L, interactive.turn());
    assertFalse(interactive.proactive());
    // While the interactive turn is open, a proactive wake cannot collide with it
    assertEquals(
        Optional.empty(),
        turns.claimProactive(thread.id(), "claude-code", session, "wake-collide", null));
  }

  @Test
  void claimProactiveWorksOnFreshChildThreadAndSupportsUnclaimAndAbandon() {
    var root = createAgentThread("t-root-pro", "claude-code", ThreadStore.Visibility.CHANNEL);
    var child = threads.createChild(channelId, root.id(), "Child proactive", ada);
    threadAgents.addAgent(ada, child.id(), "claude-code");
    var session = openThreadChat("s-child-pro", child.id(), "claude-code");

    // Fresh child thread has last_seq == 0 and no human messages at all
    var claimed =
        turns
            .claimProactive(child.id(), "claude-code", session, "wake-child-1", null)
            .orElseThrow();
    assertEquals(0L, claimed.handedFrom());
    assertEquals(0L, claimed.handedTo());
    // Unclaiming a proactive turn returns waitAgain == false (no human messages waiting)
    assertFalse(turns.unclaim(child.id(), claimed.turn()));
    assertFalse(threads.thread(ada, child.id()).value().turnOpen());

    // Re-claim, open, and abandon (failure path)
    var reclaimed =
        turns
            .claimProactive(child.id(), "claude-code", session, "wake-child-2", null)
            .orElseThrow();
    turns.opened(session, 1L, AT);
    turns.abandon(child.id(), reclaimed.turn(), AT.plusSeconds(1));
    assertFalse(threads.thread(ada, child.id()).value().turnOpen());

    // OWNER_ACTS guard: disabled owner cannot have proactive turns claimed
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", ada);
    assertEquals(
        Optional.empty(),
        turns.claimProactive(child.id(), "claude-code", session, "wake-disabled-owner", null));
    db.execute("UPDATE fdes SET status = 'active' WHERE id = ?1", ada);

    // OWNER_ACTS guard: owner who left the channel cannot have proactive turns claimed
    channels.removeMember(ada, channelId, ada);
    assertEquals(
        Optional.empty(),
        turns.claimProactive(child.id(), "claude-code", session, "wake-left-owner", null));

    // Unknown thread / non-open session return empty; blank wakeId throws
    assertEquals(
        Optional.empty(),
        turns.claimProactive(Ids.newId().toString(), "claude-code", session, "wake-x", null));
    assertEquals(
        Optional.empty(),
        turns.claimProactive(child.id(), "claude-code", "no-such-session", "wake-x", null));
    assertThrows(
        IllegalArgumentException.class,
        () -> turns.claimProactive(child.id(), "claude-code", session, "  ", null));
  }

  private static List<Object> openTurnOf(ThreadStore.Thread thread) {
    return List.of(thread.turn(), thread.turnAgent(), thread.turnSince());
  }

  private long firstItemOf(String threadId, long turn) {
    return db.queryOne(
            "SELECT first_item FROM thread_turns WHERE thread_id = ? AND turn = ?",
            row -> row.integer(0),
            threadId,
            turn)
        .orElseThrow();
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(StreamLog.Event event) {
    return (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
  }
}
