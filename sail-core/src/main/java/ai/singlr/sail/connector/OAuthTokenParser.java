/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.OAuthAppConfig;
import java.time.Duration;
import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

/** Parses OAuth 2.0 token responses and evaluates refresh expiry skew. */
final class OAuthTokenParser {

  private static final Duration REFRESH_SKEW = Duration.ofSeconds(60);
  private static final Pattern SAFE_ERROR_CODE = Pattern.compile("[A-Za-z0-9_.-]{1,64}");

  private OAuthTokenParser() {}

  static OAuthTokenClient.TokenResult parse(
      OAuthAppConfig app,
      OAuthTokenClient.HttpTransport.Response res,
      boolean isRefresh,
      Instant now) {
    var parsed = safeParseMap(res.body());
    if (res.status() < 200 || res.status() >= 300) {
      var errCode = sanitizeErrorCode(asNonBlankString(parsed.get("error")));
      var revoked =
          "invalid_grant".equals(errCode)
              || "invalid_token".equals(errCode)
              || (res.status() == 401 && errCode == null);
      if (isRefresh && revoked) {
        throw new OAuthTokenClient.ReauthRequiredException(
            "OAuth refresh rejected by " + app.provider().wire() + ".");
      }
      var msg =
          "OAuth token exchange failed for "
              + app.provider().wire()
              + " (HTTP "
              + res.status()
              + (errCode == null ? "" : ", " + errCode)
              + ").";
      if (!isRefresh && res.status() >= 400 && res.status() < 500) {
        throw new OAuthTokenClient.OAuthExchangeException(msg);
      }
      throw new IllegalStateException(msg);
    }
    var access = asNonBlankString(parsed.get("access_token"));
    if (access == null) {
      throw new IllegalStateException(
          "OAuth token response from " + app.provider().wire() + " omitted access_token.");
    }
    var expiresAt = now.plusSeconds(parseExpiresIn(parsed.get("expires_in")));
    var scopeRaw = asNonBlankString(parsed.get("scope"));
    var scopes =
        scopeRaw == null
            ? List.<String>of()
            : Arrays.stream(scopeRaw.trim().split("\\s+")).filter(s -> !s.isBlank()).toList();
    return new OAuthTokenClient.TokenResult(
        access, asNonBlankString(parsed.get("refresh_token")), expiresAt, scopes);
  }

  private static Map<String, Object> safeParseMap(String body) {
    if (Strings.isBlank(body)) {
      return Map.of();
    }
    try {
      return YamlUtil.parseMap(body);
    } catch (RuntimeException nonJson) {
      return Map.of();
    }
  }

  static boolean isExpiring(String expiresRaw, Instant now) {
    if (Strings.isBlank(expiresRaw)) {
      return false;
    }
    try {
      var expires = Instant.ofEpochSecond(Long.parseLong(expiresRaw.trim()));
      return !expires.isAfter(now.plus(REFRESH_SKEW));
    } catch (NumberFormatException e) {
      return true;
    }
  }

  static String asNonBlankString(Object raw) {
    return raw instanceof String s && !s.isBlank() ? s.trim() : null;
  }

  private static String sanitizeErrorCode(String raw) {
    return raw != null && SAFE_ERROR_CODE.matcher(raw).matches() ? raw : null;
  }

  private static long parseExpiresIn(Object raw) {
    if (raw instanceof Number n) {
      return Math.max(60L, n.longValue());
    }
    if (raw instanceof String s) {
      try {
        return Math.max(60L, Long.parseLong(s.trim()));
      } catch (NumberFormatException ignored) {
        return 3600L;
      }
    }
    return 3600L;
  }
}
