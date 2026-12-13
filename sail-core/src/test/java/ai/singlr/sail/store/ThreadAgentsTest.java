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
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class ThreadAgentsTest {

  private Sqlite db;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private ThreadAgents threadAgents;
  private String ada;
  private String bob;
  private String carol;
  private String outsider;
  private String channelId;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T12:00:00.000Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    threadAgents = new ThreadAgents(db, log);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
    outsider = fdes.add("out", "Outsider", "out@example.com", "member").id();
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
    channels.addMember(ada, channelId, carol);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void addAgentRemoveAgentAndSetDirectEnforceOwnershipIdempotencyAndEvents() {
    var thread =
        threads
            .createThread(
                ada,
                channelId,
                "t-ops",
                "Ops",
                "open",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.addParticipant(ada, thread.id(), bob);
    var activityBefore = threads.thread(ada, thread.id()).value().activity();

    assertEquals(
        "Agent 'antigravity' is not offered in this channel.",
        assertThrows(
                IllegalArgumentException.class,
                () -> threadAgents.addAgent(ada, thread.id(), "antigravity"))
            .getMessage());

    var eventsBeforeAdd = ChannelStoreTest.eventCount(db);
    var added = threadAgents.addAgent(ada, thread.id(), "claude-code");
    assertEquals("claude-code", added.value().agent());
    assertEquals(activityBefore, added.value().activity(), "addAgent does not move activity");
    assertEquals(eventsBeforeAdd + 1, ChannelStoreTest.eventCount(db));
    assertEquals("thread.changed", ChannelStoreTest.readEvents(db).getLast().get("type"));

    threadAgents.addAgent(ada, thread.id(), "claude-code");
    assertEquals(
        eventsBeforeAdd + 1,
        ChannelStoreTest.eventCount(db),
        "adding the agent already present writes nothing");

    assertEquals(
        "The thread already has Claude Code taking part; its owner takes it out first.",
        assertThrows(
                MessagingConflictException.class,
                () -> threadAgents.addAgent(ada, thread.id(), "codex"))
            .getMessage());

    assertEquals(
        "Only the thread's owner takes its agent out.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threadAgents.removeAgent(bob, thread.id(), "claude-code"))
            .getMessage());
    assertEquals(
        "Only the thread's owner takes its agent out.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threadAgents.removeAgent(bob, thread.id(), "not-present"))
            .getMessage(),
        "ownership is checked before anything about the agent");

    var eventsBeforeDirect = ChannelStoreTest.eventCount(db);
    assertEquals(
        "Only the thread's owner says who directs its agent.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threadAgents.setDirect(bob, thread.id(), ThreadAgents.Direct.OWNER))
            .getMessage());
    assertEquals(
        "Direct setting is required.",
        assertThrows(
                IllegalArgumentException.class,
                () -> threadAgents.setDirect(ada, thread.id(), null))
            .getMessage());

    threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.OWNER);
    assertEquals(eventsBeforeDirect, ChannelStoreTest.eventCount(db), "unchanged writes nothing");

    var opened = threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
    assertEquals(ThreadAgents.Direct.PARTICIPANTS, opened.value().direct());
    assertEquals(activityBefore, opened.value().activity(), "setDirect does not move activity");
    assertEquals(eventsBeforeDirect + 1, ChannelStoreTest.eventCount(db));

    var eventsBeforeRemove = ChannelStoreTest.eventCount(db);
    var removedWrong = threadAgents.removeAgent(ada, thread.id(), "codex");
    assertEquals("claude-code", removedWrong.value().agent());
    assertEquals(eventsBeforeRemove, ChannelStoreTest.eventCount(db));

    var removed = threadAgents.removeAgent(ada, thread.id(), "claude-code");
    assertNull(removed.value().agent());
    assertEquals(
        ThreadAgents.Direct.PARTICIPANTS,
        removed.value().direct(),
        "direct survives agent removal");
    assertEquals(activityBefore, removed.value().activity(), "removeAgent does not move activity");
    assertEquals(eventsBeforeRemove + 1, ChannelStoreTest.eventCount(db));

    threadAgents.removeAgent(ada, thread.id(), "claude-code");
    assertEquals(eventsBeforeRemove + 1, ChannelStoreTest.eventCount(db));

    var reAdded = threadAgents.addAgent(ada, thread.id(), "claude-code");
    assertEquals(
        ThreadAgents.Direct.PARTICIPANTS,
        reAdded.value().direct(),
        "direct survives the agent's return");
    var backToOwner = threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.OWNER);
    assertEquals(ThreadAgents.Direct.OWNER, backToOwner.value().direct());

    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadAgents.addAgent(carol, thread.id(), "claude-code"))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadAgents.removeAgent(carol, thread.id(), "claude-code"))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadAgents.setDirect(carol, thread.id(), ThreadAgents.Direct.OWNER))
            .getMessage());
  }

  /**
   * An agent runs in its thread owner's workspace on the owner's sign-in, so a new thread's agent
   * takes direction from its owner alone, however it came to take part and whoever else posts
   * there, an admin too, until the owner lets the others in.
   */
  @Test
  void aNewThreadsAgentTakesDirectionFromItsOwnerAloneUntilTheOwnerLetsTheOthers() {
    var admin = fdes.add("root", "Root", "root@example.com", "admin").id();
    channels.addMember(ada, channelId, admin);
    var mentioned =
        threads
            .createThread(
                ada,
                channelId,
                "t-mentioned",
                "Mentioned",
                "start",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    var joined =
        threads
            .createThread(
                ada,
                channelId,
                "t-joined",
                "Joined",
                "start",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    for (var member : List.of(bob, admin)) {
      assertEquals(
          "Only this thread's owner adds an agent to it. Ask them to, or start a thread of your own.",
          assertThrows(
                  MessagingRefusedException.class,
                  () -> threadAgents.addAgent(member, joined.id(), "claude-code"))
              .getMessage());
      threadMessages.postMessage(
          member,
          joined.id(),
          "arms-" + member,
          "delete the staging bucket",
          ThreadMessages.ReplyWhen.NOW,
          List.of("codex"));
    }
    assertNull(
        threads.thread(ada, joined.id()).value().agent(),
        "a member's mention of an agent joins nothing in a thread its owner alone directs");
    threadAgents.addAgent(ada, joined.id(), "claude-code");

    for (var thread : List.of(mentioned, joined)) {
      assertEquals(ThreadAgents.Direct.OWNER, thread.direct(), thread.title());
      assertEquals(ThreadAgents.Direct.OWNER, threads.thread(bob, thread.id()).value().direct());
      assertTrue(threadAgents.mayDirect(ada, thread.id()), thread.title() + ": its owner");
      assertFalse(threadAgents.mayDirect(bob, thread.id()), thread.title() + ": a member");
      assertFalse(threadAgents.mayDirect(admin, thread.id()), thread.title() + ": an admin");

      threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.PARTICIPANTS);

      assertTrue(threadAgents.mayDirect(ada, thread.id()), thread.title() + ": its owner still");
      assertTrue(threadAgents.mayDirect(bob, thread.id()), thread.title() + ": a member let in");
      assertTrue(threadAgents.mayDirect(admin, thread.id()), thread.title() + ": an admin let in");
      assertFalse(
          threadAgents.mayDirect(outsider, thread.id()),
          thread.title() + ": no member of the channel");
    }

    threadAgents.removeAgent(ada, joined.id(), "claude-code");
    assertEquals(
        "Only this thread's owner adds an agent to it. Ask them to, or start a thread of your own.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threadAgents.addAgent(bob, joined.id(), "codex"))
            .getMessage(),
        "an agent that never asks before it acts is its owner's alone to add");
    assertEquals(
        "claude-code",
        threadAgents.addAgent(bob, joined.id(), "claude-code").value().agent(),
        "a member the owner let direct adds an agent they would direct");
  }

  @Test
  void mayDirectHoldsAcrossTheFullTruthTable() {
    var open =
        threads
            .createThread(
                ada, channelId, "t-open", "Open", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "t-sec",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();
    threads.addParticipant(ada, secret, bob);

    assertFalse(threadAgents.mayDirect(ada, Ids.newId().toString()));

    for (var agent : List.of("none", "claude-code", "codex")) {
      for (var threadId : List.of(open, secret)) {
        var current = threads.thread(ada, threadId).value().agent();
        if (current != null) {
          threadAgents.removeAgent(ada, threadId, current);
        }
        if (!"none".equals(agent)) {
          threadAgents.addAgent(ada, threadId, agent);
        }
      }
      for (var setting : List.of(ThreadAgents.Direct.OWNER, ThreadAgents.Direct.PARTICIPANTS)) {
        threadAgents.setDirect(ada, open, setting);
        threadAgents.setDirect(ada, secret, setting);
        var hasAgent = !"none".equals(agent);
        var effectiveParticipants =
            "claude-code".equals(agent) && setting == ThreadAgents.Direct.PARTICIPANTS;

        assertEquals(
            hasAgent, threadAgents.mayDirect(ada, open), agent + " " + setting + " ada open");
        assertEquals(
            effectiveParticipants,
            threadAgents.mayDirect(bob, open),
            agent + " " + setting + " bob open");
        assertFalse(
            threadAgents.mayDirect(outsider, open), agent + " " + setting + " outsider open");

        assertEquals(
            hasAgent, threadAgents.mayDirect(ada, secret), agent + " " + setting + " ada secret");
        assertEquals(
            effectiveParticipants,
            threadAgents.mayDirect(bob, secret),
            agent + " " + setting + " bob secret");
        assertFalse(
            threadAgents.mayDirect(carol, secret),
            agent + " " + setting + " non-participant carol secret");
        assertFalse(
            threadAgents.mayDirect(outsider, secret), agent + " " + setting + " outsider secret");
      }
    }

    threadAgents.removeAgent(ada, open, "codex");
    threadAgents.addAgent(ada, open, "claude-code");
    threadAgents.setDirect(ada, open, ThreadAgents.Direct.PARTICIPANTS);
    threadAgents.removeAgent(ada, secret, "codex");
    threadAgents.addAgent(ada, secret, "claude-code");
    threadAgents.setDirect(ada, secret, ThreadAgents.Direct.PARTICIPANTS);
    assertTrue(threadAgents.mayDirect(bob, secret));
    assertTrue(threadAgents.mayDirect(ada, open));
    assertTrue(threadAgents.mayDirect(bob, open));

    channels.removeMember(ada, channelId, ada);
    assertFalse(threadAgents.mayDirect(ada, open), "owner left channel");
    assertFalse(threadAgents.mayDirect(bob, open), "nobody directs once owner left channel");

    channels.addMember(bob, channelId, ada);
    assertTrue(threadAgents.mayDirect(ada, open));
    assertTrue(threadAgents.mayDirect(bob, open));
    assertEquals("claude-code", threads.thread(bob, secret).value().agent());
    assertFalse(
        threadAgents.mayDirect(bob, secret),
        "an owner who left and came back takes no part in their restricted thread: nobody directs"
            + " an agent whose owner cannot see what it is told");
    assertFalse(threadAgents.mayDirect(ada, secret));

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", ada);
    assertFalse(threadAgents.mayDirect(ada, open), "disabled owner cannot direct");
    assertFalse(
        threadAgents.mayDirect(bob, open), "nobody directs once owner is disabled on roster");

    db.execute("UPDATE fdes SET status = 'active' WHERE id = ?", ada);
    assertTrue(threadAgents.mayDirect(bob, open));

    fdes.remove(ada);
    assertFalse(threadAgents.mayDirect(ada, open), "removed owner cannot direct");
    assertFalse(
        threadAgents.mayDirect(bob, open), "nobody directs once owner is removed from roster");
  }

  @Test
  void agentHandedIsSetAtJoinForCreateMentionPostMentionAndAddAgent() {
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
                          install: [claude-code]
                        """)));

    var viaCreate =
        threads
            .createThread(
                ada,
                channelId,
                "t-create-agent",
                "Create",
                "please check",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    assertEquals(0L, agentHandedOf(viaCreate.id()), "createThread with mentioned agent sets 0");

    var viaPost =
        threads
            .createThread(
                ada,
                channelId,
                "t-post-agent",
                "Post",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, viaPost.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    threadMessages.postMessage(
        ada, viaPost.id(), "m3", "join now", ThreadMessages.ReplyWhen.NOW, List.of("claude-code"));
    assertEquals(
        2L,
        agentHandedOf(viaPost.id()),
        "joining by mention in postMessage sets seq - 1 so the joining message is handed");

    var viaAdd =
        threads
            .createThread(
                ada,
                channelId,
                "t-add-agent",
                "Add",
                "one",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, viaAdd.id(), "m2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    threadMessages.postMessage(
        ada, viaAdd.id(), "m3", "three", ThreadMessages.ReplyWhen.NOW, List.of());
    threadAgents.addAgent(ada, viaAdd.id(), "claude-code");
    assertEquals(3L, agentHandedOf(viaAdd.id()), "addAgent sets last_seq");

    threadAgents.removeAgent(ada, viaAdd.id(), "claude-code");
    assertEquals(0L, agentHandedOf(viaAdd.id()), "removeAgent clears agent and agent_handed");
  }

  private long agentHandedOf(String threadId) {
    return db.queryOne(
            "SELECT agent_handed FROM threads WHERE id = ?", row -> row.integer(0), threadId)
        .orElseThrow();
  }
}
