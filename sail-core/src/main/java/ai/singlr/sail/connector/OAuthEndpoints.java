/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.OAuthAppConfig;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Hardcoded trusted OAuth endpoints, form encoding, and default JDK transport for connectors. */
final class OAuthEndpoints {

  private static final Duration TIMEOUT = Duration.ofSeconds(15);
  private static final int MAX_OAUTH_RESPONSE_BYTES = 64 * 1024;

  private OAuthEndpoints() {}

  static String buildAuthorizeUrl(
      OAuthAppConfig app,
      String redirectUri,
      String state,
      String codeChallenge,
      List<String> requestedScopes) {
    var scopes =
        requestedScopes == null || requestedScopes.isEmpty()
            ? OAuthTokenClient.defaultScopes(app.provider())
            : ConnectorValidator.validateScopes(requestedScopes);
    var params = new LinkedHashMap<String, String>();
    params.put("client_id", app.clientId());
    params.put("redirect_uri", redirectUri);
    params.put("response_type", "code");
    params.put("scope", String.join(" ", scopes));
    params.put("state", state);
    params.put("code_challenge", codeChallenge);
    params.put("code_challenge_method", "S256");
    if (app.provider() == ConnectorProviderKind.GOOGLE_WORKSPACE) {
      params.put("access_type", "offline");
      params.put("prompt", "consent");
    }
    return authorizeEndpoint(app) + "?" + encodeForm(params);
  }

  static String authorizeEndpoint(OAuthAppConfig app) {
    return switch (app.provider()) {
      case GOOGLE_WORKSPACE -> "https://accounts.google.com/o/oauth2/v2/auth";
      case MICROSOFT_365 ->
          "https://login.microsoftonline.com/"
              + urlEncode(app.effectiveTenantId())
              + "/oauth2/v2.0/authorize";
      default -> throw new IllegalArgumentException("Not an OAuth provider: " + app.provider());
    };
  }

  static String tokenEndpoint(OAuthAppConfig app) {
    return switch (app.provider()) {
      case GOOGLE_WORKSPACE -> "https://oauth2.googleapis.com/token";
      case MICROSOFT_365 ->
          "https://login.microsoftonline.com/"
              + urlEncode(app.effectiveTenantId())
              + "/oauth2/v2.0/token";
      default -> throw new IllegalArgumentException("Not an OAuth provider: " + app.provider());
    };
  }

  static URI userinfoEndpoint(ConnectorProviderKind provider) {
    return switch (provider) {
      case GOOGLE_WORKSPACE -> URI.create("https://openidconnect.googleapis.com/v1/userinfo");
      case MICROSOFT_365 -> URI.create("https://graph.microsoft.com/v1.0/me");
      default -> null;
    };
  }

  static String encodeForm(Map<String, String> params) {
    var sb = new StringBuilder();
    for (var entry : params.entrySet()) {
      if (!sb.isEmpty()) {
        sb.append('&');
      }
      sb.append(urlEncode(entry.getKey())).append('=').append(urlEncode(entry.getValue()));
    }
    return sb.toString();
  }

  static String urlEncode(String value) {
    return URLEncoder.encode(value, StandardCharsets.UTF_8);
  }

  static OAuthTokenClient.HttpTransport jdkTransport() {
    return (method, uri, headers, body) -> {
      try (var client =
          HttpClient.newBuilder()
              .connectTimeout(TIMEOUT)
              .followRedirects(HttpClient.Redirect.NEVER)
              .build()) {
        var builder = HttpRequest.newBuilder(uri).timeout(TIMEOUT);
        headers.forEach(builder::header);
        var publisher =
            body == null
                ? HttpRequest.BodyPublishers.noBody()
                : HttpRequest.BodyPublishers.ofString(body, StandardCharsets.UTF_8);
        builder.method(method, publisher);
        var response = client.send(builder.build(), HttpResponse.BodyHandlers.ofInputStream());
        try (var in = response.body()) {
          return new OAuthTokenClient.HttpTransport.Response(
              response.statusCode(), readBoundedString(in, MAX_OAUTH_RESPONSE_BYTES));
        }
      }
    };
  }

  private static String readBoundedString(InputStream in, int maxBytes) throws IOException {
    var out = new ByteArrayOutputStream();
    var buf = new byte[4096];
    var total = 0;
    while (total < maxBytes) {
      var n = in.read(buf, 0, Math.min(buf.length, maxBytes - total));
      if (n < 0) {
        break;
      }
      out.write(buf, 0, n);
      total += n;
    }
    return out.toString(StandardCharsets.UTF_8);
  }
}
