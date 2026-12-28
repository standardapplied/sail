/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorHealthChecker;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.CustomMcpConnectorProvider;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Pattern;

/**
 * Deterministic {@code wire-next/} golden recordings answering Mac Claude's Greenfield Wave 1
 * contract gaps ({@code AE1–AE7} and {@code AE10}): full CRUD writes & form refusals for Agents,
 * Triggers, Grants, Skills, Connectors (including catalog, {@code :test}, OAuth apps, native OAuth
 * start/complete/re-auth), Compute enrollment/revocation, single-round-trip Channel Setup ({@code
 * GET /v1/channels/{c}/setup}), and Knowledge edge refusals.
 */
final class GreenfieldWave1WireGoldens {

  private static final Instant AT = Instant.parse("2026-11-11T12:00:00.656Z");
  private static final Pattern CODE_CHALLENGE = Pattern.compile("code_challenge=([^&\"\\s]+)");

  private GreenfieldWave1WireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    recordAgentsTriggersGrantsAndSetup(dir.resolve("agents"), recorder, adaPin, bobPin);
    recordSkills(recorder, adaPin, bobPin);
    recordConnectors(dir.resolve("connectors"), recorder, adaPin, bobPin);
    recordCompute(recorder, adaPin, bobPin);
    recordKnowledgeEdges(recorder, adaPin);
  }

  private static void recordAgentsTriggersGrantsAndSetup(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    var secrets = IntegrationSecrets.at(dir.resolve("secrets.key"));
    try (var fixture = startFullFixture(clock, secrets, new AtomicBoolean(false))) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      var ops = createChannel(fixture, ada.token(), "ch-ae-ops", "ops");
      var eng = createChannel(fixture, ada.token(), "ch-ae-eng", "eng");
      var secretCh = createChannel(fixture, ada.token(), "ch-ae-sec", "secret-ops");
      assertEquals(
          201,
          fixture
              .send("POST", "/v1/channels/" + ops + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send("POST", "/v1/channels/" + eng + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());
      recorder.canonicalId(ops);
      recorder.canonicalId(eng);
      recorder.canonicalId(secretCh);

      // AE1: POST /v1/routines with every form field, full PUT edit, refusals, DELETE.
      var createBody = new LinkedHashMap<String, Object>();
      createBody.put("slug", "morning-triage");
      createBody.put("name", "Morning Triage");
      createBody.put("description", "Summarize open ops incidents every weekday morning.");
      createBody.put("enabled", true);
      createBody.put("channel_id", ops);
      createBody.put("agent", "claude-code");
      createBody.put("runtime_kind", "helios");
      createBody.put("model", "claude-sonnet-4-6");
      createBody.put("prompt", "Review #ops open threads and post a concise morning digest.");
      createBody.put("instructions_md", "Always prioritize customer-impacting incidents first.");
      createBody.put("thread_mode", "reuse_thread");
      createBody.put("approval_policy", "ask_outbound");
      createBody.put("silent_on_noop", false);
      createBody.put("budget_cents", 400);
      createBody.put("daily_budget_cents", 2000);
      createBody.put("precheck_command", "test -s /tmp/ops-queue");
      createBody.put("trigger_kind", "schedule");
      createBody.put("schedule_cron", "0 9 * * 1-5");
      createBody.put("timezone", "America/Chicago");
      var created =
          recorder.record(
              fixture::send, "routine-created", "POST", "/v1/routines", ada.token(), createBody);
      var routineId = created.get("id").toString();

      var updateBody = new LinkedHashMap<String, Object>();
      updateBody.put("name", "Ops Morning Triage");
      updateBody.put("description", "Updated weekday ops triage digest.");
      updateBody.put("prompt", "Summarize open #ops threads and flag stalled P1 items.");
      updateBody.put("instructions_md", "Lead with P1 customer outages, then P2 regressions.");
      updateBody.put("model", "claude-opus-4-6");
      updateBody.put("approval_policy", "ask_all");
      updateBody.put("silent_on_noop", true);
      updateBody.put("budget_cents", 600);
      updateBody.put("daily_budget_cents", 3000);
      updateBody.put("precheck_command", "");
      updateBody.put("schedule_cron", "30 8 * * 1-5");
      updateBody.put("timezone", "America/New_York");
      recorder.record(
          fixture::send,
          "routine-updated",
          "PUT",
          "/v1/routines/" + routineId,
          ada.token(),
          updateBody);

      // AE1 refusals.
      recorder.record(
          fixture::send,
          "refusal-routine-slug-taken",
          "POST",
          "/v1/routines",
          ada.token(),
          Map.of(
              "slug",
              "morning-triage",
              "name",
              "Duplicate",
              "trigger_kind",
              "manual",
              "channel_id",
              ops,
              "agent",
              "claude-code",
              "prompt",
              "Duplicate slug check."));
      recorder.record(
          fixture::send,
          "refusal-routine-not-owner",
          "PUT",
          "/v1/routines/" + routineId,
          bob.token(),
          Map.of("name", "Bob Attempt"));
      recorder.record(
          fixture::send,
          "refusal-routine-channel-not-member",
          "POST",
          "/v1/routines",
          bob.token(),
          Map.of(
              "slug",
              "bob-sneak",
              "name",
              "Bob Sneak",
              "trigger_kind",
              "manual",
              "channel_id",
              secretCh,
              "agent",
              "claude-code",
              "prompt",
              "Should be refused."));
      recorder.record(
          fixture::send,
          "refusal-routine-bad-cron",
          "POST",
          "/v1/routines",
          ada.token(),
          Map.of(
              "slug",
              "bad-cron",
              "name",
              "Bad Cron",
              "trigger_kind",
              "schedule",
              "schedule_cron",
              "not-a-cron",
              "channel_id",
              ops,
              "agent",
              "claude-code",
              "prompt",
              "Check."));
      recorder.record(
          fixture::send,
          "refusal-routine-bad-budget",
          "POST",
          "/v1/routines",
          ada.token(),
          Map.of(
              "slug",
              "bad-budget",
              "name",
              "Bad Budget",
              "trigger_kind",
              "manual",
              "budget_cents",
              -50,
              "channel_id",
              ops,
              "agent",
              "claude-code",
              "prompt",
              "Check."));

      // AE2: Triggers CRUD (schedule, event, webhook, manual, list, update, delete) + refusals.
      var schedTrig =
          recorder.record(
              fixture::send,
              "routine-trigger-schedule-created",
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of(
                  "kind",
                  "schedule",
                  "schedule_cron",
                  "0 17 * * 5",
                  "timezone",
                  "America/Chicago"));
      var schedTrigId = schedTrig.get("id").toString();

      recorder.record(
          fixture::send,
          "routine-trigger-event-created",
          "POST",
          "/v1/routines/" + routineId + "/triggers",
          ada.token(),
          Map.of(
              "kind",
              "event",
              "event_type",
              "task.changed",
              "event_channel_id",
              ops,
              "event_stage",
              "in_review"));

      var whTrig =
          recorder.record(
              fixture::send,
              "routine-trigger-webhook-created",
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of("kind", "webhook"));
      recorder.pinInGolden(
          "routine-trigger-webhook-created",
          whTrig.get("webhook_secret").toString(),
          "whsec_00000000000000000000000000000001");

      var manTrig =
          recorder.record(
              fixture::send,
              "routine-trigger-manual-created",
              "POST",
              "/v1/routines/" + routineId + "/triggers",
              ada.token(),
              Map.of("kind", "manual", "prompt_override", "Run an ad-hoc ops sweep."));
      var manTrigId = manTrig.get("id").toString();

      recorder.record(
          fixture::send,
          "routine-triggers",
          "GET",
          "/v1/routines/" + routineId + "/triggers",
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "routine-trigger-updated",
          "PUT",
          "/v1/routines/" + routineId + "/triggers/" + schedTrigId,
          ada.token(),
          Map.of("enabled", false, "schedule_cron", "0 18 * * 5", "timezone", "UTC"));
      recorder.record(
          fixture::send,
          "routine-trigger-deleted",
          "DELETE",
          "/v1/routines/" + routineId + "/triggers/" + manTrigId,
          ada.token(),
          null);

      recorder.record(
          fixture::send,
          "refusal-routine-trigger-bad-cron",
          "POST",
          "/v1/routines/" + routineId + "/triggers",
          ada.token(),
          Map.of("kind", "schedule", "schedule_cron", "99 99 * * *"));
      recorder.record(
          fixture::send,
          "refusal-routine-trigger-unknown-event",
          "POST",
          "/v1/routines/" + routineId + "/triggers",
          ada.token(),
          Map.of("kind", "event", "event_type", "channel.deleted"));

      // AE3: post_message grant + non-member refusal.
      recorder.record(
          fixture::send,
          "routine-grant-post-message",
          "POST",
          "/v1/routines/" + routineId + "/grants",
          ada.token(),
          Map.of("channel_id", eng, "action", "post_message"));
      // Bob owns a routine in ops and tries to grant access to secretCh (not a member).
      var bobRoutineId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/routines",
                          bob.token(),
                          Map.of(
                              "slug",
                              "bob-ops",
                              "name",
                              "Bob Ops",
                              "trigger_kind",
                              "manual",
                              "channel_id",
                              ops,
                              "agent",
                              "claude-code",
                              "prompt",
                              "Check ops."))
                      .body())
              .get("id")
              .toString();
      recorder.record(
          fixture::send,
          "refusal-routine-grant-not-member",
          "POST",
          "/v1/routines/" + bobRoutineId + "/grants",
          bob.token(),
          Map.of("channel_id", secretCh, "action", "post_message"));

      // AE7: Populate channel setup (template + auto-attach skill + attached skill + channel
      // connector + home-channel agent) and record GET /v1/channels/{c}/setup.
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of(
                      "slug",
                      "ops-box",
                      "name",
                      "Ops Sandbox",
                      "description",
                      "Shared ops tooling container.",
                      "repositories",
                      List.of(Map.of("url", "https://github.com/acme/ops.git", "path", "ops")),
                      "computer",
                      Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + ops + "/template",
                  ada.token(),
                  Map.of("template", "ops-box"))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/skills",
                  ada.token(),
                  Map.of(
                      "slug",
                      "company-style",
                      "name",
                      "Company Style",
                      "description",
                      "Auto-attached writing style.",
                      "content_md",
                      "# Style\n\nKeep updates short.",
                      "auto_attach",
                      true))
              .statusCode());
      var opsSkillId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/skills",
                          ada.token(),
                          Map.of(
                              "slug",
                              "incident-runbook",
                              "name",
                              "Incident Runbook",
                              "description",
                              "Escalation checklist.",
                              "content_md",
                              "# Incident Runbook\n\nPage on-call within 5 minutes.",
                              "auto_attach",
                              false))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + ops + "/skills/" + opsSkillId, ada.token(), null)
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  ada.token(),
                  Map.of(
                      "slug",
                      "pagerduty",
                      "name",
                      "Ops PagerDuty",
                      "scope",
                      "channel",
                      "channel_id",
                      ops,
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.pagerduty.com")),
                      "credentials",
                      Map.of("token", "pd_live_example_token")))
              .statusCode());
      recorder.record(
          fixture::send,
          "channel-setup",
          "GET",
          "/v1/channels/" + ops + "/setup",
          ada.token(),
          null);

      // Delete the routine last (AE1 DELETE).
      recorder.record(
          fixture::send,
          "routine-deleted",
          "DELETE",
          "/v1/routines/" + routineId,
          ada.token(),
          null);
    }
  }

  private static void recordSkills(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var ops = createChannel(fixture, ada.token(), "ch-ae-sk-ops", "ops");
      recorder.canonicalId(ops);

      // Company skill lifecycle + channel attach/list/detach + refusals.
      var created =
          recorder.record(
              fixture::send,
              "skill-created",
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of(
                  "slug",
                  "release-checklist",
                  "name",
                  "Release Checklist",
                  "description",
                  "Pre-release verification steps.",
                  "content_md",
                  "# Release Checklist\n\nVerify CI green before tagging.",
                  "auto_attach",
                  false));
      var skillId = created.get("id").toString();

      recorder.record(
          fixture::send,
          "skill-updated",
          "PUT",
          "/v1/skills/" + skillId,
          ada.token(),
          Map.of(
              "name",
              "Release Checklist v2",
              "content_md",
              "# Release Checklist\n\nVerify CI green and release notes before tagging."));
      recorder.record(
          fixture::send,
          "skill-versions",
          "GET",
          "/v1/skills/" + skillId + "/versions",
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "skill-rolled-back",
          "POST",
          "/v1/skills/" + skillId + "/versions/1:rollback",
          ada.token(),
          null);

      recorder.record(
          fixture::send,
          "channel-skill-attached",
          "PUT",
          "/v1/channels/" + ops + "/skills/" + skillId,
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "channel-skills",
          "GET",
          "/v1/channels/" + ops + "/skills",
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "channel-skill-detached",
          "DELETE",
          "/v1/channels/" + ops + "/skills/" + skillId,
          ada.token(),
          null);

      // Refusals: duplicate slug, non-admin write, content > 32k code points.
      recorder.record(
          fixture::send,
          "refusal-skill-slug-taken",
          "POST",
          "/v1/skills",
          ada.token(),
          Map.of("slug", "release-checklist", "name", "Dup", "content_md", "Duplicate skill."));
      recorder.record(
          fixture::send,
          "refusal-skill-not-admin",
          "POST",
          "/v1/skills",
          bob.token(),
          Map.of("slug", "bob-company", "name", "Bob Company", "content_md", "Forbidden."));
      recorder.record(
          fixture::send,
          "refusal-skill-content-too-large",
          "POST",
          "/v1/skills",
          ada.token(),
          Map.of("slug", "too-big", "name", "Too Big", "content_md", "a".repeat(32_001)));

      recorder.record(
          fixture::send, "skill-deleted", "DELETE", "/v1/skills/" + skillId, ada.token(), null);

      // Personal skill lifecycle (/v1/me/skills*).
      var meCreated =
          recorder.record(
              fixture::send,
              "me-skill-created",
              "POST",
              "/v1/me/skills",
              bob.token(),
              Map.of(
                  "slug",
                  "standup-notes",
                  "name",
                  "Standup Notes",
                  "description",
                  "My personal standup template.",
                  "content_md",
                  "# Standup\n\nYesterday / Today / Blockers."));
      var meSkillId = meCreated.get("id").toString();
      recorder.record(
          fixture::send,
          "me-skill-updated",
          "PUT",
          "/v1/me/skills/" + meSkillId,
          bob.token(),
          Map.of("content_md", "# Standup\n\nShipped / Next / Risks."));
      recorder.record(
          fixture::send,
          "me-skill-versions",
          "GET",
          "/v1/me/skills/" + meSkillId + "/versions",
          bob.token(),
          null);
      recorder.record(
          fixture::send,
          "me-skill-rolled-back",
          "POST",
          "/v1/me/skills/" + meSkillId + "/versions/1:rollback",
          bob.token(),
          null);
      recorder.record(
          fixture::send,
          "me-skill-deleted",
          "DELETE",
          "/v1/me/skills/" + meSkillId,
          bob.token(),
          null);
    }
  }

  private static void recordConnectors(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    var secrets = IntegrationSecrets.at(dir.resolve("secrets.key"));
    var failOAuthExchange = new AtomicBoolean(false);
    try (var fixture = startFullFixture(clock, secrets, failOAuthExchange)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      // Unset OAuth apps list + refusal starting OAuth when not configured.
      recorder.record(
          fixture::send,
          "connector-oauth-apps-empty",
          "GET",
          "/v1/connectors/oauth-apps",
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "refusal-connector-oauth-not-configured",
          "POST",
          "/v1/connectors/oauth:start",
          ada.token(),
          Map.of("provider", "google_workspace", "native_callback", true));

      // Configure OAuth app so catalog shows oauth_configured: true.
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/google_workspace",
                  ada.token(),
                  Map.of(
                      "client_id",
                      "sail-google-client-id",
                      "client_secret",
                      "super-secret-never-echoed",
                      "redirect_base_url",
                      "https://sail.example.com"))
              .statusCode());

      // Catalog + custom_mcp create + edit + test ok/failed + delete.
      recorder.record(
          fixture::send, "plugins-catalog", "GET", "/v1/plugins/catalog", ada.token(), null);

      var mcpCreated =
          recorder.record(
              fixture::send,
              "connector-mcp-created",
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug",
                  "linear-mcp",
                  "name",
                  "Linear MCP",
                  "provider",
                  "custom_mcp",
                  "config",
                  Map.of("url", "https://mcp.linear.app/sse"),
                  "credentials",
                  Map.of("token", "lin_api_example_secret"),
                  "tool_policies",
                  Map.of("list_*", "auto", "create_*", "ask_inbox")));
      var mcpId = mcpCreated.get("id").toString();

      recorder.record(
          fixture::send,
          "connector-updated",
          "PUT",
          "/v1/connectors/" + mcpId,
          ada.token(),
          Map.of(
              "name",
              "Linear Issues MCP",
              "tool_policies",
              Map.of("list_*", "auto", "delete_*", "deny")));

      // Create an http_api connector to deterministically record :test ok and :test failed.
      var httpId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/connectors",
                          ada.token(),
                          Map.of(
                              "slug",
                              "stripe-api",
                              "name",
                              "Stripe API",
                              "provider",
                              "http_api",
                              "config",
                              Map.of("allowed_hosts", List.of("api.stripe.com")),
                              "credentials",
                              Map.of("token", "sk_live_example_secret")))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(httpId);
      recorder.record(
          fixture::send,
          "connector-tested-ok",
          "POST",
          "/v1/connectors/" + httpId + ":test",
          ada.token(),
          null);
      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/connectors/" + httpId, ada.token(), Map.of("status", "disabled"))
              .statusCode());
      recorder.record(
          fixture::send,
          "connector-tested-failed",
          "POST",
          "/v1/connectors/" + httpId + ":test",
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "connector-deleted",
          "DELETE",
          "/v1/connectors/" + mcpId,
          ada.token(),
          null);

      // Native OAuth start, complete, re-auth start for needs_reauth, and personal OAuth start.
      var started =
          recorder.record(
              fixture::send,
              "connector-oauth-start-native",
              "POST",
              "/v1/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "slug",
                  "google-main",
                  "name",
                  "Company Google Workspace",
                  "native_callback",
                  true));
      var oauthState = started.get("state").toString();
      pinOAuthStart(recorder, "connector-oauth-start-native", started, "01");

      var completed =
          recorder.record(
              fixture::send,
              "connector-oauth-complete",
              "POST",
              "/v1/connectors/oauth:complete",
              ada.token(),
              Map.of("state", oauthState, "code", "auth-code-0001"));
      var googleConnId = completed.get("id").toString();

      // Mark needs_reauth and record re-auth native start.
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/" + googleConnId,
                  ada.token(),
                  Map.of("status", "needs_reauth"))
              .statusCode());
      var reauthStarted =
          recorder.record(
              fixture::send,
              "connector-oauth-reauth-start-native",
              "POST",
              "/v1/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "connector_id",
                  googleConnId,
                  "native_callback",
                  true));
      pinOAuthStart(recorder, "connector-oauth-reauth-start-native", reauthStarted, "02");

      var meStarted =
          recorder.record(
              fixture::send,
              "me-connector-oauth-start-native",
              "POST",
              "/v1/me/connectors/oauth:start",
              bob.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "slug",
                  "my-google",
                  "name",
                  "Bob Google",
                  "native_callback",
                  true));
      pinOAuthStart(recorder, "me-connector-oauth-start-native", meStarted, "03");

      // Personal connector edit & delete.
      var meConnId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/me/connectors",
                          bob.token(),
                          Map.of(
                              "slug",
                              "my-api",
                              "name",
                              "My API",
                              "provider",
                              "http_api",
                              "config",
                              Map.of("allowed_hosts", List.of("api.example.com")),
                              "credentials",
                              Map.of("token", "my_personal_token")))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(meConnId);
      recorder.record(
          fixture::send,
          "me-connector-updated",
          "PUT",
          "/v1/me/connectors/" + meConnId,
          bob.token(),
          Map.of("name", "Bob Personal API", "tool_policies", Map.of("request:read", "auto")));
      recorder.record(
          fixture::send,
          "me-connector-deleted",
          "DELETE",
          "/v1/me/connectors/" + meConnId,
          bob.token(),
          null);

      // Refusals: not admin, expired state, provider refused token exchange.
      recorder.record(
          fixture::send,
          "refusal-connector-not-admin",
          "POST",
          "/v1/connectors",
          bob.token(),
          Map.of(
              "slug",
              "bob-org",
              "name",
              "Bob Org",
              "provider",
              "http_api",
              "config",
              Map.of("allowed_hosts", List.of("api.example.com")),
              "credentials",
              Map.of("token", "secret_token_value")));
      recorder.record(
          fixture::send,
          "refusal-connector-oauth-state-expired",
          "POST",
          "/v1/connectors/oauth:complete",
          ada.token(),
          Map.of("state", "expired-or-unknown-state", "code", "auth-code-expired"));

      failOAuthExchange.set(true);
      var failStart =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/connectors/oauth:start",
                      ada.token(),
                      Map.of("provider", "google_workspace", "native_callback", true))
                  .body());
      var failState = failStart.get("state").toString();
      recorder.pinId(failState, "oauth_state_000000000000000000000004");
      recorder.record(
          fixture::send,
          "refusal-connector-oauth-provider-refused",
          "POST",
          "/v1/connectors/oauth:complete",
          ada.token(),
          Map.of("state", failState, "code", "revoked-auth-code"));
      failOAuthExchange.set(false);

      // Delete OAuth app.
      recorder.record(
          fixture::send,
          "connector-oauth-app-deleted",
          "DELETE",
          "/v1/connectors/oauth-apps/google_workspace",
          ada.token(),
          null);
    }
  }

  private static void recordCompute(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
    RunnerRouter.Tunnel tunnel =
        new RunnerRouter.Tunnel() {
          @Override
          public void disconnect(String runnerId) {}

          @Override
          public Optional<String> connectUrl() {
            return Optional.of("wss://sail.example.com/v1/runner/connect");
          }
        };
    var messaging =
        SailApiServer.Messaging.of(
            stores, MessagingRouter.Turns.none(stores), Environments.withoutEngine(stores), tunnel);
    var operations =
        new TestOperations() {
          @Override
          public PreferenceOperations preferences() {
            return new PreferenceOperations(db);
          }
        };
    var server =
        new SailApiServer(
            "127.0.0.1",
            0,
            operations,
            TestAuth.sessions(db, (String) null),
            null,
            null,
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(messaging));
    server.start();
    try (var fixture = MessagingServerFixture.wrap(db, stores, server)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      var cloud =
          recorder.record(
              fixture::send,
              "runner-enrolled-cloud",
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "hetzner-eu-2", "kind", "cloud_incus", "max_computers", 16));
      @SuppressWarnings("unchecked")
      var cloudId = ((Map<String, Object>) cloud.get("runner")).get("id").toString();
      recorder.pinInGolden(
          "runner-enrolled-cloud", cloudId, "run_00000000000070008000000000000010");
      recorder.pinInGolden(
          "runner-enrolled-cloud",
          cloud.get("runner_token").toString(),
          "sail_run_00000000000000000000000000000001");

      var mac =
          recorder.record(
              fixture::send,
              "runner-enrolled-mac",
              "POST",
              "/v1/runners/enroll",
              bob.token(),
              Map.of("name", "Bob MacBook Pro", "kind", "personal_mac", "max_computers", 4));
      @SuppressWarnings("unchecked")
      var macId = ((Map<String, Object>) mac.get("runner")).get("id").toString();
      recorder.pinInGolden("runner-enrolled-mac", macId, "run_00000000000070008000000000000011");
      recorder.pinInGolden(
          "runner-enrolled-mac",
          mac.get("runner_token").toString(),
          "sail_run_00000000000000000000000000000002");

      recorder.record(
          fixture::send, "runner-deleted", "DELETE", "/v1/runners/" + cloudId, ada.token(), null);

      recorder.record(
          fixture::send,
          "refusal-runner-enroll-not-admin",
          "POST",
          "/v1/runners/enroll",
          bob.token(),
          Map.of("name", "unauthorized-cloud", "kind", "cloud_incus"));
      recorder.record(
          fixture::send,
          "refusal-runner-delete-not-found",
          "DELETE",
          "/v1/runners/run_00000000000070008000000000000099",
          bob.token(),
          null);
    }
  }

  private static void recordKnowledgeEdges(WireGoldensTest.Recorder recorder, String adaPin)
      throws Exception {
    var clock = new ManualClock(AT, Duration.ofSeconds(10));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");

      // 1. Trashed file: :append -> 404, :restore { revision, expected_revision } -> 409.
      var trashFile =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "PUT",
                      "/v1/knowledge/file",
                      ada.token(),
                      Map.of(
                          "scope",
                          "company",
                          "path",
                          "notes/ephemeral.md",
                          "expected_revision",
                          0,
                          "content",
                          "v1\n"))
                  .body());
      @SuppressWarnings("unchecked")
      var trashId = ((Map<String, Object>) trashFile.get("file")).get("id").toString();
      recorder.canonicalId(trashId);
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/knowledge/file",
                  ada.token(),
                  Map.of(
                      "scope",
                      "company",
                      "path",
                      "notes/ephemeral.md",
                      "expected_revision",
                      1,
                      "content",
                      "v2\n"))
              .statusCode());
      assertEquals(
          200, fixture.send("DELETE", "/v1/knowledge/" + trashId, ada.token(), null).statusCode());

      recorder.record(
          fixture::send,
          "refusal-knowledge-append-trashed",
          "POST",
          "/v1/knowledge/" + trashId + ":append",
          ada.token(),
          Map.of("text", "late append"));
      recorder.record(
          fixture::send,
          "refusal-knowledge-restore-revision-trashed",
          "POST",
          "/v1/knowledge/" + trashId + ":restore",
          ada.token(),
          Map.of("revision", 1, "expected_revision", 2));

      // 2. Pruned revision (>50 revisions): diff?from=1&to=52 -> 404.
      var prunedFile =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "PUT",
                      "/v1/knowledge/file",
                      ada.token(),
                      Map.of(
                          "scope",
                          "company",
                          "path",
                          "notes/changelog.md",
                          "expected_revision",
                          0,
                          "content",
                          "rev 1\n"))
                  .body());
      @SuppressWarnings("unchecked")
      var prunedId = ((Map<String, Object>) prunedFile.get("file")).get("id").toString();
      recorder.canonicalId(prunedId);
      for (var rev = 2; rev <= 52; rev++) {
        assertEquals(
            200,
            fixture
                .send(
                    "PUT",
                    "/v1/knowledge/file",
                    ada.token(),
                    Map.of(
                        "scope",
                        "company",
                        "path",
                        "notes/changelog.md",
                        "expected_revision",
                        rev - 1,
                        "content",
                        "rev " + rev + "\n"))
                .statusCode());
      }
      recorder.record(
          fixture::send,
          "refusal-knowledge-diff-pruned",
          "GET",
          "/v1/knowledge/" + prunedId + "/diff?from=1&to=52",
          ada.token(),
          null);

      // 3. CSV by-id bad column count (422), then rename to .md and append rows (422).
      var csvFile =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "PUT",
                      "/v1/knowledge/file",
                      ada.token(),
                      Map.of(
                          "scope",
                          "company",
                          "path",
                          "data/metrics.csv",
                          "expected_revision",
                          0,
                          "content",
                          "date,value\n2026-11-11,42\n"))
                  .body());
      @SuppressWarnings("unchecked")
      var csvId = ((Map<String, Object>) csvFile.get("file")).get("id").toString();
      recorder.canonicalId(csvId);
      recorder.record(
          fixture::send,
          "refusal-knowledge-append-by-id-bad-columns",
          "POST",
          "/v1/knowledge/" + csvId + ":append",
          ada.token(),
          Map.of("rows", List.of(List.of("2026-11-12", "99", "extra"))));
      assertEquals(
          200,
          fixture
              .send(
                  "PATCH",
                  "/v1/knowledge/" + csvId,
                  ada.token(),
                  Map.of("path", "data/metrics.md", "expected_revision", 1))
              .statusCode());
      recorder.record(
          fixture::send,
          "refusal-knowledge-append-rows-non-table",
          "POST",
          "/v1/knowledge/" + csvId + ":append",
          ada.token(),
          Map.of("rows", List.of(List.of("2026-11-12", "99"))));
    }
  }

  private static MessagingServerFixture startFullFixture(
      ManualClock clock, IntegrationSecrets secrets, AtomicBoolean failOAuthExchange)
      throws IOException {
    return ConnectorsApiAndOAuthTest.startConnectorFixture(
        clock,
        stores -> {
          var oauthApps = new OAuthAppStore(stores.db(), secrets, stores.clock());
          var connStore = new ConnectorStore(stores.db(), secrets, stores.clock());
          var oauthClient =
              new OAuthTokenClient(
                  (method, uri, headers, body) -> {
                    var url = uri.toString();
                    if (url.contains("userinfo")) {
                      return new OAuthTokenClient.HttpTransport.Response(
                          200, "{\"email\":\"ada@standardapplied.com\"}");
                    }
                    if (failOAuthExchange.get()) {
                      return new OAuthTokenClient.HttpTransport.Response(
                          400, "{\"error\":\"invalid_grant\"}");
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
                    if ("api.stripe.com".equals(host) || "api.pagerduty.com".equals(host)) {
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

  private static void pinOAuthStart(
      WireGoldensTest.Recorder recorder, String goldenName, Map<String, Object> body, String seq) {
    recorder.pinInGolden(
        goldenName, body.get("state").toString(), "oauth_state_0000000000000000000000" + seq);
    var authUrl = body.get("authorize_url").toString();
    var m = CODE_CHALLENGE.matcher(authUrl);
    if (m.find()) {
      recorder.pinInGolden(
          goldenName, m.group(1), "oauth_pkce_challenge_000000000000000000000" + seq);
    }
  }

  private static String createChannel(
      MessagingServerFixture fixture, String token, String clientId, String name) throws Exception {
    var resp =
        fixture.send("POST", "/v1/channels", token, Map.of("client_id", clientId, "name", name));
    assertEquals(201, resp.statusCode(), resp.body());
    return YamlUtil.parseMap(resp.body()).get("id").toString();
  }
}
