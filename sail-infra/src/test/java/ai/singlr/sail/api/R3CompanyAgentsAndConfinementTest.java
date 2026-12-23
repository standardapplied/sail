/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * End-to-end API verification for R3: Private Confinement Invariant ({@code cross_channel_scope},
 * {@code PUT /v1/threads/{t}/scope}) and {@code GET /v1/company/agents} Company Agent roster.
 */
final class R3CompanyAgentsAndConfinementTest {

  private static final Instant START = Instant.parse("2026-12-20T12:00:00Z");

  @Test
  void privateConfinementInvariantEnforcedAcrossCreateScopeParticipantsAndDirect()
      throws Exception {
    var clock = new ManualClock(START, Duration.ofSeconds(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-conf", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      fixture.send("POST", "/v1/channels/" + ch + "/members", ada.token(), Map.of("id", bob.id()));

      // Non-boolean cross_channel_scope rejected with 422.
      var badType =
          fixture.send(
              "POST",
              "/v1/channels/" + ch + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "thr-bad-type",
                  "title",
                  "Bad",
                  "text",
                  "Hi",
                  "visibility",
                  "restricted",
                  "cross_channel_scope",
                  "yes"));
      assertEquals(422, badType.statusCode(), badType.body());

      // Channel-visible thread cannot be created with cross_channel_scope = true (409).
      var sharedCreate =
          fixture.send(
              "POST",
              "/v1/channels/" + ch + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "thr-shared-cross",
                  "title",
                  "Shared",
                  "text",
                  "Hi",
                  "visibility",
                  "channel",
                  "cross_channel_scope",
                  true));
      assertEquals(409, sharedCreate.statusCode(), sharedCreate.body());

      // Restricted private thread CAN be created with cross_channel_scope = true.
      var createBody =
          Map.<String, Object>of(
              "client_id",
              "thr-priv-cross",
              "title",
              "Executive Brief",
              "text",
              "Summarize all channels.",
              "visibility",
              "restricted",
              "cross_channel_scope",
              true);
      var created =
          fixture.send("POST", "/v1/channels/" + ch + "/threads", ada.token(), createBody);
      assertEquals(201, created.statusCode(), created.body());
      var createdMap = YamlUtil.parseMap(created.body());
      var privThreadId = createdMap.get("id").toString();
      assertEquals(Boolean.TRUE, createdMap.get("cross_channel_scope"));

      // Idempotent replay succeeds; mismatching cross_channel_scope with same client_id fails 409.
      var replay = fixture.send("POST", "/v1/channels/" + ch + "/threads", ada.token(), createBody);
      assertEquals(200, replay.statusCode(), replay.body());
      var mismatch =
          fixture.send(
              "POST",
              "/v1/channels/" + ch + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "thr-priv-cross",
                  "title",
                  "Executive Brief",
                  "text",
                  "Summarize all channels.",
                  "visibility",
                  "restricted",
                  "cross_channel_scope",
                  false));
      assertEquals(409, mismatch.statusCode(), mismatch.body());

      // While cross_channel_scope = true: adding a participant or widening direct fails 409.
      var addBob =
          fixture.send(
              "POST",
              "/v1/threads/" + privThreadId + "/participants",
              ada.token(),
              Map.of("id", bob.id()));
      assertEquals(409, addBob.statusCode(), addBob.body());
      var addSelf =
          fixture.send(
              "POST",
              "/v1/threads/" + privThreadId + "/participants",
              ada.token(),
              Map.of("id", ada.id()));
      assertEquals(200, addSelf.statusCode(), "re-adding owner stays idempotent no-op");
      var widenDirect =
          fixture.send(
              "PUT",
              "/v1/threads/" + privThreadId + "/direct",
              ada.token(),
              Map.of("direct", "participants"));
      assertEquals(409, widenDirect.statusCode(), widenDirect.body());

      // Invalid PUT /scope bodies rejected with 422.
      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/threads/" + privThreadId + "/scope", ada.token(), Map.of())
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/scope",
                  ada.token(),
                  Map.of("cross_channel_scope", "true"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/scope",
                  ada.token(),
                  Map.of("cross_channel_scope", false, "extra", 1))
              .statusCode());

      // Turning scope OFF is allowed, omits cross_channel_scope on wire, and unlocks participants.
      var seqBeforeNoop = fixture.stores().streamLog().position();
      var noop =
          fixture.send(
              "PUT",
              "/v1/threads/" + privThreadId + "/scope",
              ada.token(),
              Map.of("cross_channel_scope", true));
      assertEquals(200, noop.statusCode());
      assertEquals(seqBeforeNoop, fixture.stores().streamLog().position(), "no-op emits no event");

      var disabled =
          fixture.send(
              "PUT",
              "/v1/threads/" + privThreadId + "/scope",
              ada.token(),
              Map.of("cross_channel_scope", false));
      assertEquals(200, disabled.statusCode(), disabled.body());
      assertFalse(YamlUtil.parseMap(disabled.body()).containsKey("cross_channel_scope"));

      // With scope off: adding Bob succeeds, then re-enabling scope fails 409; Bob gets 403.
      assertEquals(
          200,
          fixture
              .send(
                  "POST",
                  "/v1/threads/" + privThreadId + "/participants",
                  ada.token(),
                  Map.of("id", bob.id()))
              .statusCode());
      assertEquals(
          403,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/scope",
                  bob.token(),
                  Map.of("cross_channel_scope", false))
              .statusCode());
      assertEquals(
          409,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/scope",
                  ada.token(),
                  Map.of("cross_channel_scope", true))
              .statusCode());

      // Remove Bob -> still blocked if direct = participants; reset direct = owner -> succeeds!
      assertEquals(
          200,
          fixture
              .send(
                  "DELETE",
                  "/v1/threads/" + privThreadId + "/participants/" + bob.id(),
                  ada.token(),
                  null)
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/direct",
                  ada.token(),
                  Map.of("direct", "participants"))
              .statusCode());
      assertEquals(
          409,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/scope",
                  ada.token(),
                  Map.of("cross_channel_scope", true))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + privThreadId + "/direct",
                  ada.token(),
                  Map.of("direct", "owner"))
              .statusCode());
      var reenabled =
          fixture.send(
              "PUT",
              "/v1/threads/" + privThreadId + "/scope",
              ada.token(),
              Map.of("cross_channel_scope", true));
      assertEquals(200, reenabled.statusCode(), reenabled.body());
      assertEquals(Boolean.TRUE, YamlUtil.parseMap(reenabled.body()).get("cross_channel_scope"));

      // Shared channel thread cannot enable scope via PUT /scope (409).
      var sharedThreadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + ch + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "thr-ch-1",
                              "title",
                              "Channel Thread",
                              "text",
                              "Hello",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          409,
          fixture
              .send(
                  "PUT",
                  "/v1/threads/" + sharedThreadId + "/scope",
                  ada.token(),
                  Map.of("cross_channel_scope", true))
              .statusCode());
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void companyAgentsEndpointListsVisibleRoutinesWithStatusAndOmitsWhenEmpty() throws Exception {
    var clock = new ManualClock(START, Duration.ofSeconds(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      fixture.addProject("app", List.of("claude-code"));

      var chEng =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-ca-eng", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      var chSecret =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-ca-sec", "name", "secret"))
                      .body())
              .get("id")
              .toString();
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'app')", chEng);
      fixture.send(
          "POST", "/v1/channels/" + chEng + "/members", ada.token(), Map.of("id", bob.id()));

      // Before any routines exist: company_agents is omitted so existing wire clients see no drift.
      var before = fixture.send("GET", "/v1/company/agents", bob.token(), null);
      assertEquals(200, before.statusCode(), before.body());
      var beforeMap = YamlUtil.parseMap(before.body());
      assertFalse(beforeMap.containsKey("company_agents"));
      assertEquals(1, ((List<?>) beforeMap.get("agents")).size());

      var routines = new RoutineStore(fixture.db(), clock);
      var idle =
          routines
              .create(
                  ada.id(),
                  new RoutineTypes.CreateSpec(
                      "ops-bot",
                      "Ops Bot",
                      "Monitors ops",
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      chEng,
                      ada.id(),
                      "claude-code",
                      "Check alerts",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      500,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      false,
                      RoutineTypes.RuntimeKind.HARNESS,
                      null,
                      RoutineTypes.CloakMode.INHERIT,
                      null,
                      null),
                  true)
              .value()
              .routine();
      var working =
          routines
              .create(
                  ada.id(),
                  new RoutineTypes.CreateSpec(
                      "helios-analyst",
                      "Helios Analyst",
                      "Analyzes metrics",
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      chEng,
                      ada.id(),
                      "claude-code",
                      "Analyze KPIs",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      500,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      false,
                      RoutineTypes.RuntimeKind.HELIOS,
                      "anthropic:claude-opus-5-5",
                      RoutineTypes.CloakMode.INHERIT,
                      null,
                      null),
                  true)
              .value()
              .routine();
      fixture
          .db()
          .execute(
              "INSERT INTO routine_runs (id, routine_id, trigger_source, status, started_at)"
                  + " VALUES ('rr-active-1', ?1, 'manual', 'running', ?2)",
              working.id(),
              START);
      fixture
          .db()
          .execute("UPDATE routines SET last_run_at = ?2 WHERE id = ?1", working.id(), START);
      routines.create(
          ada.id(),
          new RoutineTypes.CreateSpec(
              "paused-bot",
              "Paused Bot",
              "",
              false,
              RoutineTypes.TriggerKind.MANUAL,
              null,
              "UTC",
              chEng,
              ada.id(),
              "claude-code",
              "Paused",
              RoutineTypes.ThreadMode.REUSE_THREAD,
              500,
              RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
              null,
              false,
              RoutineTypes.RuntimeKind.HARNESS,
              null,
              RoutineTypes.CloakMode.INHERIT,
              null,
              null),
          true);
      // Invisible to Bob (in chSecret).
      routines.create(
          ada.id(),
          new RoutineTypes.CreateSpec(
              "secret-bot",
              "Secret Bot",
              "Private",
              true,
              RoutineTypes.TriggerKind.MANUAL,
              null,
              "UTC",
              chSecret,
              ada.id(),
              "claude-code",
              "Secret",
              RoutineTypes.ThreadMode.REUSE_THREAD,
              500,
              RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
              null,
              false,
              RoutineTypes.RuntimeKind.HARNESS,
              null,
              RoutineTypes.CloakMode.INHERIT,
              null,
              null),
          true);

      var after = fixture.send("GET", "/v1/company/agents", bob.token(), null);
      assertEquals(200, after.statusCode(), after.body());
      var roster =
          (List<Map<String, Object>>) YamlUtil.parseMap(after.body()).get("company_agents");
      assertEquals(3, roster.size(), "Bob sees only routines in channels he belongs to");
      assertEquals("helios-analyst", roster.get(0).get("slug"));
      assertEquals("working", roster.get(0).get("status"));
      assertEquals("helios", roster.get(0).get("runtime_kind"));
      assertNull(roster.get(0).get("harness"), "Helios agents omit harness field");
      assertNotNull(roster.get(0).get("last_run_at"));

      assertEquals("ops-bot", roster.get(1).get("slug"));
      assertEquals("idle", roster.get(1).get("status"));
      assertEquals("claude-code", roster.get(1).get("harness"));
      assertEquals(idle.id(), roster.get(1).get("id"));

      assertEquals("paused-bot", roster.get(2).get("slug"));
      assertEquals("paused", roster.get(2).get("status"));
      assertEquals(Boolean.FALSE, roster.get(2).get("enabled"));
    }
  }
}
