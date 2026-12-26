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
  void channelAgentsAndDirectEffectiveFollowHarnessChatCapabilities() {
    assertEquals(List.of("claude-code", "codex"), ChannelAgents.offered(db, channelId));
    assertEquals(List.of(), ChannelAgents.offered(db, Ids.newId().toString()));
    assertFalse(ChannelAgents.ownerDirectsAlone("claude-code"));
    assertFalse(ChannelAgents.ownerDirectsAlone("antigravity"));
    assertTrue(ChannelAgents.ownerDirectsAlone("codex"));
    assertTrue(ChannelAgents.ownerDirectsAlone("no-such-harness"));
    assertFalse(ChannelAgents.ownerDirectsAlone(null));

    assertEquals(
        ThreadAgents.Direct.PARTICIPANTS,
        ThreadAgents.Direct.PARTICIPANTS.effective("claude-code"));
    assertEquals(
        ThreadAgents.Direct.PARTICIPANTS,
        ThreadAgents.Direct.PARTICIPANTS.effective("antigravity"));
    assertEquals(ThreadAgents.Direct.OWNER, ThreadAgents.Direct.PARTICIPANTS.effective("codex"));
    assertEquals(ThreadAgents.Direct.OWNER, ThreadAgents.Direct.OWNER.effective("claude-code"));
    assertEquals(
        ThreadAgents.Direct.PARTICIPANTS, ThreadAgents.Direct.PARTICIPANTS.effective(null));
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
            threadMessages.postMessage(
                ada, thread.id(), "m-too-many", "hi", ThreadMessages.ReplyWhen.NOW, tooMany));

    assertMentionRefused(
        Why.UNKNOWN,
        "That person or agent is not available here.",
        () ->
            threadMessages.postMessage(
                ada,
                thread.id(),
                "m-bad-id",
                "hi",
                ThreadMessages.ReplyWhen.NOW,
                List.of("bad/id")));

    for (var malformed : List.of("a".repeat(65), bob + "," + carol, bob + "\0", "", " " + bob)) {
      assertMentionRefused(
          Why.UNKNOWN,
          "That person or agent is not available here.",
          () ->
              threadMessages.postMessage(
                  ada,
                  thread.id(),
                  "m-bad",
                  "hi",
                  ThreadMessages.ReplyWhen.NOW,
                  List.of(malformed)));
    }

    assertMentionRefused(
        Why.DUPLICATE,
        "Mention '" + bob + "' appears more than once.",
        () ->
            threadMessages.postMessage(
                ada, thread.id(), "m-dup", "hi", ThreadMessages.ReplyWhen.NOW, List.of(bob, bob)));

    assertMentionRefused(
        Why.NOT_IN_CHANNEL,
        "Mention '" + outsider + "' is not in this channel.",
        () ->
            threadMessages.postMessage(
                ada, thread.id(), "m-out", "hi", ThreadMessages.ReplyWhen.NOW, List.of(outsider)));

    assertMentionRefused(
        Why.NOT_IN_CHANNEL,
        "Mention '" + carol + "' is not in this channel.",
        () ->
            threadMessages.postMessage(
                ada, thread.id(), "m-left", "hi", ThreadMessages.ReplyWhen.NOW, List.of(carol)));

    assertMentionRefused(
        Why.UNKNOWN,
        "That person or agent is not available here.",
        () ->
            threadMessages.postMessage(
                ada,
                thread.id(),
                "m-disabled",
                "hi",
                ThreadMessages.ReplyWhen.NOW,
                List.of(disabled)));

    assertMentionRefused(
        Why.NOT_IN_CHANNEL,
        "Mention 'antigravity' is not in this channel.",
        () ->
            threadMessages.postMessage(
                ada,
                thread.id(),
                "m-unoffered-harness",
                "hi",
                ThreadMessages.ReplyWhen.NOW,
                List.of("antigravity")));

    assertMentionRefused(
        Why.UNKNOWN,
        "That person or agent is not available here.",
        () ->
            threadMessages.postMessage(
                ada,
                thread.id(),
                "m-unknown",
                "hi",
                ThreadMessages.ReplyWhen.NOW,
                List.of("fde_nobody")));

    assertEquals("unknown", Why.UNKNOWN.wire());
    assertEquals("duplicate", Why.DUPLICATE.wire());
    assertEquals("not_in_channel", Why.NOT_IN_CHANNEL.wire());
    assertEquals("too_many", Why.TOO_MANY.wire());

    assertEquals(eventsBefore, ChannelStoreTest.eventCount(db));
    assertEquals(
        1, threadMessages.messages(ada, thread.id(), null, null).value().messages().size());

    var twoAgents =
        threadMessages.postMessage(
            ada,
            thread.id(),
            "m-two-agents",
            "hi both",
            ThreadMessages.ReplyWhen.NOW,
            List.of("claude-code", "codex"));
    assertEquals(List.of("claude-code", "codex"), twoAgents.value().mentions());
    var withBoth = threads.thread(ada, thread.id()).value();
    assertEquals("codex", withBoth.agent());
    assertEquals(List.of("claude-code", "codex"), withBoth.agents());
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
    var stored = threadMessages.messages(ada, secret.id(), null, null).value();
    assertEquals(List.of(bob), stored.messages().getFirst().mentions());

    var posted =
        threadMessages
            .postMessage(
                ada, secret.id(), "m2", "still private", ThreadMessages.ReplyWhen.NOW, List.of(bob))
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
    assertEquals(ThreadAgents.Direct.OWNER, thread.direct());
    threadAgents.setDirect(ada, thread.id(), ThreadAgents.Direct.PARTICIPANTS);

    var eventsBeforeJoin = ChannelStoreTest.eventCount(db);
    var joinPost =
        threadMessages.postMessage(
            bob,
            thread.id(),
            "m-join",
            "please check",
            ThreadMessages.ReplyWhen.NOW,
            List.of(ada, "claude-code"));
    assertTrue(joinPost.created());
    assertEquals(List.of(ada, "claude-code"), joinPost.value().mentions());
    assertEquals(eventsBeforeJoin + 6, ChannelStoreTest.eventCount(db));

    var events = ChannelStoreTest.readEvents(db);
    var msgEvent = events.get(events.size() - 6);
    var changedEvent = events.get(events.size() - 5);
    var readEvent = events.get(events.size() - 4);
    var inboxEvent = events.get(events.size() - 3);
    assertEquals("inbox.added", inboxEvent.get("type"), "Ada is mentioned");
    assertEquals(ada, inboxEvent.get("person_id"));
    assertEquals("counts.changed", events.get(events.size() - 2).get("type"));
    assertEquals("counts.changed", events.getLast().get("type"));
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
    threadMessages.postMessage(
        bob, thread.id(), "m-same", "again", ThreadMessages.ReplyWhen.NOW, List.of("claude-code"));
    assertEquals(
        eventsBeforeSame + 1,
        ChannelStoreTest.eventCount(db),
        "mentioning the agent already in the thread emits message.added only");

    var secondAgentPost =
        threadMessages.postMessage(
            ada,
            thread.id(),
            "m-second-agent",
            "bring codex",
            ThreadMessages.ReplyWhen.NOW,
            List.of("codex"));
    assertTrue(secondAgentPost.created());
    assertEquals(
        List.of("claude-code", "codex"), threads.thread(ada, thread.id()).value().agents());
    assertEquals("codex", threads.thread(ada, thread.id()).value().agent());
    assertEquals(
        4, threadMessages.messages(ada, thread.id(), null, null).value().messages().size());

    threadAgents.removeAgent(ada, thread.id(), "codex");
    assertEquals("claude-code", threads.thread(ada, thread.id()).value().agent());
    threadAgents.removeAgent(ada, thread.id(), "claude-code");
    assertNull(threads.thread(ada, thread.id()).value().agent());
    var eventsBeforeRetry = ChannelStoreTest.eventCount(db);
    var retried =
        threadMessages.postMessage(
            bob,
            thread.id(),
            "m-join",
            "please check",
            ThreadMessages.ReplyWhen.NOW,
            List.of(ada, "claude-code"));
    assertFalse(retried.created());
    assertEquals(joinPost.value(), retried.value());
    assertEquals(eventsBeforeRetry, ChannelStoreTest.eventCount(db));
    assertNull(
        threads.thread(ada, thread.id()).value().agent(),
        "a retried post never re-adds an agent the owner removed since");

    threadAgents.addAgent(ada, thread.id(), "codex");
    assertEquals(
        joinPost.value(),
        threadMessages
            .postMessage(
                bob,
                thread.id(),
                "m-join",
                "please check",
                ThreadMessages.ReplyWhen.NOW,
                List.of(ada, "claude-code"))
            .value(),
        "a retried post is answered as it was even when another agent takes part now");
    assertEquals("codex", threads.thread(ada, thread.id()).value().agent());

    assertEquals(
        "Client id 'm-join' was already used for another message.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threadMessages.postMessage(
                        bob,
                        thread.id(),
                        "m-join",
                        "please check",
                        ThreadMessages.ReplyWhen.NOW,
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
    assertEquals(ThreadAgents.Direct.OWNER, created.value().direct());
    assertEquals(
        eventsBefore + 5,
        ChannelStoreTest.eventCount(db),
        "thread.added, message.added, Bob's inbox.added, and two counts.changed, no thread.changed");

    var events = ChannelStoreTest.readEvents(db);
    var threadAdded = events.get(events.size() - 5);
    var messageAdded = events.get(events.size() - 4);
    var inboxAdded = events.get(events.size() - 3);
    assertEquals("inbox.added", inboxAdded.get("type"));
    assertEquals(bob, inboxAdded.get("person_id"));
    assertEquals("counts.changed", events.get(events.size() - 2).get("type"));
    assertEquals("counts.changed", events.getLast().get("type"));
    assertEquals("thread.added", threadAdded.get("type"));
    assertEquals("message.added", messageAdded.get("type"));
    @SuppressWarnings("unchecked")
    var threadObj =
        (Map<String, Object>) YamlUtil.parseMap((String) threadAdded.get("payload")).get("object");
    assertEquals(
        Map.of("id", "codex", "for_person", ada, "direct", "owner", "direct_effective", "owner"),
        threadObj.get("agent"));
    @SuppressWarnings("unchecked")
    var messageObj =
        (Map<String, Object>) YamlUtil.parseMap((String) messageAdded.get("payload")).get("object");
    assertEquals(List.of("codex", bob), messageObj.get("mentions"));

    threadAgents.removeAgent(ada, created.value().id(), "codex");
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

  private static void assertMentionRefused(Why expectedWhy, String expectedMessage, Runnable call) {
    var thrown = assertThrows(MessagingMentionException.class, call::run);
    assertEquals(expectedWhy, thrown.why());
    assertEquals(expectedMessage, thrown.getMessage());
  }
}
