/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.OAuthAppConfig;
import java.io.IOException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Host-side OAuth 2.0 Authorization Code + PKCE ({@code S256}) client for {@code google_workspace}
 * and {@code microsoft_365}. Runs serialized per-connector refresh rotation with a 60-second skew
 * buffer and marks connectors {@code needs_reauth} on {@code invalid_grant}.
 */
public final class OAuthTokenClient {

  private static final SecureRandom RANDOM = new SecureRandom();

  public static final List<String> GOOGLE_DEFAULT_SCOPES =
      List.of(
          "openid",
          "email",
          "https://www.googleapis.com/auth/gmail.readonly",
          "https://www.googleapis.com/auth/gmail.compose",
          "https://www.googleapis.com/auth/calendar.events",
          "https://www.googleapis.com/auth/drive.readonly",
          "https://www.googleapis.com/auth/drive.file",
          "https://www.googleapis.com/auth/documents",
          "https://www.googleapis.com/auth/spreadsheets",
          "https://www.googleapis.com/auth/presentations");

  public static final List<String> MICROSOFT_DEFAULT_SCOPES =
      List.of(
          "openid",
          "email",
          "offline_access",
          "User.Read",
          "Mail.ReadWrite",
          "Mail.Send",
          "Calendars.ReadWrite",
          "Files.ReadWrite.All",
          "Sites.Read.All");

  /** Minimal HTTP seam so unit tests verify every OAuth exchange without network I/O. */
  @FunctionalInterface
  public interface HttpTransport {
    Response send(String method, URI uri, Map<String, String> headers, String body)
        throws IOException, InterruptedException;

    record Response(int status, String body) {}
  }

  /** Thrown when an OAuth provider rejects a token exchange with a 4xx refusal. */
  public static final class OAuthExchangeException extends RuntimeException {
    public OAuthExchangeException(String message) {
      super(message);
    }
  }

  /** Result of exchanging an authorization code or refreshing an OAuth token. */
  public record TokenResult(
      String accessToken, String refreshToken, Instant expiresAt, List<String> scopes) {}

  /** Thrown when the provider rejects a refresh token and the user must reconnect. */
  public static final class ReauthRequiredException extends RuntimeException {
    public ReauthRequiredException(String message) {
      super(message);
    }
  }

  private final HttpTransport transport;
  private final InstantSource clock;
  private final ConcurrentHashMap<String, Object> refreshLocks = new ConcurrentHashMap<>();

  public OAuthTokenClient(InstantSource clock) {
    this(OAuthEndpoints.jdkTransport(), clock);
  }

  public OAuthTokenClient(HttpTransport transport, InstantSource clock) {
    this.transport = Objects.requireNonNull(transport, "transport");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Returns default OAuth scopes for {@code provider}. */
  public static List<String> defaultScopes(ConnectorProviderKind provider) {
    return switch (provider) {
      case GOOGLE_WORKSPACE -> GOOGLE_DEFAULT_SCOPES;
      case MICROSOFT_365 -> MICROSOFT_DEFAULT_SCOPES;
      default -> throw new IllegalArgumentException("Not an OAuth provider: " + provider);
    };
  }

  /** Generates a 43-character RFC 7636 PKCE {@code code_verifier}. */
  public static String generateCodeVerifier() {
    var bytes = new byte[32];
    RANDOM.nextBytes(bytes);
    return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
  }

  /** Computes the RFC 7636 {@code S256} {@code code_challenge} for {@code verifier}. */
  public static String codeChallengeS256(String verifier) {
    try {
      var digest = MessageDigest.getInstance("SHA-256");
      var hashed = digest.digest(verifier.getBytes(StandardCharsets.US_ASCII));
      return Base64.getUrlEncoder().withoutPadding().encodeToString(hashed);
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("SHA-256 unavailable.", e);
    }
  }

  /** Builds the provider authorization URL using PKCE {@code S256} and opaque {@code state}. */
  public String buildAuthorizeUrl(
      OAuthAppConfig app,
      String redirectUri,
      String state,
      String codeChallenge,
      List<String> requestedScopes) {
    return OAuthEndpoints.buildAuthorizeUrl(
        Objects.requireNonNull(app, "app"), redirectUri, state, codeChallenge, requestedScopes);
  }

  /** Exchanges an authorization {@code code} + PKCE {@code codeVerifier} for OAuth tokens. */
  public TokenResult exchangeCode(
      OAuthAppConfig app, String code, String redirectUri, String codeVerifier) {
    var form = new LinkedHashMap<String, String>();
    form.put("grant_type", "authorization_code");
    form.put("code", Strings.requireNonBlank(code, "code"));
    form.put("redirect_uri", redirectUri);
    form.put("client_id", app.clientId());
    form.put("code_verifier", codeVerifier);
    if (!Strings.isBlank(app.clientSecret())) {
      form.put("client_secret", app.clientSecret());
    }
    return postToken(app, form, false);
  }

  /** Refreshes an access token using {@code refreshToken}. */
  public TokenResult refresh(OAuthAppConfig app, String refreshToken, List<String> scopes) {
    var form = new LinkedHashMap<String, String>();
    form.put("grant_type", "refresh_token");
    form.put("refresh_token", Strings.requireNonBlank(refreshToken, "refresh_token"));
    form.put("client_id", app.clientId());
    if (!Strings.isBlank(app.clientSecret())) {
      form.put("client_secret", app.clientSecret());
    }
    if (app.provider() == ConnectorProviderKind.MICROSOFT_365
        && scopes != null
        && !scopes.isEmpty()) {
      form.put("scope", String.join(" ", scopes));
    }
    return postToken(app, form, true);
  }

  /** Evicts per-connector refresh lock state when a connector is deleted. */
  public void evictLock(String connectorId) {
    if (!Strings.isBlank(connectorId)) {
      refreshLocks.remove(connectorId);
    }
  }

  /**
   * Returns a valid access token for {@code record}, refreshing atomically under a per-connector
   * lock when within 60 seconds of expiry. Refuses deleted or disabled connectors without calling
   * upstream OAuth.
   */
  public String freshAccessToken(
      ConnectorStore connectorStore, OAuthAppStore appStore, ConnectorRecord record) {
    return resolveAccessToken(connectorStore, appStore, record, null);
  }

  /**
   * Forces a refresh after an upstream {@code 401 Unauthorized} for {@code rejectedToken}. If
   * another thread already rotated to a newer unexpired token while waiting for the lock, returns
   * that rotated token without double-refreshing.
   */
  public String forceRefreshAccessToken(
      ConnectorStore connectorStore,
      OAuthAppStore appStore,
      ConnectorRecord record,
      String rejectedToken) {
    return resolveAccessToken(
        connectorStore, appStore, record, Strings.requireNonBlank(rejectedToken, "rejectedToken"));
  }

  private String resolveAccessToken(
      ConnectorStore connectorStore,
      OAuthAppStore appStore,
      ConnectorRecord record,
      String rejectedToken) {
    var id = record.summary().id();
    synchronized (refreshLocks.computeIfAbsent(id, ignored -> new Object())) {
      var latest =
          connectorStore
              .findRecordById(id)
              .orElseThrow(
                  () ->
                      new IllegalStateException(
                          "Connector '" + record.summary().name() + "' was removed."));
      if (latest.summary().status() == ConnectorStatus.DISABLED) {
        throw new IllegalStateException("Connector '" + latest.summary().name() + "' is disabled.");
      }
      if (latest.summary().status() == ConnectorStatus.NEEDS_REAUTH) {
        throw new ReauthRequiredException(
            "Connector '" + latest.summary().name() + "' needs reconnection in Sail Settings.");
      }
      var creds = connectorStore.decryptCredentials(latest);
      var accessToken = creds.get("access_token");
      var usableCached =
          !Strings.isBlank(accessToken)
              && !accessToken.equals(rejectedToken)
              && !OAuthTokenParser.isExpiring(creds.get("expires_at"), clock.instant());
      if (usableCached) {
        return accessToken;
      }
      var refreshToken = creds.get("refresh_token");
      if (Strings.isBlank(refreshToken)) {
        connectorStore.markNeedsReauth(id);
        throw new ReauthRequiredException(
            "Connector '" + latest.summary().name() + "' needs reconnection in Settings.");
      }
      var app =
          appStore
              .findConfig(latest.summary().provider())
              .orElseThrow(
                  () ->
                      new IllegalStateException(
                          "OAuth app is no longer configured for "
                              + latest.summary().provider().wire()
                              + "."));
      return refreshAndPersist(connectorStore, latest, app, refreshToken);
    }
  }

  /** Fetches the connected account email best-effort using {@code accessToken}. */
  public String fetchAccountEmail(ConnectorProviderKind provider, String accessToken) {
    var uri = Strings.isBlank(accessToken) ? null : OAuthEndpoints.userinfoEndpoint(provider);
    if (uri == null) {
      return null;
    }
    try {
      var res =
          transport.send(
              "GET",
              uri,
              Map.of("Authorization", "Bearer " + accessToken, "Accept", "application/json"),
              null);
      if (res.status() < 200 || res.status() >= 300 || Strings.isBlank(res.body())) {
        return null;
      }
      var map = YamlUtil.parseMap(res.body());
      if (provider == ConnectorProviderKind.GOOGLE_WORKSPACE) {
        return OAuthTokenParser.asNonBlankString(map.get("email"));
      }
      var mail = OAuthTokenParser.asNonBlankString(map.get("mail"));
      return mail != null ? mail : OAuthTokenParser.asNonBlankString(map.get("userPrincipalName"));
    } catch (Exception ignored) {
      return null;
    }
  }

  /** Best-effort OAuth token revocation on connector deletion; never throws. */
  public void revokeQuietly(ConnectorProviderKind provider, Map<String, String> credentials) {
    if (provider != ConnectorProviderKind.GOOGLE_WORKSPACE
        || credentials == null
        || credentials.isEmpty()) {
      return;
    }
    var refresh = credentials.get("refresh_token");
    var token = Strings.isBlank(refresh) ? credentials.get("access_token") : refresh;
    if (Strings.isBlank(token)) {
      return;
    }
    try {
      transport.send(
          "POST",
          URI.create("https://oauth2.googleapis.com/revoke"),
          Map.of("Content-Type", "application/x-www-form-urlencoded"),
          OAuthEndpoints.encodeForm(Map.of("token", token)));
    } catch (Exception ignored) {
      var unused = ignored;
    }
  }

  private String refreshAndPersist(
      ConnectorStore store, ConnectorRecord latest, OAuthAppConfig app, String refreshToken) {
    try {
      var refreshed = refresh(app, refreshToken, latest.summary().scopes());
      var updated = new LinkedHashMap<String, String>();
      updated.put("access_token", refreshed.accessToken());
      updated.put(
          "refresh_token",
          Strings.isBlank(refreshed.refreshToken()) ? refreshToken : refreshed.refreshToken());
      updated.put("expires_at", Long.toString(refreshed.expiresAt().getEpochSecond()));
      if (!store.updateRefreshedCredentials(latest.summary().id(), updated)) {
        throw new IllegalStateException(
            "Connector '" + latest.summary().name() + "' is disabled or no longer exists.");
      }
      return refreshed.accessToken();
    } catch (ReauthRequiredException reauth) {
      store.markNeedsReauth(latest.summary().id());
      throw new ReauthRequiredException(
          "Connector '"
              + latest.summary().name()
              + "' authorization expired; reconnect it in Sail Settings.");
    }
  }

  private TokenResult postToken(OAuthAppConfig app, Map<String, String> form, boolean isRefresh) {
    try {
      var res =
          transport.send(
              "POST",
              URI.create(OAuthEndpoints.tokenEndpoint(app)),
              Map.of(
                  "Content-Type", "application/x-www-form-urlencoded",
                  "Accept", "application/json"),
              OAuthEndpoints.encodeForm(form));
      return OAuthTokenParser.parse(app, res, isRefresh, clock.instant());
    } catch (ReauthRequiredException | OAuthExchangeException | IllegalStateException e) {
      throw e;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("OAuth token request interrupted.", interrupted);
    } catch (Exception e) {
      throw new IllegalStateException(
          "OAuth token request failed for " + app.provider().wire() + ".");
    }
  }
}
