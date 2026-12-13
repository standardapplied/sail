/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;

/**
 * The world an inbox test runs in: Ada, Bob and Carol in one channel of a project whose agents are
 * Claude Code and Antigravity, the stores over one database with a clock the test moves, and what
 * they told.
 */
abstract class InboxWorld {

  static final Instant AT = Instant.parse("2026-12-12T09:00:00Z");
  final AtomicReference<Instant> clock = new AtomicReference<>(AT);
  final InboxHeard told = new InboxHeard();
  Sqlite db;
  StreamLog log;
  ChannelStore channels;
  ThreadStore threads;
  ThreadMessages messages;
  TurnStore turns;
  TaskStore tasks;
  InboxStore inbox;
  String ada;
  String bob;
  String carol;
  String channelId;
  private Clock savedClock;

  @BeforeEach
  void setUpWorld() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    log = new StreamLog(db, told);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    messages = new ThreadMessages(db, log);
    turns = new TurnStore(db, log);
    tasks = new TaskStore(db, log, clock::get);
    inbox = new InboxStore(db, log, clock::get);
    ada = new FdeStore(db).add("ada", "Ada", "ada@example.com", "admin").id();
    bob = new FdeStore(db).add("bob", "Bob", "bob@example.com", "member").id();
    carol = new FdeStore(db).add("carol", "Carol", "carol@example.com", "member").id();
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
    channels.addMember(ada, channelId, carol);
  }

  @AfterEach
  void tearDownWorld() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  ThreadStore.Thread plainThread(String clientId, ThreadStore.Visibility visibility) {
    return threads
        .createThread(ada, channelId, clientId, "Work", "start", visibility, List.of())
        .value();
  }

  /** Ada's post in {@code thread} mentioning {@code people}. */
  ThreadMessages.Message mention(
      ThreadStore.Thread thread, String clientId, String text, String... people) {
    return messages
        .postMessage(
            ada, thread.id(), clientId, text, ThreadMessages.ReplyWhen.NOW, List.of(people))
        .value();
  }

  List<InboxItem> items(String personId) {
    return inbox.page(personId, null, MessagingLimits.PAGE_MAX).value().items();
  }

  static InboxItem itemAbout(List<InboxItem> items, MessageId message) {
    return items.stream().filter(item -> message.equals(item.message())).findFirst().orElseThrow();
  }

  static TaskStore.Change change(Task.Stage stage, String accountable, String needs) {
    return new TaskStore.Change(stage, accountable, needs, null, null, null);
  }
}
