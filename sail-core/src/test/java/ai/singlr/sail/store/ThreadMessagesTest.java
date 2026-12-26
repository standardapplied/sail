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
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class ThreadMessagesTest {

  private static final Instant AT = Instant.parse("2026-12-08T12:00:00Z");

  private Sqlite db;
  private FdeStore fdes;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private List<StreamLog.Event> published;
  private List<StreamLog.Audience> told;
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
    told = new ArrayList<>();
    log =
        new StreamLog(
            db,
            (event, audience) -> {
              published.add(event);
              told.add(audience);
            });
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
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

  @Test
  void postMessageIsDenseIdempotentConflictsOnMismatchAndSupportsBothReplyWhenModes() {
    var thread =
        threads
            .createThread(
                ada, channelId, "t1", "Work", "opening", ThreadStore.Visibility.CHANNEL, List.of())
            .value();

    var m2Result =
        threadMessages.postMessage(
            bob, thread.id(), "m-2", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    assertTrue(m2Result.created());
    var m2 = m2Result.value();
    assertEquals(new MessageId(thread.id(), 2L), m2.id());
    assertEquals(2L, m2.seq());
    assertEquals(ThreadMessages.ReplyWhen.NOW, m2.replyWhen());

    var m3Result =
        threadMessages.postMessage(
            ada, thread.id(), "m-3", "third", ThreadMessages.ReplyWhen.AFTER_THIS_STEP, List.of());
    assertTrue(m3Result.created());
    var m3 = m3Result.value();
    assertEquals(new MessageId(thread.id(), 3L), m3.id());
    assertEquals(3L, m3.seq());
    assertEquals(ThreadMessages.ReplyWhen.AFTER_THIS_STEP, m3.replyWhen());

    var eventsBeforeReplay = eventCount();
    var m3Replay =
        threadMessages.postMessage(
            ada, thread.id(), "m-3", "third", ThreadMessages.ReplyWhen.AFTER_THIS_STEP, List.of());
    assertFalse(m3Replay.created());
    assertEquals(m3, m3Replay.value());
    assertEquals(eventsBeforeReplay, eventCount());

    var conflict = "Client id 'm-3' was already used for another message.";
    assertEquals(
        conflict,
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threadMessages.postMessage(
                        ada,
                        thread.id(),
                        "m-3",
                        "edited",
                        ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                        List.of()))
            .getMessage());
    assertEquals(
        conflict,
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threadMessages.postMessage(
                        ada, thread.id(), "m-3", "third", ThreadMessages.ReplyWhen.NOW, List.of()))
            .getMessage());
    var bobs =
        threadMessages.postMessage(
            bob, thread.id(), "m-3", "third", ThreadMessages.ReplyWhen.AFTER_THIS_STEP, List.of());
    assertTrue(bobs.created(), "a client id is its own author's: another's is no clash");
    assertEquals(4L, bobs.value().seq());
    assertEquals(
        "Reply when is required.",
        assertThrows(
                IllegalArgumentException.class,
                () -> threadMessages.postMessage(ada, thread.id(), "m-4", "x", null, List.of()))
            .getMessage());
  }

  @Test
  void aNoteInARestrictedThreadNobodyTakesPartInAnyMoreIsToldToNobody() {
    var thread = createAgentThread("t-emptied", "claude-code", ThreadStore.Visibility.RESTRICTED);
    channels.removeMember(ada, channelId, ada);
    told.clear();

    threadMessages.note(thread.id(), "claude-code", "Its owner left.").orElseThrow();

    assertEquals(List.of(List.of()), told.stream().map(StreamLog.Audience::participants).toList());
  }

  @Test
  void noteWritesAgentAuthoredNoteOutsideATurnAndReturnsEmptyWhenThreadGone() {
    var thread = createAgentThread("t-note", "claude-code", ThreadStore.Visibility.CHANNEL);
    published.clear();

    var posted = threadMessages.note(thread.id(), "claude-code", "No workspace.").orElseThrow();
    assertEquals(2L, posted.seq());
    assertEquals(ThreadMessages.MessageKind.NOTE, posted.kind());
    assertEquals("claude-code", posted.authorId());
    assertEquals("No workspace.", posted.text());
    assertNotNull(posted.clientId());
    assertNull(posted.turn());
    assertEquals(2, published.size());
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, published.getFirst().type());
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, published.get(1).type());
    var noteWire = objectOf(published.getFirst());
    assertEquals(posted.clientId(), noteWire.get("client_id"));
    assertFalse(noteWire.containsKey("turn_id"));
    assertEquals(1L, threads.thread(ada, thread.id()).value().lastReadSeq());

    var second =
        threadMessages.note(thread.id(), "claude-code", "Still no workspace.").orElseThrow();
    assertNotNull(second.clientId());
    assertNotEquals(posted.clientId(), second.clientId());
    var listed = threadMessages.messages(ada, thread.id(), null, 10).value().messages().reversed();
    assertEquals(posted.clientId(), listed.get(1).clientId());
    assertEquals(second.clientId(), listed.get(2).clientId());

    assertEquals(
        Optional.empty(), threadMessages.note(Ids.newId().toString(), "claude-code", "gone"));
  }

  private long eventCount() {
    return ChannelStoreTest.eventCount(db);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(StreamLog.Event event) {
    return (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
  }
}
