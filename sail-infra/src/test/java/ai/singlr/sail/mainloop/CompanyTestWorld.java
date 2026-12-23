/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;

/** Real SQLite-backed Sail company world for scoped socket and CLI tests. */
final class CompanyTestWorld implements AutoCloseable {

  static final Instant NOW = Instant.parse("2026-12-17T03:00:00Z");

  final Clock clock = Clock.fixed(NOW, ZoneOffset.UTC);
  final Sqlite db;
  final CompanyStores stores;
  final ChatStore chatStore;
  final TurnStore turnStore;
  final String adaId;
  final String bobId;
  final String opsChannelId;
  final String engChannelId;
  final String restrictedChannelId;
  final String mainThreadId;
  final String otherThreadId;
  final String restrictedThreadInOpsId;
  final String restrictedChannelThreadId;
  final String chatSessionId;

  CompanyTestWorld(Path tempDir) {
    this.db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();

    var streamLog = new StreamLog(db, (event, audience) -> {});
    var fdes = new FdeStore(db);
    var channels = new ChannelStore(db, streamLog);
    var threads = new ThreadStore(db, streamLog);
    var messages = new ThreadMessages(db, streamLog);
    var taskStore = new TaskStore(db, streamLog, clock);
    var taskBoard = new TaskBoard(db, streamLog);
    var inboxStore = new InboxStore(db, streamLog, clock);
    this.chatStore = new ChatStore(db);
    this.turnStore = new TurnStore(db, streamLog);
    this.stores =
        new CompanyStores(
            channels,
            threads,
            messages,
            taskStore,
            taskBoard,
            inboxStore,
            turnStore.asks(),
            clock,
            new RoutineGrantStore(db, clock));

    this.adaId = fdes.add("ada", "Ada Lovelace", "ada@standardapplied.com", "admin").id();
    this.bobId = fdes.add("bob", "Bob Colleague", "bob@standardapplied.com", "member").id();

    this.opsChannelId = channels.createChannel(adaId, "ch-ops", "ops").value().id();
    channels.addMember(adaId, opsChannelId, bobId);

    this.engChannelId = channels.createChannel(adaId, "ch-eng", "eng").value().id();
    channels.addMember(adaId, engChannelId, bobId);

    this.restrictedChannelId =
        channels.createChannel(bobId, "ch-exec", "exec-restricted").value().id();
    this.restrictedChannelThreadId =
        threads
            .createThread(
                bobId,
                restrictedChannelId,
                "t-secret",
                "Secret M&A Memo",
                "Confidential board discussion",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    taskStore.put(
        bobId,
        restrictedChannelThreadId,
        new TaskStore.Change(null, bobId, null, null, null, null));

    this.mainThreadId =
        threads
            .createThread(
                adaId,
                opsChannelId,
                "t-main",
                "Chief of Staff Desk",
                "Morning desk initialized.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    taskStore.put(adaId, mainThreadId, new TaskStore.Change(null, adaId, null, null, null, null));

    this.otherThreadId =
        threads
            .createThread(
                bobId,
                opsChannelId,
                "t-other",
                "Release Checklist",
                "Verify staging metrics before deploy.",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    taskStore.put(bobId, otherThreadId, new TaskStore.Change(null, bobId, null, null, null, null));

    this.restrictedThreadInOpsId =
        threads
            .createThread(
                bobId,
                opsChannelId,
                "t-private-ops",
                "Bob Private Notes",
                "Only Bob can see this restricted thread.",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();

    this.chatSessionId = openTurn(adaId, mainThreadId);
  }

  CompanyActionScope scope(ApprovalPolicy policy, int spawnDepth) {
    return new CompanyActionScope(
        mainThreadId,
        opsChannelId,
        adaId,
        chatSessionId,
        policy,
        spawnDepth,
        CompanyActionScope.DEFAULT_MAX_CHILDREN_PER_RUN,
        java.util.Set.of(mainThreadId),
        null,
        null,
        null,
        true,
        true);
  }

  private String openTurn(String ownerId, String threadId) {
    var harnessName = "claude-code";
    var sessionId = "chat-" + Ids.newId();
    chatStore.open(
        new ChatStore.Chat(
            sessionId,
            ownerId,
            "app",
            "main",
            harnessName,
            "default",
            false,
            null,
            false,
            false,
            0,
            clock.instant(),
            null,
            threadId));
    db.transaction(
        () -> {
          db.execute(
              "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at)"
                  + " VALUES (?1, ?2, 0, ?3)",
              threadId,
              harnessName,
              clock.instant().toEpochMilli());
          db.execute("UPDATE threads SET agent = ?1 WHERE id = ?2", harnessName, threadId);
        });
    var lastSeq = stores.threads().thread(ownerId, threadId).value().last().seq();
    turnStore
        .claim(threadId, harnessName, sessionId, 0L, lastSeq)
        .orElseThrow(() -> new IllegalStateException("Could not open test turn"));
    return sessionId;
  }

  @Override
  public void close() {
    db.close();
  }
}
