/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorValidator;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import com.sun.net.httpserver.HttpExchange;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * CSRF-hardened OAuth 2.0 PKCE start, browser callback (bound via {@code HttpOnly; SameSite=Lax}
 * nonce cookie), and native-app completion flow for {@link ConnectorsRouter}. Re-verifies initiator
 * status and role on callback before exchanging or persisting credentials.
 */
final class ConnectorOAuthFlow {

  static final String CALLBACK_PATH = "/v1/connectors/oauth/callback";
  static final String NONCE_COOKIE = "sail_oauth_nonce";
  private static final Pattern SAFE_ERROR_CODE = Pattern.compile("[A-Za-z0-9_-]{1,64}");

  private final FdeStore fdes;
  private final OAuthAppStore oauthApps;
  private final ConnectorStore connectors;
  private final OAuthTokenClient oauthClient;
  private final PendingOAuthStore pendingAuths;
  private final String defaultOrigin;

  ConnectorOAuthFlow(
      FdeStore fdes,
      OAuthAppStore oauthApps,
      ConnectorStore connectors,
      OAuthTokenClient oauthClient,
      PendingOAuthStore pendingAuths,
      String defaultOrigin) {
    this.fdes = fdes;
    this.oauthApps = oauthApps;
    this.connectors = connectors;
    this.oauthClient = oauthClient;
    this.pendingAuths = pendingAuths;
    this.defaultOrigin = defaultOrigin;
  }

  ApiResponse start(ConnectorsViews.OAuthStartInput input) {
    var app =
        oauthApps.findConfig(input.provider()).orElseThrow(MessagingNotFoundException::oauthApp);
    connectors.verifyOAuthTarget(
        input.scope(), input.channelId(), input.personId(), input.provider(), input.connectorId());
    var baseOrigin =
        !Strings.isBlank(app.redirectBaseUrl()) ? app.redirectBaseUrl() : defaultOrigin;
    if (Strings.isBlank(baseOrigin)) {
      throw new IllegalArgumentException(
          "Configure redirect_base_url on the OAuth app before starting OAuth.");
    }
    var redirectUri = baseOrigin + CALLBACK_PATH;
    var scopes =
        input.scopes().isEmpty()
            ? OAuthTokenClient.defaultScopes(input.provider())
            : ConnectorValidator.validateScopes(input.scopes());
    var verifier = OAuthTokenClient.generateCodeVerifier();
    var challenge = OAuthTokenClient.codeChallengeS256(verifier);
    var actorPersonId = MessagingEndpoints.personId(fdes);
    var pending =
        pendingAuths.start(
            input.nativeCallback(),
            input.provider(),
            input.scope(),
            input.channelId(),
            input.personId(),
            actorPersonId,
            input.connectorId(),
            input.slug(),
            input.name(),
            scopes,
            verifier,
            redirectUri);
    var authorizeUrl =
        oauthClient.buildAuthorizeUrl(app, redirectUri, pending.state(), challenge, scopes);
    var response =
        ConnectorsViews.oauthStartResponse(
            authorizeUrl, pending.state(), pending.expiresAt(), PendingOAuthStore.TTL.toSeconds());
    if (!input.nativeCallback()) {
      return response.withHeader(
          "Set-Cookie", nonceCookie(pending.browserNonce(), redirectUri, 600));
    }
    return response;
  }

  ApiResponse callback(HttpExchange exchange) {
    var query = ApiExchange.query(exchange.getRequestURI());
    var state = query.get("state");
    var nativePending = pendingAuths.peekNative(state).orElse(null);
    if (nativePending != null) {
      return handoffNative(state, query);
    }
    var consumed =
        pendingAuths.consumeBrowser(state, expected -> matchesNonceCookie(exchange, expected));
    if (consumed.status() == PendingOAuthStore.BrowserConsume.Status.MISSING) {
      var secure = defaultOrigin != null && defaultOrigin.startsWith("https://");
      return clearCookie(
          ConnectorsViews.callbackHtml(
              400,
              "Authorization Expired",
              "This authorization session is invalid, expired, or has already been used."),
          secure);
    }
    if (consumed.status() == PendingOAuthStore.BrowserConsume.Status.NONCE_MISMATCH) {
      return clearCookie(
          ConnectorsViews.callbackHtml(
              403,
              "Authorization Could Not Be Verified",
              "Start connector sign-in from the same browser session and try again."),
          consumed.secureOrigin());
    }
    var pending = consumed.auth();
    var secure = consumed.secureOrigin();
    var providerError = query.get("error");
    if (!Strings.isBlank(providerError)) {
      var safeErr = sanitizeErrorCode(providerError);
      return clearCookie(
          ConnectorsViews.callbackHtml(
              400,
              "Authorization Cancelled",
              "The provider did not grant access (" + safeErr + "). You can close this tab."),
          secure);
    }
    var code = query.get("code");
    if (Strings.isBlank(code)) {
      return clearCookie(
          ConnectorsViews.callbackHtml(
              400, "Missing Code", "The OAuth callback did not include an authorization code."),
          secure);
    }
    if (!isInitiatorStillAuthorized(pending)) {
      return clearCookie(
          ConnectorsViews.callbackHtml(
              403,
              "Authorization Refused",
              "Your account is no longer authorized to connect this scope."),
          secure);
    }
    return clearCookie(exchangeAndRenderHtml(pending, code), secure);
  }

  ApiResponse completeNative(
      ConnectorsViews.OAuthCompleteInput input, boolean personal, String callerPersonId) {
    var actorPersonId = MessagingEndpoints.personId(fdes);
    var pending =
        pendingAuths
            .consumeForActor(input.state(), actorPersonId, personal, callerPersonId)
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.NOT_FOUND,
                        "OAuth sign-in state is invalid, expired, or belongs to another session."));
    var saved = exchangeAndSave(pending, input.code());
    return MessagingViews.at(ConnectorsViews.connectorResponse(200, saved.value()), saved.seq());
  }

  private ApiResponse handoffNative(String state, Map<String, String> query) {
    var providerError = query.get("error");
    if (!Strings.isBlank(providerError)) {
      return ConnectorsViews.nativeRedirect(
          "sail://oauth/callback?state="
              + urlEncode(state)
              + "&error="
              + urlEncode(sanitizeErrorCode(providerError)));
    }
    var code = query.get("code");
    if (Strings.isBlank(code)) {
      return ConnectorsViews.callbackHtml(
          400, "Missing Code", "The OAuth callback did not include an authorization code.");
    }
    return ConnectorsViews.nativeRedirect(
        "sail://oauth/callback?state=" + urlEncode(state) + "&code=" + urlEncode(code));
  }

  private ApiResponse exchangeAndRenderHtml(PendingOAuthStore.PendingAuth pending, String code) {
    try {
      var saved = exchangeAndSave(pending, code).value();
      var label =
          saved.accountEmail() == null
              ? saved.name()
              : saved.name() + " (" + saved.accountEmail() + ")";
      return ConnectorsViews.callbackHtml(
          200, "Connector Connected", label + " is now connected. You can close this tab.");
    } catch (MessagingNotFoundException | MessagingConflictException unavailable) {
      return ConnectorsViews.callbackHtml(
          409, "Target Unavailable", "The target channel or connector is no longer available.");
    } catch (RuntimeException failed) {
      return ConnectorsViews.callbackHtml(
          502,
          "Connection Failed",
          "Could not complete OAuth token exchange. Return to Sail and try again.");
    }
  }

  private Positioned<ConnectorSummary> exchangeAndSave(
      PendingOAuthStore.PendingAuth pending, String code) {
    var app =
        oauthApps.findConfig(pending.provider()).orElseThrow(MessagingNotFoundException::oauthApp);
    OAuthTokenClient.TokenResult tokens;
    try {
      tokens = oauthClient.exchangeCode(app, code, pending.redirectUri(), pending.codeVerifier());
    } catch (OAuthTokenClient.OAuthExchangeException rejected) {
      throw new ApiException(ErrorCode.INVALID_REQUEST, rejected.getMessage());
    }
    var email = oauthClient.fetchAccountEmail(pending.provider(), tokens.accessToken());
    var creds = new LinkedHashMap<String, String>();
    creds.put("access_token", tokens.accessToken());
    if (!Strings.isBlank(tokens.refreshToken())) {
      creds.put("refresh_token", tokens.refreshToken());
    }
    creds.put("expires_at", Long.toString(tokens.expiresAt().getEpochSecond()));
    var granted = tokens.scopes().isEmpty() ? pending.scopes() : tokens.scopes();
    return connectors.saveOAuthConnectionPositioned(
        pending.actorId(),
        pending.connectorId(),
        pending.slug(),
        pending.name(),
        pending.scope(),
        pending.channelId(),
        pending.personId(),
        pending.provider(),
        email,
        creds,
        granted);
  }

  private boolean isInitiatorStillAuthorized(PendingOAuthStore.PendingAuth pending) {
    var found = fdes.byId(pending.actorId());
    if (found.isEmpty() || !found.get().active()) {
      return false;
    }
    var fde = found.get();
    if (pending.scope() == ConnectorScope.PERSON) {
      return fde.id().equals(pending.personId()) && !"viewer".equals(fde.role());
    }
    return "admin".equals(fde.role());
  }

  private static boolean matchesNonceCookie(HttpExchange exchange, String expectedNonce) {
    var headers = exchange.getRequestHeaders().get("Cookie");
    if (headers == null) {
      return false;
    }
    var expectedBytes = expectedNonce.getBytes(StandardCharsets.UTF_8);
    for (var header : headers) {
      for (var part : header.split(";")) {
        var trimmed = part.trim();
        var prefix = NONCE_COOKIE + "=";
        if (trimmed.startsWith(prefix)) {
          var actualBytes = trimmed.substring(prefix.length()).getBytes(StandardCharsets.UTF_8);
          if (MessageDigest.isEqual(expectedBytes, actualBytes)) {
            return true;
          }
        }
      }
    }
    return false;
  }

  private static String nonceCookie(String value, String redirectUri, int maxAgeSeconds) {
    var secure = redirectUri.startsWith("https://") ? "; Secure" : "";
    return NONCE_COOKIE
        + "="
        + value
        + "; Path="
        + CALLBACK_PATH
        + "; HttpOnly; SameSite=Lax; Max-Age="
        + maxAgeSeconds
        + secure;
  }

  private static ApiResponse clearCookie(ApiResponse response, boolean secure) {
    var prefix = secure ? "https://" : "http://";
    return response.withHeader("Set-Cookie", nonceCookie("", prefix, 0));
  }

  private static String sanitizeErrorCode(String raw) {
    var trimmed = raw.trim();
    return SAFE_ERROR_CODE.matcher(trimmed).matches() ? trimmed : "access_denied";
  }

  private static String urlEncode(String value) {
    return URLEncoder.encode(value, StandardCharsets.UTF_8);
  }
}
