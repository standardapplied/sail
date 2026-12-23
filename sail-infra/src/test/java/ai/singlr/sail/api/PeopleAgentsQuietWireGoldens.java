/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.RoutineWokeNote;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * Records Section O (O1–O7) {@code wire-next/} goldens for {@link WireGoldensTest}: quiet-check
 * folding ({@code quiet_before}) on {@code thread.routine} and {@code routine_woke} (O1), paused
 * company agent + desk {@code thread_id} + {@code next_run_at} + {@code working_threads} + person
 * {@code last_active_at} on channel members and company agents (O2–O5), {@code POST
 * /v1/routines/{id}:resume} + {@code inbox.removed} SSE frame (O6), and {@code computer.changed}
 * carrying {@code changed_files} (O7).
 */
final class PeopleAgentsQuietWireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private PeopleAgentsQuietWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var adaSession =
          new AuthSessionStore(fixture.db()).create(ada.id(), Duration.ofHours(1)).token();
      fixture.addProject("ops-box", List.of("claude-code", "codex"));

      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          adaSession,
                          Map.of("client_id", "ch-o-ops", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      fixture.link(chId, "ops-box");
      assertEquals(
          201,
          fixture
              .send("POST", "/v1/channels/" + chId + "/members", adaSession, Map.of("id", bob.id()))
              .statusCode());

      // Active company agent with desk thread (O1, O3).
      var chiefResp =
          fixture.send(
              "POST",
              "/v1/routines",
              adaSession,
              Map.of(
                  "slug",
                  "deal-chief",
                  "name",
                  "Chief of Staff",
                  "description",
                  "Monitors deals and open tasks.",
                  "trigger_kind",
                  "schedule",
                  "schedule_cron",
                  "0 14 * * 1-5",
                  "timezone",
                  "UTC",
                  "channel_id",
                  chId,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Check deals.",
                  "thread_mode",
                  "reuse_thread"));
      assertEquals(201, chiefResp.statusCode(), chiefResp.body());
      var chiefMap = YamlUtil.parseMap(chiefResp.body());
      var chiefId = chiefMap.get("id").toString();
      var chiefDeskId = chiefMap.get("thread_id").toString();

      // Paused company agent with desk thread + 3 consecutive failures (O2, O3, O6).
      var engResp =
          fixture.send(
              "POST",
              "/v1/routines",
              adaSession,
              Map.of(
                  "slug",
                  "eng-lead",
                  "name",
                  "Eng Lead",
                  "description",
                  "Watches CI and release pipelines.",
                  "trigger_kind",
                  "schedule",
                  "schedule_cron",
                  "0 9 * * 1-5",
                  "timezone",
                  "UTC",
                  "channel_id",
                  chId,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Check CI.",
                  "thread_mode",
                  "reuse_thread"));
      assertEquals(201, engResp.statusCode(), engResp.body());
      var engMap = YamlUtil.parseMap(engResp.body());
      var engId = engMap.get("id").toString();
      var engDeskId = engMap.get("thread_id").toString();

      var routines = new RoutineStore(fixture.db(), clock);
      routines.recordHardFailure(engId, "Container failed to start", 3);
      routines.recordHardFailure(engId, "Container failed to start", 3);
      routines.recordHardFailure(engId, "Container failed to start", 3);
      new InboxStore(fixture.db(), fixture.stores().streamLog(), clock)
          .postAgentPaused(
              ada.id(),
              engDeskId,
              engId,
              "Eng Lead",
              3,
              "Container failed to start",
              "Eng Lead paused after 3 failures: Container failed to start.");

      // O1: two quiet runs on Chief of Staff's desk -> thread.routine.quiet_before.
      var t1 = START.plusSeconds(60);
      var q1 = routines.claimTriggered(chiefId, "schedule", false, t1).orElseThrow();
      routines.attachThread(q1.run().id(), chiefId, chiefDeskId, false);
      routines.finishTurnForThread(chiefDeskId, 0L, "subscription", false, t1.plusSeconds(5));

      var t2 = START.plusSeconds(120);
      var q2 = routines.claimTriggered(chiefId, "schedule", false, t2).orElseThrow();
      routines.attachThread(q2.run().id(), chiefId, chiefDeskId, false);
      routines.completeActiveRun(
          q2.run().id(),
          RoutineTypes.RunStatus.SKIPPED_PRECHECK,
          0L,
          "No new updates",
          null,
          t2.plusSeconds(1));

      recorder.record(
          fixture::send,
          "routine-desk-thread-quiet-before",
          "GET",
          "/v1/threads/" + chiefDeskId,
          adaSession,
          null);

      // O1: loud wake folds those 2 quiet runs onto the routine_woke divider note.
      var t3 = START.plusSeconds(180);
      var loud = routines.claimTriggered(chiefId, "schedule", false, t3).orElseThrow();
      routines.attachThread(loud.run().id(), chiefId, chiefDeskId, false);
      var wake =
          new WakeStore(fixture.db(), clock)
              .enqueue(
                  "claude-code",
                  chiefDeskId,
                  WakeStore.TriggerKind.SCHEDULE,
                  "routine:" + chiefId + ":" + chiefDeskId,
                  YamlUtil.dumpJson(
                      Map.of(
                          "routine_id",
                          chiefId,
                          "run_id",
                          loud.run().id(),
                          "trigger_kind",
                          "schedule",
                          "trigger_label",
                          "weekdays 14:00")),
                  t3,
                  3)
              .wake();
      fixture
          .db()
          .transaction(
              () ->
                  RoutineWokeNote.ensureInTx(
                      fixture.db(),
                      fixture.stores().streamLog(),
                      chiefDeskId,
                      "claude-code",
                      wake.id() + "#1",
                      t3.plusSeconds(2)));
      routines.finishTurnForThread(chiefDeskId, 0L, "subscription", true, t3.plusSeconds(10));

      recorder.record(
          fixture::send,
          "thread-messages-routine-woke-quiet-before",
          "GET",
          "/v1/threads/" + chiefDeskId + "/messages?limit=50",
          adaSession,
          null);

      // O4: open a claude-code turn in a channel thread so working_threads = 1 appears on members.
      var workThreadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          adaSession,
                          Map.of(
                              "client_id",
                              "th-o-work",
                              "title",
                              "Build release",
                              "text",
                              "Run tests.",
                              "visibility",
                              "channel",
                              "mentions",
                              List.of("claude-code")))
                      .body())
              .get("id")
              .toString();
      new ChatStore(fixture.db())
          .open(
              new ChatStore.Chat(
                  "chat-o-work",
                  ada.id(),
                  "ops-box",
                  "w-o-work",
                  "claude-code",
                  "default",
                  true,
                  "host",
                  false,
                  false,
                  0L,
                  START,
                  null,
                  workThreadId));
      new TurnStore(fixture.db(), fixture.stores().streamLog())
          .claimProactive(workThreadId, "claude-code", "chat-o-work", "wake-o-work#1", null);

      // O2 + O3 + O4 + O5: channel members and company agents.
      recorder.record(
          fixture::send,
          "channel-members-people-and-agents",
          "GET",
          "/v1/channels/" + chId + "/members",
          adaSession,
          null);
      recorder.record(
          fixture::send,
          "company-agents-status-and-desk",
          "GET",
          "/v1/company/agents",
          adaSession,
          null);

      // O6 + O7: live SSE for POST :resume -> inbox.removed, and setChangedFiles ->
      // computer.changed.
      fixture
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, template_version, shared, since,"
                  + "  attempt)"
                  + " VALUES (?1, 'ops-box', 't-o-work', 'running', 'v1', 0, ?2, 1)",
              workThreadId,
              START);

      try (var live = fixture.openStream("/v1/stream", adaSession)) {
        live.live(WAIT);

        recorder.record(
            fixture::send,
            "routine-resumed",
            "POST",
            "/v1/routines/" + engId + ":resume",
            adaSession,
            Map.of());

        MessagingServerFixture.SseFrame inboxRemoved = null;
        for (int i = 0; i < 6; i++) {
          var frame = live.nextFrame(WAIT);
          if ("inbox.removed".equals(frame.json().get("type"))) {
            inboxRemoved = frame;
            break;
          }
        }
        assertNotNull(inboxRemoved, "expected inbox.removed frame after :resume");
        recorder.recordFrame("stream-inbox-removed-agent-paused", inboxRemoved);

        assertTrue(fixture.stores().computers().setChangedFiles(workThreadId, 3));
        MessagingServerFixture.SseFrame computerChanged = null;
        for (int i = 0; i < 4; i++) {
          var frame = live.nextFrame(WAIT);
          if ("computer.changed".equals(frame.json().get("type"))) {
            computerChanged = frame;
            break;
          }
        }
        assertNotNull(computerChanged, "expected computer.changed frame after setChangedFiles");
        recorder.recordFrame("stream-computer-changed-files", computerChanged);
      }
    }
  }
}
