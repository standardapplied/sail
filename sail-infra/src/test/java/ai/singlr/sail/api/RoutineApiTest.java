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

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineSeeder;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes.RoutineRun;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class RoutineApiTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private AtomicReference<Instant> now;
  private MessagingRouter.Stores stores;
  private RoutineStore routineStore;
  private SailApiServer server;
  private HttpClient client;
  private String adaId;
  private String adaToken;
  private String bobId;
  private String bobToken;
  private String viewerToken;
  private String channelId;
  private CountDownLatch wokeLatch;
  private AtomicReference<String> wokeThread;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    now = new AtomicReference<>(Instant.parse("2026-06-08T07:55:00Z"));
    var hub = new StreamHub(StreamHub.Limits.DEFAULT);
    stores = MessagingRouter.Stores.open(db, hub, now::get);
    routineStore = new RoutineStore(db, now::get);
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var skills = new SkillRegistryStore(db, now::get);
    var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), now::get);
    var webhookLimiter = new RateLimiter(2, 0.0, () -> 0L);
    var automation =
        new SailApiServer.Automation(
            routineStore,
            new RoutineTriggerStore(db, now::get),
            skills,
            integrations,
            webhookLimiter,
            null,
            null);
    wokeLatch = new CountDownLatch(1);
    wokeThread = new AtomicReference<>();
    var turns =
        new RecordingTurns(
            stores,
            (threadId, authorId, nowFlag) -> {
              wokeThread.set(threadId);
              wokeLatch.countDown();
            });
    server =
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
                    stores, turns, Environments.withoutEngine(stores), automation)));
    server.start();
    client = HttpClient.newHttpClient();

    var tokens = new TokenStore(db);
    var ada = stores.fdes().add("ada", "Ada", "ada@example.com", "admin");
    adaId = ada.id();
    adaToken = tokens.create("tok-ada", "admin", adaId, null).token();
    var bob = stores.fdes().add("bob", "Bob", "bob@example.com", "member");
    bobId = bob.id();
    bobToken = tokens.create("tok-bob", "member", bobId, null).token();
    var viewer = stores.fdes().add("view", "View", "view@example.com", "viewer");
    viewerToken = tokens.create("tok-view", "viewer", viewer.id(), null).token();
    Actor.run(
        Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");
    channelId = stores.channels().createChannel(adaId, "c-ops", "ops").value().id();
  }

  @AfterEach
  void tearDown() {
    client.close();
    server.close();
    db.close();
  }

  @Test
  void crudValidationSeedingAndRunHistoryWorkOverHttp() throws Exception {
    assertTrue(RoutineSeeder.seedForDefaultChannel(db, now.get()));
    assertFalse(RoutineSeeder.seedForDefaultChannel(db, now.get()));

    var unauth = send("GET", "/v1/routines", null, null, Map.of());
    assertEquals(401, unauth.statusCode());
    assertEquals(
        404, send("GET", "/v1/routines/nope/extra", adaToken, null, Map.of()).statusCode());
    assertEquals(405, send("PATCH", "/v1/routines", adaToken, Map.of(), Map.of()).statusCode());
    assertEquals(403, send("POST", "/v1/routines", viewerToken, Map.of(), Map.of()).statusCode());

    var listed = send("GET", "/v1/routines", adaToken, null, Map.of());
    assertEquals(200, listed.statusCode());
    var items = listOfMaps(YamlUtil.parseMap(listed.body()).get("routines"));
    assertEquals(1, items.size());
    assertEquals("chief-of-staff", items.getFirst().get("slug"));
    var cosId = items.getFirst().get("id").toString();

    assertEquals(
        204, send("DELETE", "/v1/routines/" + cosId, adaToken, null, Map.of()).statusCode());
    assertFalse(RoutineSeeder.seedForDefaultChannel(db, now.get()));
    assertEquals(
        404, send("DELETE", "/v1/routines/" + cosId, adaToken, null, Map.of()).statusCode());

    var badCron =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.of(
                "slug", "bad-cron",
                "name", "Bad Cron",
                "trigger_kind", "schedule",
                "schedule_cron", "99 * * * *",
                "channel_id", channelId,
                "agent", "claude-code",
                "prompt", "Run"),
            Map.of());
    assertEquals(422, badCron.statusCode());

    assertInvalidCreate(
        Map.of(
            "slug",
            "x",
            "name",
            "X",
            "trigger_kind",
            "bogus",
            "channel_id",
            channelId,
            "agent",
            "claude-code",
            "prompt",
            "p"));
    assertInvalidCreate(
        Map.of(
            "slug",
            "x",
            "name",
            "X",
            "trigger_kind",
            "manual",
            "thread_mode",
            "bogus",
            "channel_id",
            channelId,
            "agent",
            "claude-code",
            "prompt",
            "p"));
    assertInvalidCreate(
        Map.of(
            "slug",
            "x",
            "name",
            "X",
            "trigger_kind",
            "manual",
            "approval_policy",
            "bogus",
            "channel_id",
            channelId,
            "agent",
            "claude-code",
            "prompt",
            "p"));
    assertInvalidCreate(
        Map.of(
            "slug",
            "x",
            "name",
            "X",
            "trigger_kind",
            "manual",
            "enabled",
            "yes",
            "channel_id",
            channelId,
            "agent",
            "claude-code",
            "prompt",
            "p"));
    assertInvalidCreate(
        Map.of(
            "slug",
            "x",
            "name",
            "X",
            "trigger_kind",
            "manual",
            "budget_cents",
            "ten",
            "channel_id",
            channelId,
            "agent",
            "claude-code",
            "prompt",
            "p"));

    var created =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.ofEntries(
                Map.entry("slug", "standup"),
                Map.entry("name", "Standup"),
                Map.entry("description", "Morning standup"),
                Map.entry("enabled", true),
                Map.entry("trigger_kind", "manual"),
                Map.entry("channel_id", channelId),
                Map.entry("agent", "claude-code"),
                Map.entry("prompt", "Post standup."),
                Map.entry("thread_mode", "new_thread"),
                Map.entry("budget_cents", 200),
                Map.entry("approval_policy", "ask_outbound")),
            Map.of());
    assertEquals(201, created.statusCode());
    assertTrue(created.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    var createdBody = YamlUtil.parseMap(created.body());
    var routineId = createdBody.get("id").toString();
    assertNull(createdBody.get("webhook_secret"));

    var nonMemberList = send("GET", "/v1/routines", bobToken, null, Map.of());
    assertTrue(nonMemberList.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertEquals(List.of(), listOfMaps(YamlUtil.parseMap(nonMemberList.body()).get("routines")));

    var updated =
        send(
            "PUT",
            "/v1/routines/" + routineId,
            adaToken,
            Map.of(
                "name", "Standup v2",
                "trigger_kind", "schedule",
                "schedule_cron", "0 8 * * 1-5",
                "budget_cents", 150,
                "approval_policy", "ask_blueprint"),
            Map.of());
    assertEquals(200, updated.statusCode());
    assertTrue(updated.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
    assertEquals("Standup v2", YamlUtil.parseMap(updated.body()).get("name"));

    var ran = send("POST", "/v1/routines/" + routineId + ":run", adaToken, null, Map.of());
    assertEquals(202, ran.statusCode());
    var runBody = YamlUtil.parseMap(ran.body());
    assertNotNull(runBody.get("thread_id"));
    assertEquals(runBody.get("thread_id"), wokeThread.get());

    var concurrent = send("POST", "/v1/routines/" + routineId + ":run", adaToken, null, Map.of());
    assertEquals(409, concurrent.statusCode());

    var runs =
        send("GET", "/v1/routines/" + routineId + "/runs?limit=10", adaToken, null, Map.of());
    assertEquals(200, runs.statusCode());
    assertEquals(1, listOfMaps(YamlUtil.parseMap(runs.body()).get("runs")).size());

    var defaultLimitRuns =
        send("GET", "/v1/routines/" + routineId + "/runs", adaToken, null, Map.of());
    assertEquals(200, defaultLimitRuns.statusCode());

    routineStore.completeRun(
        runBody.get("id").toString(), RunStatus.COMPLETED, 30L, "All clear", null, now.get());
    var afterComplete =
        send("GET", "/v1/routines/" + routineId + "/runs", adaToken, null, Map.of());
    assertNotNull(
        listOfMaps(YamlUtil.parseMap(afterComplete.body()).get("runs")).getFirst().get("ended_at"));

    stores.channels().addMember(adaId, channelId, bobId);
    assertEquals(
        403,
        send(
                "POST",
                "/v1/routines",
                bobToken,
                Map.of(
                    "slug", "forged-owner",
                    "name", "Forged Owner",
                    "trigger_kind", "manual",
                    "channel_id", channelId,
                    "owner_id", adaId,
                    "agent", "claude-code",
                    "prompt", "Run as Ada."),
                Map.of())
            .statusCode(),
        "non-admin cannot forge owner_id");
    assertEquals(
        403,
        send("PUT", "/v1/routines/" + routineId, bobToken, Map.of("name", "Hijack"), Map.of())
            .statusCode(),
        "non-owner cannot update routine");
    assertEquals(
        403,
        send("POST", "/v1/routines/" + routineId + ":run", bobToken, null, Map.of()).statusCode(),
        "non-owner cannot run routine");
    assertEquals(
        403,
        send("DELETE", "/v1/routines/" + routineId, bobToken, null, Map.of()).statusCode(),
        "non-owner cannot delete routine");
    assertEquals(
        422,
        send(
                "PUT",
                "/v1/routines/" + routineId,
                adaToken,
                Map.of("trigger_kind", "webhook"),
                Map.of())
            .statusCode(),
        "cannot switch non-webhook routine to webhook");

    var firstHttpChannel =
        send(
            "POST",
            "/v1/channels",
            adaToken,
            Map.of("client_id", "ch-auto-seed", "name", "fresh"),
            Map.of());
    assertEquals(201, firstHttpChannel.statusCode());
  }

  @Test
  void webhookVerifiesSecretCapsBodyAt64KiBAndEnforcesPerRoutineRateLimit() throws Exception {
    var created =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.of(
                "slug", "gh-hook",
                "name", "GitHub Hook",
                "trigger_kind", "webhook",
                "channel_id", channelId,
                "agent", "claude-code",
                "prompt", "Inspect webhook."),
            Map.of());
    assertEquals(201, created.statusCode());
    var body = YamlUtil.parseMap(created.body());
    var id = body.get("id").toString();
    var secret = body.get("webhook_secret").toString();
    assertTrue(secret.startsWith("whsec_"));

    var missingSecret = sendRaw("POST", "/v1/webhooks/routines/" + id, null, "{}", Map.of());
    assertEquals(401, missingSecret.statusCode());
    assertEquals(
        401,
        sendRaw("POST", "/v1/webhooks/routines/nonexistent-id", null, "{}", Map.of()).statusCode());

    var tooBig =
        sendRaw(
            "POST",
            "/v1/webhooks/routines/" + id,
            null,
            "a".repeat(RoutinesRouter.MAX_WEBHOOK_BYTES + 1),
            Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, secret));
    assertEquals(413, tooBig.statusCode());

    var rateLimited =
        sendRaw(
            "POST",
            "/v1/webhooks/routines/" + id,
            null,
            "{}",
            Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, secret));
    assertEquals(429, rateLimited.statusCode());

    var hook2 =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.of(
                "slug", "gh-hook-2",
                "name", "GitHub Hook 2",
                "trigger_kind", "webhook",
                "channel_id", channelId,
                "agent", "claude-code",
                "prompt", "Inspect webhook 2."),
            Map.of());
    var body2 = YamlUtil.parseMap(hook2.body());
    var id2 = body2.get("id").toString();
    var secret2 = body2.get("webhook_secret").toString();

    var accepted =
        sendRaw(
            "POST",
            "/v1/webhooks/routines/" + id2,
            null,
            "{\"event\":\"push\"}",
            Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, secret2));
    assertEquals(202, accepted.statusCode());
    assertNotNull(YamlUtil.parseMap(accepted.body()).get("thread_id"));

    var conflict =
        sendRaw(
            "POST",
            "/v1/webhooks/routines/" + id2,
            null,
            "",
            Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, secret2));
    assertEquals(409, conflict.statusCode());

    var hook3 =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.of(
                "slug", "gh-hook-paused",
                "name", "GitHub Hook Paused",
                "trigger_kind", "webhook",
                "channel_id", channelId,
                "agent", "claude-code",
                "prompt", "Paused check."),
            Map.of());
    var body3 = YamlUtil.parseMap(hook3.body());
    var id3 = body3.get("id").toString();
    var secret3 = body3.get("webhook_secret").toString();
    stores.channels().updateChannel(adaId, channelId, false, null, true);
    var pausedWebhook =
        sendRaw(
            "POST",
            "/v1/webhooks/routines/" + id3,
            null,
            "{}",
            Map.of(RoutinesRouter.WEBHOOK_SECRET_HEADER, secret3));
    assertEquals(202, pausedWebhook.statusCode());
    assertEquals(
        "cancelled",
        YamlUtil.parseMap(pausedWebhook.body()).get("status"),
        "webhook refreshes run status after synchronous skip");
  }

  @Test
  void schedulerClaimsDueRoutineAndSkipsWhenChannelPaused() throws Exception {
    var created =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.of(
                "slug", "morning-brief",
                "name", "Morning Brief",
                "trigger_kind", "schedule",
                "schedule_cron", "0 8 * * 1-5",
                "channel_id", channelId,
                "agent", "claude-code",
                "prompt", "Brief the team."),
            Map.of());
    var id = YamlUtil.parseMap(created.body()).get("id").toString();

    var badPause =
        send(
            "PATCH",
            "/v1/channels/" + channelId,
            adaToken,
            Map.of("agents_paused", "yes"),
            Map.of());
    assertEquals(422, badPause.statusCode());
    var pauseResp =
        send(
            "PATCH",
            "/v1/channels/" + channelId,
            adaToken,
            Map.of("agents_paused", true),
            Map.of());
    assertEquals(200, pauseResp.statusCode());
    assertEquals(true, YamlUtil.parseMap(pauseResp.body()).get("agents_paused"));

    var runner =
        new RoutineRunner(
            routineStore,
            stores.threads(),
            stores.messages(),
            stores.agents(),
            (tid, author, nowFlag) -> {
              wokeThread.set(tid);
              wokeLatch.countDown();
            },
            now::get);
    try (var scheduler = new RoutineScheduler(routineStore, runner, now::get, 2)) {
      scheduler.start();
      assertEquals(0, scheduler.tick());

      now.set(Instant.parse("2026-06-08T08:00:00Z"));
      assertEquals(1, scheduler.tick());
      var pausedRuns = awaitRunStatus(id, RunStatus.CANCELLED);
      assertEquals(RunStatus.CANCELLED, pausedRuns.status());

      var unpause =
          send(
              "PATCH",
              "/v1/channels/" + channelId,
              adaToken,
              Map.of("agents_paused", false),
              Map.of());
      assertEquals(200, unpause.statusCode());
      assertEquals(false, YamlUtil.parseMap(unpause.body()).get("agents_paused"));

      now.set(Instant.parse("2026-06-09T08:00:00Z"));
      assertEquals(1, scheduler.tick());
      assertTrue(wokeLatch.await(5, TimeUnit.SECONDS));
      assertNotNull(wokeThread.get());
    }
  }

  private RoutineRun awaitRunStatus(String routineId, RunStatus expected)
      throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      var runs = routineStore.listRunsForPerson(adaId, routineId, 5);
      if (!runs.isEmpty() && runs.getFirst().status() == expected) {
        return runs.getFirst();
      }
      Thread.onSpinWait();
    }
    throw new AssertionError("Timed out waiting for run status " + expected);
  }

  private void assertInvalidCreate(Map<String, Object> body) throws Exception {
    assertEquals(422, send("POST", "/v1/routines", adaToken, body, Map.of()).statusCode());
  }

  @Test
  void precheckSilentOnNoopAndAutoPauseFieldsRoundTripOverHttp() throws Exception {
    var created =
        send(
            "POST",
            "/v1/routines",
            adaToken,
            Map.of(
                "slug", "precheck-routine",
                "name", "Precheck Routine",
                "trigger_kind", "manual",
                "channel_id", channelId,
                "agent", "claude-code",
                "prompt", "Check items",
                "precheck_command", "test -s /tmp/flag",
                "silent_on_noop", false),
            Map.of());
    assertEquals(201, created.statusCode(), created.body());
    var createdMap = YamlUtil.parseMap(created.body());
    var routineId = createdMap.get("id").toString();
    assertEquals("test -s /tmp/flag", createdMap.get("precheck_command"));
    assertEquals(false, createdMap.get("silent_on_noop"));
    assertNull(createdMap.get("consecutive_failures"));
    assertNull(createdMap.get("paused_reason"));

    routineStore.recordHardFailure(routineId, "bad credentials", 3);
    routineStore.recordHardFailure(routineId, "bad credentials", 3);
    routineStore.recordHardFailure(routineId, "bad credentials", 3);

    var listed = send("GET", "/v1/routines", adaToken, null, Map.of());
    assertEquals(200, listed.statusCode());
    var found =
        listOfMaps(YamlUtil.parseMap(listed.body()).get("routines")).stream()
            .filter(r -> routineId.equals(r.get("id")))
            .findFirst()
            .orElseThrow();
    assertEquals(false, found.get("enabled"));
    assertEquals(3, ((Number) found.get("consecutive_failures")).intValue());
    assertEquals("bad credentials", found.get("paused_reason"));

    var resumed =
        send(
            "PUT",
            "/v1/routines/" + routineId,
            adaToken,
            Map.of("enabled", true, "silent_on_noop", true, "precheck_command", "echo ok"),
            Map.of());
    assertEquals(200, resumed.statusCode(), resumed.body());
    var resumedMap = YamlUtil.parseMap(resumed.body());
    assertEquals(true, resumedMap.get("enabled"));
    assertEquals("echo ok", resumedMap.get("precheck_command"));
    assertNull(resumedMap.get("silent_on_noop"));
    assertNull(resumedMap.get("consecutive_failures"));
    assertNull(resumedMap.get("paused_reason"));
  }

  private HttpResponse<String> send(
      String method,
      String path,
      String token,
      Map<String, Object> body,
      Map<String, String> headers)
      throws Exception {
    var json = body == null ? null : YamlUtil.dumpJson(body);
    return sendRaw(method, path, token, json, headers);
  }

  private HttpResponse<String> sendRaw(
      String method, String path, String token, String rawBody, Map<String, String> headers)
      throws Exception {
    var publisher =
        rawBody == null
            ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.ofString(rawBody);
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .method(method, publisher);
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    if (rawBody != null) {
      builder.header("Content-Type", "application/json");
    }
    headers.forEach(builder::header);
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  @SuppressWarnings("unchecked")
  private static List<Map<String, Object>> listOfMaps(Object raw) {
    return (List<Map<String, Object>>) raw;
  }

  private static final class RecordingTurns implements MessagingRouter.Turns {
    private final MessagingRouter.Turns delegate;
    private final RoutineRunner.TurnTrigger trigger;

    private RecordingTurns(MessagingRouter.Stores stores, RoutineRunner.TurnTrigger trigger) {
      this.delegate = MessagingRouter.Turns.none(stores);
      this.trigger = trigger;
    }

    @Override
    public void posted(String threadId, String authorId, boolean now) {
      trigger.posted(threadId, authorId, now);
    }

    @Override
    public void settle() {
      delegate.settle();
    }

    @Override
    public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
      return delegate.interrupt(personId, threadId);
    }

    @Override
    public Map<String, Object> turnOf(ThreadStore.Thread thread) {
      return delegate.turnOf(thread);
    }

    @Override
    public ThreadTurns.Steps steps(String personId, String threadId, String messageId, long after) {
      return delegate.steps(personId, threadId, messageId, after);
    }

    @Override
    public ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
        String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply) {
      return delegate.answer(personId, threadId, messageId, clientId, reply);
    }

    @Override
    public boolean holds(String ownerId, String project, String workspace, String threadId) {
      return delegate.holds(ownerId, project, workspace, threadId);
    }

    @Override
    public ComputerDoors computers() {
      return delegate.computers();
    }
  }
}
