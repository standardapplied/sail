/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorHealthChecker;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.CustomMcpConnectorProvider;
import ai.singlr.sail.connector.HttpApiConnectorProvider;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.store.MessagingConflictException;
import java.io.IOException;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Verifies AN1 (user-facing agent/connector/template refusal vocabulary) and AN2 (optional
 * structured {@code field_errors[].remedy} omitted when absent) across Configure write surfaces.
 */
final class An1An2RefusalsAndRemediesApiTest {

  private static final Instant T0 = Instant.parse("2026-12-30T10:00:00.000Z");

  @TempDir Path tempDir;

  @Test
  void fieldErrorSerializesRemedyOnlyWhenNonBlankAndApiExceptionForwardsIt() {
    var plain = new FieldError("slug", "Bad slug.").toMap();
    assertFalse(plain.containsKey("remedy"));
    assertEquals(Map.of("field", "slug", "message", "Bad slug."), plain);

    var blank = FieldError.of("slug", "Bad slug.", "   ").toMap();
    assertFalse(blank.containsKey("remedy"));

    var withRemedy = FieldError.of("slug", "Taken.", "Try 'ops-2'.").toMap();
    assertEquals(
        Map.of("field", "slug", "message", "Taken.", "remedy", "Try 'ops-2'."), withRemedy);

    var direct =
        ApiException.field(
            ErrorCode.INVALID_REQUEST, "Taken.", "slug", "Taken.", "Try 'ops-2'.", null);
    assertEquals("Try 'ops-2'.", direct.error().fieldErrors().getFirst().remedy());

    var conflict =
        ApiException.conflict(new MessagingConflictException("slug", "Taken.", "Try 'ops-2'."));
    assertEquals(ErrorCode.CONFLICT.code(), conflict.code());
    assertEquals("Try 'ops-2'.", conflict.error().fieldErrors().getFirst().remedy());
  }

  @Test
  void agentAndTriggerRefusalsUseAgentWordingAndStructuredRemedies() throws Exception {
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(),
            new StreamHub(StreamHub.Limits.DEFAULT),
            new ManualClock(T0, Duration.ofMinutes(1)))) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var chId = createChannel(fixture, ada.token(), "ch-an1", "ops");

      var notFound = fixture.send("GET", "/v1/routines/does-not-exist", ada.token(), null);
      assertEquals(404, notFound.statusCode());
      assertNoRoutineWord(errorMessage(notFound));
      assertEquals("Agent not found.", errorMessage(notFound));

      var badSlug =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "Bad_Slug!",
                  "name", "Ops",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check."));
      assertEquals(422, badSlug.statusCode(), badSlug.body());
      assertFieldRemedy(badSlug, "slug", "lowercase");
      assertNoRoutineWord(errorMessage(badSlug));

      var badCron =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "bad-cron",
                  "name", "Ops",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "trigger_kind", "schedule",
                  "schedule_cron", "not-a-cron"));
      assertEquals(422, badCron.statusCode(), badCron.body());
      assertFieldRemedy(badCron, "schedule_cron", "5-field cron");

      var cronMismatch =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "mismatch-cron",
                  "name", "Ops",
                  "trigger_kind", "schedule",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "schedule_cron", "0 9 * * *",
                  "cron_expr", "0 10 * * *"));
      assertEquals(422, cronMismatch.statusCode(), cronMismatch.body());
      assertFieldRemedy(cronMismatch, "schedule_cron", "schedule_cron");

      var badZone =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "bad-zone",
                  "name", "Ops",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "timezone", "Mars/Olympus"));
      assertEquals(422, badZone.statusCode(), badZone.body());
      assertFieldRemedy(badZone, "timezone", "IANA");

      var badBudget =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "bad-budget",
                  "name", "Ops",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "daily_budget_cents", -10));
      assertEquals(422, badBudget.statusCode(), badBudget.body());
      assertFieldRemedy(badBudget, "daily_budget_cents", "0");

      var badEnum =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "bad-enum",
                  "name", "Ops",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "trigger_kind", "telepathy"));
      assertEquals(422, badEnum.statusCode(), badEnum.body());
      assertFieldRemedy(badEnum, "trigger_kind", "schedule");

      var badOwner =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "bad-owner",
                  "name", "Ops",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "owner_id", bob.id(),
                  "agent", "claude-code",
                  "prompt", "Check."));
      assertEquals(422, badOwner.statusCode(), badOwner.body());
      assertFieldRemedy(badOwner, "owner_id", "channel");
      assertNoRoutineWord(errorMessage(badOwner));

      var created =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "ops-triage",
                  "name", "Ops Triage",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "client_id", "ag-cid-1"));
      assertEquals(201, created.statusCode(), created.body());
      var agentId = YamlUtil.parseMap(created.body()).get("id").toString();

      var dupSlug =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "ops-triage",
                  "name", "Ops Triage 2",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check."));
      assertEquals(409, dupSlug.statusCode(), dupSlug.body());
      assertNoRoutineWord(errorMessage(dupSlug));
      assertFieldRemedy(dupSlug, "slug", "Try 'ops-triage-2'.");

      var dupClientId =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "ops-triage-other",
                  "name", "Ops Triage Other",
                  "trigger_kind", "manual",
                  "channel_id", chId,
                  "agent", "claude-code",
                  "prompt", "Check.",
                  "client_id", "ag-cid-1"));
      assertEquals(409, dupClientId.statusCode(), dupClientId.body());
      assertNoRoutineWord(errorMessage(dupClientId));
      assertFieldRemedy(dupClientId, "client_id", "client_id");

      var switchToWebhook =
          fixture.send(
              "PUT", "/v1/routines/" + agentId, ada.token(), Map.of("trigger_kind", "webhook"));
      assertEquals(422, switchToWebhook.statusCode());
      assertFieldRemedy(switchToWebhook, "trigger_kind", "webhook trigger");

      var badWebhookAuth =
          fixture.send("POST", "/v1/webhooks/routines/" + agentId, null, Map.of("event", "ping"));
      assertEquals(401, badWebhookAuth.statusCode(), badWebhookAuth.body());
      assertNoRoutineWord(errorMessage(badWebhookAuth));

      var badTriggerKind =
          fixture.send(
              "POST",
              "/v1/routines/" + agentId + "/triggers",
              ada.token(),
              Map.of("kind", "magic"));
      assertEquals(422, badTriggerKind.statusCode());
      assertFieldRemedy(badTriggerKind, "kind", "schedule");

      var badEventStage =
          fixture.send(
              "POST",
              "/v1/routines/" + agentId + "/triggers",
              ada.token(),
              Map.of(
                  "kind", "event",
                  "event_channel_id", chId,
                  "event_type", "thread.added",
                  "event_stage", "done"));
      assertEquals(422, badEventStage.statusCode(), badEventStage.body());
      assertFieldRemedy(badEventStage, "event_stage", "task.changed");

      var staleCas =
          fixture.send(
              "PUT",
              "/v1/routines/" + agentId,
              ada.token(),
              Map.of("name", "Stale", "expected_updated_at", "2020-01-01T00:00:00Z"));
      assertEquals(409, staleCas.statusCode(), staleCas.body());
      assertNoRoutineWord(errorMessage(staleCas));

      assertEquals(
          201,
          fixture
              .send(
                  "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());
      var notOwner = fixture.send("DELETE", "/v1/routines/" + agentId, bob.token(), null);
      assertEquals(403, notOwner.statusCode(), notOwner.body());
      assertEquals(
          "Only the agent owner or an admin may manage this agent.", errorMessage(notOwner));
    }
  }

  @Test
  void connectorSkillTemplateAndRunnerRefusalsUseRightVocabularyAndRemedies() throws Exception {
    var clock = new ManualClock(T0, Duration.ofMinutes(1));
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    try (var fixture = startConnectorFixture(clock, secrets)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      var badConnSlug =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "Bad_Connector!",
                  "name", "Stripe",
                  "provider", "http_api",
                  "config", Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials", Map.of("token", "sk_test")));
      assertEquals(422, badConnSlug.statusCode());
      assertFalse(errorMessage(badConnSlug).contains("Skill name"));
      assertTrue(errorMessage(badConnSlug).contains("Connector slug"));
      assertFieldRemedy(badConnSlug, "slug", "lowercase");

      var badProvider =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "bad-provider",
                  "name", "Bad",
                  "provider", "ftp_server"));
      assertEquals(422, badProvider.statusCode());
      assertFieldRemedy(badProvider, "provider", "http_api");

      var badHosts =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "bad-hosts",
                  "name", "Bad Hosts",
                  "provider", "http_api",
                  "config", Map.of("allowed_hosts", List.of("https://api.stripe.com")),
                  "credentials", Map.of("token", "sk_test")));
      assertEquals(422, badHosts.statusCode());
      assertFieldRemedy(badHosts, "config.allowed_hosts", "bare public hostnames");

      var badMcpUrl =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "bad-mcp",
                  "name", "Bad MCP",
                  "provider", "custom_mcp",
                  "config", Map.of("url", "http://mcp.linear.app/mcp"),
                  "credentials", Map.of("token", "tok")));
      assertEquals(422, badMcpUrl.statusCode());
      assertFieldRemedy(badMcpUrl, "config.url", "HTTPS");

      var badOAuthRedirect =
          fixture.send(
              "PUT",
              "/v1/connectors/oauth-apps/google_workspace",
              ada.token(),
              Map.of(
                  "client_id", "cid",
                  "client_secret", "csec",
                  "redirect_base_url", "http://insecure.example.com"));
      assertEquals(422, badOAuthRedirect.statusCode());
      assertFieldRemedy(badOAuthRedirect, "redirect_base_url", "https://");

      var okConn =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "stripe-main",
                  "name", "Stripe",
                  "provider", "http_api",
                  "config", Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials", Map.of("token", "sk_test")));
      assertEquals(201, okConn.statusCode(), okConn.body());
      var connId = YamlUtil.parseMap(okConn.body()).get("id").toString();

      var dupConn =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "stripe-main",
                  "name", "Stripe Dup",
                  "provider", "http_api",
                  "config", Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials", Map.of("token", "sk_test")));
      assertEquals(409, dupConn.statusCode());
      assertFieldRemedy(dupConn, "slug", "Try 'stripe-main-2'.");

      var badConnStatus =
          fixture.send("PUT", "/v1/connectors/" + connId, ada.token(), Map.of("status", "broken"));
      assertEquals(422, badConnStatus.statusCode());
      assertFieldRemedy(badConnStatus, "status", "connected");

      var badSkillSlug =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of("slug", "Bad_Skill", "name", "Bad", "content_md", "# Hi"));
      assertEquals(422, badSkillSlug.statusCode());
      assertFieldRemedy(badSkillSlug, "slug", "lowercase");

      var badTemplateSlug =
          fixture.send(
              "POST",
              "/v1/templates",
              ada.token(),
              Map.of("slug", "Bad_Template", "name", "Bad Template"));
      assertEquals(422, badTemplateSlug.statusCode());
      assertFalse(errorMessage(badTemplateSlug).toLowerCase().contains("project"));
      assertFieldRemedy(badTemplateSlug, "slug", "lowercase");

      var okTemplate =
          fixture.send(
              "POST", "/v1/templates", ada.token(), Map.of("slug", "web-app", "name", "Web App"));
      assertEquals(201, okTemplate.statusCode(), okTemplate.body());

      var memberDefaultTemplate =
          fixture.send("PUT", "/v1/templates/web-app", bob.token(), Map.of("is_default", true));
      assertEquals(403, memberDefaultTemplate.statusCode(), memberDefaultTemplate.body());
      assertFalse(errorMessage(memberDefaultTemplate).toLowerCase().contains("project"));

      var dupTemplate =
          fixture.send(
              "POST", "/v1/templates", ada.token(), Map.of("slug", "web-app", "name", "Web App 2"));
      assertEquals(409, dupTemplate.statusCode());
      assertFieldRemedy(dupTemplate, "slug", "Try 'web-app-2'.");

      var badRunnerKind =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "mac-1", "kind", "windows"));
      assertEquals(422, badRunnerKind.statusCode());
      assertFieldRemedy(badRunnerKind, "kind", "personal_mac");

      var badRunnerRange =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "mac-1", "kind", "personal_mac", "max_computers", 0));
      assertEquals(422, badRunnerRange.statusCode());
      assertFieldRemedy(badRunnerRange, "max_computers", "1 and 1024");

      var badRunnerType =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "mac-1", "kind", "personal_mac", "max_computers", "many"));
      assertEquals(422, badRunnerType.statusCode());
      assertFieldRemedy(badRunnerType, "max_computers", "whole number");
    }
  }

  private static void assertNoRoutineWord(String message) {
    assertNotNull(message);
    assertFalse(
        message.toLowerCase().contains("routine"),
        "User-facing refusal must never say 'routine': " + message);
  }

  @SuppressWarnings("unchecked")
  private static String errorMessage(HttpResponse<String> resp) {
    var body = YamlUtil.parseMap(resp.body());
    var error = (Map<String, Object>) body.get("error");
    return error.get("message").toString();
  }

  @SuppressWarnings("unchecked")
  private static void assertFieldRemedy(
      HttpResponse<String> resp, String field, String expectedFragment) {
    var body = YamlUtil.parseMap(resp.body());
    var error = (Map<String, Object>) body.get("error");
    var fieldErrors = (List<Map<String, Object>>) error.get("field_errors");
    assertNotNull(fieldErrors, resp.body());
    var match =
        fieldErrors.stream()
            .filter(fe -> field.equals(fe.get("field")))
            .findFirst()
            .orElseThrow(
                () -> new AssertionError("Missing field_error for " + field + ": " + resp.body()));
    var remedy = (String) match.get("remedy");
    assertNotNull(remedy, "Missing remedy for field " + field + ": " + resp.body());
    assertTrue(
        remedy.contains(expectedFragment),
        "Expected remedy for " + field + " to contain '" + expectedFragment + "', got: " + remedy);
  }

  private static String createChannel(
      MessagingServerFixture fixture, String token, String clientId, String name) throws Exception {
    var resp =
        fixture.send("POST", "/v1/channels", token, Map.of("client_id", clientId, "name", name));
    assertEquals(201, resp.statusCode(), resp.body());
    return YamlUtil.parseMap(resp.body()).get("id").toString();
  }

  private static MessagingServerFixture startConnectorFixture(
      ManualClock clock, IntegrationSecrets secrets) throws IOException {
    return ConnectorsApiAndOAuthTest.startConnectorFixture(
        clock,
        stores -> {
          var oauthApps = new OAuthAppStore(stores.db(), secrets, stores.clock());
          var connStore = new ConnectorStore(stores.db(), secrets, stores.clock());
          var oauthClient =
              new OAuthTokenClient(
                  (method, uri, headers, body) ->
                      new OAuthTokenClient.HttpTransport.Response(200, "{}"),
                  stores.clock());
          var ssrf =
              TransportValidator.strict(
                  host -> {
                    if ("api.stripe.com".equals(host) || "mcp.linear.app".equals(host)) {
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
                  new CustomMcpConnectorProvider(
                      (m, u, ip, h, b) ->
                          new HttpApiConnectorProvider.HttpExecutor.HttpResult(
                              200, Map.of(), new byte[0], false),
                      ssrf),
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
}
