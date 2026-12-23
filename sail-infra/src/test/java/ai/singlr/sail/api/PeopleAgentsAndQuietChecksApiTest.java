/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.InboxStore;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * End-to-end HTTP and SSE verification for Section O (O5 session presence, O6 routine resume +
 * {@code inbox.removed}, O7 {@code computer.changed} carrying {@code changed_files}).
 */
class PeopleAgentsAndQuietChecksApiTest {

  private static final Instant START = Instant.parse("2026-12-23T10:15:42Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private Clock savedClock;

  @BeforeEach
  void pinClock() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
  }

  @AfterEach
  void restoreClock() {
    DateTimeUtils.clock = savedClock;
  }

  @Test
  @SuppressWarnings("unchecked")
  void sessionPresenceResumeInboxRemovedAndComputerChangedFilesWorkEndToEnd() throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var adaSession =
          new AuthSessionStore(fixture.db()).create(ada.id(), Duration.ofHours(1)).token();

      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          adaSession,
                          Map.of("client_id", "ch-o-e2e", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send("POST", "/v1/channels/" + chId + "/members", adaSession, Map.of("id", bob.id()))
              .statusCode());

      // O5: Ada authenticated with a human sess_ token -> last_active_at truncated to minute.
      // Bob has never used a session -> last_active_at omitted.
      var membersResp = fixture.send("GET", "/v1/channels/" + chId + "/members", adaSession, null);
      assertEquals(200, membersResp.statusCode(), membersResp.body());
      var members =
          (List<Map<String, Object>>) YamlUtil.parseMap(membersResp.body()).get("members");
      var adaRow =
          members.stream().filter(m -> ada.id().equals(m.get("id"))).findFirst().orElseThrow();
      var bobRow =
          members.stream().filter(m -> bob.id().equals(m.get("id"))).findFirst().orElseThrow();
      assertEquals("2026-12-23T10:15:00.000Z", adaRow.get("last_active_at"));
      assertFalse(bobRow.containsKey("last_active_at"));

      // O6: Pause a routine, create agent_paused inbox item, then POST :resume while watching SSE.
      var routineResp =
          fixture.send(
              "POST",
              "/v1/routines",
              adaSession,
              Map.of(
                  "slug",
                  "eng-lead",
                  "name",
                  "Eng Lead",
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
      assertEquals(201, routineResp.statusCode(), routineResp.body());
      var routineMap = YamlUtil.parseMap(routineResp.body());
      var routineId = routineMap.get("id").toString();
      var deskId = routineMap.get("thread_id").toString();

      var routines = new RoutineStore(fixture.db(), clock);
      routines.recordHardFailure(routineId, "Container failed to start", 1);
      var pausedInbox =
          new InboxStore(fixture.db(), fixture.stores().streamLog(), clock)
              .postAgentPaused(
                  ada.id(),
                  deskId,
                  routineId,
                  "Eng Lead",
                  3,
                  "Container failed to start",
                  "Eng Lead paused after 3 failures: Container failed to start.")
              .orElseThrow();

      // O7: Attach a running computer on the desk thread, then call setChangedFiles while watching
      // SSE.
      fixture
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, template_version, shared, since,"
                  + "  attempt)"
                  + " VALUES (?1, 'app', 't-desk-ws', 'running', 'v1', 0, ?2, 1)",
              deskId,
              START);

      try (var live = fixture.openStream("/v1/stream", adaSession)) {
        live.live(WAIT);

        var resumeResp =
            fixture.send("POST", "/v1/routines/" + routineId + ":resume", adaSession, Map.of());
        assertEquals(200, resumeResp.statusCode(), resumeResp.body());
        var resumedRoutine = YamlUtil.parseMap(resumeResp.body());
        assertEquals(Boolean.TRUE, resumedRoutine.get("enabled"));
        assertFalse(resumedRoutine.containsKey("consecutive_failures"));
        assertFalse(resumedRoutine.containsKey("paused_reason"));

        // Expect foundations.changed, thread.changed, and inbox.removed (with pausedInbox.id()).
        Map<String, Object> inboxRemoved = null;
        for (int i = 0; i < 6; i++) {
          var frame = live.nextFrame(WAIT);
          if ("inbox.removed".equals(frame.json().get("type"))) {
            inboxRemoved = frame.json();
            break;
          }
        }
        assertNotNull(inboxRemoved, "expected inbox.removed SSE frame after :resume");
        var removedObj = (Map<String, Object>) inboxRemoved.get("object");
        assertEquals(pausedInbox.id(), removedObj.get("id"));

        // O7: setChangedFiles on running computer emits computer.changed with changed_files = 3.
        assertTrue(fixture.stores().computers().setChangedFiles(deskId, 3));
        Map<String, Object> computerChanged = null;
        for (int i = 0; i < 4; i++) {
          var frame = live.nextFrame(WAIT);
          if ("computer.changed".equals(frame.json().get("type"))) {
            computerChanged = frame.json();
            break;
          }
        }
        assertNotNull(computerChanged, "expected computer.changed SSE frame");
        var compObj = (Map<String, Object>) computerChanged.get("object");
        assertEquals("running", compObj.get("state"));
        assertEquals(3, ((Number) compObj.get("changed_files")).intValue());
      }
    }
  }
}
