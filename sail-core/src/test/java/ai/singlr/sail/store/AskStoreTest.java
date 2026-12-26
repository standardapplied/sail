/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class AskStoreTest {

  private static final Instant AT = Instant.parse("2026-12-08T12:00:00Z");
  private static final Map<String, Object> SAMPLE_REQUEST =
      Map.of("type", "permission", "id", "req-1", "tool", "Bash", "summary", "Run echo hi");

  private Sqlite db;
  private FdeStore fdes;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ChatStore chats;
  private TurnStore turns;
  private AskStore asks;
  private List<StreamLog.Event> events;
  private List<StreamLog.Audience> audiences;
  private String ada;
  private String bob;
  private String carol;
  private String channelId;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    events = new ArrayList<>();
    audiences = new ArrayList<>();
    log =
        new StreamLog(
            db,
            (event, audience) -> {
              events.add(event);
              audiences.add(audience);
            });
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    chats = new ChatStore(db);
    turns = new TurnStore(db, log);
    asks = turns.asks();
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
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
                          install: [claude-code, antigravity]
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

  private ThreadStore.Thread createAgentThread(String clientId, ThreadStore.Visibility visibility) {
    return threads
        .createThread(ada, channelId, clientId, "Work", "start", visibility, List.of("claude-code"))
        .value();
  }

  private String openSession(String sessionId, String threadId, String harness) {
    chats.open(
        new ChatStore.Chat(
            sessionId, ada, "app", "main", harness, "default", false, null, false, false, 0, AT,
            null, threadId));
    return sessionId;
  }

  @Test
  void anAnswerByAnOwnerWhoHadReadToTheEndTellsTheirOtherDevicesNothingMore() {
    var thread = createAgentThread("t-read", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-read", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var ask =
        asks.asked(session, "req-read", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    channels.readThread(ada, thread.id(), ask.seq());
    events.clear();

    asks.answered(
        ada,
        thread.id(),
        ask.seq(),
        "c-read",
        new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
        AT.plusSeconds(1));

    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.CHANNEL_CHANGED),
        events.stream().map(StreamLog.Event::type).toList());
  }

  @Test
  void aRequestAskedAgainUnderAnIdStillOpenWithdrawsTheAskBeforeItAndBothGoWithTheId() {
    var thread = createAgentThread("t-twice", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-twice", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var first =
        asks.asked(session, "r1", "Say hi?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    events.clear();

    var second =
        asks.asked(session, "r1", "Delete it all?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();

    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.INBOX_ADDED),
        events.stream().map(StreamLog.Event::type).toList());
    assertEquals(
        Map.of(
            "message",
            second.id().format(),
            "to",
            ada,
            "by",
            "claude-code",
            "summary",
            "Delete it all?"),
        objectOf(events.get(3)).get("ask"));
    assertEquals(
        AskStore.withdrawnSentence("claude-code"),
        asks.ask(ada, thread.id(), first.seq()).withdrawn());
    assertNull(asks.ask(ada, thread.id(), second.seq()).withdrawn());
    assertThrows(
        MessagingConflictException.class,
        () ->
            asks.answered(
                ada,
                thread.id(),
                first.seq(),
                "c-first",
                new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
                AT));

    asks.asked(session, " ", "A blank id?", List.of("allow"), SAMPLE_REQUEST, AT).orElseThrow();
    asks.asked(session, " ", "The same again?", List.of("allow"), SAMPLE_REQUEST, AT).orElseThrow();
    assertEquals(1, asks.withdrawn(session, " ", AskStore.withdrawnSentence("claude-code"), AT));
    assertEquals(1, asks.withdrawn(session, "r1", AskStore.withdrawnSentence("claude-code"), AT));
  }

  @Test
  void aTurnUndoneWithdrawsWhatItAsked() {
    var thread = createAgentThread("t-undone", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-undone", thread.id(), "claude-code");
    var claimed = turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var ask =
        asks.asked(session, "r-undone", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    events.clear();

    assertTrue(turns.unclaim(thread.id(), claimed.turn()));

    assertEquals(
        AskStore.withdrawnSentence("claude-code"),
        asks.ask(ada, thread.id(), ask.seq()).withdrawn());
    assertEquals(StreamLog.EventType.MESSAGE_CHANGED, events.getFirst().type());
  }

  @Test
  void withdrawnSentenceUsesHarnessDisplayName() {
    assertEquals(
        "Claude Code no longer waits for this answer.", AskStore.withdrawnSentence("claude-code"));
    assertEquals(
        "Antigravity CLI no longer waits for this answer.",
        AskStore.withdrawnSentence("antigravity"));
  }

  @Test
  void threadSessionAgentsAndSessionAgentReportThreadSessionsOnly() {
    var thread = createAgentThread("t-sess", ThreadStore.Visibility.CHANNEL);
    openSession("s-thread", thread.id(), "claude-code");
    openSession("s-personal", null, "antigravity");

    assertEquals(Map.of("s-thread", "claude-code"), asks.threadSessionAgents());
    assertEquals(Optional.of("claude-code"), asks.sessionAgent("s-thread"));
    assertEquals(Optional.of("antigravity"), asks.sessionAgent("s-personal"));
    assertEquals(Optional.empty(), asks.sessionAgent("missing"));
  }

  @Test
  void askedWritesAskMessageWithThreadAudienceAndReturnsEmptyWithoutOpenTurn() {
    var open = createAgentThread("t-open", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-open", open.id(), "claude-code");

    assertEquals(
        Optional.empty(),
        asks.asked(session, "req-0", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT));

    turns.claim(open.id(), "claude-code", session, 0L, 1L).orElseThrow();
    events.clear();
    audiences.clear();

    var recorded =
        asks.asked(
                session,
                "req-1",
                "Run echo hi",
                List.of("allow", "allow_always", "deny"),
                SAMPLE_REQUEST,
                AT.plusSeconds(1))
            .orElseThrow();

    assertEquals(2L, recorded.seq());
    assertEquals("claude-code", recorded.authorId());
    assertEquals(ThreadMessages.MessageKind.ASK, recorded.kind());
    assertEquals(1L, recorded.turn());
    assertNull(recorded.text());
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.INBOX_ADDED,
            StreamLog.EventType.CHANNEL_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        events.stream().map(StreamLog.Event::type).toList());
    assertEquals(StreamLog.Audience.thread(channelId, open.id(), null), audiences.getFirst());
    assertEquals(audiences.getFirst(), audiences.get(1));
    assertEquals(StreamLog.Audience.person(channelId, open.id(), ada), audiences.get(2));
    assertEquals(StreamLog.Audience.person(channelId, null, ada), audiences.get(3));

    var wire = objectOf(events.getFirst());
    assertEquals(open.id() + ".1", wire.get("turn_id"));
    assertEquals(
        Map.of(
            "to",
            ada,
            "request_id",
            "req-1",
            "question",
            "Run echo hi",
            "options",
            List.of("allow", "allow_always", "deny"),
            "request",
            SAMPLE_REQUEST),
        wire.get("ask"));
    assertEquals(1L, threads.thread(ada, open.id()).value().lastReadSeq());

    var restricted = createAgentThread("t-sec", ThreadStore.Visibility.RESTRICTED);
    threads.addParticipant(ada, restricted.id(), bob);
    var secSession = openSession("s-sec", restricted.id(), "claude-code");
    turns.claim(restricted.id(), "claude-code", secSession, 0L, 1L).orElseThrow();
    events.clear();
    audiences.clear();

    assertTrue(
        asks.asked(secSession, "req-sec", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .isPresent());
    var restrictedAudience = audiences.getFirst();
    assertEquals(channelId, restrictedAudience.channelId());
    assertEquals(restricted.id(), restrictedAudience.threadId());
    assertEquals(Set.of(ada, bob), Set.copyOf(restrictedAudience.participants()));
  }

  @Test
  void askedRejectsNullOrBlankArguments() {
    assertThrows(
        NullPointerException.class,
        () -> asks.asked(null, "req", "q", List.of(), SAMPLE_REQUEST, AT));
    assertThrows(
        NullPointerException.class,
        () -> asks.asked("s", "req", null, List.of(), SAMPLE_REQUEST, AT));
    assertThrows(
        NullPointerException.class, () -> asks.asked("s", "req", "q", null, SAMPLE_REQUEST, AT));
    assertThrows(
        NullPointerException.class, () -> asks.asked("s", "req", "q", List.of(), null, AT));
    assertThrows(
        NullPointerException.class,
        () -> asks.asked("s", "req", "q", List.of(), SAMPLE_REQUEST, null));
  }

  @Test
  void withdrawnUpdatesMatchingOpenAskWithoutMovingActivityAndIgnoresAlreadySettled() {
    var thread = createAgentThread("t-wd", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-wd", thread.id(), "claude-code");
    var sentence = AskStore.withdrawnSentence("claude-code");
    assertEquals(0, asks.withdrawn(session, "req-1", sentence, AT));

    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var first =
        asks.asked(session, "req-1", "First?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var second =
        asks.asked(session, "req-2", "Second?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    asks.answered(
        ada,
        thread.id(),
        second.seq(),
        "c-ans",
        new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
        AT.plusSeconds(1));

    var beforeThread = threads.thread(ada, thread.id()).value();
    events.clear();

    assertEquals(0, asks.withdrawn(session, "unknown", sentence, AT.plusSeconds(2)));
    assertEquals(0, asks.withdrawn(session, "req-2", sentence, AT.plusSeconds(2)));
    assertTrue(events.isEmpty());

    assertEquals(1, asks.withdrawn(session, "req-1", sentence, AT.plusSeconds(2)));
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.CHANNEL_CHANGED),
        events.stream().map(StreamLog.Event::type).toList());
    assertNull(events.getFirst().personId());
    assertEquals(sentence, asks.ask(ada, thread.id(), first.seq()).withdrawn());

    var afterThread = threads.thread(ada, thread.id()).value();
    assertEquals(beforeThread.last().seq(), afterThread.last().seq());
    assertEquals(beforeThread.activity(), afterThread.activity());

    events.clear();
    assertEquals(0, asks.withdrawn(session, "req-1", sentence, AT.plusSeconds(3)));
    assertTrue(events.isEmpty());

    turns.closed(session, 1L, new TurnStore.Usage(0L, 0L, null, 0L), AT.plusSeconds(4), null);
    events.clear();
    assertEquals(
        Optional.empty(),
        asks.asked(session, "req-after-close", "Late?", List.of("allow"), SAMPLE_REQUEST, AT));
    assertEquals(0, asks.withdrawn(session, "req-1", sentence, AT.plusSeconds(5)));
    assertTrue(events.isEmpty());
  }

  @Test
  void withdrawnRejectsNullOrBlankArguments() {
    assertThrows(NullPointerException.class, () -> asks.withdrawn(null, "r", "w", AT));
    assertThrows(IllegalArgumentException.class, () -> asks.withdrawn("s", "r", " ", AT));
    assertThrows(NullPointerException.class, () -> asks.withdrawn("s", "r", "w", null));
  }

  @Test
  void withdrawOpenWithdrawsEveryOpenAskOfTurnInOrderAndSkipsSettledOnes() {
    var thread = createAgentThread("t-wo", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-wo", thread.id(), "claude-code");
    var sentence = AskStore.withdrawnSentence("claude-code");
    assertEquals(0, asks.withdrawOpen(thread.id(), 99L, sentence, AT));

    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var a1 =
        asks.asked(session, "r1", "One?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var a2 =
        asks.asked(session, "r2", "Two?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var a3 =
        asks.asked(session, "r3", "Three?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var a4 =
        asks.asked(session, "r4", "Four?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    asks.answered(
        ada,
        thread.id(),
        a2.seq(),
        "c-2",
        new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
        AT);
    asks.withdrawn(session, "r3", sentence, AT);

    events.clear();
    var count = asks.withdrawOpen(thread.id(), 1L, sentence, AT.plusSeconds(4));

    assertEquals(2, count);
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.CHANNEL_CHANGED),
        events.stream().map(StreamLog.Event::type).toList());
    assertEquals(a1.seq(), ((Number) objectOf(events.get(0)).get("seq")).longValue());
    assertEquals(a4.seq(), ((Number) objectOf(events.get(2)).get("seq")).longValue());
    assertEquals(0, asks.withdrawOpen(thread.id(), 1L, sentence, AT.plusSeconds(5)));
  }

  @Test
  void withdrawOpenRejectsInvalidArguments() {
    var thread = createAgentThread("t-wo-bad", ThreadStore.Visibility.CHANNEL);
    assertThrows(IllegalArgumentException.class, () -> asks.withdrawOpen("not-uuid", 1L, "w", AT));
    assertThrows(IllegalArgumentException.class, () -> asks.withdrawOpen(thread.id(), 0L, "w", AT));
    assertThrows(IllegalArgumentException.class, () -> asks.withdrawOpen(thread.id(), 1L, " ", AT));
    assertThrows(NullPointerException.class, () -> asks.withdrawOpen(thread.id(), 1L, "w", null));
  }

  @Test
  void askEnforcesVisibilityAndMessageKindAndReturnsSessionAndOwnerName() {
    var secret = createAgentThread("t-ask-sec", ThreadStore.Visibility.RESTRICTED);
    var session = openSession("s-ask-sec", secret.id(), "claude-code");
    turns.claim(secret.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var recorded =
        asks.asked(session, "req-vis", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();

    var loaded = asks.ask(ada, secret.id(), recorded.seq());
    assertEquals(recorded.id(), loaded.id());
    assertEquals(secret.id(), loaded.threadId());
    assertEquals(recorded.seq(), loaded.seq());
    assertEquals(session, loaded.session());
    assertEquals("req-vis", loaded.requestId());
    assertEquals(ada, loaded.to());
    assertEquals("Ada", loaded.ownerName());
    assertFalse(loaded.answered());
    assertNull(loaded.withdrawn());

    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class, () -> asks.ask(bob, secret.id(), recorded.seq()))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> asks.ask(carol, secret.id(), recorded.seq()))
            .getMessage());
    assertEquals(
        "That message is not an agent's ask in this thread.",
        assertThrows(MessagingNotFoundException.class, () -> asks.ask(ada, secret.id(), 1L))
            .getMessage());
    assertEquals(
        "That message is not an agent's ask in this thread.",
        assertThrows(MessagingNotFoundException.class, () -> asks.ask(ada, secret.id(), 99L))
            .getMessage());
  }

  @Test
  void askRejectsInvalidArguments() {
    var thread = createAgentThread("t-ask-bad", ThreadStore.Visibility.CHANNEL);
    assertThrows(IllegalArgumentException.class, () -> asks.ask(" ", thread.id(), 1L));
    assertThrows(IllegalArgumentException.class, () -> asks.ask(ada, "bad", 1L));
    assertThrows(IllegalArgumentException.class, () -> asks.ask(ada, thread.id(), 0L));
  }

  @Test
  void answeredWritesAnswerAdvancesOwnerReadMarkUpdatesAskAndEmitsEventsInOrder() {
    var thread = createAgentThread("t-ans", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-ans", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var ask =
        asks.asked(session, "req-ans", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var reply = new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());
    events.clear();

    var created = asks.answered(ada, thread.id(), ask.seq(), "c-allow", reply, AT.plusSeconds(2));

    assertTrue(created.created());
    assertEquals(log.position(), created.seq());
    var answerMsg = created.value();
    assertEquals(3L, answerMsg.seq());
    assertEquals("c-allow", answerMsg.clientId());
    assertEquals(ada, answerMsg.authorId());
    assertEquals(ThreadMessages.MessageKind.ANSWER, answerMsg.kind());
    assertNull(answerMsg.text());
    assertNull(answerMsg.turn());

    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_ADDED,
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.THREAD_READ,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.CHANNEL_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        events.stream().map(StreamLog.Event::type).toList());
    assertNull(events.get(2).personId(), "the thread's change is told to everyone who sees it");
    assertEquals(false, objectOf(events.get(2)).containsKey("ask"));
    assertEquals(ada, events.get(3).personId(), "the owner's other devices are told they read");
    assertEquals(3, objectOf(events.get(3)).get("last_read_seq"));

    var addedWire = objectOf(events.get(0));
    assertEquals(Map.of("ask", ask.id().format(), "decision", "allow"), addedWire.get("answer"));

    var changedWire = objectOf(events.get(1));
    @SuppressWarnings("unchecked")
    var askObj = (Map<String, Object>) changedWire.get("ask");
    assertEquals(
        Map.of("by", ada, "decision", "allow", "answer", answerMsg.id().format()),
        askObj.get("answered"));

    var updatedThread = threads.thread(ada, thread.id()).value();
    assertEquals(3L, updatedThread.last().seq());
    assertEquals(3L, updatedThread.lastReadSeq());
    assertEquals(events.get(0).seq(), updatedThread.activity());
    assertTrue(asks.ask(ada, thread.id(), ask.seq()).answered());
  }

  @Test
  void answeredAndPriorAnswerHandleIdempotentRetryAndClientIdConflict() {
    var thread = createAgentThread("t-retry", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-retry", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var ask =
        asks.asked(session, "req-r", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var allow = new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());
    var deny = new ChatWire.Reply(ChatWire.Decision.DENY, "No.", List.of());

    assertEquals(Optional.empty(), asks.priorAnswer(ada, thread.id(), ask.seq(), "c-1", allow));

    var first = asks.answered(ada, thread.id(), ask.seq(), "c-1", allow, AT.plusSeconds(1));
    events.clear();

    var prior = asks.priorAnswer(ada, thread.id(), ask.seq(), "c-1", allow).orElseThrow();
    assertFalse(prior.created());
    assertEquals(first.value(), prior.value());
    assertEquals(log.position(), prior.seq());

    var retry = asks.answered(ada, thread.id(), ask.seq(), "c-1", allow, AT.plusSeconds(2));
    assertFalse(retry.created());
    assertEquals(first.value(), retry.value());
    assertTrue(events.isEmpty());

    assertThrows(
        MessagingConflictException.class,
        () -> asks.priorAnswer(ada, thread.id(), ask.seq(), "c-1", deny));
    assertThrows(
        MessagingConflictException.class,
        () -> asks.answered(ada, thread.id(), ask.seq(), "c-1", deny, AT.plusSeconds(2)));

    new ThreadMessages(db, log)
        .postMessage(ada, thread.id(), "c-text", "hello", ThreadMessages.ReplyWhen.NOW, List.of());
    assertThrows(
        MessagingConflictException.class,
        () -> asks.priorAnswer(ada, thread.id(), ask.seq(), "c-text", allow));
  }

  @Test
  void answeredRefusesNonOwnerAlreadyAnsweredAlreadyWithdrawnAndNonAsk() {
    var thread = createAgentThread("t-ref", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-ref", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var ask1 =
        asks.asked(session, "r-1", "One?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var ask2 =
        asks.asked(session, "r-2", "Two?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var allow = new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());

    assertEquals(
        "Only Ada answers this.",
        assertThrows(
                MessagingRefusedException.class,
                () -> asks.answered(bob, thread.id(), ask1.seq(), "c-bob", allow, AT))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> asks.answered(carol, thread.id(), ask1.seq(), "c-carol", allow, AT))
            .getMessage());
    assertEquals(
        "That message is not an agent's ask in this thread.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> asks.answered(ada, thread.id(), 1L, "c-notask", allow, AT))
            .getMessage());

    asks.answered(ada, thread.id(), ask1.seq(), "c-first", allow, AT);
    assertEquals(
        "Ada answered this already.",
        assertThrows(
                MessagingConflictException.class,
                () -> asks.answered(ada, thread.id(), ask1.seq(), "c-second", allow, AT))
            .getMessage());

    var sentence = AskStore.withdrawnSentence("claude-code");
    asks.withdrawn(session, "r-2", sentence, AT);
    assertEquals(
        sentence,
        assertThrows(
                MessagingConflictException.class,
                () -> asks.answered(ada, thread.id(), ask2.seq(), "c-after-wd", allow, AT))
            .getMessage());
  }

  @Test
  void answeredPreservesDenyMessageAndQuestionAnswersInDetail() {
    var thread = createAgentThread("t-kinds", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-kinds", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    var a1 =
        asks.asked(session, "r-deny", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var a2 =
        asks.asked(
                session,
                "r-q",
                "Which colors?",
                List.of("answer"),
                Map.of("type", "question", "id", "r-q", "questions", List.of()),
                AT)
            .orElseThrow();

    var denyReply = new ChatWire.Reply(ChatWire.Decision.DENY, "Not in prod.", List.of());
    var denyMsg = asks.answered(ada, thread.id(), a1.seq(), "c-deny", denyReply, AT).value();
    assertEquals(
        Map.of("ask", a1.id().format(), "decision", "deny", "message", "Not in prod."),
        MessagingObjects.messageObject(denyMsg).get("answer"));

    var qReply =
        new ChatWire.Reply(
            ChatWire.Decision.ANSWER,
            null,
            List.of(
                new ChatWire.Answer("Which colors?", List.of("Red", "Blue"), null),
                new ChatWire.Answer("Which size?", List.of(), "small")));
    events.clear();
    var qMsg = asks.answered(ada, thread.id(), a2.seq(), "c-q", qReply, AT).value();
    assertEquals(
        Map.of(
            "ask",
            a2.id().format(),
            "decision",
            "answer",
            "answers",
            List.of(
                Map.of("question", "Which colors?", "chosen", List.of("Red", "Blue")),
                Map.of("question", "Which size?", "chosen", List.of(), "own", "small"))),
        MessagingObjects.messageObject(qMsg).get("answer"));
    @SuppressWarnings("unchecked")
    var updatedAsk = (Map<String, Object>) objectOf(events.get(1)).get("ask");
    assertEquals(
        Map.of(
            "by",
            ada,
            "decision",
            "answer",
            "answers",
            List.of(
                Map.of("question", "Which colors?", "chosen", List.of("Red", "Blue")),
                Map.of("question", "Which size?", "chosen", List.of(), "own", "small")),
            "answer",
            qMsg.id().format()),
        updatedAsk.get("answered"));
  }

  @Test
  void answeredAndPriorAnswerRejectInvalidArguments() {
    var thread = createAgentThread("t-ans-bad", ThreadStore.Visibility.CHANNEL);
    var allow = new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of());
    assertThrows(
        IllegalArgumentException.class, () -> asks.priorAnswer(" ", thread.id(), 1L, "c", allow));
    assertThrows(
        IllegalArgumentException.class, () -> asks.priorAnswer(ada, "bad", 1L, "c", allow));
    assertThrows(
        IllegalArgumentException.class, () -> asks.priorAnswer(ada, thread.id(), 0L, "c", allow));
    assertThrows(
        IllegalArgumentException.class, () -> asks.priorAnswer(ada, thread.id(), 1L, " ", allow));
    assertThrows(
        NullPointerException.class, () -> asks.priorAnswer(ada, thread.id(), 1L, "c", null));
    assertThrows(
        NullPointerException.class, () -> asks.answered(ada, thread.id(), 1L, "c", allow, null));
  }

  @Test
  void aThreadSaysItsOldestOpenAskAndToWhomUntilItIsAnsweredOrWithdrawn() {
    var thread = createAgentThread("t-facts", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-facts", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    assertNull(askOf(thread.id()));
    events.clear();

    var first =
        asks.asked(session, "r1", "One?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    var firstOpen = new ThreadStore.OpenAsk(first.id(), ada, "claude-code", "One?");
    assertEquals(firstOpen, askOf(thread.id()));
    assertEquals(wire(firstOpen), objectOf(lastThreadChanged()).get("ask"));

    var second =
        asks.asked(session, "r2", "Two?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();
    assertEquals(firstOpen, askOf(thread.id()), "the oldest open ask stands while it is open");
    assertEquals(wire(firstOpen), objectOf(lastThreadChanged()).get("ask"));

    asks.answered(
        ada,
        thread.id(),
        first.seq(),
        "c-facts",
        new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
        AT);
    var secondOpen = new ThreadStore.OpenAsk(second.id(), ada, "claude-code", "Two?");
    assertEquals(secondOpen, askOf(thread.id()));
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.THREAD_READ,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.COUNTS_CHANGED),
        events.subList(events.size() - 4, events.size()).stream()
            .map(StreamLog.Event::type)
            .toList());
    assertEquals(wire(secondOpen), objectOf(lastThreadChanged()).get("ask"));

    events.clear();
    asks.withdrawn(session, "r2", AskStore.withdrawnSentence("claude-code"), AT);
    assertNull(askOf(thread.id()));
    assertEquals(
        List.of(
            StreamLog.EventType.MESSAGE_CHANGED,
            StreamLog.EventType.INBOX_REMOVED,
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.CHANNEL_CHANGED),
        events.stream().map(StreamLog.Event::type).toList());
    var told = objectOf(events.get(events.size() - 2));
    assertFalse(told.containsKey("ask"));
    assertEquals(thread.id() + ".1", ((Map<?, ?>) told.get("turn")).get("turn_id"));
  }

  @Test
  void anAskOpenAsItsTurnEndsGoesWithTheTurnsOwnThreadChanged() {
    var thread = createAgentThread("t-end", ThreadStore.Visibility.CHANNEL);
    var session = openSession("s-end", thread.id(), "claude-code");
    turns.claim(thread.id(), "claude-code", session, 0L, 1L).orElseThrow();
    asks.asked(session, "r-end", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
        .orElseThrow();
    events.clear();

    turns.closed(session, 1L, new TurnStore.Usage(0L, 0L, null, 0L), AT.plusSeconds(1), null);

    assertNull(askOf(thread.id()));
    var types = events.stream().map(StreamLog.Event::type).toList();
    assertEquals(StreamLog.EventType.MESSAGE_CHANGED, types.getFirst());
    var threadChangedEvents =
        events.stream().filter(e -> e.type() == StreamLog.EventType.THREAD_CHANGED).toList();
    assertEquals(1, threadChangedEvents.size());
    assertTrue(
        types.subList(types.indexOf(StreamLog.EventType.THREAD_CHANGED) + 1, types.size()).stream()
            .allMatch(StreamLog.EventType.COUNTS_CHANGED::equals));
    var told = objectOf(threadChangedEvents.getFirst());
    assertFalse(told.containsKey("ask"));
    assertFalse(told.containsKey("turn"));
  }

  @Test
  void aRestrictedThreadsAskIsSeenAndToldOnlyAsTheThreadIs() {
    var secret = createAgentThread("t-ask-who", ThreadStore.Visibility.RESTRICTED);
    threads.addParticipant(ada, secret.id(), bob);
    channels.addMember(ada, channelId, carol);
    var session = openSession("s-ask-who", secret.id(), "claude-code");
    turns.claim(secret.id(), "claude-code", session, 0L, 1L).orElseThrow();
    events.clear();
    audiences.clear();

    var ask =
        asks.asked(session, "r-who", "Run?", List.of("allow", "deny"), SAMPLE_REQUEST, AT)
            .orElseThrow();

    var open = new ThreadStore.OpenAsk(ask.id(), ada, "claude-code", "Run?");
    assertEquals(open, threads.thread(bob, secret.id()).value().ask());
    assertEquals(
        List.of(open),
        threads.threads(bob, channelId, null, 50).value().threads().stream()
            .filter(seen -> seen.id().equals(secret.id()))
            .map(ThreadStore.Thread::ask)
            .toList());
    assertTrue(
        threads.threads(carol, channelId, null, 50).value().threads().stream()
            .noneMatch(seen -> seen.id().equals(secret.id())));
    assertThrows(MessagingNotFoundException.class, () -> threads.thread(carol, secret.id()));
    assertEquals(StreamLog.EventType.THREAD_CHANGED, events.get(events.size() - 4).type());
    assertEquals(
        Set.of(ada, bob),
        Set.copyOf(audiences.get(audiences.size() - 4).participants()),
        "told as the thread is");
    assertEquals(StreamLog.EventType.INBOX_ADDED, events.get(events.size() - 3).type());
    assertEquals(
        StreamLog.Audience.person(channelId, secret.id(), ada),
        audiences.get(audiences.size() - 3));
    assertEquals(StreamLog.EventType.CHANNEL_CHANGED, events.get(events.size() - 2).type());
    assertEquals(
        StreamLog.Audience.person(channelId, null, ada), audiences.get(audiences.size() - 2));
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, events.getLast().type());
    assertEquals(StreamLog.Audience.personOnly(ada), audiences.getLast());
  }

  private StreamLog.Event lastThreadChanged() {
    return events.reversed().stream()
        .filter(event -> event.type() == StreamLog.EventType.THREAD_CHANGED)
        .findFirst()
        .orElseThrow();
  }

  private ThreadStore.OpenAsk askOf(String threadId) {
    var read = threads.thread(ada, threadId).value().ask();
    var listed =
        threads.threads(ada, channelId, null, 50).value().threads().stream()
            .filter(seen -> seen.id().equals(threadId))
            .findFirst()
            .orElseThrow()
            .ask();
    assertEquals(read, listed, "the list and the thread's own read say the same ask");
    return read;
  }

  private static Map<String, Object> wire(ThreadStore.OpenAsk ask) {
    var map = new java.util.LinkedHashMap<String, Object>();
    map.put("message", ask.message().format());
    map.put("to", ask.to());
    if (ask.by() != null) {
      map.put("by", ask.by());
    }
    if (ask.summary() != null) {
      map.put("summary", ask.summary());
    }
    return map;
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(StreamLog.Event event) {
    return (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
  }
}
