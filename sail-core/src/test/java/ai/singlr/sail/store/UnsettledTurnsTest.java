/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class UnsettledTurnsTest {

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

  @Test
  void unownedFindsOpenTurnsAndConversationsWhoseAgentOrOwnerStoppedActing() {
    var healthy = createAgentThread("t-ok", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-ok", healthy.id(), "claude-code");
    turns.claim(healthy.id(), "claude-code", "s-ok", 0L, 1L);

    var agentGone = createAgentThread("t-noagent", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-noagent", agentGone.id(), "claude-code");
    turns.claim(agentGone.id(), "claude-code", "s-noagent", 0L, 1L);
    threadAgents.removeAgent(ada, agentGone.id(), "claude-code");

    var idleSwitched = createAgentThread("t-switch", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-switch", idleSwitched.id(), "claude-code");
    threadAgents.removeAgent(ada, idleSwitched.id(), "claude-code");
    threadAgents.addAgent(ada, idleSwitched.id(), "codex");

    chats.open(
        new ChatStore.Chat(
            "s-personal",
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

    assertEquals(
        List.of(
            new UnsettledTurns.Unowned("s-noagent", agentGone.id()),
            new UnsettledTurns.Unowned("s-switch", idleSwitched.id())),
        turns.unsettled().unowned());

    var endedChatOpenTurn =
        createAgentThread("t-ended-chat", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-ended-chat", endedChatOpenTurn.id(), "claude-code");
    turns.claim(endedChatOpenTurn.id(), "claude-code", "s-ended-chat", 0L, 1L);
    chats.ended("s-ended-chat", AT.plusSeconds(1));

    channels.removeMember(ada, channelId, ada);
    assertTrue(
        turns.unsettled().unowned().contains(new UnsettledTurns.Unowned("s-ok", healthy.id())));
    assertTrue(
        turns
            .unsettled()
            .unowned()
            .contains(new UnsettledTurns.Unowned("s-ended-chat", endedChatOpenTurn.id())));
  }

  @Test
  void orphansUnsentAndAbandonHandleErasedAndUnopenedTurns() {
    var openedOrphan = createAgentThread("t-orph1", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-orph1", openedOrphan.id(), "claude-code");
    turns.claim(openedOrphan.id(), "claude-code", "s-orph1", 0L, 1L);
    turns.opened("s-orph1", 1L, AT);

    var unopenedOrphan =
        createAgentThread("t-orph2", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-orph2", unopenedOrphan.id(), "claude-code");
    turns.claim(unopenedOrphan.id(), "claude-code", "s-orph2", 0L, 1L);

    var keptUnsent = createAgentThread("t-unsent", "claude-code", ThreadStore.Visibility.CHANNEL);
    chats.open(
        new ChatStore.Chat(
            "s-unsent",
            ada,
            "app",
            "other",
            "claude-code",
            "default",
            false,
            null,
            false,
            false,
            0,
            AT,
            null,
            keptUnsent.id()));
    turns.claim(keptUnsent.id(), "claude-code", "s-unsent", 0L, 1L);

    chats.eraseWorkspace("app", "main");

    assertEquals(
        List.of(
            new UnsettledTurns.Orphan(openedOrphan.id(), 1L, false),
            new UnsettledTurns.Orphan(unopenedOrphan.id(), 1L, true)),
        turns.unsettled().orphans());
    assertEquals(
        List.of(keptUnsent.id()),
        turns.unsettled().unsent().stream().map(TurnStore.Claimed::threadId).toList());
    assertEquals(List.of("s-unsent"), turns.unsettled().threadSessions());

    published.clear();
    turns.abandon(unopenedOrphan.id(), 1L, AT.plusSeconds(5));
    assertTrue(published.isEmpty(), "unopened orphan is unclaimed, never abandoned");

    turns.abandon(openedOrphan.id(), 1L, AT.plusSeconds(5));
    assertEquals(
        List.of(
            StreamLog.EventType.THREAD_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED,
            StreamLog.EventType.COUNTS_CHANGED),
        published.stream().map(StreamLog.Event::type).toList());
    assertFalse(threads.thread(ada, openedOrphan.id()).value().turnOpen());
    assertEquals(
        1, threadMessages.messages(ada, openedOrphan.id(), null, 10).value().messages().size());
    assertEquals(
        0L,
        db.queryOne(
                "SELECT steps FROM thread_turns WHERE thread_id = ? AND turn = 1",
                row -> row.integer(0),
                openedOrphan.id())
            .orElseThrow());
  }

  @Test
  void waitingThreadsListsOnlyThreadsWithAgentNoOpenTurnAndUnhandedHumanText() {
    var waiting = createAgentThread("t-wait", "claude-code", ThreadStore.Visibility.CHANNEL);
    var noAgent =
        threads
            .createThread(
                ada, channelId, "t-none", "None", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var busy = createAgentThread("t-busy", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-busy", busy.id(), "claude-code");
    turns.claim(busy.id(), "claude-code", "s-busy", 0L, 1L);

    var caughtUp = createAgentThread("t-done", "claude-code", ThreadStore.Visibility.CHANNEL);
    openThreadChat("s-done", caughtUp.id(), "claude-code");
    turns.claim(caughtUp.id(), "claude-code", "s-done", 0L, 1L);
    var sItem = chats.append("s-done", "message", "{\"text\":\"hi\"}", AT);
    turns.opened("s-done", sItem, AT);
    chats.append("s-done", "text", "{\"text\":\"reply\"}", AT);
    var eItem = chats.append("s-done", "turn_ended", "{}", AT);
    turns.closed("s-done", eItem, new TurnStore.Usage(1L, 1L, null, 1_000L), AT, null);
    threadMessages.note(caughtUp.id(), "claude-code", "just a note");

    assertEquals(List.of(waiting.id()), turns.unsettled().waitingThreads());
    assertFalse(turns.unsettled().waitingThreads().contains(noAgent.id()));
  }
}
