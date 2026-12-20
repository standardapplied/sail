/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;

/**
 * Records the K4 (Slice 4: Configure) {@code wire-next/} goldens for {@link WireGoldensTest}:
 * inline {@code triggers} and {@code daily_spent_cents} on {@code GET /v1/routines} (K4a/K4b),
 * company-wide {@code agents_paused} and {@code daily_spent_cents} on {@code PATCH /v1/server} and
 * {@code GET /v1/me} (K4b/K4c), indexed unfiltered {@code GET /v1/traces} (K4d), and mentionable
 * Company Agents on {@code GET /v1/channels/{c}/members} and {@code POST /v1/threads/{t}/agents}
 * (K4e).
 */
final class ConfigureWireGoldens {

  private ConfigureWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var traces = new ColdTraceStore(dir.resolve("traces"), bench.stores.clock())) {
      var automation = SailApiServer.Automation.open(bench.stores).withTraces(traces);
      try (var http = new ThreadHttp(bench, TurnWireGoldens.door(), automation)) {
        recorder.pinId(
            new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
        recorder.pinId(bench.samId, adaPin);
        recorder.pinId(bench.adaId, bobPin);
        var sam = http.tokenFor("sam");
        var ada = http.tokenFor("ada");
        var now = DateTimeUtils.now();

        Acting.system(
            () ->
                new ProjectStore(bench.stores.db())
                    .upsert(
                        TestDefinitions.yaml(
                            "name: acme\nagent:\n  type: claude-code\n"
                                + "  install: [claude-code]\n")));
        var opsCh = bench.acmeChannel.id();
        bench
            .stores
            .db()
            .execute(
                "DELETE FROM channel_members WHERE channel_id = ?1 AND member_id <> ?2",
                opsCh,
                bench.samId);

        var cosResp =
            http.send(
                "POST",
                "/v1/routines",
                sam,
                Map.of(
                    "slug",
                    "chief-of-staff",
                    "name",
                    "Chief of Staff",
                    "trigger_kind",
                    "schedule",
                    "schedule_cron",
                    "0 8 * * 1-5",
                    "timezone",
                    "UTC",
                    "channel_id",
                    opsCh,
                    "agent",
                    "claude-code",
                    "prompt",
                    "Morning briefing.",
                    "daily_budget_cents",
                    2000));
        assertEquals(201, cosResp.statusCode(), cosResp.body());
        var cosId = YamlUtil.parseMap(cosResp.body()).get("id").toString();

        assertEquals(
            201,
            http.send(
                    "POST",
                    "/v1/routines/" + cosId + "/triggers",
                    sam,
                    Map.of("kind", "schedule", "schedule_cron", "30 8 * * 1-5", "timezone", "UTC"))
                .statusCode());
        assertEquals(
            201,
            http.send(
                    "POST",
                    "/v1/routines/" + cosId + "/triggers",
                    sam,
                    Map.of(
                        "kind", "event", "event_type", "thread.added", "event_channel_id", opsCh))
                .statusCode());

        var routines = new RoutineStore(bench.stores.db(), bench.stores.clock());
        var run = routines.claimManual(bench.samId, cosId, true, now).orElseThrow();
        routines.completeRun(
            run.run().id(), RoutineTypes.RunStatus.COMPLETED, 342L, "Morning brief.", null, now);

        // K4a + K4b: GET /v1/routines with inline triggers + daily_spent_cents.
        recorder.record(
            http::send, "routines-with-triggers-and-spend", "GET", "/v1/routines", sam, null);

        // K4e: GET /v1/channels/{c}/members surfacing Company Agent alongside people & harnesses.
        recorder.record(
            http::send,
            "channel-members-company-agents",
            "GET",
            "/v1/channels/" + opsCh + "/members",
            sam,
            null);

        var threadId =
            bench
                .stores
                .threads()
                .createThread(
                    bench.samId,
                    opsCh,
                    "th-k4-golden",
                    "Renewal strategy",
                    "Let's pull in Chief of Staff.",
                    ThreadStore.Visibility.CHANNEL,
                    List.of(),
                    "none")
                .value()
                .id();
        var addAgentBody = Map.<String, Object>of("id", "chief-of-staff");
        recorder.record(
            http::send,
            "thread-company-agent-added",
            "POST",
            "/v1/threads/" + threadId + "/agents",
            sam,
            addAgentBody);

        // K4d: GET /v1/traces without thread_id.
        traces.openRun(
            new ColdTraceStore.OpenRun(
                "tr-k4-1",
                run.run().id(),
                "acme",
                threadId,
                "claude-code",
                "helios",
                "anthropic/claude-sonnet-4-6",
                false,
                false,
                false,
                "api_key"));
        traces.finishRun("tr-k4-1", "completed", 1200L, 340L, 3_420_000L);
        recorder.record(http::send, "traces-recent", "GET", "/v1/traces?limit=10", sam, null);

        // K4b + K4c: PATCH /v1/server with agents_paused + daily_budget_cents + daily_spent_cents,
        // followed by GET /v1/me.
        var pauseBody = Map.<String, Object>of("daily_budget_cents", 10_000, "agents_paused", true);
        recorder.record(
            http::send, "server-paused-and-spend", "PATCH", "/v1/server", ada, pauseBody);
        recorder.record(http::send, "me-server-paused-and-spend", "GET", "/v1/me", sam, null);
      }
    }
  }
}
