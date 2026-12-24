/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineSummaries;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadQueue;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnItems;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** End-to-end API, store, and SSE tests for Mac Claude's phone thread row asks (N1–N5). */
class N1ToN5PhoneThreadRowsTest {

  private static final Instant START = Instant.parse("2026-12-23T08:00:00Z");

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void n1DoingUpdatesOnlyOnTopLevelStepChangeAndIsBoundedTo80Chars() throws Exception {
    try (var bench =
            new ThreadBench(
                tempDir,
                duration -> {
                  throw new InterruptedException("sync words");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var channelId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "n1-ch", "name", "n1-work"))
                      .body())
              .get("id")
              .toString();

      var created =
          YamlUtil.parseMap(
              http.send(
                      "POST",
                      "/v1/channels/" + channelId + "/threads",
                      sam,
                      Map.of(
                          "client_id",
                          "n1-thread",
                          "title",
                          "Run suites",
                          "text",
                          "Run all checks",
                          "visibility",
                          "channel",
                          "agent",
                          "none"))
                  .body());
      var threadId = created.get("id").toString();
      bench.stores.db().execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", threadId);
      bench
          .stores
          .db()
          .execute(
              "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at, agent_kind)"
                  + " VALUES (?1, 'claude-code', 0, 1, 'harness')",
              threadId);
      var session = Ids.newId().toString();
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  session,
                  bench.samId,
                  "acme",
                  "main",
                  "claude-code",
                  "default",
                  false,
                  null,
                  false,
                  false,
                  0L,
                  START,
                  null,
                  threadId));
      bench.turnStore.claim(threadId, "claude-code", session, 0L, 1L).orElseThrow();
      bench.turns.tap().track(session);

      var eventsBefore = bench.stores.streamLog().position();
      // Streaming words must never set doing or emit thread.changed.
      bench.turns.tap().said(session, new ChatItem.Text(null, "Working on it...", true, false));
      assertEquals(eventsBefore, bench.stores.streamLog().position());

      // Subagent tool call (under != null) must not overwrite top-level doing.
      bench
          .turns
          .tap()
          .told(
              session,
              new ChatItem.Tool(
                  "sub-1", "t1", ChatItem.ToolKind.COMMAND, "subagent work", null, false),
              2L);
      assertEquals(eventsBefore, bench.stores.streamLog().position());

      // Top-level tool call sets doing (bounded to 80 chars, newlines flattened) and emits
      // thread.changed.
      var longDesc =
          "Running\n  the full terminal integration suites with extra detail that exceeds eighty characters easily!!";
      bench
          .turns
          .tap()
          .told(
              session,
              new ChatItem.Tool(null, "t2", ChatItem.ToolKind.COMMAND, longDesc, null, false),
              3L);
      var afterFirstTool = bench.stores.streamLog().position();
      assertTrue(afterFirstTool > eventsBefore);

      // Identical label is a no-op (no duplicate thread.changed).
      bench
          .turns
          .tap()
          .told(
              session,
              new ChatItem.Tool(null, "t3", ChatItem.ToolKind.COMMAND, longDesc, null, false),
              4L);
      assertEquals(afterFirstTool, bench.stores.streamLog().position());

      var list =
          YamlUtil.parseMap(
              http.send("GET", "/v1/channels/" + channelId + "/threads", sam, null).body());
      var rows = (List<Map<String, Object>>) list.get("threads");
      var turn = (Map<String, Object>) rows.getFirst().get("turn");
      var doing = (String) turn.get("doing");
      assertNotNull(doing);
      assertEquals(MessagingLimits.DOING_MAX, doing.length());
      assertFalse(doing.contains("\n"));
      assertTrue(doing.startsWith("Running the full terminal integration suites"));

      // Blank tool words fall back to tool kind name; Helios explicit turn update works too.
      bench
          .turns
          .tap()
          .told(
              session,
              new ChatItem.Tool(null, "t4", ChatItem.ToolKind.READ, "  ", null, false),
              5L);
      var readRow =
          YamlUtil.parseMap(http.send("GET", "/v1/threads/" + threadId, sam, null).body());
      assertEquals("read", ((Map<String, Object>) readRow.get("turn")).get("doing"));

      TurnItems.updateDoingForThread(
          bench.stores.db(),
          bench.stores.streamLog(),
          threadId,
          1L,
          "Helios step",
          START.plusSeconds(10));
      var heliosRow =
          YamlUtil.parseMap(http.send("GET", "/v1/threads/" + threadId, sam, null).body());
      assertEquals("Helios step", ((Map<String, Object>) heliosRow.get("turn")).get("doing"));

      // Blank/empty updates and null-kind tools are safely ignored.
      var beforeBlank = bench.stores.streamLog().position();
      bench
          .turns
          .tap()
          .told(session, new ChatItem.Tool(null, "t-null", null, null, null, false), 6L);
      TurnItems.updateDoing(bench.stores.db(), bench.stores.streamLog(), "", "x", START);
      TurnItems.updateDoing(bench.stores.db(), bench.stores.streamLog(), session, "   ", START);
      TurnItems.updateDoingForThread(
          bench.stores.db(), bench.stores.streamLog(), threadId, 1L, " \t ", START);
      assertEquals(beforeBlank, bench.stores.streamLog().position());
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void n2AskCarriesByAndSummaryForPlainQuestionsAndStructuredApprovals() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-n2", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      var threadId = createThread(fixture, channelId, ada.token(), "th-n2", "Release");
      fixture.db().execute("UPDATE threads SET agent = 'codex' WHERE id = ?1", threadId);
      fixture
          .db()
          .execute(
              "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at, agent_kind)"
                  + " VALUES (?1, 'codex', 0, 1, 'harness')",
              threadId);
      var session = Ids.newId().toString();
      new ChatStore(fixture.db())
          .open(
              new ChatStore.Chat(
                  session, ada.id(), "acme", "main", "codex", "default", false, null, false, false,
                  0L, START, null, threadId));
      var streamLog = new StreamLog(fixture.db(), StreamLog.Listener.NONE);
      var turns = new TurnStore(fixture.db(), streamLog);
      turns.claim(threadId, "codex", session, 0L, 1L).orElseThrow();
      turns
          .asks()
          .asked(
              session,
              "req-1",
              "Should I send this email?",
              List.of("allow", "deny"),
              Map.of("type", "permission"),
              Map.of("action", "connector_call", "tool", "send_email", "connector_name", "Gmail"),
              START);

      var listed =
          YamlUtil.parseMap(
              fixture
                  .send("GET", "/v1/channels/" + channelId + "/threads", ada.token(), null)
                  .body());
      var rows = (List<Map<String, Object>>) listed.get("threads");
      var ask = (Map<String, Object>) rows.getFirst().get("ask");
      assertEquals("codex", ask.get("by"));
      assertEquals("send_email on Gmail", ask.get("summary"));
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void n3RoutineLastRunAndNextRunAtAppearOnDeskThreadAndRoutinesListWithoutMarkingUnread()
      throws Exception {
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(),
            new StreamHub(StreamHub.Limits.DEFAULT),
            new ManualClock(START, Duration.ofDays(7)))) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-n3", "name", "briefings"))
                      .body())
              .get("id")
              .toString();

      var created =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/routines",
                      ada.token(),
                      Map.of(
                          "slug",
                          "morning-check",
                          "name",
                          "Morning Check",
                          "trigger_kind",
                          "schedule",
                          "schedule_cron",
                          "0 14 * * *",
                          "timezone",
                          "UTC",
                          "channel_id",
                          channelId,
                          "agent",
                          "claude-code",
                          "thread_mode",
                          "reuse_thread",
                          "prompt",
                          "Check status"))
                  .body());
      var routineId = created.get("id").toString();
      var deskThreadId = created.get("thread_id").toString();

      // Add an earlier scheduled multi-trigger so effective next_run_at picks the earliest one.
      var triggerRes =
          fixture.send(
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of("kind", "schedule", "schedule_cron", "30 8 * * *", "timezone", "UTC"));
      assertEquals(201, triggerRes.statusCode(), triggerRes.body());

      var streamPosBefore = StreamLog.position(fixture.db());
      var routineStore = new RoutineStore(fixture.db(), () -> START);
      var claimed =
          routineStore
              .claimTriggered(routineId, "manual", true, START.plusSeconds(60))
              .orElseThrow();
      routineStore.completeRun(
          claimed.run().id(),
          RoutineTypes.RunStatus.NOOP,
          0L,
          "Nothing to report",
          null,
          START.plusSeconds(120));

      var page =
          fixture
              .db()
              .query(
                  "SELECT seq, type FROM stream_events WHERE seq > ?1 ORDER BY seq ASC",
                  row -> row.text(1),
                  streamPosBefore);
      assertTrue(page.contains("thread.changed"), "desk thread must emit thread.changed: " + page);
      assertTrue(
          page.contains("foundations.changed"),
          "routines list must emit foundations.changed: " + page);

      // Desk thread row carries routine.last_run + routine.next_run_at and stays unread=false.
      var deskThread =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + deskThreadId, ada.token(), null).body());
      var routine = (Map<String, Object>) deskThread.get("routine");
      assertNotNull(routine.get("next_run_at"));
      var lastRun = (Map<String, Object>) routine.get("last_run");
      assertEquals("noop", lastRun.get("status"));
      assertEquals("2026-12-23T08:02:00.000Z", lastRun.get("at"));
      var last = (Map<String, Object>) deskThread.get("last");
      assertEquals(0, last.get("seq"), "quiet run must not add messages or mark thread unread");

      // GET /v1/routines also surfaces last_run and effective next_run_at.
      var routinesResp =
          YamlUtil.parseMap(fixture.send("GET", "/v1/routines", ada.token(), null).body());
      var routines = (List<Map<String, Object>>) routinesResp.get("routines");
      var listRow = routines.getFirst();
      assertEquals(lastRun, listRow.get("last_run"));
      assertEquals(routine.get("next_run_at"), listRow.get("next_run_at"));

      // Mention runs also update last_run via RoutineSummaries.recordMentionRun.
      RoutineSummaries.recordMentionRun(
          routineStore,
          routineId,
          deskThreadId,
          RoutineTypes.RunStatus.COMPLETED,
          0L,
          "subscription",
          "Done",
          null,
          START.plusSeconds(180),
          START.plusSeconds(200));
      var afterMention =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + deskThreadId, ada.token(), null).body());
      var afterLastRun =
          (Map<String, Object>) ((Map<String, Object>) afterMention.get("routine")).get("last_run");
      assertEquals("completed", afterLastRun.get("status"));
      assertEquals("2026-12-23T08:03:20.000Z", afterLastRun.get("at"));

      // Claiming due scheduled trigger also emits updates cleanly.
      var triggerStore =
          new RoutineTriggerStore(fixture.db(), () -> START.plus(Duration.ofDays(2)));
      var dueTriggers = triggerStore.claimDueScheduled(START.plus(Duration.ofDays(2)), 10);
      assertFalse(dueTriggers.isEmpty());

      // MAJOR #2 regressions: routine update (schedule/disable), resume, hard failure, and trigger
      // create/delete all emit thread.changed on the desk thread, and disabled routines omit
      // next_run_at everywhere.
      var beforeUpdate = StreamLog.position(fixture.db());
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/routines/" + routineId, ada.token(), Map.of("enabled", false))
              .statusCode());
      var afterDisableEvents =
          fixture
              .db()
              .query(
                  "SELECT type FROM stream_events WHERE seq > ?1 ORDER BY seq ASC",
                  row -> row.text(0),
                  beforeUpdate);
      assertTrue(
          afterDisableEvents.contains("thread.changed"),
          "disabling routine must emit thread.changed on desk thread: " + afterDisableEvents);
      var disabledDesk =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + deskThreadId, ada.token(), null).body());
      assertNull(
          ((Map<?, ?>) disabledDesk.get("routine")).get("next_run_at"),
          "disabled routine desk thread must omit next_run_at");
      var disabledList =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(fixture.send("GET", "/v1/routines", ada.token(), null).body())
                  .get("routines");
      assertNull(
          disabledList.getFirst().get("next_run_at"),
          "disabled routine in GET /v1/routines must omit next_run_at");

      var beforeResume = StreamLog.position(fixture.db());
      routineStore.resume(ada.id(), routineId, true);
      assertTrue(
          fixture
              .db()
              .query(
                  "SELECT type FROM stream_events WHERE seq > ?1 ORDER BY seq ASC",
                  row -> row.text(0),
                  beforeResume)
              .contains("thread.changed"),
          "routineStore.resume must emit thread.changed on desk thread");

      var beforeTriggerDel = StreamLog.position(fixture.db());
      var createdTriggerId = YamlUtil.parseMap(triggerRes.body()).get("id").toString();
      assertEquals(
          204,
          fixture
              .send(
                  "DELETE",
                  "/v1/routines/" + routineId + "/triggers/" + createdTriggerId,
                  ada.token(),
                  null)
              .statusCode());
      assertTrue(
          fixture
              .db()
              .query(
                  "SELECT type FROM stream_events WHERE seq > ?1 ORDER BY seq ASC",
                  row -> row.text(0),
                  beforeTriggerDel)
              .contains("thread.changed"),
          "deleting a scheduled trigger must emit thread.changed on desk thread");

      var beforeFailure = StreamLog.position(fixture.db());
      routineStore.recordHardFailure(routineId, "boom", 1);
      assertTrue(
          fixture
              .db()
              .query(
                  "SELECT type FROM stream_events WHERE seq > ?1 ORDER BY seq ASC",
                  row -> row.text(0),
                  beforeFailure)
              .contains("thread.changed"),
          "recordHardFailure must emit thread.changed on desk thread");
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void n4NarrowFilterNeedsYouWorkingExcludesUnreadOnlyThreadsAndValidatesTokens() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-n4", "name", "phone"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + channelId + "/members",
                  ada.token(),
                  Map.of("id", bob.id()))
              .statusCode());

      var tUnread = createThread(fixture, channelId, bob.token(), "n4-unread", "Unread only");
      var tNeeds = createThread(fixture, channelId, bob.token(), "n4-needs", "Needs Ada");
      var tWorking = createThread(fixture, channelId, bob.token(), "n4-working", "Agent working");

      // Mark tNeeds as needing Ada on the board.
      assertEquals(
          201,
          fixture
              .send(
                  "PUT", "/v1/threads/" + tNeeds + "/task", bob.token(), Map.of("needs", ada.id()))
              .statusCode());
      // Open a turn on tWorking.
      fixture.db().execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", tWorking);
      fixture
          .db()
          .execute(
              "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at, agent_kind)"
                  + " VALUES (?1, 'claude-code', 0, 1, 'harness')",
              tWorking);
      var session = Ids.newId().toString();
      new ChatStore(fixture.db())
          .open(
              new ChatStore.Chat(
                  session,
                  bob.id(),
                  "acme",
                  "main",
                  "claude-code",
                  "default",
                  false,
                  null,
                  false,
                  false,
                  0L,
                  START,
                  null,
                  tWorking));
      var streamLog = new StreamLog(fixture.db(), StreamLog.Listener.NONE);
      new TurnStore(fixture.db(), streamLog)
          .claim(tWorking, "claude-code", session, 0L, 1L)
          .orElseThrow();

      // filter=active returns all 3 (including unread-only).
      var activeIds = listIds(fixture, channelId, ada.token(), "filter=active");
      assertEquals(3, activeIds.size());
      assertTrue(activeIds.contains(tUnread));

      // filter=needs_you,working returns ONLY tNeeds and tWorking (excludes tUnread).
      var narrowIds = listIds(fixture, channelId, ada.token(), "filter=needs_you,working");
      assertEquals(2, narrowIds.size());
      assertFalse(narrowIds.contains(tUnread));
      assertTrue(narrowIds.containsAll(List.of(tNeeds, tWorking)));

      // Individual slices work too.
      assertEquals(List.of(tNeeds), listIds(fixture, channelId, ada.token(), "filter=needs_you"));
      assertEquals(List.of(tWorking), listIds(fixture, channelId, ada.token(), "filter=working"));

      // Paging works on filter=needs_you,working.
      var p1 =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "GET",
                      "/v1/channels/" + channelId + "/threads?filter=needs_you,working&limit=1",
                      ada.token(),
                      null)
                  .body());
      assertNotNull(p1.get("next"));
      var p2 =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "GET",
                      "/v1/channels/"
                          + channelId
                          + "/threads?filter=needs_you,working&limit=1&before="
                          + p1.get("next"),
                      ada.token(),
                      null)
                  .body());
      assertNull(p2.get("next"));
      assertEquals(1, ((List<?>) p2.get("threads")).size());

      // Invalid / duplicate filter values are refused with 422.
      for (var bad : List.of("bogus", "needs_you,needs_you", "working,working", "needs_you,")) {
        var res =
            fixture.send(
                "GET", "/v1/channels/" + channelId + "/threads?filter=" + bad, ada.token(), null);
        assertEquals(422, res.statusCode(), bad + ": " + res.body());
      }
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void n5ChildLatestArtifactAndComputerChangedFilesCacheAndBackendCountWorkCleanly()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-n5", "name", "work"))
                      .body())
              .get("id")
              .toString();
      var parentId = createThread(fixture, channelId, ada.token(), "n5-parent", "Parent");
      var streamLog = new StreamLog(fixture.db(), StreamLog.Listener.NONE);
      var threadStore = new ThreadStore(fixture.db(), streamLog);
      var child1 = threadStore.createChild(channelId, parentId, "Child 1", ada.id());
      var child2 = threadStore.createChild(channelId, parentId, "Child 2", ada.id());

      // Publish two artifacts on child1; newest (spec.md) wins. child2 has none (field omitted).
      fixture
          .db()
          .execute(
              "INSERT INTO artifacts"
                  + " (id, scope, channel_id, thread_id, owner_id, kind, title, filename,"
                  + "  mime_type, content_hash, size_bytes, created_by, created_at, updated_at)"
                  + " VALUES (?1, 'thread', ?2, ?3, ?4, 'doc', 'Draft', 'draft.md',"
                  + "  'text/markdown', 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',"
                  + "  10, ?4, ?5, ?5)",
              Ids.newId().toString(),
              channelId,
              child1.id(),
              ada.id(),
              START);
      fixture
          .db()
          .execute(
              "INSERT INTO artifacts"
                  + " (id, scope, channel_id, thread_id, owner_id, kind, title, filename,"
                  + "  mime_type, content_hash, size_bytes, created_by, created_at, updated_at)"
                  + " VALUES (?1, 'thread', ?2, ?3, ?4, 'doc', 'Spec', 'spec.md',"
                  + "  'text/markdown', 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',"
                  + "  20, ?4, ?5, ?5)",
              Ids.newId().toString(),
              channelId,
              child1.id(),
              ada.id(),
              START.plusSeconds(10));

      // BLOCKER #1 regression: Bob's private (scope='person') artifact on shared child1 must NEVER
      // leak into Ada's /children response, even when newer than spec.md, while Bob sees it.
      var bob = fixture.addPerson("bob", "Bob", "member");
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + channelId + "/members",
                  ada.token(),
                  Map.of("id", bob.id()))
              .statusCode());
      fixture
          .db()
          .execute(
              "INSERT INTO artifacts"
                  + " (id, scope, channel_id, thread_id, owner_id, kind, title, filename,"
                  + "  mime_type, content_hash, size_bytes, created_by, created_at, updated_at)"
                  + " VALUES (?1, 'person', ?2, ?3, ?4, 'doc', 'Secret', 'bob-private-secret.md',"
                  + "  'text/markdown', 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',"
                  + "  30, ?4, ?5, ?5)",
              Ids.newId().toString(),
              channelId,
              child1.id(),
              bob.id(),
              START.plusSeconds(20));

      var childrenResp =
          YamlUtil.parseMap(
              fixture
                  .send("GET", "/v1/threads/" + parentId + "/children", ada.token(), null)
                  .body());
      var children = (List<Map<String, Object>>) childrenResp.get("threads");
      var byId = new HashMap<String, Map<String, Object>>();
      for (var row : children) {
        byId.put(row.get("id").toString(), row);
      }
      assertEquals("spec.md", byId.get(child1.id()).get("latest_artifact"));
      assertFalse(byId.get(child2.id()).containsKey("latest_artifact"));

      // Bob sees his own newer personal artifact on child1.
      var bobChildrenResp =
          YamlUtil.parseMap(
              fixture
                  .send("GET", "/v1/threads/" + parentId + "/children", bob.token(), null)
                  .body());
      var bobById = new HashMap<String, Map<String, Object>>();
      for (var row : (List<Map<String, Object>>) bobChildrenResp.get("threads")) {
        bobById.put(row.get("id").toString(), row);
      }
      assertEquals("bob-private-secret.md", bobById.get(child1.id()).get("latest_artifact"));

      // Empty batch lookup returns empty map without hitting SQLite.
      var queue = new ThreadQueue(fixture.db(), streamLog);
      assertEquals(Map.of(), queue.latestArtifacts(ada.id(), List.of()));

      // Computer changed_files cached in SQLite, omitted when 0, emitted when > 0, emits
      // computer.changed on change.
      var computers = new ComputerStore(fixture.db(), streamLog, () -> START);
      fixture.addProject("acme", List.of("claude-code"));
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'acme')",
              channelId);
      computers.begin(ada.id(), parentId, List.of("t-n5"), 4, true);
      computers.ran(parentId, 1L, "v1");

      var beforeZero =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + parentId, ada.token(), null).body());
      assertFalse(((Map<?, ?>) beforeZero.get("computer")).containsKey("changed_files"));

      assertTrue(computers.setChangedFiles(parentId, 4));
      assertFalse(computers.setChangedFiles(parentId, 4), "unchanged count is a no-op");
      var withFour =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + parentId, ada.token(), null).body());
      assertEquals(4, ((Map<?, ?>) withFour.get("computer")).get("changed_files"));

      assertTrue(computers.setChangedFiles(parentId, 0));
      var resetToZero =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + parentId, ada.token(), null).body());
      assertFalse(((Map<?, ?>) resetToZero.get("computer")).containsKey("changed_files"));

      // Verify IncusDocumentBackend.changedFileCount parses git porcelain output and handles
      // non-git cleanly.
      var backendWithFiles =
          new IncusDocumentBackend(
              fixedShell(
                  new ShellExec.Result(0, " M src/App.java\n?? notes.md\nA  spec.md\n", "")));
      assertEquals(Optional.of(3), backendWithFiles.changedFileCount("acme-main"));
      var backendClean = new IncusDocumentBackend(fixedShell(new ShellExec.Result(0, "\n", "")));
      assertEquals(Optional.of(0), backendClean.changedFileCount("acme-main"));
      var backendNotGit =
          new IncusDocumentBackend(fixedShell(new ShellExec.Result(128, "", "not a git repo")));
      assertEquals(Optional.empty(), backendNotGit.changedFileCount("acme-main"));

      // Default interface method returns Optional.empty().
      DocumentBackend minimal =
          new DocumentBackend() {
            @Override
            public List<ListeningPort> listListeningPorts(String containerName) {
              return List.of();
            }

            @Override
            public List<WorkspaceFile> listWorkspaceFiles(
                String containerName, int maxDepth, int maxFiles) {
              return List.of();
            }

            @Override
            public FileRead readCurrentFile(
                String containerName, String relativePath, int maxBytes) {
              return new FileRead.Missing();
            }

            @Override
            public FileRead readGitHeadFile(
                String containerName, String relativePath, int maxBytes) {
              return new FileRead.Missing();
            }

            @Override
            public FileRead readSnapshotFile(
                String containerName, String snapshotName, String relativePath, int maxBytes) {
              return new FileRead.Missing();
            }

            @Override
            public Optional<String> gitHead(String containerName) {
              return Optional.empty();
            }
          };
      assertEquals(Optional.empty(), minimal.changedFileCount("any"));

      // PortalsAndDocs.refreshChangedFiles updates the cached computer count when present.
      var stores =
          MessagingRouter.Stores.open(
              fixture.db(), new StreamHub(StreamHub.Limits.DEFAULT), () -> START);
      PortalsAndDocs.refreshChangedFiles(stores, parentId, backendWithFiles, "acme-main");
      var refreshed =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + parentId, ada.token(), null).body());
      assertEquals(3, ((Map<?, ?>) refreshed.get("computer")).get("changed_files"));
    }
  }

  private static ShellExec fixedShell(ShellExec.Result result) {
    return new ShellExec() {
      @Override
      public Result exec(List<String> command) {
        return result;
      }

      @Override
      public Result exec(List<String> command, Path workDir, Duration timeout) {
        return result;
      }

      @Override
      public boolean isDryRun() {
        return false;
      }
    };
  }

  private static String createThread(
      MessagingServerFixture fixture, String channelId, String token, String clientId, String title)
      throws Exception {
    return YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels/" + channelId + "/threads",
                    token,
                    Map.of(
                        "client_id",
                        clientId,
                        "title",
                        title,
                        "text",
                        title,
                        "visibility",
                        "channel",
                        "agent",
                        "none"))
                .body())
        .get("id")
        .toString();
  }

  @SuppressWarnings("unchecked")
  private static List<String> listIds(
      MessagingServerFixture fixture, String channelId, String token, String query)
      throws Exception {
    var resp =
        YamlUtil.parseMap(
            fixture
                .send("GET", "/v1/channels/" + channelId + "/threads?" + query, token, null)
                .body());
    return ((List<Map<String, Object>>) resp.get("threads"))
        .stream().map(m -> m.get("id").toString()).toList();
  }
}
