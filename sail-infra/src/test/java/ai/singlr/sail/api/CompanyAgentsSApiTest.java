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
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.PageToken;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** End-to-end API, visibility, and query-plan tests for Section S ({@code S1–S8}). */
class CompanyAgentsSApiTest {

  @Test
  @SuppressWarnings("unchecked")
  void activeRunPauseAttributionRunsPagingSingleReadsAndOwnerAuthWork(@TempDir Path dir)
      throws Exception {
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var ada = http.tokenFor("ada");
      var channelId = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + channelId + "/members", sam, Map.of("id", bench.tomId));
      http.send("POST", "/v1/channels/" + channelId + "/members", sam, Map.of("id", bench.adaId));

      // Create routine owned by Sam (signed in via api_key) and one disabled on creation by Tom
      var createdSam =
          YamlUtil.parseMap(
              http.send(
                      "POST",
                      "/v1/routines",
                      sam,
                      Map.of(
                          "slug",
                          "ops-bot",
                          "name",
                          "Ops Bot",
                          "enabled",
                          true,
                          "trigger_kind",
                          "manual",
                          "channel_id",
                          channelId,
                          "agent",
                          "claude-code",
                          "prompt",
                          "Check ops."))
                  .body());
      var samRoutineId = createdSam.get("id").toString();
      assertNull(createdSam.get("paused_at"));
      assertNull(createdSam.get("paused_by"));

      var createdTomDisabled =
          YamlUtil.parseMap(
              http.send(
                      "POST",
                      "/v1/routines",
                      tom,
                      Map.of(
                          "slug",
                          "deal-bot",
                          "name",
                          "Deal Bot",
                          "enabled",
                          false,
                          "trigger_kind",
                          "manual",
                          "channel_id",
                          channelId,
                          "agent",
                          "claude-code",
                          "prompt",
                          "Check deals."))
                  .body());
      var tomRoutineId = createdTomDisabled.get("id").toString();
      assertNotNull(createdTomDisabled.get("paused_at"));
      assertEquals(bench.tomId, createdTomDisabled.get("paused_by"));

      // S1: active run in a restricted thread is visible to owner Sam, hidden from non-participant
      // Tom
      var restrictedThreadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "s1-restricted",
                              "title",
                              "Private Incident",
                              "text",
                              "Investigating.",
                              "visibility",
                              "restricted",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var now = bench.stores.clock().instant();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
                  + " VALUES (?1, 'claude-code', 0, 1)",
              restrictedThreadId);
      bench
          .stores
          .db()
          .execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", restrictedThreadId);
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  "sess-s1-test",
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
                  now,
                  null,
                  restrictedThreadId));
      bench.turnStore.claim(restrictedThreadId, "claude-code", "sess-s1-test", 0L, 1L);
      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_turns SET doing = 'Inspecting logs' WHERE thread_id = ?1",
              restrictedThreadId);
      var activeRunId = Ids.newId().toString();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO routine_runs (id, routine_id, trigger_source, thread_id, status,"
                  + " cost_cents, started_at) VALUES (?1, ?2, 'manual', ?3, 'running', 0, ?4)",
              activeRunId,
              samRoutineId,
              restrictedThreadId,
              now);

      // S7 + S1 + S6: Sam reads GET /v1/company/agents/{id} (by id and by slug) -> sees run +
      // owner_auth_source
      var samSingle = http.send("GET", "/v1/company/agents/" + samRoutineId, sam, null);
      assertEquals(200, samSingle.statusCode(), samSingle.body());
      assertTrue(samSingle.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      var samAgentBody = YamlUtil.parseMap(samSingle.body());
      assertEquals("working", samAgentBody.get("status"));
      assertEquals("api_key", samAgentBody.get("owner_auth_source"));
      var runObj = (Map<String, Object>) samAgentBody.get("run");
      assertNotNull(runObj);
      assertEquals(restrictedThreadId, runObj.get("thread_id"));
      assertEquals("Private Incident", runObj.get("thread_title"));
      assertEquals("Inspecting logs", runObj.get("doing"));
      assertNotNull(runObj.get("started_at"));

      // Tom reads GET /v1/company/agents/ops-bot by slug -> sees owner_auth_source=api_key, but
      // NOT the restricted thread's run details!
      var tomSingle = http.send("GET", "/v1/company/agents/ops-bot", tom, null);
      assertEquals(200, tomSingle.statusCode(), tomSingle.body());
      var tomAgentBody = YamlUtil.parseMap(tomSingle.body());
      assertEquals("working", tomAgentBody.get("status"));
      assertEquals("api_key", tomAgentBody.get("owner_auth_source"));
      assertNull(tomAgentBody.get("run"), "restricted run thread must not leak to non-participant");

      // S8: needs_sign_in_by_name appears on both GET /v1/company/agents/{id} and channel members
      var tomOwn =
          YamlUtil.parseMap(
              http.send("GET", "/v1/company/agents/" + tomRoutineId, sam, null).body());
      assertEquals(bench.tomId, tomOwn.get("needs_sign_in_by"));
      assertEquals("Tom", tomOwn.get("needs_sign_in_by_name"));
      assertNotNull(tomOwn.get("paused_at"));
      assertEquals(bench.tomId, tomOwn.get("paused_by"));

      var membersResp =
          YamlUtil.parseMap(
              http.send("GET", "/v1/channels/" + channelId + "/members", sam, null).body());
      var members = (List<Map<String, Object>>) membersResp.get("members");
      var dealMember =
          members.stream().filter(m -> tomRoutineId.equals(m.get("id"))).findFirst().orElseThrow();
      assertEquals(bench.tomId, dealMember.get("needs_sign_in_by"));
      assertEquals("Tom", dealMember.get("needs_sign_in_by_name"));

      // S7: GET /v1/routines/{id} returns full routine summary with Seq; unknown -> 404
      var routineGet = http.send("GET", "/v1/routines/" + samRoutineId, sam, null);
      assertEquals(200, routineGet.statusCode(), routineGet.body());
      assertTrue(routineGet.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      assertEquals("Ops Bot", YamlUtil.parseMap(routineGet.body()).get("name"));
      assertEquals(404, http.send("GET", "/v1/routines/no-such-routine", sam, null).statusCode());
      assertEquals(
          404, http.send("GET", "/v1/company/agents/no-such-agent", sam, null).statusCode());

      // S7 on a Helios company agent (harness == null -> ResolvedAuth.EMPTY, omits auth fields)
      var heliosId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/routines",
                          sam,
                          Map.of(
                              "slug",
                              "helios-scout",
                              "name",
                              "Helios Scout",
                              "enabled",
                              true,
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              channelId,
                              "runtime_kind",
                              "helios",
                              "agent",
                              "claude-code",
                              "prompt",
                              "Check inbox."))
                      .body())
              .get("id")
              .toString();
      var heliosResp = http.send("GET", "/v1/company/agents/" + heliosId, sam, null);
      assertEquals(200, heliosResp.statusCode(), heliosResp.body());
      var heliosBody = YamlUtil.parseMap(heliosResp.body());
      assertEquals("helios", heliosBody.get("runtime_kind"));
      assertNull(heliosBody.get("owner_auth_source"));
      assertNull(heliosBody.get("needs_sign_in_by"));

      // S2: manual pause sets paused_at + paused_by; resume clears both; auto-pause sets paused_at
      // with paused_by=null
      var pausedResp =
          http.send("PUT", "/v1/routines/" + samRoutineId, sam, Map.of("enabled", false));
      assertEquals(200, pausedResp.statusCode(), pausedResp.body());
      var pausedMap = YamlUtil.parseMap(pausedResp.body());
      assertNotNull(pausedMap.get("paused_at"));
      assertEquals(bench.samId, pausedMap.get("paused_by"));

      var resumedResp = http.send("POST", "/v1/routines/" + samRoutineId + ":resume", sam, null);
      assertEquals(200, resumedResp.statusCode(), resumedResp.body());
      var resumedMap = YamlUtil.parseMap(resumedResp.body());
      assertNull(resumedMap.get("paused_at"));
      assertNull(resumedMap.get("paused_by"));

      var routineStore = new RoutineStore(bench.stores.db(), bench.stores.clock());
      // S2: pausing mid-run preserves paused_at/paused_by when the in-flight run finishes cleanly!
      assertEquals(
          200,
          http.send("PUT", "/v1/routines/" + samRoutineId, sam, Map.of("enabled", false))
              .statusCode());
      routineStore.finishTurnForThread(restrictedThreadId, 0L, "subscription", true, now);
      routineStore.recordRunSuccess(samRoutineId);
      var afterFinishWhilePaused = routineStore.findById(samRoutineId).orElseThrow();
      assertFalse(afterFinishWhilePaused.enabled());
      assertNotNull(
          afterFinishWhilePaused.pausedAt(),
          "finishTurnForThread/recordRunSuccess must preserve paused_at while enabled=0");
      assertEquals(
          bench.samId,
          afterFinishWhilePaused.pausedBy(),
          "finishTurnForThread/recordRunSuccess must preserve paused_by while enabled=0");

      // Resume clears paused_at/paused_by; auto-pause sets paused_at with paused_by=null and
      // recordRunSuccess preserves auto-pause until explicitly resumed
      assertEquals(
          200,
          http.send("POST", "/v1/routines/" + samRoutineId + ":resume", sam, null).statusCode());
      routineStore.recordHardFailure(samRoutineId, "boom", 1);
      var afterAutoPause =
          YamlUtil.parseMap(http.send("GET", "/v1/routines/" + samRoutineId, sam, null).body());
      assertEquals(false, afterAutoPause.get("enabled"));
      assertNotNull(afterAutoPause.get("paused_at"));
      assertNull(afterAutoPause.get("paused_by"), "auto-pause must leave paused_by absent");
      routineStore.recordRunSuccess(samRoutineId);
      assertNotNull(
          routineStore.findById(samRoutineId).orElseThrow().pausedAt(),
          "recordRunSuccess must not wipe paused_at while routine remains disabled");
      assertEquals(
          200,
          http.send("POST", "/v1/routines/" + samRoutineId + ":resume", sam, null).statusCode());
      assertNull(
          routineStore.findById(samRoutineId).orElseThrow().pausedAt(),
          "explicit resume clears paused_at");

      // S1 cross-channel isolation: a routine moved from private channel A to channel B while a
      // new_thread run is still active in A must NOT leak A's run thread to a B-only member!
      var privateChA =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "s1-priv-a", "name", "priv-a"))
                      .body())
              .get("id")
              .toString();
      var sharedChB =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "s1-shared-b", "name", "shared-b"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/channels/" + sharedChB + "/members", sam, Map.of("id", bench.tomId));
      var movedRoutineId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/routines",
                          sam,
                          Map.of(
                              "slug",
                              "moved-bot",
                              "name",
                              "Moved Bot",
                              "enabled",
                              true,
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              privateChA,
                              "agent",
                              "claude-code",
                              "prompt",
                              "Check A."))
                      .body())
              .get("id")
              .toString();
      var threadInA =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + privateChA + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "s1-th-a",
                              "title",
                              "Secret Channel A Thread",
                              "text",
                              "Confidential.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO routine_runs (id, routine_id, trigger_source, thread_id, status,"
                  + " cost_cents, started_at) VALUES (?1, ?2, 'manual', ?3, 'running', 0, ?4)",
              Ids.newId().toString(),
              movedRoutineId,
              threadInA,
              now);
      assertEquals(
          200,
          http.send("PUT", "/v1/routines/" + movedRoutineId, sam, Map.of("channel_id", sharedChB))
              .statusCode());
      var tomSeesMoved =
          YamlUtil.parseMap(
              http.send("GET", "/v1/company/agents/" + movedRoutineId, tom, null).body());
      assertEquals("working", tomSeesMoved.get("status"));
      assertNull(
          tomSeesMoved.get("run"),
          "B-only member must not see active run thread from private channel A");
      var samSeesMoved =
          YamlUtil.parseMap(
              http.send("GET", "/v1/company/agents/" + movedRoutineId, sam, null).body());
      assertNotNull(samSeesMoved.get("run"), "member of channel A still sees active run thread");

      // S3 + S4: paged runs with before/next, Seq header, unknown query rejection, bad scope cursor
      var r1 = Ids.newId().toString();
      var r2 = Ids.newId().toString();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO routine_runs (id, routine_id, trigger_source, status, cost_cents,"
                  + " started_at) VALUES (?1, ?2, 'schedule', 'completed', 5, ?3)",
              r1,
              samRoutineId,
              now.minusSeconds(20));
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO routine_runs (id, routine_id, trigger_source, status, cost_cents,"
                  + " started_at) VALUES (?1, ?2, 'schedule', 'completed', 5, ?3)",
              r2,
              samRoutineId,
              now.minusSeconds(10));

      var defaultPage = http.send("GET", "/v1/routines/" + samRoutineId + "/runs", sam, null);
      assertEquals(200, defaultPage.statusCode(), defaultPage.body());
      assertTrue(defaultPage.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      assertEquals(3, ((List<?>) YamlUtil.parseMap(defaultPage.body()).get("runs")).size());

      var p1 = http.send("GET", "/v1/routines/" + samRoutineId + "/runs?limit=2", sam, null);
      assertEquals(200, p1.statusCode(), p1.body());
      assertTrue(p1.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      var p1Body = YamlUtil.parseMap(p1.body());
      var p1Runs = (List<Map<String, Object>>) p1Body.get("runs");
      assertEquals(2, p1Runs.size());
      var nextCursor = (String) p1Body.get("next");
      assertNotNull(nextCursor);

      var p2 =
          http.send(
              "GET",
              "/v1/routines/" + samRoutineId + "/runs?before=" + nextCursor + "&limit=2",
              sam,
              null);
      assertEquals(200, p2.statusCode(), p2.body());
      assertTrue(p2.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      var p2Body = YamlUtil.parseMap(p2.body());
      var p2Runs = (List<Map<String, Object>>) p2Body.get("runs");
      assertEquals(1, p2Runs.size());
      assertEquals(r1, p2Runs.getFirst().get("id"));
      assertNull(p2Body.get("next"));

      // Reject unknown query param and foreign-scope PageToken
      assertEquals(
          422,
          http.send("GET", "/v1/routines/" + samRoutineId + "/runs?bogus=1", sam, null)
              .statusCode());
      var wrongScope =
          PageToken.encodePosition(
              PageToken.Scope.INBOX, new PageToken.Position(0L, now.toEpochMilli(), r1));
      assertEquals(
          422,
          http.send("GET", "/v1/routines/" + samRoutineId + "/runs?before=" + wrongScope, sam, null)
              .statusCode());

      // Verify EXPLAIN QUERY PLAN for paged routine runs uses idx_routine_runs_routine with zero
      // SCAN / TEMP B-TREE
      var plan =
          bench
              .stores
              .db()
              .query(
                  "EXPLAIN QUERY PLAN SELECT id FROM routine_runs WHERE routine_id = ?1"
                      + " AND (started_at < ?2 OR (started_at = ?2 AND id < ?3))"
                      + " ORDER BY started_at DESC, id DESC LIMIT ?4",
                  row -> row.text(3),
                  samRoutineId,
                  now.toEpochMilli(),
                  r2,
                  21);
      var planText = String.join("\n", plan);
      assertTrue(
          planText.contains("idx_routine_runs_routine"),
          "paged runs must use idx_routine_runs_routine: " + planText);
      assertFalse(planText.contains("TEMP B-TREE"), "no TEMP B-TREE: " + planText);
      assertFalse(planText.contains("SCAN "), "no table SCAN: " + planText);

      // Channel archive records paused_at and paused_by on enabled routines
      var archiveCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          ada,
                          Map.of("client_id", "s2-arch-ch", "name", "arch-s2"))
                      .body())
              .get("id")
              .toString();
      var archRoutine =
          routineStore
              .create(
                  bench.adaId,
                  new RoutineTypes.CreateSpec(
                      "arch-bot",
                      "Arch Bot",
                      "",
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      archiveCh,
                      bench.adaId,
                      "claude-code",
                      "Check.",
                      RoutineTypes.ThreadMode.NEW_THREAD,
                      100L,
                      RoutineTypes.ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();
      assertEquals(
          204, http.send("POST", "/v1/channels/" + archiveCh + ":archive", ada, null).statusCode());
      var archivedRoutine = routineStore.findById(archRoutine.id()).orElseThrow();
      assertFalse(archivedRoutine.enabled());
      assertNotNull(archivedRoutine.pausedAt());
      assertEquals(bench.adaId, archivedRoutine.pausedBy());
    }
  }
}
