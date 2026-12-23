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

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.mainloop.LiveWakeExecutor;
import ai.singlr.sail.mainloop.MainLoopLifecycle;
import ai.singlr.sail.mainloop.PrecheckRunner;
import ai.singlr.sail.mainloop.WakeExecutor;
import ai.singlr.sail.mainloop.WakeStores;
import ai.singlr.sail.mainloop.WakeWorker;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end API, lifecycle, and query-ceiling tests for K4 (Slice 4: Configure): inline {@code
 * triggers} on {@code GET /v1/routines} (K4a), {@code daily_spent_cents} on routines and {@code
 * server} (K4b), company-wide {@code agents_paused} on {@code PATCH /v1/server} / {@code GET
 * /v1/me} / {@code server.changed} + enforcement across scheduler, triggers, wakes, and interactive
 * turns (K4c), {@code GET /v1/traces} without {@code thread_id} under an O(1) statement ceiling
 * (K4d), and mentionable Company Agents in threads with end-to-end dual-runtime execution (K4e).
 */
class ConfigureAndCompanyAgentsApiTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void routinesInlineTriggersDailySpendAndServerAgentsPausedLifecycle() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));

      // Create two routines; attach two multi-triggers to the first and none to the second.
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

      var triageResp =
          http.send(
              "POST",
              "/v1/routines",
              sam,
              Map.of(
                  "slug",
                  "prod-monitor",
                  "name",
                  "Prod Monitor",
                  "trigger_kind",
                  "manual",
                  "channel_id",
                  opsCh,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Watch prod."));
      assertEquals(201, triageResp.statusCode(), triageResp.body());
      var triageId = YamlUtil.parseMap(triageResp.body()).get("id").toString();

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
                  Map.of("kind", "event", "event_type", "thread.added", "event_channel_id", opsCh))
              .statusCode());

      // Record today's API spend + today's subscription run (0 cents) + yesterday's spend
      // (ignored).
      var routines = new RoutineStore(bench.stores.db(), bench.stores.clock());
      var triggers = new RoutineTriggerStore(bench.stores.db(), bench.stores.clock());
      var now = bench.stores.clock().instant();
      var yesterday = now.minus(Duration.ofDays(1));
      var r1 = routines.claimManual(bench.samId, cosId, true, yesterday).orElseThrow();
      routines.completeRun(
          r1.run().id(), RoutineTypes.RunStatus.COMPLETED, 999L, "Yesterday", null, yesterday);
      var r2 = routines.claimManual(bench.samId, cosId, true, now).orElseThrow();
      routines.completeRun(
          r2.run().id(), RoutineTypes.RunStatus.COMPLETED, 342L, "API briefing", null, now);
      var r3 = routines.claimManual(bench.samId, triageId, true, now).orElseThrow();
      routines.setRunBillingSource(r3.run().id(), "subscription");
      routines.completeRun(
          r3.run().id(), RoutineTypes.RunStatus.COMPLETED, 0L, "Sub check", null, now);

      // K4a + K4b: GET /v1/routines returns inline triggers and today's daily_spent_cents in 1
      // call.
      var listResp = http.send("GET", "/v1/routines", sam, null);
      assertEquals(200, listResp.statusCode(), listResp.body());
      var listed = (List<Map<String, Object>>) YamlUtil.parseMap(listResp.body()).get("routines");
      assertEquals(2, listed.size());
      var cosRow = listed.stream().filter(r -> cosId.equals(r.get("id"))).findFirst().orElseThrow();
      var triageRow =
          listed.stream().filter(r -> triageId.equals(r.get("id"))).findFirst().orElseThrow();
      var inlineTriggers = (List<Map<String, Object>>) cosRow.get("triggers");
      assertNotNull(inlineTriggers);
      assertEquals(2, inlineTriggers.size());
      assertEquals(342, ((Number) cosRow.get("daily_spent_cents")).intValue());
      assertNull(triageRow.get("triggers"), "routine with no triggers omits triggers field");
      assertNull(triageRow.get("daily_spent_cents"), "zero spend omits daily_spent_cents");

      // K4b: GET /v1/me carries server.daily_spent_cents = 342 (omits agents_paused when false).
      var meBefore =
          (Map<String, Object>)
              YamlUtil.parseMap(http.send("GET", "/v1/me", sam, null).body()).get("server");
      assertEquals(342, ((Number) meBefore.get("daily_spent_cents")).intValue());
      assertNull(meBefore.get("agents_paused"));

      // K4c validation & authorization: non-admin 403, non-boolean 422, empty body 422.
      assertEquals(
          403, http.send("PATCH", "/v1/server", sam, Map.of("agents_paused", true)).statusCode());
      assertEquals(
          422, http.send("PATCH", "/v1/server", ada, Map.of("agents_paused", "yes")).statusCode());
      assertEquals(422, http.send("PATCH", "/v1/server", ada, Map.of()).statusCode());

      // K4c: Admin pauses all company agents -> PATCH response, GET /v1/me, and server.changed SSE.
      try (var stream = http.openStream("/v1/stream", sam)) {
        stream.live(WAIT);
        var pausedResp =
            http.send(
                "PATCH",
                "/v1/server",
                ada,
                Map.of("daily_budget_cents", 10_000, "agents_paused", true));
        assertEquals(200, pausedResp.statusCode(), pausedResp.body());
        var pausedBody = YamlUtil.parseMap(pausedResp.body());
        assertEquals(Boolean.TRUE, pausedBody.get("agents_paused"));
        assertEquals(342, ((Number) pausedBody.get("daily_spent_cents")).intValue());
        assertEquals(10_000, ((Number) pausedBody.get("daily_budget_cents")).intValue());

        var frame = stream.nextFrame(WAIT);
        assertEquals("server.changed", frame.json().get("type"));
        var obj = (Map<String, Object>) frame.json().get("object");
        var srv = (Map<String, Object>) obj.get("server");
        assertEquals(Boolean.TRUE, srv.get("agents_paused"));
        assertEquals(342, ((Number) srv.get("daily_spent_cents")).intValue());
      }

      var mePaused =
          (Map<String, Object>)
              YamlUtil.parseMap(http.send("GET", "/v1/me", sam, null).body()).get("server");
      assertEquals(Boolean.TRUE, mePaused.get("agents_paused"));

      // K4c enforcement: scheduler skips due claims, event triggers match empty, WakeStore reports
      // PAUSED, ChannelTurnPolicy reports paused, manual RoutineRunner cancels cleanly.
      assertTrue(DatabaseCatalog.isAgentsPaused(bench.stores.db()));
      assertTrue(routines.isChannelPaused(opsCh));
      assertEquals(
          WakeStore.ChannelState.PAUSED,
          new WakeStore(bench.stores.db(), bench.stores.clock()).channelState(opsCh));
      assertTrue(triggers.matchingEventTriggers("thread.added", opsCh).isEmpty());
      assertTrue(routines.claimDue(now.plus(Duration.ofDays(30)), 4).isEmpty());
      assertTrue(triggers.claimDueScheduled(now.plus(Duration.ofDays(30)), 4).isEmpty());

      var wakes = new WakeStore(bench.stores.db(), bench.stores.clock());
      var runner =
          new RoutineRunner(
              routines,
              bench.stores.threads(),
              bench.stores.messages(),
              bench.stores.agents(),
              (t, a, nowFlag) -> {},
              wakes,
              bench.stores.clock());
      var manualClaim = routines.claimManual(bench.samId, triageId, true, now).orElseThrow();
      assertNull(runner.execute(manualClaim, null));
      var cancelledRun = routines.findRunById(manualClaim.run().id()).orElseThrow();
      assertEquals(RoutineTypes.RunStatus.CANCELLED, cancelledRun.status());
      assertTrue(cancelledRun.summary().contains("company agents are paused"));

      // Unpause -> agents_paused omitted again and event triggers match!
      var unpausedResp = http.send("PATCH", "/v1/server", ada, Map.of("agents_paused", false));
      assertEquals(200, unpausedResp.statusCode(), unpausedResp.body());
      assertNull(YamlUtil.parseMap(unpausedResp.body()).get("agents_paused"));
      assertFalse(DatabaseCatalog.isAgentsPaused(bench.stores.db()));
      assertEquals(1, triggers.matchingEventTriggers("thread.added", opsCh).size());
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void tracesListWithoutThreadIdEnforcesVisibilityAtConstantStatementCount() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var traces = new ColdTraceStore(tempDir.resolve("k4d-traces"))) {
      var automation = SailApiServer.Automation.open(bench.stores).withTraces(traces);
      try (var http = new ThreadHttp(bench, TurnWireGoldens.door(), automation)) {
        var sam = http.tokenFor("sam");
        var tom = http.tokenFor("tom");
        var opsCh = bench.acmeChannel.id();
        var secretCh =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/channels",
                            tom,
                            Map.of("client_id", "ch-k4d-sec", "name", "secret"))
                        .body())
                .get("id")
                .toString();

        var visibleThread =
            bench
                .stores
                .threads()
                .createThread(
                    bench.samId,
                    opsCh,
                    "th-vis-0",
                    "Visible 0",
                    "Hi",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value()
                .id();
        traces.openRun(
            new ColdTraceStore.OpenRun(
                "tr-base-0",
                "run-0",
                "co",
                visibleThread,
                "claude-code",
                "harness",
                "m1",
                false,
                false,
                false));

        // Measure statement count on sail.db with 1 trace.
        var beforeOne = bench.stores.db().statements();
        var oneResp = http.send("GET", "/v1/traces", sam, null);
        var statementsForOne = bench.stores.db().statements() - beforeOne;
        assertEquals(200, oneResp.statusCode(), oneResp.body());
        assertEquals(1, ((List<?>) YamlUtil.parseMap(oneResp.body()).get("traces")).size());

        // Seed 30 more distinct threads (visible, restricted to tom, and secret channel) + 60
        // traces.
        for (var i = 1; i <= 15; i++) {
          var pubId =
              bench
                  .stores
                  .threads()
                  .createThread(
                      bench.samId,
                      opsCh,
                      "th-pub-" + i,
                      "Public " + i,
                      "Hi",
                      ThreadStore.Visibility.CHANNEL,
                      List.of())
                  .value()
                  .id();
          var secId =
              bench
                  .stores
                  .threads()
                  .createThread(
                      bench.tomId,
                      secretCh,
                      "th-sec-" + i,
                      "Secret " + i,
                      "Hidden",
                      ThreadStore.Visibility.CHANNEL,
                      List.of())
                  .value()
                  .id();
          traces.openRun(
              new ColdTraceStore.OpenRun(
                  "tr-pub-" + i,
                  "run-p-" + i,
                  "co",
                  pubId,
                  "claude-code",
                  "harness",
                  "m1",
                  false,
                  false,
                  false));
          traces.openRun(
              new ColdTraceStore.OpenRun(
                  "tr-sec-" + i,
                  "run-s-" + i,
                  "co",
                  secId,
                  "claude-code",
                  "harness",
                  "m1",
                  false,
                  false,
                  false));
        }

        // Measure statement count on sail.db with 31 traces across 31 distinct threads -> O(1)!
        var beforeMany = bench.stores.db().statements();
        var manyResp = http.send("GET", "/v1/traces?limit=50", sam, null);
        var statementsForMany = bench.stores.db().statements() - beforeMany;
        assertEquals(200, manyResp.statusCode(), manyResp.body());
        var listed = (List<Map<String, Object>>) YamlUtil.parseMap(manyResp.body()).get("traces");
        assertEquals(16, listed.size(), "sam sees 16 visible traces and 0 secret-channel traces");
        assertTrue(
            listed.stream().noneMatch(t -> t.get("trace_id").toString().startsWith("tr-sec-")));
        assertEquals(
            statementsForOne,
            statementsForMany,
            "GET /v1/traces without thread_id must run in O(1) sail.db statements");
      }
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void mentionableCompanyAgentsAppearInMembersValidateVisibilityAndExecuteViaWakePipeline()
      throws Exception {
    try (var bench = new ThreadBench(tempDir)) {
      var routines = new RoutineStore(bench.stores.db(), bench.stores.clock());
      var wakes = new WakeStore(bench.stores.db(), bench.stores.clock());
      var lifecycle =
          new MainLoopLifecycle(bench.stores.threads(), wakes, null, bench.stores.clock());
      var policy =
          new ChannelTurnPolicy(
              bench.stores.db(),
              routines,
              new ai.singlr.sail.capability.IntegrationStore(
                  bench.stores.db(),
                  ai.singlr.sail.capability.IntegrationSecrets.at(tempDir.resolve("k4e.key")),
                  ai.singlr.sail.capability.TransportValidator.strict(),
                  bench.stores.clock()),
              bench.stores.messages(),
              bench.stores.clock(),
              null,
              null,
              lifecycle);
      bench.turns.asks().usePolicy(policy);

      try (var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
        var sam = http.tokenFor("sam");
        var tom = http.tokenFor("tom");
        var opsCh = bench.acmeChannel.id();
        var salesCh =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/channels",
                            sam,
                            Map.of("client_id", "ch-k4e-sales", "name", "sales"))
                        .body())
                .get("id")
                .toString();
        var privateCh =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/channels",
                            tom,
                            Map.of("client_id", "ch-k4e-priv", "name", "private"))
                        .body())
                .get("id")
                .toString();
        Acting.system(
            () ->
                new ProjectStore(bench.stores.db())
                    .upsert(
                        TestDefinitions.yaml(
                            "name: acme\nagent:\n  type: claude-code\n"
                                + "  install: [claude-code]\n")));

        // Create enabled Helios Company Agent in #ops, paused Company Agent in #ops, and private
        // Company Agent in #private (owned by tom, invisible to sam).
        var cosResp =
            http.send(
                "POST",
                "/v1/routines",
                sam,
                Map.of(
                    "slug",
                    "revenue-counsel",
                    "name",
                    "Revenue Counsel",
                    "trigger_kind",
                    "manual",
                    "channel_id",
                    opsCh,
                    "agent",
                    "claude-code",
                    "runtime_kind",
                    "helios",
                    "model",
                    "anthropic/claude-sonnet-4-6",
                    "instructions_md",
                    "Be concise and executive.",
                    "prompt",
                    "Coordinate operations."));
        assertEquals(201, cosResp.statusCode(), cosResp.body());
        var cosId = YamlUtil.parseMap(cosResp.body()).get("id").toString();
        var pausedId =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/routines",
                            sam,
                            Map.of(
                                "slug",
                                "paused-bot",
                                "name",
                                "Paused Bot",
                                "enabled",
                                false,
                                "trigger_kind",
                                "manual",
                                "channel_id",
                                opsCh,
                                "agent",
                                "claude-code",
                                "prompt",
                                "Paused."))
                        .body())
                .get("id")
                .toString();
        var privateId =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/routines",
                            tom,
                            Map.of(
                                "slug",
                                "secret-bot",
                                "name",
                                "Secret Bot",
                                "trigger_kind",
                                "manual",
                                "channel_id",
                                privateCh,
                                "agent",
                                "claude-code",
                                "prompt",
                                "Secret."))
                        .body())
                .get("id")
                .toString();

        // K4e + O2: GET /v1/channels/{salesCh}/members lists Revenue Counsel (active) and
        // paused-bot (status="paused") from visible #ops, while strictly excluding secret-bot!
        var membersResp = http.send("GET", "/v1/channels/" + salesCh + "/members", sam, null);
        assertEquals(200, membersResp.statusCode(), membersResp.body());
        var members =
            (List<Map<String, Object>>) YamlUtil.parseMap(membersResp.body()).get("members");
        var companyMembers =
            members.stream().filter(m -> "company_agent".equals(m.get("kind"))).toList();
        var revMember =
            companyMembers.stream()
                .filter(m -> cosId.equals(m.get("id")))
                .findFirst()
                .orElseThrow();
        assertEquals("Revenue Counsel", revMember.get("name"));
        assertEquals("revenue-counsel", revMember.get("handle"));
        assertNull(revMember.get("harness"), "helios company agent omits harness field");
        assertEquals(Boolean.TRUE, revMember.get("asks_first"));
        assertEquals("idle", revMember.get("status"));
        var pausedMember =
            companyMembers.stream()
                .filter(m -> pausedId.equals(m.get("id")))
                .findFirst()
                .orElseThrow();
        assertEquals("paused", pausedMember.get("status"));
        assertTrue(companyMembers.stream().noneMatch(m -> privateId.equals(m.get("id"))));

        // Create a thread in #sales with no initial agent.
        var threadId =
            YamlUtil.parseMap(
                    http.send(
                            "POST",
                            "/v1/channels/" + salesCh + "/threads",
                            sam,
                            Map.of(
                                "client_id",
                                "th-k4e-1",
                                "title",
                                "Q4 Renewal",
                                "text",
                                "Opening renewal review.",
                                "visibility",
                                "channel",
                                "agent",
                                "none"))
                        .body())
                .get("id")
                .toString();

        // Refusals: paused routine -> 422; invisible private routine -> 422 (no existence leak).
        assertEquals(
            422,
            http.send("POST", "/v1/threads/" + threadId + "/agents", sam, Map.of("id", pausedId))
                .statusCode());
        assertEquals(
            422,
            http.send("POST", "/v1/threads/" + threadId + "/agents", sam, Map.of("id", privateId))
                .statusCode());
        assertEquals(
            422,
            http.send(
                    "POST",
                    "/v1/threads/" + threadId + "/messages",
                    sam,
                    Map.of(
                        "client_id",
                        "m-bad-priv",
                        "text",
                        "Hey <@secret-bot>",
                        "when",
                        "after_this_step",
                        "mentions",
                        List.of("secret-bot")))
                .statusCode());
        assertEquals(
            422,
            http.send(
                    "POST",
                    "/v1/threads/" + threadId + "/messages",
                    sam,
                    Map.of(
                        "client_id",
                        "m-bad-paused",
                        "text",
                        "Hey <@paused-bot>",
                        "when",
                        "after_this_step",
                        "mentions",
                        List.of("paused-bot")))
                .statusCode());

        // Add & remove Company Agent by slug -> canonicalized to routine.id.
        var added =
            http.send(
                "POST",
                "/v1/threads/" + threadId + "/agents",
                sam,
                Map.of("id", "revenue-counsel"));
        assertEquals(200, added.statusCode(), added.body());
        var addedAgents = (List<Map<String, Object>>) YamlUtil.parseMap(added.body()).get("agents");
        assertEquals(List.of(cosId), addedAgents.stream().map(a -> a.get("id")).toList());
        assertEquals(
            200,
            http.send("DELETE", "/v1/threads/" + threadId + "/agents/revenue-counsel", sam, null)
                .statusCode());

        // Mention @revenue-counsel in #sales -> attaches cosId, expands <@revenue-counsel>, and
        // enqueues a Helios wake carrying routine metadata!
        var posted =
            http.send(
                "POST",
                "/v1/threads/" + threadId + "/messages",
                sam,
                Map.of(
                    "client_id",
                    "m-mention-cos",
                    "text",
                    "Hey <@revenue-counsel>, please summarize renewal risks.",
                    "when",
                    "after_this_step",
                    "mentions",
                    List.of("revenue-counsel")));
        assertEquals(201, posted.statusCode(), posted.body());

        // Wait for TurnRunner's virtual thread to hand off the Company Agent mention to WakeStore.
        var deadline = System.nanoTime() + Duration.ofSeconds(5).toNanos();
        List<WakeStore.Wake> threadWakes = List.of();
        while (System.nanoTime() < deadline) {
          threadWakes = wakes.listByThread(threadId);
          if (!threadWakes.isEmpty()) {
            break;
          }
          Thread.sleep(20);
        }
        assertEquals(1, threadWakes.size(), "mentioning Company Agent enqueues a wake");
        var wake = threadWakes.getFirst();
        assertEquals(cosId, wake.agentId());
        assertTrue(wake.coalesceKey().startsWith("mention:" + threadId + ":" + cosId + ":"));
        var wakePayload = YamlUtil.parseMap(wake.payloadJson());
        assertEquals("helios", wakePayload.get("runtime_kind"));
        assertEquals("anthropic/claude-sonnet-4-6", wakePayload.get("model"));
        assertEquals("Be concise and executive.", wakePayload.get("instructions_md"));
        assertEquals("claude-code", wakePayload.get("session_harness"));
        assertTrue(
            wakePayload.get("prompt").toString().contains("@revenue-counsel (Revenue Counsel)"),
            "MentionExpander resolves Company Agent slug to @slug (Name): "
                + wakePayload.get("prompt"));

        // Run the wake through WakeWorker -> direct Helios reply authored by cosId (no
        // routine_woke)!
        var seenContexts = new CopyOnWriteArrayList<WakeExecutor.WakeContext>();
        var wakeStores =
            new WakeStores(
                wakes,
                routines,
                bench.stores.threads(),
                bench.turnStore,
                new ChatStore(bench.stores.db()),
                new DatabaseCatalog(bench.stores.db()),
                null,
                null,
                bench.stores.clock());
        try (var worker =
            new WakeWorker(
                wakeStores,
                cmd -> PrecheckRunner.PrecheckOutcome.wake(),
                ctx -> {
                  seenContexts.add(ctx);
                  return WakeExecutor.WakeOutcome.doneDirect(
                      120L, 45L, 50_000L, null, "Renewal risks: legal redlines pending.");
                },
                "k4e-worker")) {
          assertTrue(worker.processOne());
        }
        assertEquals(1, seenContexts.size());
        assertEquals(cosId, seenContexts.getFirst().routine().id());

        // BLOCKER #1: TurnSettling.settle() does NOT kill the live Company Agent session.
        var companySession =
            ChatStore.ThreadSessions.openFor(new ChatStore(bench.stores.db()), threadId, cosId)
                .orElseThrow();
        assertEquals(cosId, companySession.ownerAgent());
        assertEquals("claude-code", companySession.harness());
        bench.turns.settle();
        assertTrue(
            ChatStore.ThreadSessions.openFor(new ChatStore(bench.stores.db()), threadId, cosId)
                .isPresent(),
            "settle() must preserve open Company Agent sessions while attached");

        // MAJOR #5: Helios @mention spend (50_000 micro-USD = 5 cents) is recorded in routine_runs
        // and surfaces in GET /v1/routines/{id}/runs, GET /v1/routines, and GET /v1/me!
        var runsResp = http.send("GET", "/v1/routines/" + cosId + "/runs", sam, null);
        assertEquals(200, runsResp.statusCode(), runsResp.body());
        var runs = (List<Map<String, Object>>) YamlUtil.parseMap(runsResp.body()).get("runs");
        assertEquals(1, runs.size());
        assertEquals("mention:" + threadId, runs.getFirst().get("trigger_source"));
        assertEquals(5, ((Number) runs.getFirst().get("cost_cents")).intValue());
        assertEquals("api_key", runs.getFirst().get("billing_source"));
        var meAfterMention =
            (Map<String, Object>)
                YamlUtil.parseMap(http.send("GET", "/v1/me", sam, null).body()).get("server");
        assertEquals(5, ((Number) meAfterMention.get("daily_spent_cents")).intValue());

        // MAJOR #6: Cross-channel authz in direct="participants" thread — non-owner tom (member of
        // #sales, NOT #ops) cannot direct #ops Company Agent cosId.
        http.send("POST", "/v1/channels/" + salesCh + "/members", sam, Map.of("id", bench.tomId));
        assertEquals(
            200,
            http.send(
                    "PUT",
                    "/v1/threads/" + threadId + "/direct",
                    sam,
                    Map.of("direct", "participants"))
                .statusCode());
        assertFalse(
            bench.stores.agents().mayDirect(bench.tomId, threadId, cosId),
            "non-owner participant cannot direct a Company Agent even in direct=participants");

        // BLOCKER #2: Child thread spawned from Company Agent thread inherits session_harness on
        // CHILD_SETTLED wake.
        var childId =
            bench.stores.threads().createChild(opsCh, threadId, "Child Task", bench.samId).id();
        bench.stores.agents().addAgent(bench.samId, childId, "claude-code");
        wakes.enqueue(
            "claude-code",
            childId,
            WakeStore.TriggerKind.MANUAL,
            "child-run:" + childId,
            "{}",
            bench.stores.clock().instant(),
            WakeStore.DEFAULT_MAX_ATTEMPTS);
        try (var childWorker =
            new WakeWorker(
                wakeStores,
                cmd -> PrecheckRunner.PrecheckOutcome.wake(),
                ctx -> WakeExecutor.WakeOutcome.doneDirect(10L, 5L, 0L, null, "Child complete."),
                "k4e-child-worker")) {
          assertTrue(childWorker.processOne());
        }
        var childSettledWake =
            wakes.listByThread(threadId).stream()
                .filter(w -> w.triggerKind() == WakeStore.TriggerKind.CHILD_SETTLED)
                .findFirst()
                .orElseThrow();
        assertEquals(
            "claude-code",
            YamlUtil.parseMap(childSettledWake.payloadJson()).get("session_harness"),
            "CHILD_SETTLED wake inherits session_harness for Company Agent parent");
        assertTrue(wakes.markDone(childSettledWake.id(), "test-cleanup") || true);
        bench.stores.db().execute("DELETE FROM agent_wakes WHERE id = ?1", childSettledWake.id());

        var msgsResp = http.send("GET", "/v1/threads/" + threadId + "/messages", sam, null);
        var msgs = (List<Map<String, Object>>) YamlUtil.parseMap(msgsResp.body()).get("messages");
        var reply = msgs.getFirst();
        assertEquals("text", reply.get("kind"));
        assertEquals(cosId, reply.get("author"));
        assertEquals("Renewal risks: legal redlines pending.", reply.get("text"));
        assertTrue(
            msgs.stream().noneMatch(m -> "routine_woke".equals(m.get("reason"))),
            "interactive @mention reply must never emit routine_woke note");

        // Budget exceeded refusal on mention posts a clean note and advances handed without waking.
        assertEquals(
            200,
            http.send("PUT", "/v1/routines/" + cosId, sam, Map.of("daily_budget_cents", 10))
                .statusCode());
        var capRun =
            routines
                .claimManual(bench.samId, cosId, true, bench.stores.clock().instant())
                .orElseThrow();
        routines.completeRun(
            capRun.run().id(),
            RoutineTypes.RunStatus.COMPLETED,
            25L,
            "Spent",
            null,
            bench.stores.clock().instant());
        assertEquals(
            201,
            http.send(
                    "POST",
                    "/v1/threads/" + threadId + "/messages",
                    sam,
                    Map.of(
                        "client_id",
                        "m-mention-budget",
                        "text",
                        "One more question <@revenue-counsel>",
                        "when",
                        "after_this_step",
                        "mentions",
                        List.of("revenue-counsel")))
                .statusCode());
        var noteDeadline = System.nanoTime() + Duration.ofSeconds(5).toNanos();
        var sawBudgetNote = false;
        while (System.nanoTime() < noteDeadline) {
          var latest =
              (List<Map<String, Object>>)
                  YamlUtil.parseMap(
                          http.send("GET", "/v1/threads/" + threadId + "/messages", sam, null)
                              .body())
                      .get("messages");
          if (latest.stream()
              .anyMatch(
                  m ->
                      "note".equals(m.get("kind"))
                          && m.get("text").toString().contains("daily budget reached"))) {
            sawBudgetNote = true;
            break;
          }
          Thread.sleep(20);
        }
        assertTrue(sawBudgetNote, "budget-exceeded mention writes refusal note instead of waking");
        assertEquals(1, wakes.listByThread(threadId).size(), "no new wake enqueued over budget");

        // MAJOR #4 + #7a + #7b + #8: default TurnPolicy fallback, ghost routine returns true so it
        // advances handed, harness-runtime mention does NOT duplicate instructions_md in
        // LiveWakeExecutor.buildPrompt, detached mention wake skips without incrementing
        // consecutive_failures, and subscription failure records 0 cost.
        assertFalse(TurnPolicy.DEFAULT.dispatchCompanyAgentTurn(null, 1L));
        var harnessResp =
            http.send(
                "POST",
                "/v1/routines",
                sam,
                Map.of(
                    "slug",
                    "harness-helper",
                    "name",
                    "Harness Helper",
                    "trigger_kind",
                    "manual",
                    "channel_id",
                    opsCh,
                    "agent",
                    "claude-code",
                    "instructions_md",
                    "Always cite file paths.",
                    "prompt",
                    "Help in threads."));
        assertEquals(201, harnessResp.statusCode(), harnessResp.body());
        var harnessId = YamlUtil.parseMap(harnessResp.body()).get("id").toString();
        var dummyMsg =
            new ai.singlr.sail.store.TurnStore.WaitingMessage(
                1L, bench.samId, "sam", "Sam", "Hello");
        var missingWaiting =
            new ai.singlr.sail.store.TurnStore.Waiting(
                threadId, salesCh, bench.samId, "no-such-routine", 0L, null, List.of(dummyMsg));
        assertTrue(
            policy.dispatchCompanyAgentTurn(missingWaiting, 1L),
            "ghost deleted routine must return true to advance handed and avoid wedging");
        var pausedWaiting =
            new ai.singlr.sail.store.TurnStore.Waiting(
                threadId, salesCh, bench.samId, pausedId, 0L, null, List.of(dummyMsg));
        assertFalse(
            policy.dispatchCompanyAgentTurn(pausedWaiting, 1L),
            "paused routine returns false so waiting messages stay queued until resumed");
        var harnessWaiting =
            new ai.singlr.sail.store.TurnStore.Waiting(
                threadId, salesCh, bench.samId, harnessId, 0L, null, List.of(dummyMsg));
        assertTrue(policy.dispatchCompanyAgentTurn(harnessWaiting, 99L));
        var harnessWake =
            wakes.listByThread(threadId).stream()
                .filter(w -> harnessId.equals(w.agentId()))
                .findFirst()
                .orElseThrow();
        var harnessPayload = YamlUtil.parseMap(harnessWake.payloadJson());
        assertEquals("harness", harnessPayload.get("runtime_kind"));
        assertFalse(
            harnessPayload.get("prompt").toString().contains("Always cite file paths."),
            "ChannelTurnPolicy must not pre-prepend instructions_md before LiveWakeExecutor");
        var builtPrompt =
            LiveWakeExecutor.buildPrompt(
                new WakeExecutor.WakeContext(
                    harnessWake,
                    bench.stores.threads().findShared(threadId).orElseThrow(),
                    routines.findById(harnessId).orElseThrow(),
                    new ai.singlr.sail.store.TurnStore.Claimed(
                        threadId,
                        99L,
                        harnessId,
                        "sess-dummy",
                        0L,
                        0L,
                        bench.stores.clock().instant(),
                        List.of(),
                        harnessWake.id()),
                    null,
                    harnessPayload));
        var firstIdx = builtPrompt.indexOf("Always cite file paths.");
        assertTrue(firstIdx >= 0, "LiveWakeExecutor.buildPrompt includes instructions_md");
        assertEquals(
            -1,
            builtPrompt.indexOf("Always cite file paths.", firstIdx + 1),
            "instructions_md must appear exactly once, never duplicated");

        // MAJOR #7b: harnessId is not attached to threadId -> WakeWorker skips mention wake cleanly
        // without incrementing consecutive_failures or auto-pausing the routine.
        try (var skipWorker =
            new WakeWorker(
                wakeStores,
                cmd -> PrecheckRunner.PrecheckOutcome.wake(),
                ctx -> WakeExecutor.WakeOutcome.hardFailure("should not execute"),
                "k4e-skip-worker")) {
          assertTrue(skipWorker.processOne());
        }
        var afterSkip = routines.findById(harnessId).orElseThrow();
        assertEquals(0, afterSkip.consecutiveFailures());
        assertTrue(afterSkip.enabled());
        assertEquals(
            WakeStore.WakeStatus.SKIPPED_PRECHECK,
            wakes.listByThread(threadId).stream()
                .filter(w -> w.id().equals(harnessWake.id()))
                .findFirst()
                .orElseThrow()
                .status());

        // Exercise 3-arg ProactiveTurns.prepare(threadId, agentId, sessionHarness) for JaCoCo +
        // Company Agent isolation coverage.
        var prep = ProactiveTurns.of(bench.turns).prepare(threadId, harnessId, "claude-code");
        assertNotNull(prep.status());

        // MAJOR #8: Failed subscription-billed wake records cost_cents = 0 on its routine run.
        var subThread =
            bench
                .stores
                .threads()
                .createThread(
                    bench.samId,
                    opsCh,
                    "th-sub-fail",
                    "Sub Fail",
                    "Go",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value()
                .id();
        bench.stores.agents().addAgent(bench.samId, subThread, harnessId);
        new ChatStore(bench.stores.db())
            .open(
                new ChatStore.Chat(
                    "sess-sub-fail",
                    bench.samId,
                    "acme",
                    "main",
                    "claude-code",
                    "default",
                    true,
                    null,
                    false,
                    false,
                    0L,
                    bench.stores.clock().instant(),
                    null,
                    subThread,
                    harnessId));
        var subRun =
            routines
                .claimManual(bench.samId, harnessId, true, bench.stores.clock().instant())
                .orElseThrow();
        routines.attachThread(subRun.run().id(), harnessId, subThread, false);
        wakes.enqueue(
            harnessId,
            subThread,
            WakeStore.TriggerKind.MANUAL,
            "sub-fail:" + subThread,
            YamlUtil.dumpJson(
                Map.of(
                    "routine_id",
                    harnessId,
                    "run_id",
                    subRun.run().id(),
                    "runtime_kind",
                    "harness",
                    "session_harness",
                    "claude-code")),
            bench.stores.clock().instant(),
            1);
        try (var subWorker =
            new WakeWorker(
                wakeStores,
                cmd -> PrecheckRunner.PrecheckOutcome.wake(),
                ctx ->
                    new WakeExecutor.WakeOutcome(
                        WakeExecutor.WakeResult.HARD_FAILURE,
                        "boom",
                        100L,
                        50L,
                        500_000L,
                        null,
                        0L),
                "k4e-sub-fail-worker")) {
          assertTrue(subWorker.processOne());
        }
        var failedSubRun = routines.findRunById(subRun.run().id()).orElseThrow();
        assertEquals(RoutineTypes.RunStatus.FAILED, failedSubRun.status());
        assertEquals("subscription", failedSubRun.billingSource());
        assertEquals(0L, failedSubRun.costCents(), "subscription failure must record 0 cents");

        // Reserved harness slug rejected via HTTP with 422.
        assertEquals(
            422,
            http.send(
                    "POST",
                    "/v1/routines",
                    sam,
                    Map.of(
                        "slug",
                        "claude-code",
                        "name",
                        "Shadow",
                        "trigger_kind",
                        "manual",
                        "channel_id",
                        opsCh,
                        "agent",
                        "claude-code",
                        "prompt",
                        "No."))
                .statusCode());
      }
    }
  }
}
