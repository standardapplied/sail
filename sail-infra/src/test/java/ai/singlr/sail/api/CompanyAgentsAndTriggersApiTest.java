/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class CompanyAgentsAndTriggersApiTest {

  @TempDir Path tempDir;

  @Test
  void companyAgentFieldsResumeMultiTriggersWebhooksDailyBudgetAndSchedulerWorkEndToEnd()
      throws Exception {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var now = new AtomicReference<>(Instant.parse("2026-06-08T07:55:00Z"));
      var hub = new StreamHub(StreamHub.Limits.DEFAULT);
      var observedEvents = new CopyOnWriteArrayList<StreamLog.EventType>();
      hub.setOnAppended((event, audience) -> observedEvents.add(event.type()));
      var stores = MessagingRouter.Stores.open(db, hub, now::get);
      var routines = new RoutineStore(db, now::get);
      var triggers = new RoutineTriggerStore(db, now::get);
      var wakes = new WakeStore(db, now::get);
      var secrets = IntegrationSecrets.at(tempDir.resolve("s.key"));
      var skills = new SkillRegistryStore(db, now::get);
      var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), now::get);
      var webhookLimiter = new RateLimiter(3, 0.0, () -> 0L);
      var automation =
          new SailApiServer.Automation(
              routines, triggers, skills, integrations, webhookLimiter, wakes, null);
      try (var server = startServer(db, stores, automation);
          var client = HttpClient.newHttpClient()) {
        var ids = seedPeopleAndChannel(db, stores);
        var adaToken = ids.get("adaToken");
        var bobToken = ids.get("bobToken");
        var channelId = ids.get("channelId");

        assertEquals(
            422,
            postJson(
                    client,
                    server,
                    "/v1/routines",
                    adaToken,
                    Map.of(
                        "slug",
                        "bad-rt",
                        "name",
                        "Bad",
                        "trigger_kind",
                        "manual",
                        "channel_id",
                        channelId,
                        "agent",
                        "claude-code",
                        "prompt",
                        "Hi",
                        "runtime_kind",
                        "unknown"))
                .statusCode());
        assertEquals(
            422,
            postJson(
                    client,
                    server,
                    "/v1/routines",
                    adaToken,
                    Map.of(
                        "slug",
                        "bad-cloak",
                        "name",
                        "Bad",
                        "trigger_kind",
                        "manual",
                        "channel_id",
                        channelId,
                        "agent",
                        "claude-code",
                        "prompt",
                        "Hi",
                        "cloak_mode",
                        "maybe"))
                .statusCode());

        var created =
            postJson(
                client,
                server,
                "/v1/routines",
                adaToken,
                Map.ofEntries(
                    Map.entry("slug", "counsel"),
                    Map.entry("name", "Counsel"),
                    Map.entry("trigger_kind", "schedule"),
                    Map.entry("schedule_cron", "0 9 * * 1-5"),
                    Map.entry("timezone", "UTC"),
                    Map.entry("channel_id", channelId),
                    Map.entry("agent", "claude-code"),
                    Map.entry("prompt", "Review contracts"),
                    Map.entry("thread_mode", "reuse_thread"),
                    Map.entry("runtime_kind", "helios"),
                    Map.entry("model", "anthropic:claude-opus-5-5"),
                    Map.entry("cloak_mode", "on"),
                    Map.entry("instructions_md", "Always cite clause numbers."),
                    Map.entry("daily_budget_cents", 100)));
        assertEquals(201, created.statusCode(), created.body());
        var routineBody = YamlUtil.parseMap(created.body());
        var routineId = (String) routineBody.get("id");
        assertEquals("helios", routineBody.get("runtime_kind"));
        assertEquals("anthropic:claude-opus-5-5", routineBody.get("model"));
        assertEquals("on", routineBody.get("cloak_mode"));
        assertEquals("Always cite clause numbers.", routineBody.get("instructions_md"));
        assertEquals(100, ((Number) routineBody.get("daily_budget_cents")).intValue());

        var updated =
            putJson(
                client,
                server,
                "/v1/routines/" + routineId,
                adaToken,
                Map.of(
                    "model", "gemini:gemini-4-neon",
                    "cloak_mode", "off",
                    "daily_budget_cents", 200));
        assertEquals(200, updated.statusCode(), updated.body());
        assertEquals("gemini:gemini-4-neon", YamlUtil.parseMap(updated.body()).get("model"));

        routines.recordHardFailure(routineId, "boom", 1);
        assertFalse(routines.findById(routineId).orElseThrow().enabled());
        var resumed =
            postJson(client, server, "/v1/routines/" + routineId + ":resume", adaToken, Map.of());
        assertEquals(200, resumed.statusCode(), resumed.body());
        assertEquals(Boolean.TRUE, YamlUtil.parseMap(resumed.body()).get("enabled"));
        var resumedAgain =
            postJson(client, server, "/v1/routines/" + routineId + ":resume", adaToken, Map.of());
        assertEquals(200, resumedAgain.statusCode());

        assertEquals(
            422,
            postJson(
                    client,
                    server,
                    "/v1/routines/" + routineId + "/triggers",
                    adaToken,
                    Map.of("kind", "bogus"))
                .statusCode());
        assertEquals(
            422,
            postJson(
                    client,
                    server,
                    "/v1/routines/" + routineId + "/triggers",
                    adaToken,
                    Map.of("kind", "manual", "enabled", "yes"))
                .statusCode());

        var schedTrigRes =
            postJson(
                client,
                server,
                "/v1/routines/" + routineId + "/triggers",
                adaToken,
                Map.of(
                    "kind",
                    "schedule",
                    "schedule_cron",
                    "0 8 * * *",
                    "timezone",
                    "UTC",
                    "precheck_command",
                    "true",
                    "prompt_override",
                    "Morning trigger prompt"));
        assertEquals(201, schedTrigRes.statusCode(), schedTrigRes.body());
        var schedTrigId = (String) YamlUtil.parseMap(schedTrigRes.body()).get("id");

        var eventTrigRes =
            postJson(
                client,
                server,
                "/v1/routines/" + routineId + "/triggers",
                adaToken,
                Map.of(
                    "kind",
                    "event",
                    "event_type",
                    "task.changed",
                    "event_channel_id",
                    channelId,
                    "event_stage",
                    "in_review"));
        assertEquals(201, eventTrigRes.statusCode(), eventTrigRes.body());
        var eventTrigId = (String) YamlUtil.parseMap(eventTrigRes.body()).get("id");

        var hookTrigRes =
            postJson(
                client,
                server,
                "/v1/routines/" + routineId + "/triggers",
                adaToken,
                Map.of("kind", "webhook"));
        assertEquals(201, hookTrigRes.statusCode(), hookTrigRes.body());
        var hookTrigBody = YamlUtil.parseMap(hookTrigRes.body());
        var hookTrigId = (String) hookTrigBody.get("id");
        var hookSecret = (String) hookTrigBody.get("webhook_secret");
        assertNotNull(hookSecret);
        assertEquals(Boolean.TRUE, hookTrigBody.get("has_webhook_secret"));

        var listTriggersRes =
            get(client, server, "/v1/routines/" + routineId + "/triggers", adaToken);
        assertEquals(200, listTriggersRes.statusCode());
        assertEquals(
            3, ((List<?>) YamlUtil.parseMap(listTriggersRes.body()).get("triggers")).size());

        var updTrigRes =
            putJson(
                client,
                server,
                "/v1/routines/" + routineId + "/triggers/" + eventTrigId,
                adaToken,
                Map.of("enabled", false, "event_stage", "done"));
        assertEquals(200, updTrigRes.statusCode(), updTrigRes.body());
        assertEquals(Boolean.FALSE, YamlUtil.parseMap(updTrigRes.body()).get("enabled"));

        assertEquals(
            204,
            delete(
                    client,
                    server,
                    "/v1/routines/" + routineId + "/triggers/" + eventTrigId,
                    adaToken)
                .statusCode());
        assertEquals(
            404,
            delete(client, server, "/v1/routines/" + routineId + "/triggers/missing", adaToken)
                .statusCode());

        assertEquals(
            401,
            postRaw(client, server, "/v1/webhooks/triggers/unknown", "{}", Map.of()).statusCode());
        assertEquals(
            401,
            postRaw(
                    client,
                    server,
                    "/v1/webhooks/triggers/" + hookTrigId,
                    "{}",
                    Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, "wrong"))
                .statusCode());
        var okHook =
            postRaw(
                client,
                server,
                "/v1/webhooks/triggers/" + hookTrigId,
                "{\"event\":\"signed\"}",
                Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, hookSecret));
        assertEquals(202, okHook.statusCode(), okHook.body());
        var okHookBody = YamlUtil.parseMap(okHook.body());
        assertEquals("running", okHookBody.get("status"), okHook.body());
        assertNotNull(okHookBody.get("thread_id"), okHook.body());
        var hookRunId = (String) okHookBody.get("id");

        assertEquals(
            409,
            postRaw(
                    client,
                    server,
                    "/v1/webhooks/triggers/" + hookTrigId,
                    "{}",
                    Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, hookSecret))
                .statusCode(),
            "Concurrent webhook trigger while routine has an active run must return 409");
        assertEquals(
            429,
            postRaw(
                    client,
                    server,
                    "/v1/webhooks/triggers/" + hookTrigId,
                    "{}",
                    Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, hookSecret))
                .statusCode());
        routines.completeRun(hookRunId, RunStatus.COMPLETED, 50L, "done", null, now.get());

        var runner =
            new RoutineRunner(
                routines,
                stores.threads(),
                stores.messages(),
                stores.agents(),
                (t, a, n) -> {},
                wakes,
                now::get);
        now.set(Instant.parse("2026-06-08T08:01:00Z"));
        try (var scheduler = new RoutineScheduler(routines, triggers, runner, now::get, 2)) {
          assertEquals(1, scheduler.tick());
        }
        assertNotNull(schedTrigId);
        var activeRun = routines.listRunsForPerson(ids.get("adaId"), routineId, 5).getFirst();
        routines.completeRun(activeRun.id(), RunStatus.COMPLETED, 60L, "done", null, now.get());

        assertEquals(
            422,
            patchJson(client, server, "/v1/server", adaToken, Map.of("daily_budget_cents", "bad"))
                .statusCode());
        var capServer =
            patchJson(client, server, "/v1/server", adaToken, Map.of("daily_budget_cents", 100));
        assertEquals(200, capServer.statusCode(), capServer.body());
        assertEquals(
            100,
            ((Number) YamlUtil.parseMap(capServer.body()).get("daily_budget_cents")).intValue());
        var meRes = get(client, server, "/v1/me", adaToken);
        assertEquals(200, meRes.statusCode());
        @SuppressWarnings("unchecked")
        var meServer = (Map<String, Object>) YamlUtil.parseMap(meRes.body()).get("server");
        assertEquals(100, ((Number) meServer.get("daily_budget_cents")).intValue());

        var overCapRun =
            postJson(client, server, "/v1/routines/" + routineId + ":run", adaToken, Map.of());
        assertEquals(202, overCapRun.statusCode(), overCapRun.body());
        assertEquals("budget_exceeded", YamlUtil.parseMap(overCapRun.body()).get("status"));

        assertEquals(200, get(client, server, "/v1/traces", adaToken).statusCode());
        assertEquals(404, get(client, server, "/v1/traces/tr-none", adaToken).statusCode());
        assertFalse(observedEvents.isEmpty());
        assertNotNull(bobToken);
      }
    }
  }

  @Test
  void childrenCountsCloakToggleAndTracesRouterEnforceStrictVisibilityIsolation() throws Exception {
    try (var db = Sqlite.openMemory();
        var traces = new ColdTraceStore(tempDir.resolve("traces"))) {
      new SchemaManager(db).migrate();
      var now = new AtomicReference<>(Instant.parse("2026-06-08T10:00:00Z"));
      var hub = new StreamHub(StreamHub.Limits.DEFAULT);
      var stores = MessagingRouter.Stores.open(db, hub, now::get);
      var automation = SailApiServer.Automation.open(stores).withTraces(traces);
      try (var server = startServer(db, stores, automation);
          var client = HttpClient.newHttpClient()) {
        var ids = seedPeopleAndChannel(db, stores);
        var adaId = ids.get("adaId");
        var adaToken = ids.get("adaToken");
        var bobToken = ids.get("bobToken");
        var channelId = ids.get("channelId");

        var parent =
            stores
                .threads()
                .createThread(
                    adaId,
                    channelId,
                    "p-client",
                    "Parent Desk",
                    "Start",
                    ThreadStore.Visibility.CHANNEL,
                    List.of(),
                    null)
                .value();
        var publicChild = stores.threads().createChild(channelId, parent.id(), "Public Sub", adaId);
        var restrictedChild =
            stores.threads().createChild(channelId, parent.id(), "Secret Sub", adaId);
        db.execute(
            "UPDATE threads SET visibility = 'restricted' WHERE id = ?1", restrictedChild.id());

        var adaList = get(client, server, "/v1/channels/" + channelId + "/threads", adaToken);
        assertEquals(200, adaList.statusCode());
        @SuppressWarnings("unchecked")
        var adaThreads =
            (List<Map<String, Object>>) YamlUtil.parseMap(adaList.body()).get("threads");
        var parentInList =
            adaThreads.stream()
                .filter(t -> parent.id().equals(t.get("id")))
                .findFirst()
                .orElseThrow();
        assertEquals(2, ((Number) parentInList.get("children_count")).intValue());

        var bobDetail = get(client, server, "/v1/threads/" + parent.id(), bobToken);
        assertEquals(200, bobDetail.statusCode());
        assertEquals(
            1, ((Number) YamlUtil.parseMap(bobDetail.body()).get("children_count")).intValue());

        var bobChildren = get(client, server, "/v1/threads/" + parent.id() + "/children", bobToken);
        assertEquals(200, bobChildren.statusCode());
        @SuppressWarnings("unchecked")
        var bobChildList =
            (List<Map<String, Object>>) YamlUtil.parseMap(bobChildren.body()).get("children");
        assertEquals(1, bobChildList.size());
        assertEquals(publicChild.id(), bobChildList.getFirst().get("id"));

        assertEquals(
            422,
            putJson(client, server, "/v1/threads/" + parent.id() + "/cloak", adaToken, Map.of())
                .statusCode());
        assertEquals(
            422,
            putJson(
                    client,
                    server,
                    "/v1/threads/" + parent.id() + "/cloak",
                    adaToken,
                    Map.of("cloak_override", "yes"))
                .statusCode());
        assertEquals(
            403,
            putJson(
                    client,
                    server,
                    "/v1/threads/" + parent.id() + "/cloak",
                    bobToken,
                    Map.of("cloak_override", true))
                .statusCode());
        var cloakOn =
            putJson(
                client,
                server,
                "/v1/threads/" + parent.id() + "/cloak",
                adaToken,
                Map.of("cloak_override", true));
        assertEquals(200, cloakOn.statusCode(), cloakOn.body());
        assertEquals(Boolean.TRUE, YamlUtil.parseMap(cloakOn.body()).get("cloak_override"));
        var cloakReset =
            putRaw(
                client,
                server,
                "/v1/threads/" + parent.id() + "/cloak",
                adaToken,
                "{\"cloak_override\":null}");
        assertEquals(200, cloakReset.statusCode());
        assertFalse(YamlUtil.parseMap(cloakReset.body()).containsKey("cloak_override"));

        var pubTrace =
            traces.openRun(
                new ColdTraceStore.OpenRun(
                    "tr-pub-1",
                    "run-1",
                    "co-1",
                    publicChild.id(),
                    "claude-code",
                    "helios",
                    "anthropic:claude-opus-5-5",
                    true,
                    true,
                    false));
        traces.recordReward(
            pubTrace.traceId(), new ColdTraceStore.RewardUpdate(true, true, true, "done"));
        traces.finishRun(pubTrace.traceId(), "done", 100L, 40L, 5000L);

        var secTrace =
            traces.openRun(
                new ColdTraceStore.OpenRun(
                    "tr-sec-1",
                    "run-2",
                    "co-1",
                    restrictedChild.id(),
                    "claude-code",
                    "helios",
                    "anthropic:claude-opus-5-5",
                    true,
                    false,
                    true));
        traces.finishRun(secTrace.traceId(), "done", 50L, 20L, 2000L);

        var bobTraces = get(client, server, "/v1/traces", bobToken);
        assertEquals(200, bobTraces.statusCode(), bobTraces.body());
        @SuppressWarnings("unchecked")
        var bobTraceList =
            (List<Map<String, Object>>) YamlUtil.parseMap(bobTraces.body()).get("traces");
        assertEquals(1, bobTraceList.size());
        assertEquals("tr-pub-1", bobTraceList.getFirst().get("trace_id"));

        var adaFiltered =
            get(client, server, "/v1/traces?thread_id=" + publicChild.id() + "&limit=1", adaToken);
        assertEquals(200, adaFiltered.statusCode());
        assertEquals(1, ((List<?>) YamlUtil.parseMap(adaFiltered.body()).get("traces")).size());

        assertEquals(
            404,
            get(client, server, "/v1/traces?thread_id=" + restrictedChild.id(), bobToken)
                .statusCode());
        assertEquals(200, get(client, server, "/v1/traces/tr-pub-1", bobToken).statusCode());
        assertEquals(404, get(client, server, "/v1/traces/tr-sec-1", bobToken).statusCode());
        assertEquals(404, get(client, server, "/v1/traces/tr-missing", adaToken).statusCode());
        assertEquals(404, get(client, server, "/v1/traces/a/b", adaToken).statusCode());
        assertEquals(405, postJson(client, server, "/v1/traces", adaToken, Map.of()).statusCode());
      }
    }
  }

  private static SailApiServer startServer(
      Sqlite db, MessagingRouter.Stores stores, SailApiServer.Automation automation)
      throws Exception {
    var server =
        new SailApiServer(
            "127.0.0.1",
            0,
            new TestOperations(),
            TestAuth.sessions(db),
            null,
            null,
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(
                SailApiServer.Messaging.of(
                    stores,
                    MessagingRouter.Turns.none(stores),
                    Environments.withoutEngine(stores),
                    automation)));
    server.start();
    return server;
  }

  private static Map<String, String> seedPeopleAndChannel(
      Sqlite db, MessagingRouter.Stores stores) {
    var tokens = new TokenStore(db);
    var ada = stores.fdes().add("ada", "Ada", "ada@example.com", "admin");
    var bob = stores.fdes().add("bob", "Bob", "bob@example.com", "member");
    var adaToken = tokens.create("tok-ada", "admin", ada.id(), null).token();
    var bobToken = tokens.create("tok-bob", "member", bob.id(), null).token();
    Actor.run(
        Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");
    var channel = stores.channels().createChannel(ada.id(), "ch-1", "ops").value();
    stores.channels().addMember(ada.id(), channel.id(), bob.id());
    return Map.of(
        "adaId", ada.id(),
        "bobId", bob.id(),
        "adaToken", adaToken,
        "bobToken", bobToken,
        "channelId", channel.id());
  }

  private static HttpResponse<String> get(
      HttpClient client, SailApiServer server, String path, String token) throws Exception {
    var req =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .header("Authorization", "Bearer " + token)
            .GET()
            .build();
    return client.send(req, HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> delete(
      HttpClient client, SailApiServer server, String path, String token) throws Exception {
    var req =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .header("Authorization", "Bearer " + token)
            .DELETE()
            .build();
    return client.send(req, HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> postJson(
      HttpClient client, SailApiServer server, String path, String token, Map<String, Object> body)
      throws Exception {
    return sendJson(client, server, "POST", path, token, YamlUtil.dumpJson(body));
  }

  private static HttpResponse<String> putJson(
      HttpClient client, SailApiServer server, String path, String token, Map<String, Object> body)
      throws Exception {
    return sendJson(client, server, "PUT", path, token, YamlUtil.dumpJson(body));
  }

  private static HttpResponse<String> putRaw(
      HttpClient client, SailApiServer server, String path, String token, String json)
      throws Exception {
    return sendJson(client, server, "PUT", path, token, json);
  }

  private static HttpResponse<String> patchJson(
      HttpClient client, SailApiServer server, String path, String token, Map<String, Object> body)
      throws Exception {
    return sendJson(client, server, "PATCH", path, token, YamlUtil.dumpJson(body));
  }

  private static HttpResponse<String> sendJson(
      HttpClient client,
      SailApiServer server,
      String method,
      String path,
      String token,
      String json)
      throws Exception {
    var req =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .header("Authorization", "Bearer " + token)
            .header("Content-Type", "application/json")
            .method(method, HttpRequest.BodyPublishers.ofString(json))
            .build();
    return client.send(req, HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> postRaw(
      HttpClient client,
      SailApiServer server,
      String path,
      String rawBody,
      Map<String, String> headers)
      throws Exception {
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .POST(HttpRequest.BodyPublishers.ofString(rawBody));
    headers.forEach(builder::header);
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }
}
