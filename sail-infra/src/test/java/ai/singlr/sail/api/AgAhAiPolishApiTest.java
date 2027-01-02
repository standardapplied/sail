/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorHealthChecker;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.CustomMcpConnectorProvider;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end API and store tests covering AG1–AG13 (Connectors & Compute), AH1–AH6 (Skills), and
 * AI1–AI11 (Agents / Routines) polish, optimistic concurrency, idempotency, and visibility rules.
 */
class AgAhAiPolishApiTest {

  private static final Instant T0 = Instant.parse("2026-12-28T10:00:00.000Z");

  @TempDir Path tempDir;

  @Test
  void connectorsGetSingleReauthSinceCasAndExpiresIn() throws Exception {
    var clock = new ManualClock(T0, Duration.ofHours(1));
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var storeRef = new AtomicReference<ConnectorStore>();
    try (var fixture = startConnectorFixture(clock, secrets, storeRef)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var opsCh = createChannel(fixture, ada.token(), "ch-ops", "ops");
      var privCh = createChannel(fixture, ada.token(), "ch-priv", "secret");
      addMember(fixture, ada.token(), opsCh, bob.id());

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/google_workspace",
                  ada.token(),
                  Map.of(
                      "client_id", "gid",
                      "client_secret", "gsec",
                      "redirect_base_url", "https://sail.example.com"))
              .statusCode());

      var startResp =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "scope",
                  "channel",
                  "channel_id",
                  privCh,
                  "native_callback",
                  true));
      assertEquals(200, startResp.statusCode(), startResp.body());
      var startBody = YamlUtil.parseMap(startResp.body());
      assertEquals(600, ((Number) startBody.get("expires_in")).intValue());

      var completeResp =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:complete",
              ada.token(),
              Map.of("state", startBody.get("state"), "code", "c1"));
      assertEquals(200, completeResp.statusCode(), completeResp.body());
      var privConn = YamlUtil.parseMap(completeResp.body());
      var privId = privConn.get("id").toString();

      assertEquals(
          200, fixture.send("GET", "/v1/connectors/" + privId, ada.token(), null).statusCode());
      assertEquals(
          404,
          fixture.send("GET", "/v1/connectors/" + privId, bob.token(), null).statusCode(),
          "non-member must not read channel connector");

      var outsiderAdmin = fixture.addPerson("dan", "Dan Admin", "admin");
      assertEquals(
          404,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/" + privId,
                  outsiderAdmin.token(),
                  Map.of("name", "Oracle", "expected_updated_at", T0.minusSeconds(5).toString()))
              .statusCode(),
          "non-member admin must get 404 before precondition check on private channel connector");
      assertEquals(
          404,
          fixture
              .send(
                  "PUT",
                  "/v1/me/connectors/" + privId,
                  ada.token(),
                  Map.of("name", "WrongEndpoint", "expected_updated_at", T0.toString()))
              .statusCode());

      var personalCreate =
          fixture.send(
              "POST",
              "/v1/me/connectors",
              bob.token(),
              Map.of(
                  "slug", "bob-stripe",
                  "name", "Bob Stripe",
                  "provider", "http_api",
                  "config", Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials", Map.of("token", "sk_bob")));
      assertEquals(201, personalCreate.statusCode(), personalCreate.body());
      var bobConnId = YamlUtil.parseMap(personalCreate.body()).get("id").toString();

      assertEquals(
          200,
          fixture.send("GET", "/v1/me/connectors/" + bobConnId, bob.token(), null).statusCode());
      assertEquals(
          404,
          fixture.send("GET", "/v1/me/connectors/" + bobConnId, ada.token(), null).statusCode(),
          "admin must not read another person's personal connector via /v1/me");
      assertEquals(
          404,
          fixture.send("GET", "/v1/connectors/" + bobConnId, ada.token(), null).statusCode(),
          "admin must not read personal connector via /v1/connectors/{id}");
      assertEquals(
          404,
          fixture.send("GET", "/v1/me/connectors/" + privId, ada.token(), null).statusCode(),
          "channel connector must not be readable via /v1/me/connectors/{id}");

      var initialUpdatedAt = privConn.get("updated_at").toString();
      assertTrue(
          storeRef
              .get()
              .updateRefreshedCredentials(
                  privId, Map.of("access_token", "new-tok", "refresh_token", "1//stub")));
      var afterRefresh =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/connectors/" + privId, ada.token(), null).body());
      assertEquals(
          initialUpdatedAt,
          afterRefresh.get("updated_at"),
          "silent token refresh must not bump updated_at and break open edit forms");

      clock.advance(Duration.ofMinutes(5));
      storeRef.get().markNeedsReauth(privId);
      var reauthRead =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/connectors/" + privId, ada.token(), null).body());
      assertEquals("needs_reauth", reauthRead.get("status"));
      var reauthSince = reauthRead.get("reauth_since").toString();
      assertEquals(DateTimeUtils.format(T0.plus(Duration.ofMinutes(5))), reauthSince);

      var matchingUpdate =
          fixture.send(
              "PUT",
              "/v1/connectors/" + privId,
              ada.token(),
              Map.of("name", "Renamed Priv"),
              "\"" + reauthRead.get("updated_at") + "\"");
      assertEquals(200, matchingUpdate.statusCode(), matchingUpdate.body());
      var renamedBody = YamlUtil.parseMap(matchingUpdate.body());
      assertEquals(
          reauthSince,
          renamedBody.get("reauth_since"),
          "non-status edit must preserve reauth_since");
      assertNotEquals(reauthRead.get("updated_at"), renamedBody.get("updated_at"));

      var conflict =
          fixture.send(
              "PUT",
              "/v1/connectors/" + privId,
              ada.token(),
              Map.of("name", "Stale", "expected_updated_at", initialUpdatedAt));
      assertEquals(409, conflict.statusCode(), conflict.body());
      var conflictBody = YamlUtil.parseMap(conflict.body());
      assertEquals(ada.id(), conflictBody.get("updated_by"));
      assertEquals("Ada Lovelace", conflictBody.get("updated_by_name"));
      assertEquals(renamedBody.get("updated_at"), conflictBody.get("updated_at"));
      assertEquals(ada.id(), renamedBody.get("updated_by"));
      assertEquals("Ada Lovelace", renamedBody.get("updated_by_name"));
      assertTrue(conflict.headers().firstValue("Seq").isPresent());

      var disagree =
          fixture.send(
              "PUT",
              "/v1/connectors/" + privId,
              ada.token(),
              Map.of("name", "Bad", "expected_updated_at", initialUpdatedAt),
              "W/\"" + renamedBody.get("updated_at") + "\"");
      assertEquals(422, disagree.statusCode(), disagree.body());

      var disabled =
          fixture.send(
              "PUT",
              "/v1/connectors/" + privId,
              ada.token(),
              Map.of("status", ConnectorStatus.DISABLED.wire()));
      assertEquals(200, disabled.statusCode(), disabled.body());
      assertNull(
          YamlUtil.parseMap(disabled.body()).get("reauth_since"), "disabling clears reauth_since");
    }
  }

  @Test
  void skillsChannelsCreatedByNameFieldErrorsPreconditionsAndAttachCreated() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var sharedCh = createChannel(fixture, ada.token(), "ch-s1", "ops");
      var privCh = createChannel(fixture, ada.token(), "ch-s2", "exec");
      addMember(fixture, ada.token(), sharedCh, bob.id());

      var badSlug =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of("slug", "BAD SLUG", "name", "Bad", "content_md", "hi"));
      assertEquals(422, badSlug.statusCode(), badSlug.body());
      assertFieldError(badSlug.body(), "slug");

      var createdResp =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of(
                  "slug", "triage-guide",
                  "name", "Triage Guide",
                  "description", "v1",
                  "content_md", "# Triage\n\nStep 1."));
      assertEquals(201, createdResp.statusCode(), createdResp.body());
      var created = YamlUtil.parseMap(createdResp.body());
      var skillId = created.get("id").toString();

      var dupResp =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of("slug", "triage-guide", "name", "Dup", "content_md", "dup"));
      assertEquals(409, dupResp.statusCode(), dupResp.body());
      assertFieldError(dupResp.body(), "slug");

      var attach1 =
          fixture.send(
              "PUT", "/v1/channels/" + sharedCh + "/skills/triage-guide", ada.token(), null);
      assertEquals(200, attach1.statusCode(), attach1.body());
      assertEquals(Boolean.TRUE, YamlUtil.parseMap(attach1.body()).get("created"));

      var attach2 =
          fixture.send(
              "PUT", "/v1/channels/" + sharedCh + "/skills/triage-guide", bob.token(), null);
      assertEquals(200, attach2.statusCode(), attach2.body());
      var attach2Body = YamlUtil.parseMap(attach2.body());
      assertEquals(Boolean.FALSE, attach2Body.get("created"));
      assertEquals(
          ada.id(),
          attach2Body.get("attached_by"),
          "re-attaching existing skill preserves original attached_by");

      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + privCh + "/skills/triage-guide", ada.token(), null)
              .statusCode());

      var adaChannels =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/skills/" + skillId + "/channels", ada.token(), null).body());
      assertEquals(2, ((List<?>) adaChannels.get("channels")).size());

      var bobChannels =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/skills/" + skillId + "/channels", bob.token(), null).body());
      var bobList = (List<?>) bobChannels.get("channels");
      assertEquals(1, bobList.size(), "bob must not see private channel attachment");
      assertEquals("ops", ((Map<?, ?>) bobList.getFirst()).get("name"));

      var bobSkillGet =
          YamlUtil.parseMap(fixture.send("GET", "/v1/skills/" + skillId, bob.token(), null).body());
      assertEquals(1, ((List<?>) bobSkillGet.get("channels")).size());

      var bobSkillsList =
          YamlUtil.parseMap(fixture.send("GET", "/v1/skills", bob.token(), null).body());
      var bobSkills = (List<?>) bobSkillsList.get("skills");
      assertEquals(1, bobSkills.size());
      assertEquals(1, ((List<?>) ((Map<?, ?>) bobSkills.getFirst()).get("channels")).size());

      var metaEdit1 =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("description", "v1-meta", "expected_updated_at", created.get("updated_at")));
      assertEquals(200, metaEdit1.statusCode(), metaEdit1.body());
      var metaBody = YamlUtil.parseMap(metaEdit1.body());
      assertEquals(1, ((Number) metaBody.get("version")).intValue());
      assertNotEquals(created.get("updated_at"), metaBody.get("updated_at"));

      var staleMetaEdit =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of(
                  "description", "stale-meta", "expected_updated_at", created.get("updated_at")));
      assertEquals(409, staleMetaEdit.statusCode(), staleMetaEdit.body());
      var conflictBody = YamlUtil.parseMap(staleMetaEdit.body());
      assertEquals(1, ((Number) conflictBody.get("current_version")).intValue());
      assertEquals("Ada Lovelace", conflictBody.get("updated_by_name"));

      var contentEdit =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("content_md", "# Triage\n\nStep 2."),
              "\"1\"");
      assertEquals(200, contentEdit.statusCode(), contentEdit.body());
      assertEquals(2, ((Number) YamlUtil.parseMap(contentEdit.body()).get("version")).intValue());

      var staleRollback =
          fixture.send(
              "POST",
              "/v1/skills/" + skillId + "/versions/1:rollback",
              ada.token(),
              Map.of("expected_version", 1));
      assertEquals(409, staleRollback.statusCode(), staleRollback.body());

      var okRollback =
          fixture.send(
              "POST",
              "/v1/skills/" + skillId + "/versions/1:rollback",
              ada.token(),
              Map.of("expected_version", 2));
      assertEquals(200, okRollback.statusCode(), okRollback.body());

      var versionsResp =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/skills/" + skillId + "/versions", ada.token(), null).body());
      var versions = (List<?>) versionsResp.get("versions");
      assertEquals(3, versions.size());
      assertEquals("Ada Lovelace", ((Map<?, ?>) versions.getFirst()).get("created_by_name"));

      var personalCreate =
          fixture.send(
              "POST",
              "/v1/me/skills",
              bob.token(),
              Map.of("slug", "my-notes", "name", "My Notes", "content_md", "# Notes"));
      assertEquals(201, personalCreate.statusCode(), personalCreate.body());
      var meSkillId = YamlUtil.parseMap(personalCreate.body()).get("id").toString();
      var meVersions =
          YamlUtil.parseMap(
              fixture
                  .send("GET", "/v1/me/skills/" + meSkillId + "/versions", bob.token(), null)
                  .body());
      assertEquals(
          "Bob",
          ((Map<?, ?>) ((List<?>) meVersions.get("versions")).getFirst()).get("created_by_name"));
    }
  }

  @Test
  void routinesUpdatedByChannelNameCasBudgetZeroTriggerClearsAndClientId() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var opsCh = createChannel(fixture, ada.token(), "ch-r1", "ops");
      addMember(fixture, ada.token(), opsCh, bob.id());

      var createBody =
          Map.<String, Object>of(
              "slug", "ops-watcher",
              "name", "Ops Watcher",
              "trigger_kind", "webhook",
              "channel_id", opsCh,
              "agent", "claude-code",
              "prompt", "Watch ops.",
              "budget_cents", 500,
              "client_id", "cid-r-1");
      var first = fixture.send("POST", "/v1/routines", ada.token(), createBody);
      assertEquals(201, first.statusCode(), first.body());
      var created = YamlUtil.parseMap(first.body());
      assertNotNull(created.get("webhook_secret"));
      assertEquals("ops", created.get("channel_name"));
      assertEquals(ada.id(), created.get("updated_by"));
      assertEquals("Ada Lovelace", created.get("updated_by_name"));
      var routineId = created.get("id").toString();

      var replay = fixture.send("POST", "/v1/routines", ada.token(), createBody);
      assertEquals(200, replay.statusCode(), replay.body());
      var replayBody = YamlUtil.parseMap(replay.body());
      assertEquals(routineId, replayBody.get("id"));
      assertNull(replayBody.get("webhook_secret"), "200 replay must not leak plaintext secret");

      var cidConflict =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "ops-watcher-other",
                  "name", "Other",
                  "trigger_kind", "manual",
                  "channel_id", opsCh,
                  "agent", "claude-code",
                  "prompt", "Other.",
                  "client_id", "cid-r-1"));
      assertEquals(409, cidConflict.statusCode(), cidConflict.body());
      assertFieldError(cidConflict.body(), "client_id");

      var bySlug =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/routines/ops-watcher", bob.token(), null).body());
      assertEquals(routineId, bySlug.get("id"));
      assertEquals("ops", bySlug.get("channel_name"));

      var agentsList =
          YamlUtil.parseMap(fixture.send("GET", "/v1/company/agents", bob.token(), null).body());
      var companyAgents = (List<?>) agentsList.get("company_agents");
      assertEquals("ops", ((Map<?, ?>) companyAgents.getFirst()).get("channel_name"));

      var badCronAlias =
          fixture.send(
              "PUT",
              "/v1/routines/" + routineId,
              ada.token(),
              Map.of("schedule_cron", "0 9 * * *", "cron_expr", "0 10 * * *"));
      assertEquals(422, badCronAlias.statusCode(), badCronAlias.body());

      var clearBudgetBody = new LinkedHashMap<String, Object>();
      clearBudgetBody.put("budget_cents", null);
      clearBudgetBody.put("daily_budget_cents", null);
      clearBudgetBody.put("expected_updated_at", created.get("updated_at"));
      var cleared = fixture.send("PUT", "/v1/routines/" + routineId, ada.token(), clearBudgetBody);
      assertEquals(200, cleared.statusCode(), cleared.body());
      var clearedMap = YamlUtil.parseMap(cleared.body());
      assertEquals(0L, ((Number) clearedMap.get("budget_cents")).longValue());
      assertNull(clearedMap.get("daily_budget_cents"));
      assertNotEquals(created.get("updated_at"), clearedMap.get("updated_at"));

      var staleNoOp =
          fixture.send(
              "PUT",
              "/v1/routines/" + routineId,
              ada.token(),
              Map.of("name", "Ops Watcher", "expected_updated_at", created.get("updated_at")));
      assertEquals(
          409,
          staleNoOp.statusCode(),
          "precondition must fail even when update fields match current values");

      var routines = new RoutineStore(fixture.db(), () -> T0.plusSeconds(30));
      var claimed =
          routines.claimTriggered(routineId, "manual:" + ada.id(), true, T0.plusSeconds(30));
      assertTrue(claimed.isPresent());
      assertEquals(
          clearedMap.get("updated_at"),
          YamlUtil.parseMap(
                  fixture.send("GET", "/v1/routines/" + routineId, ada.token(), null).body())
              .get("updated_at"),
          "claiming a run must not mutate updated_at");
      var threadResp =
          fixture.send(
              "POST",
              "/v1/channels/" + opsCh + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "thr-unlimited-1",
                  "title",
                  "Unlimited budget run",
                  "text",
                  "Starting run"));
      assertEquals(201, threadResp.statusCode(), threadResp.body());
      var threadId = YamlUtil.parseMap(threadResp.body()).get("id").toString();
      routines.attachThread(claimed.get().run().id(), routineId, threadId, false);
      var exceeded =
          routines.finishTurnForThread(threadId, 999L, "api_key", true, T0.plusSeconds(60));
      assertTrue(exceeded.isEmpty(), "budget_cents == 0 must mean unlimited");

      var evTriggerResp =
          fixture.send(
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of(
                  "kind", "event",
                  "event_type", "task.changed",
                  "event_stage", "review",
                  "prompt_override", "Check review",
                  "client_id", "cid-t-1"));
      assertEquals(201, evTriggerResp.statusCode(), evTriggerResp.body());
      var evTrigger = YamlUtil.parseMap(evTriggerResp.body());
      var triggerId = evTrigger.get("id").toString();
      assertEquals(
          opsCh, evTrigger.get("event_channel_id"), "omitted event_channel_id echoes home");
      assertEquals("review", evTrigger.get("event_stage"));

      var triggerReplay =
          fixture.send(
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of(
                  "kind", "event",
                  "event_type", "task.changed",
                  "event_stage", "review",
                  "prompt_override", "Check review",
                  "client_id", "cid-t-1"));
      assertEquals(200, triggerReplay.statusCode(), triggerReplay.body());
      assertEquals(triggerId, YamlUtil.parseMap(triggerReplay.body()).get("id"));

      var clearNulls = new LinkedHashMap<String, Object>();
      clearNulls.put("event_stage", null);
      clearNulls.put("prompt_override", null);
      var clearedTrig =
          fixture.send(
              "PUT",
              "/v1/routines/" + routineId + "/triggers/" + triggerId,
              ada.token(),
              clearNulls);
      assertEquals(200, clearedTrig.statusCode(), clearedTrig.body());
      var clearedTrigMap = YamlUtil.parseMap(clearedTrig.body());
      assertNull(clearedTrigMap.get("event_stage"));
      assertNull(clearedTrigMap.get("prompt_override"));

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/routines/" + routineId + "/triggers/" + triggerId,
                  ada.token(),
                  Map.of("event_stage", "done"))
              .statusCode());
      var switchType =
          fixture.send(
              "PUT",
              "/v1/routines/" + routineId + "/triggers/" + triggerId,
              ada.token(),
              Map.of("event_type", "thread.added"));
      assertEquals(200, switchType.statusCode(), switchType.body());
      assertNull(
          YamlUtil.parseMap(switchType.body()).get("event_stage"),
          "switching event_type away from task.changed auto-clears event_stage");

      var triggers = new RoutineTriggerStore(fixture.db(), () -> T0.plusSeconds(90));
      var directCreate =
          routines.create(
              ada.id(),
              new CreateSpec(
                  "direct-budget",
                  "Direct",
                  "",
                  true,
                  TriggerKind.MANUAL,
                  null,
                  "UTC",
                  opsCh,
                  ada.id(),
                  "claude-code",
                  "Hi",
                  ThreadMode.NEW_THREAD,
                  0L,
                  ApprovalPolicy.AUTO),
              true);
      assertFalse(
          triggers.listForRoutine(ada.id(), directCreate.value().routine().id()).value().size()
              > 0);
    }
  }

  @Test
  void preconditionsEdgeCasesValidationAndRemainingApiBranches() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var opsCh = createChannel(fixture, ada.token(), "ch-edge-1", "ops");
      var archCh = createChannel(fixture, ada.token(), "ch-edge-2", "archived-ops");
      addMember(fixture, ada.token(), opsCh, bob.id());
      addMember(fixture, ada.token(), archCh, bob.id());

      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/skills",
                  ada.token(),
                  Map.of("slug", "ok-slug", "name", "x".repeat(129), "content_md", "# Hi"))
              .statusCode());
      var tooLongDesc =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of(
                  "slug", "ok-slug",
                  "name", "Ok",
                  "description", "d".repeat(1025),
                  "content_md", "# Hi"));
      assertEquals(422, tooLongDesc.statusCode(), tooLongDesc.body());
      assertFieldError(tooLongDesc.body(), "description");

      var tooLongContent =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of("slug", "ok-slug", "name", "Ok", "content_md", "a".repeat(32001)));
      assertEquals(422, tooLongContent.statusCode(), tooLongContent.body());
      assertFieldError(tooLongContent.body(), "content_md");

      var badAutoAttach =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of("slug", "ok-slug", "name", "Ok", "content_md", "# Hi", "auto_attach", "yes"));
      assertEquals(422, badAutoAttach.statusCode(), badAutoAttach.body());
      assertFieldError(badAutoAttach.body(), "auto_attach");

      var created =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/skills",
                      ada.token(),
                      Map.of("slug", "edge-skill", "name", "Edge", "content_md", "# Edge"))
                  .body());
      var skillId = created.get("id").toString();

      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + opsCh + "/skills/edge-skill", ada.token(), null)
              .statusCode());
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + archCh + "/skills/edge-skill", ada.token(), null)
              .statusCode());
      assertEquals(
          204,
          fixture
              .send("POST", "/v1/channels/" + archCh + ":archive", ada.token(), null)
              .statusCode());
      var visibleChannels =
          (List<?>)
              YamlUtil.parseMap(
                      fixture
                          .send("GET", "/v1/skills/" + skillId + "/channels", ada.token(), null)
                          .body())
                  .get("channels");
      assertEquals(
          1, visibleChannels.size(), "archived channel must be omitted from /skills/{id}/channels");

      var personalSkillId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/me/skills",
                          bob.token(),
                          Map.of("slug", "bob-priv", "name", "Bob Priv", "content_md", "# Bob"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          404,
          fixture
              .send("GET", "/v1/skills/" + personalSkillId + "/channels", ada.token(), null)
              .statusCode(),
          "personal skill must return 404 on /v1/skills/{id}/channels");

      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/skills/" + skillId, ada.token(), Map.of("name", "E"), "\"\"")
              .statusCode(),
          "empty quoted If-Match must be rejected");
      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/skills/" + skillId, ada.token(), Map.of("name", "E"), "\"0\"")
              .statusCode(),
          "zero If-Match version must be rejected");
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/skills/" + skillId,
                  ada.token(),
                  Map.of("name", "E"),
                  "\"99999999999999999999\"")
              .statusCode(),
          "overflow If-Match version must be rejected");
      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/skills/" + skillId, ada.token(), Map.of("name", "E"), "not-a-date")
              .statusCode());
      var badVerZero =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("name", "E", "expected_version", 0));
      assertEquals(422, badVerZero.statusCode());
      assertFieldError(badVerZero.body(), "expected_version");
      var badVerFloat =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("name", "E", "expected_version", 1.5));
      assertEquals(422, badVerFloat.statusCode());
      assertFieldError(badVerFloat.body(), "expected_version");
      var badUpdatedAtType =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("name", "E", "expected_updated_at", 42));
      assertEquals(422, badUpdatedAtType.statusCode());
      assertFieldError(badUpdatedAtType.body(), "expected_updated_at");
      var badUpdatedAtText =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("name", "E", "expected_updated_at", "not-iso"));
      assertEquals(422, badUpdatedAtText.statusCode());
      assertFieldError(badUpdatedAtText.body(), "expected_updated_at");

      var disagreeVer =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("name", "E", "expected_version", 1),
              "\"2\"");
      assertEquals(422, disagreeVer.statusCode());
      assertFieldError(disagreeVer.body(), "expected_version");

      var disagreeAt =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("name", "E", "expected_updated_at", T0.toString()),
              "\"" + T0.plusSeconds(10) + "\"");
      assertEquals(422, disagreeAt.statusCode());
      assertFieldError(disagreeAt.body(), "expected_updated_at");

      var updatedAt = created.get("updated_at").toString();
      var matchIfMatchAt =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("description", "via-if-match-ts"),
              "W/\"" + updatedAt + "\"");
      assertEquals(200, matchIfMatchAt.statusCode(), matchIfMatchAt.body());

      var matchBothVer =
          fixture.send(
              "PUT",
              "/v1/skills/" + skillId,
              ada.token(),
              Map.of("content_md", "# Edge v2", "expected_version", 1),
              "1");
      assertEquals(200, matchBothVer.statusCode(), matchBothVer.body());

      var routineCreated =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/routines",
                      ada.token(),
                      Map.of(
                          "slug", "edge-agent",
                          "name", "Edge Agent",
                          "trigger_kind", "manual",
                          "channel_id", opsCh,
                          "agent", "claude-code",
                          "prompt", "Run edge."))
                  .body());
      var routineId = routineCreated.get("id").toString();
      var routineDupSlug =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "edge-agent",
                  "name", "Edge Agent Dup",
                  "trigger_kind", "manual",
                  "channel_id", opsCh,
                  "agent", "claude-code",
                  "prompt", "Run dup."));
      assertEquals(409, routineDupSlug.statusCode(), routineDupSlug.body());
      assertFieldError(routineDupSlug.body(), "slug");

      var cara = fixture.addPerson("cara", "Cara Admin", "admin");
      addMember(fixture, ada.token(), opsCh, cara.id());
      assertEquals(
          403,
          fixture
              .send(
                  "PUT",
                  "/v1/routines/" + routineId,
                  bob.token(),
                  Map.of("description", "Bob stale", "expected_updated_at", T0.toString()))
              .statusCode(),
          "non-owner member must get 403 before precondition check");

      var ifMatchRoutineOk =
          fixture.send(
              "PUT",
              "/v1/routines/" + routineId,
              cara.token(),
              Map.of("description", "Cara edited"),
              "\"" + routineCreated.get("updated_at") + "\"");
      assertEquals(200, ifMatchRoutineOk.statusCode(), ifMatchRoutineOk.body());
      var caraEdited = YamlUtil.parseMap(ifMatchRoutineOk.body());
      assertEquals(cara.id(), caraEdited.get("updated_by"));
      assertEquals("Cara Admin", caraEdited.get("updated_by_name"));

      var paused =
          fixture.send("PUT", "/v1/routines/" + routineId, ada.token(), Map.of("enabled", false));
      assertEquals(200, paused.statusCode(), paused.body());
      var resumed =
          fixture.send("POST", "/v1/routines/" + routineId + ":resume", cara.token(), null);
      assertEquals(200, resumed.statusCode(), resumed.body());
      assertEquals("Cara Admin", YamlUtil.parseMap(resumed.body()).get("updated_by_name"));

      var whTrigBody =
          Map.<String, Object>of(
              "kind", "webhook",
              "prompt_override", "Handle hook",
              "client_id", "wh-cid-1");
      var wh1 =
          fixture.send("POST", "/v1/routines/" + routineId + "/triggers", ada.token(), whTrigBody);
      assertEquals(201, wh1.statusCode(), wh1.body());
      assertNotNull(YamlUtil.parseMap(wh1.body()).get("webhook_secret"));

      var whReplay =
          fixture.send("POST", "/v1/routines/" + routineId + "/triggers", ada.token(), whTrigBody);
      assertEquals(200, whReplay.statusCode(), whReplay.body());
      assertNull(
          YamlUtil.parseMap(whReplay.body()).get("webhook_secret"),
          "webhook trigger 200 replay must omit webhook_secret");

      var whConflict =
          fixture.send(
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of("kind", "webhook", "prompt_override", "Different", "client_id", "wh-cid-1"));
      assertEquals(409, whConflict.statusCode(), whConflict.body());
      assertFieldError(whConflict.body(), "client_id");

      var whId = YamlUtil.parseMap(wh1.body()).get("id").toString();
      var clearByEmpty =
          fixture.send(
              "PUT",
              "/v1/routines/" + routineId + "/triggers/" + whId,
              ada.token(),
              Map.of("prompt_override", ""));
      assertEquals(200, clearByEmpty.statusCode(), clearByEmpty.body());
      assertNull(YamlUtil.parseMap(clearByEmpty.body()).get("prompt_override"));

      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/routines/" + routineId + "/triggers/" + whId,
                  ada.token(),
                  Map.of("client_id", "should-fail"))
              .statusCode(),
          "client_id must not be accepted on trigger PUT");

      assertEquals(
          404,
          fixture
              .send(
                  "PUT",
                  "/v1/me/skills/" + personalSkillId,
                  ada.token(),
                  Map.of("name", "Oracle", "expected_version", 99))
              .statusCode(),
          "admin must get 404 before precondition check on another person's skill");
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/me/skills/" + personalSkillId + "/versions/1:rollback",
                  ada.token(),
                  Map.of("expected_version", 99))
              .statusCode(),
          "admin must get 404 before precondition check on another person's skill rollback");

      var tempCh = createChannel(fixture, ada.token(), "ch-replay-sec", "temp-ops");
      var tempRoutineBody =
          Map.<String, Object>of(
              "slug", "temp-agent",
              "name", "Temp Agent",
              "trigger_kind", "manual",
              "channel_id", tempCh,
              "agent", "claude-code",
              "prompt", "Temp.",
              "thread_mode", "reuse_thread",
              "client_id", "cid-replay-sec");
      var tempCreated = fixture.send("POST", "/v1/routines", ada.token(), tempRoutineBody);
      assertEquals(201, tempCreated.statusCode(), tempCreated.body());
      var tempRoutineMap = YamlUtil.parseMap(tempCreated.body());
      var tempRoutineId = tempRoutineMap.get("id").toString();
      var deskThreadId = tempRoutineMap.get("thread_id").toString();

      assertEquals(
          204,
          fixture.send("DELETE", "/v1/routines/" + tempRoutineId, ada.token(), null).statusCode());
      assertEquals(
          200,
          fixture.send("GET", "/v1/threads/" + deskThreadId, ada.token(), null).statusCode(),
          "deleting a routine must preserve its threads");

      var archRoutineBody =
          Map.<String, Object>of(
              "slug", "arch-agent",
              "name", "Arch Agent",
              "trigger_kind", "manual",
              "channel_id", tempCh,
              "agent", "claude-code",
              "prompt", "Arch.",
              "client_id", "cid-arch-replay");
      assertEquals(
          201, fixture.send("POST", "/v1/routines", ada.token(), archRoutineBody).statusCode());
      assertEquals(
          204,
          fixture
              .send("POST", "/v1/channels/" + tempCh + ":archive", ada.token(), null)
              .statusCode());
      assertEquals(
          404,
          fixture.send("POST", "/v1/routines", ada.token(), archRoutineBody).statusCode(),
          "replaying routine client_id for an archived channel must return 404 without leaking");
    }
  }

  @Test
  void runnerEnrollEmitsShellQuotedConnectCommandWhenTunnelConfigured() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var noTunnel =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "local-mac", "kind", "personal_mac"));
      assertEquals(201, noTunnel.statusCode(), noTunnel.body());
      var noTunnelBody = YamlUtil.parseMap(noTunnel.body());
      assertNull(noTunnelBody.get("connect_url"));
      assertNull(noTunnelBody.get("connect_command"));
    }

    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var stores =
        MessagingRouter.Stores.open(
            db, new StreamHub(StreamHub.Limits.DEFAULT), new ManualClock(T0, Duration.ofHours(1)));
    var tunnel =
        new RunnerRouter.Tunnel() {
          @Override
          public void disconnect(String runnerId) {}

          @Override
          public Optional<String> connectUrl() {
            return Optional.of("wss://sail.example.com/v1/runner/connect?tag=a'b");
          }
        };
    var messaging =
        SailApiServer.Messaging.of(
            stores, MessagingRouter.Turns.none(stores), Environments.withoutEngine(stores), tunnel);
    var server =
        new SailApiServer(
            "127.0.0.1",
            0,
            new TestOperations(),
            TestAuth.tokens(db),
            null,
            null,
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(messaging));
    server.start();
    try (var fixture = MessagingServerFixture.wrap(db, stores, server)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var macResp =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "ada-mac", "kind", "personal_mac"));
      assertEquals(201, macResp.statusCode(), macResp.body());
      var macBody = YamlUtil.parseMap(macResp.body());
      var macTok = macBody.get("runner_token").toString();
      assertEquals(
          "SAIL_RUNNER_TOKEN='"
              + macTok
              + "' sail runner connect --url 'wss://sail.example.com/v1/runner/connect?tag=a'\\''b'",
          macBody.get("connect_command"));

      var cloudResp =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "hetzner-1", "kind", "cloud_incus", "max_computers", 8));
      assertEquals(201, cloudResp.statusCode(), cloudResp.body());
      var cloudBody = YamlUtil.parseMap(cloudResp.body());
      var cloudTok = cloudBody.get("runner_token").toString();
      assertEquals(
          "SAIL_RUNNER_TOKEN='"
              + cloudTok
              + "' sail runner connect --url"
              + " 'wss://sail.example.com/v1/runner/connect?tag=a'\\''b' --kind cloud_incus",
          cloudBody.get("connect_command"));
    }
  }

  private static void assertFieldError(String responseBody, String expectedField) {
    var root = YamlUtil.parseMap(responseBody);
    var error = (Map<?, ?>) root.get("error");
    var fieldErrors = (List<?>) error.get("field_errors");
    assertFalse(
        fieldErrors.isEmpty(), "expected field_errors for " + expectedField + ": " + responseBody);
    var match =
        fieldErrors.stream()
            .map(Map.class::cast)
            .anyMatch(e -> expectedField.equals(e.get("field")));
    assertTrue(match, "expected field_errors to include '" + expectedField + "': " + responseBody);
  }

  private static MessagingServerFixture startConnectorFixture(
      ManualClock clock, IntegrationSecrets secrets, AtomicReference<ConnectorStore> storeRef)
      throws IOException {
    return ConnectorsApiAndOAuthTest.startConnectorFixture(
        clock,
        stores -> {
          var oauthApps = new OAuthAppStore(stores.db(), secrets, stores.clock());
          var connStore = new ConnectorStore(stores.db(), secrets, stores.clock());
          storeRef.set(connStore);
          var oauthClient =
              new OAuthTokenClient(
                  (method, uri, headers, body) -> {
                    if (uri.toString().contains("userinfo")) {
                      return new OAuthTokenClient.HttpTransport.Response(
                          200, "{\"email\":\"ada@standardapplied.com\"}");
                    }
                    return new OAuthTokenClient.HttpTransport.Response(
                        200,
                        "{\"access_token\":\"ya29.stub\",\"refresh_token\":\"1//stub\","
                            + "\"expires_in\":3600,\"scope\":\"https://www.googleapis.com/auth/gmail.readonly\"}");
                  },
                  stores.clock());
          var ssrf =
              TransportValidator.strict(
                  host -> {
                    if ("api.stripe.com".equals(host)) {
                      return new InetAddress[] {
                        InetAddress.getByAddress(new byte[] {93, (byte) 184, (byte) 216, 34})
                      };
                    }
                    throw new UnknownHostException(host);
                  });
          var healthChecker =
              new ConnectorHealthChecker(
                  connStore,
                  oauthApps,
                  oauthClient,
                  new CustomMcpConnectorProvider(),
                  ssrf,
                  stores.clock());
          return new SailApiServer.Connectors(
              oauthApps,
              connStore,
              oauthClient,
              new PendingOAuthStore(stores.clock()),
              "https://sail.example.com",
              healthChecker);
        });
  }

  private static String createChannel(
      MessagingServerFixture fixture, String token, String clientId, String name) throws Exception {
    var resp =
        fixture.send("POST", "/v1/channels", token, Map.of("client_id", clientId, "name", name));
    assertEquals(201, resp.statusCode(), resp.body());
    return YamlUtil.parseMap(resp.body()).get("id").toString();
  }

  private static void addMember(
      MessagingServerFixture fixture, String token, String channelId, String personId)
      throws Exception {
    var resp =
        fixture.send(
            "POST", "/v1/channels/" + channelId + "/members", token, Map.of("id", personId));
    assertEquals(201, resp.statusCode(), resp.body());
  }
}
