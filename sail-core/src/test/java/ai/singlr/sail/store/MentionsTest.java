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
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.MessagingMentionException.Why;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.stream.IntStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class MentionsTest {

  private Sqlite db;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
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
    channels.addMember(ada, channelId, bob);
    channels.addMember(ada, channelId, carol);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void channelAgentsAndDirectEffectiveFollowHarnessChatCapabilities() {
    assertEquals(List.of("claude-code", "codex"), ChannelAgents.offered(db, channelId));
    assertEquals(List.of(), ChannelAgents.offered(db, Ids.newId().toString()));
    assertFalse(ChannelAgents.ownerDirectsAlone("claude-code"));
    assertFalse(ChannelAgents.ownerDirectsAlone("antigravity"));
    assertTrue(ChannelAgents.ownerDirectsAlone("codex"));
    assertFalse(ChannelAgents.ownerDirectsAlone("no-such-harness"));
    assertFalse(ChannelAgents.ownerDirectsAlone(null));

    assertEquals(
        ThreadStore.Direct.PARTICIPANTS, ThreadStore.Direct.PARTICIPANTS.effective("claude-code"));
    assertEquals(
        ThreadStore.Direct.PARTICIPANTS, ThreadStore.Direct.PARTICIPANTS.effective("antigravity"));
    assertEquals(ThreadStore.Direct.OWNER, ThreadStore.Direct.PARTICIPANTS.effective("codex"));
    assertEquals(ThreadStore.Direct.OWNER, ThreadStore.Direct.OWNER.effective("claude-code"));
    assertEquals(ThreadStore.Direct.PARTICIPANTS, ThreadStore.Direct.PARTICIPANTS.effective(null));
  }

  @Test
  void mentionValidationCoversEveryWhyAndLeavesNothingWrittenOnRefusal() {
    var thread =
        threads
            .createThread(
                ada, channelId, "t1", "Work", "opening", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    channels.removeMember(ada, channelId, carol);
    var disabled = fdes.add("dis", "Disabled", null, "member").id();
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", disabled);
    var eventsBefore = ChannelStoreTest.eventCount(db);

    var tooMany =
        IntStream.range(0, MessagingLimits.MENTIONS_MAX + 1).mapToObj(i -> "u" + i).toList();
    assertMentionRefused(
        Why.TOO_MANY,
        "A message mentions at most 20 ids.",
        () ->
            threads.postMessage(
                ada, thread.id(), "m-too-many", "hi", ThreadStore.ReplyWhen.NOW, tooMany));

    assertMentionRefused(
        Why.UNKNOWN,
        "Mention 'bad/id' is unknown.",
        () ->
            threads.postMessage(
                ada, thread.id(), "m-bad-id", "hi", ThreadStore.ReplyWhen.NOW, List.of("bad/id")));

    for (var malformed : List.of("a".repeat(65), bob + "," + carol, bob + "\0", "", " " + bob)) {
      assertMentionRefused(
          Why.UNKNOWN,
          "Mention '" + malformed + "' is unknown.",
          () ->
              threads.postMessage(
                  ada, thread.id(), "m-bad", "hi", ThreadStore.ReplyWhen.NOW, List.of(malformed)));
    }

    assertMentionRefused(
        Why.DUPLICATE,
        "Mention '" + bob + "' appears more than once.",
        () ->
            threads.postMessage(
                ada, thread.id(), "m-dup", "hi", ThreadStore.ReplyWhen.NOW, List.of(bob, bob)));

    assertMentionRefused(
        Why.NOT_IN_CHANNEL,
        "Mention '" + outsider + "' is not in this channel.",
        () ->
            threads.postMessage(
                ada, thread.id(), "m-out", "hi", ThreadStore.ReplyWhen.NOW, List.of(outsider)));

    assertMentionRefused(
        Why.NOT_IN_CHANNEL,
        "Mention '" + carol + "' is not in this channel.",
        () ->
            threads.postMessage(
                ada, thread.id(), "m-left", "hi", ThreadStore.ReplyWhen.NOW, List.of(carol)));

    assertMentionRefused(
        Why.UNKNOWN,
        "Mention '" + disabled + "' is unknown.",
        () ->
            threads.postMessage(
                ada,
                thread.id(),
                "m-disabled",
                "hi",
                ThreadStore.ReplyWhen.NOW,
                List.of(disabled)));

    assertMentionRefused(
        Why.NOT_IN_CHANNEL,
        "Mention 'antigravity' is not in this channel.",
        () ->
            threads.postMessage(
                ada,
                thread.id(),
                "m-unoffered-harness",
                "hi",
                ThreadStore.ReplyWhen.NOW,
                List.of("antigravity")));

    assertMentionRefused(
        Why.UNKNOWN,
        "Mention 'fde_nobody' is unknown.",
        () ->
            threads.postMessage(
                ada,
                thread.id(),
                "m-unknown",
                "hi",
                ThreadStore.ReplyWhen.NOW,
                List.of("fde_nobody")));

    assertMentionRefused(
        Why.TOO_MANY,
        "A message mentions at most one agent.",
        () ->
            threads.postMessage(
                ada,
                thread.id(),
                "m-two-agents",
                "hi",
                ThreadStore.ReplyWhen.NOW,
                List.of("claude-code", "codex")));

    assertEquals("unknown", Why.UNKNOWN.wire());
    assertEquals("duplicate", Why.DUPLICATE.wire());
    assertEquals("not_in_channel", Why.NOT_IN_CHANNEL.wire());
    assertEquals("too_many", Why.TOO_MANY.wire());

    assertEquals(eventsBefore, ChannelStoreTest.eventCount(db));
    assertEquals(1, threads.messages(ada, thread.id(), null, null).value().messages().size());
  }

  @Test
  void mentioningAPersonInARestrictedThreadDoesNotAddThemAsAParticipant() {
    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "ts-1",
                "Private",
                "secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of(bob))
            .value();
    assertEquals(List.of(ada), secret.participants());
    var stored = threads.messages(ada, secret.id(), null, null).value();
    assertEquals(List.of(bob), stored.messages().getFirst().mentions());

    var posted =
        threads
            .postMessage(
                ada, secret.id(), "m2", "still private", ThreadStore.ReplyWhen.NOW, List.of(bob))
            .value();
    assertEquals(List.of(bob), posted.mentions());
    assertEquals(List.of(ada), threads.thread(ada, secret.id()).value().participants());
    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> threads.thread(bob, secret.id()))
            .getMessage());
  }

  @Test
  void mentioningAnAgentJoinsOnceEmitsExactEventsConflictsOnDifferentAgentAndRetryNeverReAdds() {
    var thread =
        threads
            .createThread(
                ada, channelId, "t1", "Work", "opening", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    assertNull(thread.agent());
    assertEquals(ThreadStore.Direct.PARTICIPANTS, thread.direct());

    var eventsBeforeJoin = ChannelStoreTest.eventCount(db);
    var joinPost =
        threads.postMessage(
            bob,
            thread.id(),
            "m-join",
            "please check",
            ThreadStore.ReplyWhen.NOW,
            List.of(ada, "claude-code"));
    assertTrue(joinPost.created());
    assertEquals(List.of(ada, "claude-code"), joinPost.value().mentions());
    assertEquals(eventsBeforeJoin + 3, ChannelStoreTest.eventCount(db));

    var events = ChannelStoreTest.readEvents(db);
    var msgEvent = events.get(events.size() - 3);
    var changedEvent = events.get(events.size() - 2);
    var readEvent = events.getLast();
    assertEquals("message.added", msgEvent.get("type"));
    assertNull(msgEvent.get("person_id"));
    assertEquals("thread.changed", changedEvent.get("type"));
    assertNull(changedEvent.get("person_id"));
    assertEquals("thread.read", readEvent.get("type"), "bob had not read the opening message");
    assertEquals(bob, readEvent.get("person_id"));
    @SuppressWarnings("unchecked")
    var readObj =
        (Map<String, Object>) YamlUtil.parseMap((String) readEvent.get("payload")).get("object");
    assertEquals(2, readObj.get("last_read_seq"));
    assertEquals(Map.of("id", channelId, "unread", false), readObj.get("channel"));
    assertEquals("claude-code", ((Map<?, ?>) readObj.get("agent")).get("id"));

    @SuppressWarnings("unchecked")
    var msgObj =
        (Map<String, Object>) YamlUtil.parseMap((String) msgEvent.get("payload")).get("object");
    assertEquals(List.of(ada, "claude-code"), msgObj.get("mentions"));

    @SuppressWarnings("unchecked")
    var changedObj =
        (Map<String, Object>) YamlUtil.parseMap((String) changedEvent.get("payload")).get("object");
    assertFalse(changedObj.containsKey("last_read_seq"));
    assertEquals(
        Map.of(
            "id",
            "claude-code",
            "for_person",
            ada,
            "direct",
            "participants",
            "direct_effective",
            "participants"),
        changedObj.get("agent"));
    @SuppressWarnings("unchecked")
    var lastObj = (Map<String, Object>) changedObj.get("last");
    assertEquals(2, lastObj.get("seq"));
    assertEquals("please check", lastObj.get("text"));

    var afterJoin = threads.thread(ada, thread.id()).value();
    assertEquals("claude-code", afterJoin.agent());
    assertEquals(msgEvent.get("seq"), afterJoin.activity());

    var eventsBeforeSame = ChannelStoreTest.eventCount(db);
    threads.postMessage(
        bob, thread.id(), "m-same", "again", ThreadStore.ReplyWhen.NOW, List.of("claude-code"));
    assertEquals(
        eventsBeforeSame + 1,
        ChannelStoreTest.eventCount(db),
        "mentioning the agent already in the thread emits message.added only");

    var eventsBeforeConflict = ChannelStoreTest.eventCount(db);
    assertEquals(
        "The thread already has Claude Code taking part; its owner takes it out first.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.postMessage(
                        bob,
                        thread.id(),
                        "m-conflict",
                        "bring codex",
                        ThreadStore.ReplyWhen.NOW,
                        List.of("codex")))
            .getMessage());
    assertEquals(eventsBeforeConflict, ChannelStoreTest.eventCount(db));
    assertEquals(3, threads.messages(ada, thread.id(), null, null).value().messages().size());

    threads.removeAgent(ada, thread.id(), "claude-code");
    assertNull(threads.thread(ada, thread.id()).value().agent());
    var eventsBeforeRetry = ChannelStoreTest.eventCount(db);
    var retried =
        threads.postMessage(
            bob,
            thread.id(),
            "m-join",
            "please check",
            ThreadStore.ReplyWhen.NOW,
            List.of(ada, "claude-code"));
    assertFalse(retried.created());
    assertEquals(joinPost.value(), retried.value());
    assertEquals(eventsBeforeRetry, ChannelStoreTest.eventCount(db));
    assertNull(
        threads.thread(ada, thread.id()).value().agent(),
        "a retried post never re-adds an agent the owner removed since");

    threads.addAgent(ada, thread.id(), "codex");
    assertEquals(
        joinPost.value(),
        threads
            .postMessage(
                bob,
                thread.id(),
                "m-join",
                "please check",
                ThreadStore.ReplyWhen.NOW,
                List.of(ada, "claude-code"))
            .value(),
        "a retried post is answered as it was even when another agent takes part now");
    assertEquals("codex", threads.thread(ada, thread.id()).value().agent());

    assertEquals(
        "Client id 'm-join' was already used for another message.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.postMessage(
                        bob,
                        thread.id(),
                        "m-join",
                        "please check",
                        ThreadStore.ReplyWhen.NOW,
                        List.of(ada)))
            .getMessage());
  }

  @Test
  void createThreadWithAgentMentionStartsWithAgentAndComparesMentionsOnRetry() {
    var eventsBefore = ChannelStoreTest.eventCount(db);
    var created =
        threads.createThread(
            ada,
            channelId,
            "ta-1",
            "With Agent",
            "start codex",
            ThreadStore.Visibility.CHANNEL,
            List.of("codex", bob));
    assertTrue(created.created());
    assertEquals("codex", created.value().agent());
    assertEquals(ThreadStore.Direct.PARTICIPANTS, created.value().direct());
    assertEquals(
        eventsBefore + 2,
        ChannelStoreTest.eventCount(db),
        "thread.added and message.added only, no thread.changed");

    var events = ChannelStoreTest.readEvents(db);
    var threadAdded = events.get(events.size() - 2);
    var messageAdded = events.getLast();
    assertEquals("thread.added", threadAdded.get("type"));
    assertEquals("message.added", messageAdded.get("type"));
    @SuppressWarnings("unchecked")
    var threadObj =
        (Map<String, Object>) YamlUtil.parseMap((String) threadAdded.get("payload")).get("object");
    assertEquals(
        Map.of(
            "id",
            "codex",
            "for_person",
            ada,
            "direct",
            "participants",
            "direct_effective",
            "owner"),
        threadObj.get("agent"));
    @SuppressWarnings("unchecked")
    var messageObj =
        (Map<String, Object>) YamlUtil.parseMap((String) messageAdded.get("payload")).get("object");
    assertEquals(List.of("codex", bob), messageObj.get("mentions"));

    threads.removeAgent(ada, created.value().id(), "codex");
    var eventsBeforeReplay = ChannelStoreTest.eventCount(db);
    var replay =
        threads.createThread(
            ada,
            channelId,
            "ta-1",
            "With Agent",
            "start codex",
            ThreadStore.Visibility.CHANNEL,
            List.of("codex", bob));
    assertFalse(replay.created());
    assertNull(replay.value().agent(), "retried create never re-adds removed agent");
    assertEquals(eventsBeforeReplay, ChannelStoreTest.eventCount(db));

    assertEquals(
        "Client id 'ta-1' was already used for another thread.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "ta-1",
                        "With Agent",
                        "start codex",
                        ThreadStore.Visibility.CHANNEL,
                        List.of(bob)))
            .getMessage());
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
                () -> threads.addAgent(bob, thread.id(), "antigravity"))
            .getMessage());

    var eventsBeforeAdd = ChannelStoreTest.eventCount(db);
    var added = threads.addAgent(bob, thread.id(), "claude-code");
    assertEquals("claude-code", added.value().agent());
    assertEquals(activityBefore, added.value().activity(), "addAgent does not move activity");
    assertEquals(eventsBeforeAdd + 1, ChannelStoreTest.eventCount(db));
    assertEquals("thread.changed", ChannelStoreTest.readEvents(db).getLast().get("type"));

    threads.addAgent(ada, thread.id(), "claude-code");
    assertEquals(
        eventsBeforeAdd + 1,
        ChannelStoreTest.eventCount(db),
        "adding the agent already present writes nothing");

    assertEquals(
        "The thread already has Claude Code taking part; its owner takes it out first.",
        assertThrows(
                MessagingConflictException.class, () -> threads.addAgent(ada, thread.id(), "codex"))
            .getMessage());

    assertEquals(
        "Only the thread's owner takes its agent out.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threads.removeAgent(bob, thread.id(), "claude-code"))
            .getMessage());
    assertEquals(
        "Only the thread's owner takes its agent out.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threads.removeAgent(bob, thread.id(), "not-present"))
            .getMessage(),
        "ownership is checked before anything about the agent");

    var eventsBeforeDirect = ChannelStoreTest.eventCount(db);
    assertEquals(
        "Only the thread's owner says who directs its agent.",
        assertThrows(
                MessagingRefusedException.class,
                () -> threads.setDirect(bob, thread.id(), ThreadStore.Direct.OWNER))
            .getMessage());
    assertEquals(
        "Direct setting is required.",
        assertThrows(
                IllegalArgumentException.class, () -> threads.setDirect(ada, thread.id(), null))
            .getMessage());

    threads.setDirect(ada, thread.id(), ThreadStore.Direct.PARTICIPANTS);
    assertEquals(eventsBeforeDirect, ChannelStoreTest.eventCount(db), "unchanged writes nothing");

    var ownerOnly = threads.setDirect(ada, thread.id(), ThreadStore.Direct.OWNER);
    assertEquals(ThreadStore.Direct.OWNER, ownerOnly.value().direct());
    assertEquals(activityBefore, ownerOnly.value().activity(), "setDirect does not move activity");
    assertEquals(eventsBeforeDirect + 1, ChannelStoreTest.eventCount(db));

    var eventsBeforeRemove = ChannelStoreTest.eventCount(db);
    var removedWrong = threads.removeAgent(ada, thread.id(), "codex");
    assertEquals("claude-code", removedWrong.value().agent());
    assertEquals(eventsBeforeRemove, ChannelStoreTest.eventCount(db));

    var removed = threads.removeAgent(ada, thread.id(), "claude-code");
    assertNull(removed.value().agent());
    assertEquals(
        ThreadStore.Direct.OWNER, removed.value().direct(), "direct survives agent removal");
    assertEquals(activityBefore, removed.value().activity(), "removeAgent does not move activity");
    assertEquals(eventsBeforeRemove + 1, ChannelStoreTest.eventCount(db));

    threads.removeAgent(ada, thread.id(), "claude-code");
    assertEquals(eventsBeforeRemove + 1, ChannelStoreTest.eventCount(db));

    var backToParticipants = threads.setDirect(ada, thread.id(), ThreadStore.Direct.PARTICIPANTS);
    assertNull(backToParticipants.value().agent());
    assertEquals(ThreadStore.Direct.PARTICIPANTS, backToParticipants.value().direct());
    var reAdded = threads.addAgent(ada, thread.id(), "claude-code");
    assertEquals(ThreadStore.Direct.PARTICIPANTS, reAdded.value().direct());

    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threads.addAgent(carol, thread.id(), "claude-code"))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threads.removeAgent(carol, thread.id(), "claude-code"))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threads.setDirect(carol, thread.id(), ThreadStore.Direct.OWNER))
            .getMessage());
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

    assertFalse(threads.mayDirect(ada, Ids.newId().toString()));

    for (var agent : List.of("none", "claude-code", "codex")) {
      for (var threadId : List.of(open, secret)) {
        var current = threads.thread(ada, threadId).value().agent();
        if (current != null) {
          threads.removeAgent(ada, threadId, current);
        }
        if (!"none".equals(agent)) {
          threads.addAgent(ada, threadId, agent);
        }
      }
      for (var setting : List.of(ThreadStore.Direct.OWNER, ThreadStore.Direct.PARTICIPANTS)) {
        threads.setDirect(ada, open, setting);
        threads.setDirect(ada, secret, setting);
        var hasAgent = !"none".equals(agent);
        var effectiveParticipants =
            "claude-code".equals(agent) && setting == ThreadStore.Direct.PARTICIPANTS;

        assertEquals(hasAgent, threads.mayDirect(ada, open), agent + " " + setting + " ada open");
        assertEquals(
            effectiveParticipants,
            threads.mayDirect(bob, open),
            agent + " " + setting + " bob open");
        assertFalse(threads.mayDirect(outsider, open), agent + " " + setting + " outsider open");

        assertEquals(
            hasAgent, threads.mayDirect(ada, secret), agent + " " + setting + " ada secret");
        assertEquals(
            effectiveParticipants,
            threads.mayDirect(bob, secret),
            agent + " " + setting + " bob secret");
        assertFalse(
            threads.mayDirect(carol, secret),
            agent + " " + setting + " non-participant carol secret");
        assertFalse(
            threads.mayDirect(outsider, secret), agent + " " + setting + " outsider secret");
      }
    }

    threads.removeAgent(ada, open, "codex");
    threads.addAgent(ada, open, "claude-code");
    threads.setDirect(ada, open, ThreadStore.Direct.PARTICIPANTS);
    threads.removeAgent(ada, secret, "codex");
    threads.addAgent(ada, secret, "claude-code");
    threads.setDirect(ada, secret, ThreadStore.Direct.PARTICIPANTS);
    assertTrue(threads.mayDirect(bob, secret));
    assertTrue(threads.mayDirect(ada, open));
    assertTrue(threads.mayDirect(bob, open));

    channels.removeMember(ada, channelId, ada);
    assertFalse(threads.mayDirect(ada, open), "owner left channel");
    assertFalse(threads.mayDirect(bob, open), "nobody directs once owner left channel");

    channels.addMember(bob, channelId, ada);
    assertTrue(threads.mayDirect(ada, open));
    assertTrue(threads.mayDirect(bob, open));
    assertEquals("claude-code", threads.thread(bob, secret).value().agent());
    assertFalse(
        threads.mayDirect(bob, secret),
        "an owner who left and came back takes no part in their restricted thread: nobody directs"
            + " an agent whose owner cannot see what it is told");
    assertFalse(threads.mayDirect(ada, secret));

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", ada);
    assertFalse(threads.mayDirect(ada, open), "disabled owner cannot direct");
    assertFalse(threads.mayDirect(bob, open), "nobody directs once owner is disabled on roster");

    db.execute("UPDATE fdes SET status = 'active' WHERE id = ?", ada);
    assertTrue(threads.mayDirect(bob, open));

    fdes.remove(ada);
    assertFalse(threads.mayDirect(ada, open), "removed owner cannot direct");
    assertFalse(threads.mayDirect(bob, open), "nobody directs once owner is removed from roster");
  }

  private static void assertMentionRefused(Why expectedWhy, String expectedMessage, Runnable call) {
    var thrown = assertThrows(MessagingMentionException.class, call::run);
    assertEquals(expectedWhy, thrown.why());
    assertEquals(expectedMessage, thrown.getMessage());
  }
}
