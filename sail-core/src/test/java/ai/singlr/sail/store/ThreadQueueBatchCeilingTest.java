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
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** Verifies batched {@link ThreadQueue#forThreads} executes O(1) SQL statements without N+1. */
class ThreadQueueBatchCeilingTest {

  private Sqlite db;
  private StreamLog streamLog;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private ThreadQueue queue;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-20T12:00:00Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    messages = new ThreadMessages(db, streamLog);
    queue = new ThreadQueue(db, streamLog);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void forThreadsBatchesLaggingQueuesInConstantSqlStatementsRegardlessOfThreadCount() {
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1),"
            + "        ('fde_bob', 'bob', 'Bob', 'bob@example.com', 'member', 'active', 1)");
    Acting.system(
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: app\nagent:\n  type: claude-code\n  install: [claude-code,"
                            + " codex]\n")));
    var channelId = channels.createChannel("fde_ada", "ch-q", "app").value().id();
    db.execute(
        "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'app')", channelId);
    channels.addMember("fde_ada", channelId, "fde_bob");

    var threadIds = new ArrayList<String>();
    for (int i = 0; i < 25; i++) {
      var threadId =
          threads
              .createThread(
                  "fde_ada",
                  channelId,
                  "thr-q-" + i,
                  "Thread " + i,
                  "Start @claude-code",
                  ThreadStore.Visibility.CHANNEL,
                  List.of("claude-code"))
              .value()
              .id();
      threadIds.add(threadId);
      // Open turn on claude-code (handed through seq 1), then queue codex via owner mention.
      db.execute(
          "INSERT INTO chat_sessions"
              + " (id, opener, project, workspace, harness, mode, inside, created_at, thread_id,"
              + " owner_agent)"
              + " VALUES (?1, 'fde_ada', 'app', 'ws', 'claude-code', 'default', 0, 100, ?2,"
              + " 'claude-code')",
          "sess-" + i,
          threadId);
      db.execute(
          "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to,"
              + " first_item, since) VALUES (?1, 1, 'claude-code', ?2, 0, 1, 1, 100)",
          threadId,
          "sess-" + i);
      db.execute(
          "UPDATE thread_agents SET handed = 1 WHERE thread_id = ?1 AND agent = 'claude-code'",
          threadId);
      messages.postMessage(
          "fde_ada",
          threadId,
          "msg-q-" + i,
          "@codex please check build " + i,
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of("codex"));
    }

    var beforeOne = db.statements();
    var single = queue.forThreads(List.of(threadIds.getFirst()));
    var statementsOne = db.statements() - beforeOne;
    assertEquals(1, single.size());
    assertEquals(
        List.of("codex"),
        single.get(threadIds.getFirst()).stream().map(ThreadQueue.Entry::agent).toList());

    var beforeAll = db.statements();
    var all = queue.forThreads(threadIds);
    var statementsAll = db.statements() - beforeAll;

    assertEquals(25, all.size(), "every lagging thread returns its queued agent");
    assertEquals(
        statementsOne,
        statementsAll,
        "25 lagging threads must execute the exact same O(1) SQL statement count as 1");
    assertTrue(
        statementsAll <= 4L,
        "expected BEGIN + 2 batched queries + COMMIT = 4 statements, got " + statementsAll);
    for (int i = 0; i < 25; i++) {
      var entries = all.get(threadIds.get(i));
      assertEquals(1, entries.size());
      assertEquals("codex", entries.getFirst().agent());
      assertEquals("fde_ada", entries.getFirst().author());
    }

    // Edge cases: removed author, owner_acts=false, and TURN_WAITING_MAX parity with TurnStore.
    var edgeThread = threadIds.getFirst();
    // Insert 500 agent-reply messages after the owner's queued message (seq 2): both TurnStore
    // waiting window and ThreadQueue must drop seq 2 beyond TURN_WAITING_MAX (500).
    db.transaction(
        () -> {
          for (int k = 0; k < MessagingLimits.TURN_WAITING_MAX; k++) {
            var seq = 3L + k;
            db.execute(
                "INSERT INTO messages (thread_id, seq, author_id, kind, text, client_id, at, event,"
                    + " turn) VALUES (?1, ?2, 'claude-code', 'text', 'reply', ?3, 200, ?4, 1)",
                edgeThread,
                seq,
                "agent-r-" + k,
                1000L + k);
          }
          db.execute(
              "UPDATE threads SET last_seq = ?1 WHERE id = ?2",
              2L + MessagingLimits.TURN_WAITING_MAX,
              edgeThread);
        });
    assertTrue(
        queue.forThreads(List.of(edgeThread)).isEmpty(),
        "messages beyond TURN_WAITING_MAX window must not stay queued");

    // Owner leaving channel disables queueing across remaining threads (OWNER_ACTS = false).
    channels.removeMember("fde_ada", channelId, "fde_ada");
    assertTrue(
        queue.forThreads(threadIds).isEmpty(),
        "threads whose owner no longer acts must return empty queue");
  }
}
