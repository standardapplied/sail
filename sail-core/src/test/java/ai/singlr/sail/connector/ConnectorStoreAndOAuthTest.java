/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.ConnectorTypes.UpdateConnector;
import ai.singlr.sail.connector.ConnectorTypes.UpsertOAuthApp;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ConnectorStoreAndOAuthTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private IntegrationSecrets secrets;
  private AtomicReference<Instant> now;
  private InstantSource clock;
  private OAuthAppStore oauthApps;
  private ConnectorStore connectors;
  private ChannelStore channels;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    now = new AtomicReference<>(Instant.parse("2026-12-01T12:00:00Z"));
    clock = now::get;
    oauthApps = new OAuthAppStore(db, secrets, clock);
    connectors = new ConnectorStore(db, secrets, clock);
    channels = new ChannelStore(db, new StreamLog(db, StreamLog.Listener.NONE));
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1), ('fde_bob', 'bob', 'Bob', 1)");
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void oauthAppStoreEncryptsPreservesClearsAndValidatesInputs() {
    var saved =
        oauthApps
            .upsertPositioned(
                "ada",
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                new UpsertOAuthApp(
                    "google-client-1", "g-secret-xyz", false, null, "https://sail.example.com/"))
            .value();
    assertEquals("google-client-1", saved.clientId());
    assertTrue(saved.hasClientSecret());
    assertEquals("https://sail.example.com", saved.redirectBaseUrl());

    // Omitting client_secret preserves existing encrypted secret.
    var updated =
        oauthApps
            .upsertPositioned(
                "ada",
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                new UpsertOAuthApp(
                    "google-client-2", null, false, null, "https://sail.example.com"))
            .value();
    assertEquals("google-client-2", updated.clientId());
    assertTrue(updated.hasClientSecret());
    assertEquals(
        "g-secret-xyz",
        oauthApps.findConfig(ConnectorProviderKind.GOOGLE_WORKSPACE).orElseThrow().clientSecret());

    // Explicit clear removes client secret.
    var cleared =
        oauthApps
            .upsertPositioned(
                "ada",
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                new UpsertOAuthApp("google-client-2", null, true, null, "https://sail.example.com"))
            .value();
    assertFalse(cleared.hasClientSecret());
    assertNull(
        oauthApps.findConfig(ConnectorProviderKind.GOOGLE_WORKSPACE).orElseThrow().clientSecret());

    // Microsoft tenant_id accepted; rejected for Google.
    var ms =
        oauthApps
            .upsertPositioned(
                "ada",
                ConnectorProviderKind.MICROSOFT_365,
                new UpsertOAuthApp(
                    "ms-client", null, false, "contoso.onmicrosoft.com", "http://127.0.0.1:8080"))
            .value();
    assertEquals("contoso.onmicrosoft.com", ms.tenantId());
    assertEquals(2, oauthApps.listPositioned().value().size());

    assertThrows(
        IllegalArgumentException.class,
        () ->
            oauthApps.upsertPositioned(
                "ada",
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                new UpsertOAuthApp("c", null, false, "tenant", null)));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            oauthApps.upsertPositioned(
                "ada",
                ConnectorProviderKind.MICROSOFT_365,
                new UpsertOAuthApp("c", null, false, "../bad", null)));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            oauthApps.upsertPositioned(
                "ada",
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                new UpsertOAuthApp("c", null, false, null, "http://evil.example.com")));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            oauthApps.upsertPositioned(
                "ada",
                ConnectorProviderKind.HTTP_API,
                new UpsertOAuthApp("c", null, false, null, null)));

    oauthApps.deletePositioned(ConnectorProviderKind.GOOGLE_WORKSPACE);
    assertTrue(oauthApps.findConfig(ConnectorProviderKind.GOOGLE_WORKSPACE).isEmpty());
    assertThrows(
        MessagingNotFoundException.class,
        () -> oauthApps.deletePositioned(ConnectorProviderKind.GOOGLE_WORKSPACE));
  }

  @Test
  void connectorStoreEnforcesOrgChannelAndPersonalIsolationAndCascades() {
    var finance = channels.createChannel("fde_ada", "c-fin", "finance").value().id();
    var eng = channels.createChannel("fde_ada", "c-eng", "eng").value().id();
    channels.addMember("fde_ada", eng, "fde_bob");

    var companyStripe =
        connectors
            .createPositioned(
                "ada",
                new CreateConnector(
                    "stripe",
                    "Company Stripe",
                    ConnectorScope.COMPANY,
                    null,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.stripe.com")),
                    Map.of("token", "sk_company_123456"),
                    List.of(),
                    Map.of()))
            .value();
    var financeStripe =
        connectors
            .createPositioned(
                "ada",
                new CreateConnector(
                    "stripe",
                    "Finance Stripe",
                    ConnectorScope.CHANNEL,
                    finance,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.stripe.com")),
                    Map.of("token", "sk_finance_123456"),
                    List.of(),
                    Map.of()))
            .value();
    var engApi =
        connectors
            .createPositioned(
                "ada",
                new CreateConnector(
                    "linear",
                    "Eng Linear",
                    ConnectorScope.CHANNEL,
                    eng,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.linear.app")),
                    Map.of("token", "lin_secret_123456"),
                    List.of(),
                    Map.of()))
            .value();
    var bobPersonal =
        connectors
            .createPositioned(
                "bob",
                new CreateConnector(
                    "stripe",
                    "Bob Personal Stripe",
                    ConnectorScope.PERSON,
                    null,
                    "fde_bob",
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.stripe.com")),
                    Map.of("token", "sk_bob_personal_999"),
                    List.of(),
                    Map.of("request:write", ToolPolicy.DENY)))
            .value();

    // Same slug 'stripe' allowed independently in company, channel, and person scopes.
    assertEquals("company:stripe", companyStripe.qualifiedSlug());
    assertEquals("channel:stripe", financeStripe.qualifiedSlug());
    assertEquals("person:stripe", bobPersonal.qualifiedSlug());
    assertEquals(List.of("token"), bobPersonal.credentialKeys());

    // Duplicate slug within same scope rejected.
    assertThrows(
        MessagingConflictException.class,
        () ->
            connectors.createPositioned(
                "ada",
                new CreateConnector(
                    "stripe",
                    "Dup",
                    ConnectorScope.COMPANY,
                    null,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.stripe.com")),
                    Map.of("token", "sk_dup_123456"),
                    List.of(),
                    Map.of())));

    // Bob sees company + eng (joined), NEVER finance (not member), NEVER personal in org list.
    var bobOrgList = connectors.listOrgAndVisibleChannelsPositioned("fde_bob").value();
    assertEquals(
        List.of(engApi.id(), companyStripe.id()),
        bobOrgList.stream().map(ConnectorTypes.ConnectorSummary::id).toList());
    assertEquals(
        List.of(bobPersonal.id()),
        connectors.listPersonalPositioned("fde_bob").value().stream()
            .map(ConnectorTypes.ConnectorSummary::id)
            .toList());
    assertEquals(List.of(), connectors.listPersonalPositioned("fde_ada").value());
    assertThrows(
        MessagingNotFoundException.class,
        () -> connectors.listChannelPositioned("fde_bob", finance));

    // Turn visibility honors personalAllowed flag strictly.
    var bobTurnWithPersonal = connectors.visibleForTurn("fde_bob", eng, true);
    assertEquals(3, bobTurnWithPersonal.size());
    var bobTurnWithoutPersonal = connectors.visibleForTurn("fde_bob", eng, false);
    assertEquals(2, bobTurnWithoutPersonal.size());
    assertTrue(
        bobTurnWithoutPersonal.stream()
            .noneMatch(r -> r.summary().scope() == ConnectorScope.PERSON));

    // Org endpoint cannot update or delete Bob's personal connector; Ada cannot touch Bob's.
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            connectors.updatePositioned(
                "ada",
                bobPersonal.id(),
                false,
                null,
                new UpdateConnector("Hijack", null, null, null, null)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            connectors.updatePositioned(
                "ada",
                bobPersonal.id(),
                true,
                "fde_ada",
                new UpdateConnector("Hijack", null, null, null, null)));
    assertThrows(
        MessagingNotFoundException.class,
        () -> connectors.deletePositioned(bobPersonal.id(), false, null));

    // Updating metadata preserves encrypted secret when credentials=null.
    var renamed =
        connectors
            .updatePositioned(
                "bob",
                bobPersonal.id(),
                true,
                "fde_bob",
                new UpdateConnector("Bob Billing", null, null, null, null))
            .value();
    assertEquals("Bob Billing", renamed.name());
    assertEquals(
        "sk_bob_personal_999",
        connectors
            .decryptCredentials(connectors.findRecordById(bobPersonal.id()).orElseThrow())
            .get("token"));

    // Archiving channel excludes its connectors from list and turn visibility.
    channels.archiveChannel("fde_ada", finance);
    assertTrue(
        connectors.listOrgAndVisibleChannelsPositioned("fde_ada").value().stream()
            .noneMatch(c -> c.id().equals(financeStripe.id())));
    assertTrue(
        connectors.visibleForTurn("fde_ada", finance, false).stream()
            .noneMatch(r -> r.summary().id().equals(financeStripe.id())));

    // Deleting person cascades their personal connectors.
    db.execute("DELETE FROM fdes WHERE id = 'fde_bob'");
    assertTrue(connectors.findRecordById(bobPersonal.id()).isEmpty());
  }

  @Test
  void oauthTokenClientHandlesPkceRefreshRotationAndInvalidGrantNeedsReauth() {
    var verifier = OAuthTokenClient.generateCodeVerifier();
    assertEquals(43, verifier.length());
    var challenge = OAuthTokenClient.codeChallengeS256(verifier);
    assertNotEquals(verifier, challenge);

    oauthApps.upsertPositioned(
        "ada",
        ConnectorProviderKind.GOOGLE_WORKSPACE,
        new UpsertOAuthApp("g-client", "g-secret", false, null, "https://sail.example.com"));
    var app = oauthApps.findConfig(ConnectorProviderKind.GOOGLE_WORKSPACE).orElseThrow();

    var requests = new ArrayList<String>();
    var refreshMode = new AtomicReference<>("ok");
    var client =
        new OAuthTokenClient(
            (method, uri, headers, body) -> {
              requests.add(method + " " + uri);
              if (uri.toString().contains("/token")) {
                if (body.contains("grant_type=authorization_code")) {
                  return new OAuthTokenClient.HttpTransport.Response(
                      200,
                      """
                      {"access_token":"tok-initial-12345","refresh_token":"ref-11111","expires_in":120,"scope":"openid email"}""");
                }
                if ("invalid_grant".equals(refreshMode.get())) {
                  return new OAuthTokenClient.HttpTransport.Response(
                      400, "{\"error\":\"invalid_grant\"}");
                }
                return new OAuthTokenClient.HttpTransport.Response(
                    200, "{\"access_token\":\"tok-refreshed-67890\",\"expires_in\":3600}");
              }
              if (uri.toString().contains("/userinfo")) {
                return new OAuthTokenClient.HttpTransport.Response(
                    200, "{\"email\":\"ada@example.com\"}");
              }
              return new OAuthTokenClient.HttpTransport.Response(200, "");
            },
            clock);

    var authUrl =
        client.buildAuthorizeUrl(
            app, "https://sail.example.com/v1/connectors/oauth/callback", "st-1", challenge, null);
    assertTrue(authUrl.startsWith("https://accounts.google.com/o/oauth2/v2/auth?"));
    assertTrue(authUrl.contains("code_challenge_method=S256"));
    assertTrue(authUrl.contains("access_type=offline"));

    var exchanged =
        client.exchangeCode(
            app, "auth-code-1", "https://sail.example.com/v1/connectors/oauth/callback", verifier);
    assertEquals("tok-initial-12345", exchanged.accessToken());
    assertEquals("ref-11111", exchanged.refreshToken());
    assertEquals(
        "ada@example.com", client.fetchAccountEmail(app.provider(), exchanged.accessToken()));

    var saved =
        connectors
            .saveOAuthConnectionPositioned(
                "ada",
                null,
                "google-workspace",
                "Ada Google",
                ConnectorScope.PERSON,
                null,
                "fde_ada",
                ConnectorProviderKind.GOOGLE_WORKSPACE,
                "ada@example.com",
                Map.of(
                    "access_token",
                    exchanged.accessToken(),
                    "refresh_token",
                    exchanged.refreshToken(),
                    "expires_at",
                    Long.toString(exchanged.expiresAt().getEpochSecond())),
                List.of("openid", "email"))
            .value();
    var rec = connectors.findRecordById(saved.id()).orElseThrow();

    // Still fresh (120s left > 60s skew) -> returns cached token without HTTP call.
    var beforeCalls = requests.size();
    assertEquals("tok-initial-12345", client.freshAccessToken(connectors, oauthApps, rec));
    assertEquals(beforeCalls, requests.size());

    // Advance 90s (30s left <= 60s skew) -> refreshes and preserves original refresh_token.
    now.set(now.get().plusSeconds(90));
    assertEquals("tok-refreshed-67890", client.freshAccessToken(connectors, oauthApps, rec));
    var reloaded = connectors.findRecordById(saved.id()).orElseThrow();
    var reloadedCreds = connectors.decryptCredentials(reloaded);
    assertEquals("tok-refreshed-67890", reloadedCreds.get("access_token"));
    assertEquals("ref-11111", reloadedCreds.get("refresh_token"));

    // Advance past expiry and simulate invalid_grant -> marks needs_reauth.
    now.set(now.get().plusSeconds(3700));
    refreshMode.set("invalid_grant");
    assertThrows(
        OAuthTokenClient.ReauthRequiredException.class,
        () -> client.freshAccessToken(connectors, oauthApps, reloaded));
    assertEquals(
        ConnectorStatus.NEEDS_REAUTH,
        connectors.findRecordById(saved.id()).orElseThrow().summary().status());

    // Best-effort revoke hits Google revoke endpoint.
    client.revokeQuietly(ConnectorProviderKind.GOOGLE_WORKSPACE, reloadedCreds);
    assertTrue(requests.stream().anyMatch(r -> r.contains("oauth2.googleapis.com/revoke")));

    // Disabled connector refuses refresh without touching upstream OAuth and stays disabled.
    connectors.updatePositioned(
        "ada",
        saved.id(),
        true,
        "fde_ada",
        new UpdateConnector(null, ConnectorStatus.DISABLED, null, null, null));
    var callsBeforeDisabled = requests.size();
    assertThrows(
        IllegalStateException.class,
        () -> client.freshAccessToken(connectors, oauthApps, reloaded));
    assertEquals(callsBeforeDisabled, requests.size());
    assertFalse(
        connectors.updateRefreshedCredentials(
            saved.id(), Map.of("access_token", "should-not-enable")));
    assertEquals(
        ConnectorStatus.DISABLED,
        connectors.findRecordById(saved.id()).orElseThrow().summary().status());

    // Deleted connector refuses refresh without touching upstream OAuth.
    connectors.deletePositioned(saved.id(), true, "fde_ada");
    client.evictLock(saved.id());
    assertThrows(
        IllegalStateException.class,
        () -> client.freshAccessToken(connectors, oauthApps, reloaded));
  }
}
