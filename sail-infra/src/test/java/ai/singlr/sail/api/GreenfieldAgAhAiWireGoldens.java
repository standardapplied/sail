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
import ai.singlr.sail.connector.HttpApiConnectorProvider;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import java.io.IOException;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * Deterministic {@code wire-next/} goldens for AG1–AG13 (Connectors & Compute), AH1–AH6 (Skills),
 * and AI1–AI11 (Agents / Routines) requested in {@code sail-plan/BACKEND-GAPS.md}.
 */
final class GreenfieldAgAhAiWireGoldens {

  private static final Instant START = Instant.parse("2026-11-12T10:00:00.000Z");
  private static final Pattern CODE_CHALLENGE = Pattern.compile("code_challenge=([^&]+)");

  private GreenfieldAgAhAiWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaId, String bobId)
      throws Exception {
    recordConnectorsAndCompute(dir, recorder, adaId, bobId);
    recordSkills(recorder, adaId, bobId);
    recordRoutines(recorder, adaId, bobId);
  }

  private static void recordConnectorsAndCompute(
      Path dir, WireGoldensTest.Recorder recorder, String adaId, String bobId) throws Exception {
    Files.createDirectories(dir);
    var clock = new ManualClock(START, Duration.ofHours(1));
    var secrets = IntegrationSecrets.at(dir.resolve("secrets.key"));
    try (var fixture = startConnectorFixture(clock, secrets)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaId, "ada", "Ada Lovelace", "admin");
      fixture.addPinnedPerson(bobId, "bob", "Bob", "member");
      var channelId = createChannel(fixture, ada.token(), "ch-ag", "ops");

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/google_workspace",
                  ada.token(),
                  Map.of(
                      "client_id", "google-client-id.apps.googleusercontent.com",
                      "client_secret", "gsec_ag_secret",
                      "redirect_base_url", "https://sail.example.com"))
              .statusCode());

      recorder.record(
          fixture::send,
          "connector-oauth-app-microsoft-tenant",
          "PUT",
          "/v1/connectors/oauth-apps/microsoft_365",
          ada.token(),
          Map.of(
              "client_id", "ms-client-id",
              "client_secret", "ms-secret",
              "tenant_id", "contoso.onmicrosoft.com",
              "redirect_base_url", "https://sail.example.com"));

      recorder.record(
          fixture::send,
          "connector-oauth-app-secret-cleared",
          "PUT",
          "/v1/connectors/oauth-apps/microsoft_365",
          ada.token(),
          Map.of(
              "client_id", "ms-client-id",
              "clear_client_secret", true,
              "tenant_id", "contoso.onmicrosoft.com",
              "redirect_base_url", "https://sail.example.com"));

      var chStart =
          recorder.record(
              fixture::send,
              "connector-channel-oauth-start-native",
              "POST",
              "/v1/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider", "google_workspace",
                  "scope", "channel",
                  "channel_id", channelId,
                  "slug", "ops-google",
                  "name", "Ops Google Workspace",
                  "native_callback", true));
      pinOAuthStart(recorder, "connector-channel-oauth-start-native", chStart, "41");

      var companyStartResp =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider", "google_workspace",
                  "slug", "company-google",
                  "name", "Company Google Workspace",
                  "native_callback", true));
      assertEquals(200, companyStartResp.statusCode(), companyStartResp.body());
      var companyState = YamlUtil.parseMap(companyStartResp.body()).get("state").toString();
      var companyCompleteResp =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:complete",
              ada.token(),
              Map.of("state", companyState, "code", "auth-code-company"));
      assertEquals(200, companyCompleteResp.statusCode(), companyCompleteResp.body());
      var googleId = YamlUtil.parseMap(companyCompleteResp.body()).get("id").toString();

      recorder.record(
          fixture::send,
          "connector-oauth-policies-updated",
          "PUT",
          "/v1/connectors/" + googleId,
          ada.token(),
          Map.of(
              "tool_policies",
              Map.of("gmail.read", "auto", "gmail.send", "deny", "drive.search", "auto")));

      recorder.record(
          fixture::send, "connector-get", "GET", "/v1/connectors/" + googleId, ada.token(), null);

      var staleUpdatedAt = START.minusSeconds(60).toString();
      recorder.record(
          fixture::send,
          "refusal-connector-conflict",
          "PUT",
          "/v1/connectors/" + googleId,
          ada.token(),
          Map.of("name", "Stale Name", "expected_updated_at", staleUpdatedAt));

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/" + googleId,
                  ada.token(),
                  Map.of("status", "needs_reauth"))
              .statusCode());
      recorder.record(
          fixture::send,
          "connector-needs-reauth",
          "GET",
          "/v1/connectors/" + googleId,
          ada.token(),
          null);

      var stripeResp =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "stripe-api",
                  "name", "Stripe API",
                  "provider", "http_api",
                  "config", Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials", Map.of("token", "sk_test_ag")));
      assertEquals(201, stripeResp.statusCode(), stripeResp.body());

      recorder.record(
          fixture::send,
          "refusal-connector-slug-taken",
          "POST",
          "/v1/connectors",
          ada.token(),
          Map.of(
              "slug", "stripe-api",
              "name", "Duplicate Stripe",
              "provider", "http_api",
              "config", Map.of("allowed_hosts", List.of("api.stripe.com")),
              "credentials", Map.of("token", "sk_test_ag")));

      recorder.record(
          fixture::send,
          "refusal-connector-bad-hosts",
          "POST",
          "/v1/connectors",
          ada.token(),
          Map.of(
              "slug", "stripe-bad-hosts",
              "name", "Stripe Bad Hosts",
              "provider", "http_api",
              "config", Map.of("allowed_hosts", List.of("https://api.stripe.com")),
              "credentials", Map.of("token", "sk_test_ag")));

      recorder.record(
          fixture::send,
          "refusal-runner-bad-max-computers",
          "POST",
          "/v1/runners/enroll",
          ada.token(),
          Map.of("name", "mac-studio", "kind", "personal_mac", "max_computers", 0));

      recorder.record(
          fixture::send,
          "plugins-catalog-installed",
          "GET",
          "/v1/plugins/catalog",
          ada.token(),
          null);

      var mcpCreateResp =
          fixture.send(
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug", "linear-mcp",
                  "name", "Linear MCP",
                  "provider", "custom_mcp",
                  "config", Map.of("url", "https://mcp.linear.app/mcp"),
                  "credentials", Map.of("token", "lin_api_test")));
      assertEquals(201, mcpCreateResp.statusCode(), mcpCreateResp.body());
      var mcpId = YamlUtil.parseMap(mcpCreateResp.body()).get("id").toString();

      recorder.record(
          fixture::send,
          "connector-mcp-tested-ok",
          "POST",
          "/v1/connectors/" + mcpId + ":test",
          ada.token(),
          Map.of());

      var meStartResp =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider", "google_workspace",
                  "slug", "my-google",
                  "name", "My Google",
                  "native_callback", true));
      assertEquals(200, meStartResp.statusCode(), meStartResp.body());
      var meState = YamlUtil.parseMap(meStartResp.body()).get("state").toString();

      var meComplete =
          recorder.record(
              fixture::send,
              "me-connector-oauth-complete",
              "POST",
              "/v1/me/connectors/oauth:complete",
              ada.token(),
              Map.of("state", meState, "code", "auth-code-personal"));
      recorder.pinInGolden(
          "me-connector-oauth-complete", meState, "oauth_state_000000000000000000000042");
      var meId = meComplete.get("id").toString();

      recorder.record(
          fixture::send, "me-connector-get", "GET", "/v1/me/connectors/" + meId, ada.token(), null);

      var meReauthStart =
          recorder.record(
              fixture::send,
              "me-connector-oauth-reauth-start-native",
              "POST",
              "/v1/me/connectors/oauth:start",
              ada.token(),
              Map.of(
                  "provider", "google_workspace", "connector_id", meId, "native_callback", true));
      pinOAuthStart(recorder, "me-connector-oauth-reauth-start-native", meReauthStart, "43");
    }
  }

  private static MessagingServerFixture startClocked() throws IOException {
    return MessagingServerFixture.start(
        new RateLimitGate(),
        new StreamHub(StreamHub.Limits.DEFAULT),
        new ManualClock(START, Duration.ofHours(1)));
  }

  private static void recordSkills(WireGoldensTest.Recorder recorder, String adaId, String bobId)
      throws Exception {
    try (var fixture = startClocked()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaId, "ada", "Ada Lovelace", "admin");
      fixture.addPinnedPerson(bobId, "bob", "Bob", "member");
      var channelId = createChannel(fixture, ada.token(), "ch-ah", "ops");

      var created =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of(
                  "slug", "deploy-checks",
                  "name", "Deploy Checks",
                  "description", "Pre-deploy verification checklist",
                  "content_md", "# Deploy Checks\n\nVerify green CI.",
                  "auto_attach", false));
      assertEquals(201, created.statusCode(), created.body());
      var skillId = YamlUtil.parseMap(created.body()).get("id").toString();

      assertEquals(
          200,
          fixture
              .send("PUT", "/v1/channels/" + channelId + "/skills/deploy-checks", ada.token(), null)
              .statusCode());

      recorder.record(
          fixture::send,
          "channel-skill-attached-existing",
          "PUT",
          "/v1/channels/" + channelId + "/skills/deploy-checks",
          ada.token(),
          null);

      recorder.record(
          fixture::send, "skill-get", "GET", "/v1/skills/" + skillId, ada.token(), null);

      recorder.record(
          fixture::send,
          "skill-channels",
          "GET",
          "/v1/skills/" + skillId + "/channels",
          ada.token(),
          null);

      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/skills/" + skillId,
                  ada.token(),
                  Map.of("content_md", "# Deploy Checks v2\n\nVerify green CI and smoke tests."))
              .statusCode());

      recorder.record(
          fixture::send,
          "refusal-skill-conflict",
          "PUT",
          "/v1/skills/" + skillId,
          ada.token(),
          Map.of("description", "Stale edit", "expected_version", 1));
    }
  }

  private static void recordRoutines(WireGoldensTest.Recorder recorder, String adaId, String bobId)
      throws Exception {
    try (var fixture = startClocked()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaId, "ada", "Ada Lovelace", "admin");
      fixture.addPinnedPerson(bobId, "bob", "Bob", "member");
      var channelId = createChannel(fixture, ada.token(), "ch-ai", "ops");

      var createBody =
          Map.<String, Object>of(
              "slug", "daily-triage",
              "name", "Daily Triage",
              "description", "Reviews incoming tickets.",
              "trigger_kind", "manual",
              "channel_id", channelId,
              "agent", "claude-code",
              "prompt", "Summarize open items.",
              "client_id", "routine-client-01");
      var firstCreate = fixture.send("POST", "/v1/routines", ada.token(), createBody);
      assertEquals(201, firstCreate.statusCode(), firstCreate.body());
      var routineId = YamlUtil.parseMap(firstCreate.body()).get("id").toString();

      recorder.record(
          fixture::send, "routine-created-replay", "POST", "/v1/routines", ada.token(), createBody);

      recorder.record(
          fixture::send,
          "routine-get-by-slug",
          "GET",
          "/v1/routines/daily-triage",
          ada.token(),
          null);

      var staleAt = START.minusSeconds(60).toString();
      recorder.record(
          fixture::send,
          "refusal-routine-conflict",
          "PUT",
          "/v1/routines/" + routineId,
          ada.token(),
          Map.of("name", "Stale Rename", "expected_updated_at", staleAt));

      var triggerBody =
          Map.<String, Object>of(
              "kind", "webhook",
              "enabled", true,
              "client_id", "trigger-client-01");
      var firstTrigger =
          fixture.send("POST", "/v1/routines/" + routineId + "/triggers", ada.token(), triggerBody);
      assertEquals(201, firstTrigger.statusCode(), firstTrigger.body());

      recorder.record(
          fixture::send,
          "routine-trigger-created-replay",
          "POST",
          "/v1/routines/" + routineId + "/triggers",
          ada.token(),
          triggerBody);
    }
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
                    if ("api.stripe.com".equals(host) || "mcp.linear.app".equals(host)) {
                      return new InetAddress[] {
                        InetAddress.getByAddress(new byte[] {93, (byte) 184, (byte) 216, 34})
                      };
                    }
                    throw new UnknownHostException(host);
                  });
          HttpApiConnectorProvider.HttpExecutor mcpExecutor =
              (method, uri, resolvedIp, headers, body) -> {
                var bodyStr = body == null ? "" : body;
                if (bodyStr.contains("\"initialize\"")) {
                  return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
                      200,
                      Map.of("mcp-session-id", "sess-ag-1"),
                      "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2025-03-26\"}}"
                          .getBytes(StandardCharsets.UTF_8),
                      false);
                }
                return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
                    200,
                    Map.of(),
                    ("{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{\"tools\":["
                            + "{\"name\":\"list_issues\",\"description\":\"Search issues in Linear\","
                            + "\"annotations\":{\"readOnlyHint\":true},"
                            + "\"inputSchema\":{\"type\":\"object\",\"properties\":{"
                            + "\"query\":{\"type\":\"string\",\"description\":\"Search text\"}}}},"
                            + "{\"name\":\"create_issue\",\"description\":\"Create a Linear issue\","
                            + "\"annotations\":{\"readOnlyHint\":false},"
                            + "\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}"
                            + "]}}")
                        .getBytes(StandardCharsets.UTF_8),
                    false);
              };
          var healthChecker =
              new ConnectorHealthChecker(
                  connStore,
                  oauthApps,
                  oauthClient,
                  new CustomMcpConnectorProvider(mcpExecutor, ssrf),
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
