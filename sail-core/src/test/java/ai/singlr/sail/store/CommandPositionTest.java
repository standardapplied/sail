/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.function.LongSupplier;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Every messaging command answers the stream position of its own transaction. Another writer
 * commits a row to the log the moment each command's commit is published, before the command
 * returns, so a position read after the commit would count that row too.
 */
class CommandPositionTest {

  private Sqlite db;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private ThreadAgents threadAgents;
  private String ada;
  private String bob;
  private final List<Long> own = new ArrayList<>();

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    log = new StreamLog(db, (event, audience) -> anotherWriterCommitsAfter(event));
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    threadAgents = new ThreadAgents(db, log);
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
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void everyCommandAnswersThePositionItsOwnWritesLeftAndTheCurrentOneWhenItWroteNothing() {
    var channel = channels.createChannel(ada, "c-setup", "app").value().id();
    EnvironmentStoreTest.link(db, channel, "app");
    var open = thread(channel, "t-open", ThreadStore.Visibility.CHANNEL);
    var secret = thread(channel, "t-secret", ThreadStore.Visibility.RESTRICTED);
    threadMessages.postMessage(
        ada, open, "m-setup", "second", ThreadMessages.ReplyWhen.NOW, List.of());

    var commands = new LinkedHashMap<String, LongSupplier>();
    commands.put("createChannel", () -> channels.createChannel(ada, "c-1", "other").seq());
    commands.put("addMember", () -> channels.addMember(ada, channel, bob).seq());
    commands.put(
        "createThread",
        () ->
            threads
                .createThread(
                    ada, channel, "t-1", "One", "one", ThreadStore.Visibility.CHANNEL, List.of())
                .seq());
    commands.put(
        "postMessage",
        () ->
            threadMessages
                .postMessage(ada, open, "m-1", "third", ThreadMessages.ReplyWhen.NOW, List.of())
                .seq());
    commands.put("readThread", () -> channels.readThread(bob, open, 3L).seq());
    commands.put("readChannel", () -> channels.readChannel(bob, channel, log.position()).seq());
    commands.put("addParticipant", () -> threads.addParticipant(ada, open, bob).seq());
    commands.put("addParticipant restricted", () -> threads.addParticipant(ada, secret, bob).seq());
    commands.put("addAgent", () -> threadAgents.addAgent(ada, open, "claude-code").seq());
    commands.put(
        "setDirect",
        () -> threadAgents.setDirect(ada, open, ThreadAgents.Direct.PARTICIPANTS).seq());
    commands.put("removeAgent", () -> threadAgents.removeAgent(ada, open, "claude-code").seq());
    commands.put("removeParticipant", () -> threads.removeParticipant(ada, secret, bob).seq());
    commands.put("removeMember", () -> channels.removeMember(ada, channel, bob));

    commands.forEach(this::assertAnswersItsOwnPosition);
  }

  @Test
  void aPostSentAgainAnswersTheEventOfTheFirstPostAndThePositionAsItStands() {
    var channel = channels.createChannel(ada, "c-setup", "app").value().id();
    EnvironmentStoreTest.link(db, channel, "app");
    var open = thread(channel, "t-open", ThreadStore.Visibility.CHANNEL);
    own.clear();

    var first =
        threadMessages.postMessage(
            ada, open, "m-1", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(own.getFirst(), first.value().event(), "the cursor of its own message.added");
    assertEquals(first.value().event(), first.seq());
    assertEquals(
        first.value().event(),
        threadMessages.messages(ada, open, null, 1).value().messages().getFirst().event(),
        "a page reads the same cursor");

    threadMessages.postMessage(ada, open, "m-2", "third", ThreadMessages.ReplyWhen.NOW, List.of());
    var again =
        threadMessages.postMessage(
            ada, open, "m-1", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(first.value(), again.value(), "the first post, its event with it");
    assertEquals(log.position(), again.seq());
    assertTrue(again.seq() > again.value().event());
  }

  private void assertAnswersItsOwnPosition(String name, LongSupplier command) {
    own.clear();
    var before = log.position();
    var answered = command.getAsLong();
    assertTrue(own.size() >= 1, name + " writes to the stream");
    assertEquals(before + own.size(), own.getLast(), name + " appends from where the log stood");
    assertEquals(own.getLast(), answered, name + " answers the position of its own last event");
    assertEquals(before + 2L * own.size(), log.position(), name + ": the other writer's rows");

    own.clear();
    var current = log.position();
    assertEquals(current, command.getAsLong(), name + " again answers the current position");
    assertEquals(List.of(), own, name + " again writes nothing");
  }

  private String thread(String channel, String clientId, ThreadStore.Visibility visibility) {
    return threads
        .createThread(ada, channel, clientId, clientId, "first", visibility, List.of())
        .value()
        .id();
  }

  private void anotherWriterCommitsAfter(StreamLog.Event event) {
    own.add(event.seq());
    db.execute(
        "INSERT INTO stream_events (channel_id, thread_id, person_id, type, payload, at)"
            + " VALUES (?, NULL, NULL, ?, '{}', ?)",
        event.channelId(),
        StreamLog.EventType.CHANNEL_CHANGED.wire(),
        DateTimeUtils.now());
  }
}
