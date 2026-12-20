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
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.net.URLEncoder;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Function;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end HTTP integration tests for org/channel/personal connectors, box OAuth app config,
 * CSRF-hardened OAuth 2.0 PKCE start, browser callback, native callback completion, RBAC isolation,
 * and strict-CSP callback HTML.
 */
class ConnectorsApiAndOAuthTest {

  @TempDir Path tempDir;

  static MessagingServerFixture startConnectorFixture(
      InstantSource clock,
      Function<MessagingRouter.Stores, SailApiServer.Connectors> connectorsFactory)
      throws IOException {
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
    var auto =
        SailApiServer.Automation.open(stores).withConnectors(connectorsFactory.apply(stores));
    var messaging =
        SailApiServer.Messaging.of(
            stores, MessagingRouter.Turns.none(stores), Environments.withoutEngine(stores), auto);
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
    return MessagingServerFixture.wrap(db, stores, server);
  }

  @Test
  void orgChannelAndPersonalConnectorsEnforceRbacAndNeverLeakSecrets() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-01T10:00:00Z"), Duration.ofMinutes(1));
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    try (var fixture =
        startConnectorFixture(
            clock,
            stores ->
                new SailApiServer.Connectors(
                        new OAuthAppStore(stores.db(), secrets, stores.clock()),
                        new ConnectorStore(stores.db(), secrets, stores.clock()),
                        new OAuthTokenClient(stores.clock()),
                        new PendingOAuthStore(stores.clock()),
                        null)
                    .withDefaultOrigin("https://sail.example.com"))) {
      var admin = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      var financeId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "c-fin", "name", "finance"))
                      .body())
              .get("id")
              .toString();
      var engId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "c-eng", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/channels/" + engId + "/members", admin.token(), Map.of("id", bob.id()));

      // Member cannot create org/channel connectors.
      assertEquals(
          403,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  bob.token(),
                  Map.of(
                      "slug",
                      "stripe",
                      "name",
                      "Stripe",
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.stripe.com")),
                      "credentials",
                      Map.of("token", "sk_test_denied")))
              .statusCode());

      // Admin creates a company http_api connector and two channel http_api connectors.
      var companySecret = "sk_live_company_secret_11111";
      var createCompany =
          fixture.send(
              "POST",
              "/v1/connectors",
              admin.token(),
              Map.of(
                  "slug",
                  "stripe",
                  "name",
                  "Company Stripe",
                  "provider",
                  "http_api",
                  "config",
                  Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials",
                  Map.of("token", companySecret),
                  "tool_policies",
                  Map.of("request:write", "ask_inbox")));
      assertEquals(201, createCompany.statusCode());
      assertFalse(createCompany.body().contains(companySecret));
      var companyId = YamlUtil.parseMap(createCompany.body()).get("id").toString();

      // Duplicate slug in same scope returns 409 Conflict.
      assertEquals(
          409,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of(
                      "slug",
                      "stripe",
                      "name",
                      "Duplicate Stripe",
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.stripe.com")),
                      "credentials",
                      Map.of("token", "sk_dup_123456")))
              .statusCode());

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of(
                      "slug",
                      "finance-stripe",
                      "name",
                      "Finance Stripe",
                      "scope",
                      "channel",
                      "channel_id",
                      financeId,
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.stripe.com")),
                      "credentials",
                      Map.of("token", "sk_live_finance_secret_22222")))
              .statusCode());

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of(
                      "slug",
                      "linear",
                      "name",
                      "Eng Linear",
                      "scope",
                      "channel",
                      "channel_id",
                      engId,
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.linear.app")),
                      "credentials",
                      Map.of("token", "lin_secret_33333")))
              .statusCode());

      // Bob creates a personal connector under /v1/me/connectors.
      var bobSecret = "ghp_bob_personal_secret_44444";
      var createBob =
          fixture.send(
              "POST",
              "/v1/me/connectors",
              bob.token(),
              Map.of(
                  "slug",
                  "github",
                  "name",
                  "Bob GitHub",
                  "provider",
                  "http_api",
                  "config",
                  Map.of("allowed_hosts", List.of("api.github.com")),
                  "credentials",
                  Map.of("token", bobSecret)));
      assertEquals(201, createBob.statusCode());
      assertFalse(createBob.body().contains(bobSecret));
      var bobConnId = YamlUtil.parseMap(createBob.body()).get("id").toString();

      // /v1/me/preferences still routes to ApiRouter.
      assertEquals(200, fixture.send("GET", "/v1/me/preferences", bob.token(), null).statusCode());

      // Bob sees company + eng (joined) on GET /v1/connectors, NOT finance, NOT personal.
      var bobOrgRes = fixture.send("GET", "/v1/connectors", bob.token(), null);
      assertEquals(200, bobOrgRes.statusCode());
      assertTrue(bobOrgRes.body().contains("Company Stripe"));
      assertTrue(bobOrgRes.body().contains("Eng Linear"));
      assertFalse(bobOrgRes.body().contains("Finance Stripe"));
      assertFalse(bobOrgRes.body().contains("Bob GitHub"));

      // Channel endpoint enforces membership.
      assertEquals(
          200,
          fixture
              .send("GET", "/v1/channels/" + engId + "/connectors", bob.token(), null)
              .statusCode());
      assertEquals(
          404,
          fixture
              .send("GET", "/v1/channels/" + financeId + "/connectors", bob.token(), null)
              .statusCode());
      assertEquals(
          405,
          fixture
              .send("DELETE", "/v1/channels/" + financeId + "/connectors", admin.token(), null)
              .statusCode());
      assertEquals(
          404,
          fixture
              .send("GET", "/v1/channels/" + financeId + "/unknown", admin.token(), null)
              .statusCode());

      // Even admin CANNOT see, update, or delete Bob's personal connector!
      var adminMeRes = fixture.send("GET", "/v1/me/connectors", admin.token(), null);
      assertEquals(200, adminMeRes.statusCode());
      assertFalse(adminMeRes.body().contains("Bob GitHub"));
      assertEquals(
          404,
          fixture
              .send("PUT", "/v1/connectors/" + bobConnId, admin.token(), Map.of("name", "Steal"))
              .statusCode());
      assertEquals(
          404,
          fixture
              .send("PUT", "/v1/me/connectors/" + bobConnId, admin.token(), Map.of("name", "Steal"))
              .statusCode());
      assertEquals(
          404,
          fixture.send("DELETE", "/v1/connectors/" + bobConnId, admin.token(), null).statusCode());

      // Explicit null tool_policies is rejected (must pass {} to clear).
      var nullPolicies = new LinkedHashMap<String, Object>();
      nullPolicies.put("tool_policies", null);
      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/me/connectors/" + bobConnId, bob.token(), nullPolicies)
              .statusCode());

      // Bob updates and deletes his own personal connector cleanly.
      var bobUpdated =
          fixture.send(
              "PUT",
              "/v1/me/connectors/" + bobConnId,
              bob.token(),
              Map.of(
                  "name",
                  "Bob GitHub Updated",
                  "status",
                  "disabled",
                  "tool_policies",
                  Map.of("default", "ask_inbox")));
      assertEquals(200, bobUpdated.statusCode());
      assertTrue(bobUpdated.body().contains("Bob GitHub Updated"));
      assertEquals(
          204,
          fixture.send("DELETE", "/v1/me/connectors/" + bobConnId, bob.token(), null).statusCode());

      // Admin updates and deletes company connector.
      var companyUpdated =
          fixture.send(
              "PUT",
              "/v1/connectors/" + companyId,
              admin.token(),
              Map.of(
                  "name",
                  "Company Stripe v2",
                  "config",
                  Map.of("allowed_hosts", List.of("api.stripe.com")),
                  "credentials",
                  Map.of("token", "sk_live_rotated_99999")));
      assertEquals(200, companyUpdated.statusCode());
      assertFalse(companyUpdated.body().contains("sk_live_rotated_99999"));
      assertEquals(
          204,
          fixture.send("DELETE", "/v1/connectors/" + companyId, admin.token(), null).statusCode());

      // Validation & routing error branches.
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of("slug", "g", "name", "G", "provider", "google_workspace"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of(
                      "slug",
                      "x",
                      "name",
                      "X",
                      "scope",
                      "person",
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.stripe.com")),
                      "credentials",
                      Map.of("token", "secret123")))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of(
                      "slug",
                      "x",
                      "name",
                      "X",
                      "scope",
                      "company",
                      "channel_id",
                      engId,
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.stripe.com")),
                      "credentials",
                      Map.of("token", "secret123")))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of("slug", "x", "name", "X", "scope", 123, "provider", "http_api"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  admin.token(),
                  Map.of("slug", "x", "name", "X", "scope", "invalid", "provider", "http_api"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors",
                  bob.token(),
                  Map.of("slug", "x", "name", "X", "provider", "http_api", "config", "not-a-map"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors",
                  bob.token(),
                  Map.of(
                      "slug", "x", "name", "X", "provider", "http_api", "credentials", "not-a-map"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors",
                  bob.token(),
                  Map.of(
                      "slug",
                      "x",
                      "name",
                      "X",
                      "provider",
                      "http_api",
                      "credentials",
                      Map.of("token", 123)))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors",
                  bob.token(),
                  Map.of(
                      "slug",
                      "x",
                      "name",
                      "X",
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.github.com"))))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/me/connectors/id", bob.token(), Map.of("status", "bogus"))
              .statusCode());
      assertEquals(
          405, fixture.send("PATCH", "/v1/connectors", admin.token(), Map.of()).statusCode());
      assertEquals(
          404, fixture.send("GET", "/v1/connectors/a/b/c", admin.token(), null).statusCode());
      assertEquals(
          405,
          fixture
              .send("POST", "/v1/channels/" + engId + "/connectors", bob.token(), Map.of())
              .statusCode());
    }
  }

  @Test
  void oauthPkceBrowserCsrfNativeCompletionInitiatorReverifyAndRevoke() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-01T10:00:00Z"), Duration.ofHours(1));
    var secrets = IntegrationSecrets.at(tempDir.resolve("oauth-secrets.key"));
    var exchangeFails = new AtomicBoolean(false);
    var revokeLatch = new CountDownLatch(1);
    var lastEmail = new AtomicReference<>("bob@example.com");

    OAuthTokenClient.HttpTransport transport =
        (method, uri, headers, body) -> {
          if (uri.toString().contains("/revoke")) {
            revokeLatch.countDown();
            return new OAuthTokenClient.HttpTransport.Response(200, "");
          }
          if (uri.toString().contains("/token")) {
            if (exchangeFails.get()) {
              return new OAuthTokenClient.HttpTransport.Response(
                  500, "{\"error\":\"server_error\"}");
            }
            return new OAuthTokenClient.HttpTransport.Response(
                200,
                """
                {"access_token":"ya29.access-secret-123","refresh_token":"1//refresh-secret-456","expires_in":3600}""");
          }
          if (uri.toString().contains("/userinfo")) {
            var email = lastEmail.get();
            return new OAuthTokenClient.HttpTransport.Response(
                200, email == null ? "{}" : "{\"email\":\"" + email + "\"}");
          }
          return new OAuthTokenClient.HttpTransport.Response(200, "{\"mail\":\"ms@example.com\"}");
        };

    var pendingStore = new PendingOAuthStore(clock, 2, 2);
    try (var fixture =
        startConnectorFixture(
            clock,
            stores ->
                new SailApiServer.Connectors(
                    new OAuthAppStore(stores.db(), secrets, stores.clock()),
                    new ConnectorStore(stores.db(), secrets, stores.clock()),
                    new OAuthTokenClient(transport, stores.clock()),
                    pendingStore,
                    null))) {
      var admin = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      // Non-admin cannot manage OAuth apps.
      assertEquals(
          403, fixture.send("GET", "/v1/connectors/oauth-apps", bob.token(), null).statusCode());

      // Configure Google OAuth app without redirect_base_url first -> start fails cleanly.
      var putNoOrigin =
          fixture.send(
              "PUT",
              "/v1/connectors/oauth-apps/google_workspace",
              admin.token(),
              Map.of("client_id", "google-client-id", "client_secret", "google-client-secret"));
      assertEquals(200, putNoOrigin.statusCode());
      assertFalse(putNoOrigin.body().contains("google-client-secret"));
      assertEquals(Boolean.TRUE, YamlUtil.parseMap(putNoOrigin.body()).get("has_client_secret"));
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:start",
                  bob.token(),
                  Map.of("provider", "google_workspace"))
              .statusCode());

      // Configure Google + Microsoft 365 OAuth apps with redirect_base_url.
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/google_workspace",
                  admin.token(),
                  Map.of(
                      "client_id",
                      "google-client-id",
                      "redirect_base_url",
                      "https://sail.example.com",
                      "clear_client_secret",
                      false))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/microsoft_365",
                  admin.token(),
                  Map.of(
                      "client_id",
                      "ms-client-id",
                      "tenant_id",
                      "contoso.onmicrosoft.com",
                      "redirect_base_url",
                      "https://sail.example.com"))
              .statusCode());
      var appsList = fixture.send("GET", "/v1/connectors/oauth-apps", admin.token(), null);
      assertEquals(200, appsList.statusCode());
      assertTrue(appsList.body().contains("google_workspace"));
      assertTrue(appsList.body().contains("microsoft_365"));

      // Validation errors on oauth-app and oauth:start.
      assertEquals(
          422,
          fixture
              .send("DELETE", "/v1/connectors/oauth-apps/bogus_provider", admin.token(), null)
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/google_workspace",
                  admin.token(),
                  Map.of("client_id", "x", "clear_client_secret", "yes"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:start",
                  bob.token(),
                  Map.of("provider", "http_api"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/connectors/oauth:start",
                  admin.token(),
                  Map.of(
                      "provider", "google_workspace", "scope", "company", "channel_id", "ch-bad"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:start",
                  bob.token(),
                  Map.of("provider", "google_workspace", "scopes", "not-a-list"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:start",
                  bob.token(),
                  Map.of("provider", "google_workspace", "scopes", List.of(123)))
              .statusCode());

      // CSRF protection: browser callback WITHOUT cookie or with WRONG cookie returns 403 and
      // does NOT burn the initiator's pending state, so Bob's legitimate callback still succeeds!
      var startRes =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:start",
              bob.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "slug",
                  "bob-gmail",
                  "name",
                  "Bob Google",
                  "scopes",
                  List.of("openid", "email")));
      assertEquals(200, startRes.statusCode());
      var nonceCookie = extractNonceCookie(startRes);
      assertNotNull(nonceCookie);
      var startMap = YamlUtil.parseMap(startRes.body());
      var state = startMap.get("state").toString();
      var authUrl = startMap.get("authorize_url").toString();
      assertTrue(authUrl.contains("code_challenge_method=S256"));
      assertTrue(authUrl.contains("state=" + URLEncoder.encode(state, StandardCharsets.UTF_8)));

      var csrfBlocked =
          fixture.send(
              "GET",
              "/v1/connectors/oauth/callback?state=" + state + "&code=stolen-victim-code",
              null,
              null);
      assertEquals(403, csrfBlocked.statusCode());
      assertTrue(csrfBlocked.body().contains("Could Not Be Verified"));

      var wrongCookieBlocked =
          fixture.sendRaw(
              "GET",
              "/v1/connectors/oauth/callback?state=" + state + "&code=abc",
              null,
              null,
              null,
              Map.of("Cookie", "other=1; sail_oauth_nonce=wrong-nonce"));
      assertEquals(403, wrongCookieBlocked.statusCode());

      // Bob's legitimate callback with matching HttpOnly nonce cookie still succeeds!

      var cbRes =
          fixture.sendRaw(
              "GET",
              "/v1/connectors/oauth/callback?state=" + state + "&code=auth-code-xyz",
              null,
              null,
              null,
              Map.of("Cookie", nonceCookie));
      assertEquals(200, cbRes.statusCode());
      assertTrue(cbRes.headers().firstValue("Content-Type").orElse("").contains("text/html"));
      assertTrue(
          cbRes
              .headers()
              .firstValue("Content-Security-Policy")
              .orElse("")
              .contains("default-src 'none'"));
      assertTrue(cbRes.body().contains("Bob Google (bob@example.com)"));

      // Replay of same state is rejected (single-use!).
      var replayRes =
          fixture.sendRaw(
              "GET",
              "/v1/connectors/oauth/callback?state=" + state + "&code=auth-code-xyz",
              null,
              null,
              null,
              Map.of("Cookie", nonceCookie));
      assertEquals(400, replayRes.statusCode());
      assertTrue(replayRes.body().contains("Authorization Expired"));

      // Missing state returns 400 HTML.
      assertEquals(
          400, fixture.send("GET", "/v1/connectors/oauth/callback", null, null).statusCode());

      // Verify Bob's personal Google connector is saved and zero tokens leak.
      var bobList = fixture.send("GET", "/v1/me/connectors", bob.token(), null);
      assertEquals(200, bobList.statusCode());
      assertTrue(bobList.body().contains("bob@example.com"));
      assertFalse(bobList.body().contains("ya29.access-secret-123"));
      assertFalse(bobList.body().contains("1//refresh-secret-456"));
      @SuppressWarnings("unchecked")
      var bobConnId =
          ((Map<String, Object>)
                  ((List<?>) YamlUtil.parseMap(bobList.body()).get("connectors")).getFirst())
              .get("id")
              .toString();

      // Native-app OAuth flow: callback redirects 302 to sail://oauth/callback; cross-user
      // completion refused; authenticated initiator completion returns 200 ConnectorSummary JSON!
      var nativeStart =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:start",
              bob.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "slug",
                  "bob-native",
                  "name",
                  "Bob Native",
                  "native_callback",
                  true));
      assertEquals(200, nativeStart.statusCode());
      assertTrue(nativeStart.headers().firstValue("Set-Cookie").isEmpty());
      var nativeState = YamlUtil.parseMap(nativeStart.body()).get("state").toString();

      // Native error redirect and missing-code check.
      var nativeErrRedirect =
          fixture.send(
              "GET",
              "/v1/connectors/oauth/callback?state=" + nativeState + "&error=access_denied",
              null,
              null);
      assertEquals(302, nativeErrRedirect.statusCode());
      assertTrue(
          nativeErrRedirect
              .headers()
              .firstValue("Location")
              .orElse("")
              .startsWith("sail://oauth/callback?state=" + nativeState + "&error=access_denied"));
      assertEquals(
          400,
          fixture
              .send("GET", "/v1/connectors/oauth/callback?state=" + nativeState, null, null)
              .statusCode());

      var nativeRedirect =
          fixture.send(
              "GET",
              "/v1/connectors/oauth/callback?state=" + nativeState + "&code=native-code-1",
              null,
              null);
      assertEquals(302, nativeRedirect.statusCode());
      assertEquals(
          "sail://oauth/callback?state=" + nativeState + "&code=native-code-1",
          nativeRedirect.headers().firstValue("Location").orElse(""));

      // Cross-user CSRF attempt on native complete: Ada tries to complete Bob's state -> 404!
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:complete",
                  admin.token(),
                  Map.of("state", nativeState, "code", "native-code-1"))
              .statusCode());
      // Org endpoint cannot complete personal native state -> 404!
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/connectors/oauth:complete",
                  admin.token(),
                  Map.of("state", nativeState, "code", "native-code-1"))
              .statusCode());
      // Bob completes his own native flow -> 200 ConnectorSummary!
      var nativeCompleted =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:complete",
              bob.token(),
              Map.of("state", nativeState, "code", "native-code-1"));
      assertEquals(200, nativeCompleted.statusCode());
      assertTrue(nativeCompleted.body().contains("Bob Native"));

      // Blank state rejected directly; admin's own personal native state cannot complete via org
      // endpoint (scope isolation), only via /v1/me/connectors/oauth:complete.
      assertTrue(pendingStore.consumeForActor(" ", admin.handle(), true, admin.id()).isEmpty());
      var adminPersonalNative =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:start",
              admin.token(),
              Map.of(
                  "provider",
                  "google_workspace",
                  "slug",
                  "ada-native",
                  "name",
                  "Ada Native",
                  "native_callback",
                  true));
      assertEquals(200, adminPersonalNative.statusCode());
      var adminPersonalState =
          YamlUtil.parseMap(adminPersonalNative.body()).get("state").toString();
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/connectors/oauth:complete",
                  admin.token(),
                  Map.of("state", adminPersonalState, "code", "ada-code-1"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:complete",
                  admin.token(),
                  Map.of("state", adminPersonalState, "code", "ada-code-1"))
              .statusCode());

      // Org native completion succeeds for admin and fails for personal endpoint.
      var orgNativeStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of(
                  "provider", "google_workspace", "slug", "org-native", "native_callback", true));
      var orgNativeState = YamlUtil.parseMap(orgNativeStart.body()).get("state").toString();
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors/oauth:complete",
                  admin.token(),
                  Map.of("state", orgNativeState, "code", "org-code-1"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "POST",
                  "/v1/connectors/oauth:complete",
                  admin.token(),
                  Map.of("state", orgNativeState, "code", "org-code-1"))
              .statusCode());

      // Provider error callback sanitizes arbitrary spoofed text and returns 400.
      var errStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "google_workspace"));
      var errCb =
          fixture.sendRaw(
              "GET",
              "/v1/connectors/oauth/callback?state="
                  + YamlUtil.parseMap(errStart.body()).get("state")
                  + "&error=%3Cscript%3E",
              null,
              null,
              null,
              Map.of("Cookie", extractNonceCookie(errStart)));
      assertEquals(400, errCb.statusCode());
      assertFalse(errCb.body().contains("<script>"));
      assertTrue(errCb.body().contains("access_denied"));

      // Missing code returns 400.
      var noCodeStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "microsoft_365"));
      assertEquals(
          400,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(noCodeStart.body()).get("state"),
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(noCodeStart)))
              .statusCode());

      // Exchange failure returns 502 HTML.
      exchangeFails.set(true);
      var failStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "google_workspace"));
      assertEquals(
          502,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(failStart.body()).get("state")
                      + "&code=abc",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(failStart)))
              .statusCode());
      exchangeFails.set(false);

      // New org OAuth connection without email in userinfo still succeeds cleanly.
      lastEmail.set(null);
      var noEmailStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "google_workspace", "slug", "org-google-no-email"));
      var noEmailCb =
          fixture.sendRaw(
              "GET",
              "/v1/connectors/oauth/callback?state="
                  + YamlUtil.parseMap(noEmailStart.body()).get("state")
                  + "&code=ok-no-email",
              null,
              null,
              null,
              Map.of("Cookie", extractNonceCookie(noEmailStart)));
      assertEquals(200, noEmailCb.statusCode());
      assertTrue(noEmailCb.body().contains("Google Workspace is now connected."));

      // Reconnect existing connector without email keeps prior email cleanly.
      var reconnStart =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:start",
              bob.token(),
              Map.of("provider", "google_workspace", "connector_id", bobConnId));
      assertEquals(
          200,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(reconnStart.body()).get("state")
                      + "&code=ok2",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(reconnStart)))
              .statusCode());

      // Initiator demotion between oauth:start and oauth/callback is refused with 403!
      var tempAdmin = fixture.addPerson("carol", "Carol", "admin");
      var demoteStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              tempAdmin.token(),
              Map.of("provider", "google_workspace", "slug", "demoted-org"));
      fixture.db().execute("UPDATE fdes SET role = 'member' WHERE handle = 'carol'");
      assertEquals(
          403,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(demoteStart.body()).get("state")
                      + "&code=abc",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(demoteStart)))
              .statusCode());

      // Disabled user between oauth:start and callback is refused with 403!
      var disableStart =
          fixture.send(
              "POST",
              "/v1/me/connectors/oauth:start",
              tempAdmin.token(),
              Map.of("provider", "google_workspace", "slug", "disabled-me"));
      fixture.db().execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'carol'");
      assertEquals(
          403,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(disableStart.body()).get("state")
                      + "&code=abc",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(disableStart)))
              .statusCode());

      // Archived channel between oauth:start and callback returns 409 Target Unavailable!
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "c-arch", "name", "arch-ch"))
                      .body())
              .get("id")
              .toString();
      var archStart =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "google_workspace", "scope", "channel", "channel_id", chId));
      fixture.send("POST", "/v1/channels/" + chId + ":archive", admin.token(), Map.of());
      assertEquals(
          409,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(archStart.body()).get("state")
                      + "&code=abc",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(archStart)))
              .statusCode());

      // PendingOAuthStore capacity limit (max 2) returns 429; advancing clock expires them.
      var s1 =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "microsoft_365"));
      assertEquals(200, s1.statusCode());
      var s2 =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "microsoft_365"));
      assertEquals(200, s2.statusCode());
      assertEquals(
          429,
          fixture
              .send(
                  "POST",
                  "/v1/connectors/oauth:start",
                  admin.token(),
                  Map.of("provider", "microsoft_365"))
              .statusCode());
      clock.advance(Duration.ofMinutes(15));
      assertEquals(
          400,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(s1.body()).get("state")
                      + "&code=late",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(s1)))
              .statusCode());

      // Deleting OAuth app before callback returns 409 Target Unavailable.
      var beforeDel =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:start",
              admin.token(),
              Map.of("provider", "microsoft_365"));
      assertEquals(
          204,
          fixture
              .send("DELETE", "/v1/connectors/oauth-apps/microsoft_365", admin.token(), null)
              .statusCode());
      assertEquals(
          409,
          fixture
              .sendRaw(
                  "GET",
                  "/v1/connectors/oauth/callback?state="
                      + YamlUtil.parseMap(beforeDel.body()).get("state")
                      + "&code=abc",
                  null,
                  null,
                  null,
                  Map.of("Cookie", extractNonceCookie(beforeDel)))
              .statusCode());

      // Deleting Bob's Google connector invokes best-effort async token revoke.
      assertEquals(
          204,
          fixture.send("DELETE", "/v1/me/connectors/" + bobConnId, bob.token(), null).statusCode());
      assertTrue(revokeLatch.await(5, TimeUnit.SECONDS), "expected async OAuth revoke call");
    }
  }

  private static String extractNonceCookie(HttpResponse<String> response) {
    var raw = response.headers().firstValue("Set-Cookie").orElse(null);
    assertNotNull(raw, "expected Set-Cookie header");
    return raw.split(";")[0].trim();
  }
}
