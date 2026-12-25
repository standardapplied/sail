/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;

/**
 * Records Section S ({@code S1} working agent {@code run}, {@code S2} {@code paused_at}/{@code
 * paused_by}, {@code S3/S4} paged routine runs with {@code Seq}, {@code S5} write goldens, {@code
 * S6} {@code owner_auth_source}, {@code S7} single-routine &amp; single-agent reads, and {@code S8}
 * {@code needs_sign_in_by_name}) {@code wire-next/} goldens for {@link WireGoldensTest}.
 */
final class CompanyAgentsSWireGoldens {

  private CompanyAgentsSWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");

      var channelId = bench.acmeChannel.id();
      recorder.canonicalId(channelId);
      http.send("POST", "/v1/channels/" + channelId + "/members", sam, Map.of("id", bench.tomId));
      http.send("POST", "/v1/channels/" + channelId + "/members", sam, Map.of("id", bench.adaId));

      // Create a routine owned by Sam (signed in via api_key)
      var createBody =
          Map.<String, Object>ofEntries(
              Map.entry("slug", "ops-brief"),
              Map.entry("name", "Ops Brief"),
              Map.entry("description", "Daily operations check."),
              Map.entry("enabled", true),
              Map.entry("trigger_kind", "schedule"),
              Map.entry("schedule_cron", "0 9 * * 1-5"),
              Map.entry("timezone", "UTC"),
              Map.entry("channel_id", channelId),
              Map.entry("agent", "claude-code"),
              Map.entry("prompt", "Summarize open ops work."),
              Map.entry("thread_mode", "new_thread"),
              Map.entry("budget_cents", 250),
              Map.entry("approval_policy", "ask_outbound"));
      var created = http.send("POST", "/v1/routines", sam, createBody);
      assertEquals(201, created.statusCode(), created.body());
      var routineId = YamlUtil.parseMap(created.body()).get("id").toString();
      recorder.canonicalId(routineId);

      // Create a second routine owned by Tom (not signed in) to show needs_sign_in_by_name
      var createTom =
          Map.<String, Object>of(
              "slug",
              "deal-scout",
              "name",
              "Deal Scout",
              "enabled",
              true,
              "trigger_kind",
              "manual",
              "channel_id",
              channelId,
              "agent",
              "claude-code",
              "prompt",
              "Check open deals.",
              "thread_mode",
              "new_thread",
              "budget_cents",
              100,
              "approval_policy",
              "ask_outbound");
      var createdTom = http.send("POST", "/v1/routines", http.tokenFor("tom"), createTom);
      assertEquals(201, createdTom.statusCode(), createdTom.body());
      var tomRoutineId = YamlUtil.parseMap(createdTom.body()).get("id").toString();
      recorder.canonicalId(tomRoutineId);

      // Seed two completed historical runs for ops-brief (for S3/S4 paging goldens)
      var run1Id = Ids.newId().toString();
      var run2Id = Ids.newId().toString();
      var activeRunId = Ids.newId().toString();
      recorder.canonicalId(run1Id);
      recorder.canonicalId(run2Id);
      recorder.canonicalId(activeRunId);

      var tBase = bench.stores.clock().instant();
      bench
          .stores
          .db()
          .execute(
              """
              INSERT INTO routine_runs (
                  id, routine_id, trigger_source, thread_id, status, cost_cents, summary,
                  started_at, ended_at, billing_source)
              VALUES (?1, ?2, 'schedule', NULL, 'completed', 12, 'Reviewed 3 PRs.', ?3, ?4, 'api_key')""",
              run1Id,
              routineId,
              tBase.minusSeconds(120),
              tBase.minusSeconds(90));
      bench
          .stores
          .db()
          .execute(
              """
              INSERT INTO routine_runs (
                  id, routine_id, trigger_source, thread_id, status, cost_cents, summary,
                  started_at, ended_at, billing_source)
              VALUES (?1, ?2, 'manual', NULL, 'noop', 0, 'Nothing changed.', ?3, ?4, 'subscription')""",
              run2Id,
              routineId,
              tBase.minusSeconds(60),
              tBase.minusSeconds(50));

      // Create an active working thread + open turn with `doing` for ops-brief (S1)
      var runThreadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "s1-run-thread",
                              "title",
                              "Ops Brief — morning sweep",
                              "text",
                              "Checking open deploys.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(runThreadId);
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
                  + " VALUES (?1, 'claude-code', 0, 1)",
              runThreadId);
      bench
          .stores
          .db()
          .execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", runThreadId);
      var chats = new ChatStore(bench.stores.db());
      chats.open(
          new ChatStore.Chat(
              "sess-s1",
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
              tBase,
              null,
              runThreadId));
      bench.turnStore.claim(runThreadId, "claude-code", "sess-s1", 0L, 1L);
      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_turns SET doing = 'Checking CI pipelines' WHERE thread_id = ?1",
              runThreadId);
      bench
          .stores
          .db()
          .execute(
              """
              INSERT INTO routine_runs (
                  id, routine_id, trigger_source, thread_id, status, cost_cents, started_at)
              VALUES (?1, ?2, 'schedule', ?3, 'running', 0, ?4)""",
              activeRunId,
              routineId,
              runThreadId,
              tBase);

      // S1/S6/S8: GET /v1/company/agents (working ops-brief with run + owner_auth_source,
      // deal-scout with needs_sign_in_by_name)
      recorder.record(http::send, "company-agents-working", "GET", "/v1/company/agents", sam, null);

      // S7: GET /v1/company/agents/{id} and GET /v1/routines/{id}
      recorder.record(
          http::send, "company-agent-get", "GET", "/v1/company/agents/" + routineId, sam, null);
      recorder.record(http::send, "routine-get", "GET", "/v1/routines/" + routineId, sam, null);

      // S3/S4: GET /v1/routines/{id}/runs?limit=1 (first page) + next page with before cursor
      var runsPreview =
          YamlUtil.parseMap(
              http.send("GET", "/v1/routines/" + routineId + "/runs?limit=1", sam, null).body());
      var nextToken = (String) runsPreview.get("next");
      assertNotNull(nextToken, "first page of runs must carry next cursor");
      HomeAndInboxQWireGoldens.pinCursor(recorder, nextToken, List.of(activeRunId, run2Id, run1Id));
      recorder.record(
          http::send,
          "routine-runs-first-page",
          "GET",
          "/v1/routines/" + routineId + "/runs?limit=1",
          sam,
          null);

      var page2Preview =
          YamlUtil.parseMap(
              http.send(
                      "GET",
                      "/v1/routines/" + routineId + "/runs?before=" + nextToken + "&limit=1",
                      sam,
                      null)
                  .body());
      var nextToken2 = (String) page2Preview.get("next");
      assertNotNull(nextToken2, "second page of 3 runs must carry next cursor");
      HomeAndInboxQWireGoldens.pinCursor(
          recorder, nextToken2, List.of(activeRunId, run2Id, run1Id));
      recorder.record(
          http::send,
          "routine-runs-next-page",
          "GET",
          "/v1/routines/" + routineId + "/runs?before=" + nextToken + "&limit=1",
          sam,
          null);

      // Finish active run so S5 POST /v1/routines/{id}:run can claim a fresh manual run
      bench
          .stores
          .db()
          .execute(
              "UPDATE routine_runs SET status = 'completed', ended_at = ?2 WHERE id = ?1",
              activeRunId,
              tBase.plusSeconds(10));
      bench.chat.clock.advance(Duration.ofSeconds(15));

      // S5: POST /v1/routines/{id}:run (202 with Seq)
      recorder.record(
          http::send, "routine-run-now", "POST", "/v1/routines/" + routineId + ":run", sam, null);

      // S2/S5: PUT /v1/routines/{id} {"enabled":false} (200 with paused_at + paused_by + Seq)
      recorder.record(
          http::send,
          "routine-paused",
          "PUT",
          "/v1/routines/" + routineId,
          sam,
          Map.of("enabled", false));

      // S5: PATCH /v1/server {"agents_paused":false} (200 with Seq, admin ada)
      http.send("PATCH", "/v1/server", ada, Map.of("agents_paused", true));
      recorder.record(
          http::send,
          "server-agents-resumed",
          "PATCH",
          "/v1/server",
          ada,
          Map.of("agents_paused", false));
    }
  }
}
