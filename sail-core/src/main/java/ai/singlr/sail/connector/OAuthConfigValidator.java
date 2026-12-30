/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import java.net.URI;
import java.net.URISyntaxException;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;

/** Validates OAuth app tenant identifiers, redirect base origins, and requested OAuth scopes. */
final class OAuthConfigValidator {

  private static final int MAX_SCOPES = 64;
  private static final int MAX_TENANT_CHARS = 128;
  private static final Pattern TENANT_ID = Pattern.compile("[A-Za-z0-9._-]{1,128}");
  private static final String TENANT_REMEDY =
      "Use a Microsoft Entra tenant ID or domain (letters, digits, '.', '-', or '_').";
  private static final String REDIRECT_REMEDY =
      "Enter a bare HTTPS origin without path or query (for example, 'https://sail.example.com').";

  private OAuthConfigValidator() {}

  static String validateTenantId(String tenantId) {
    if (tenantId == null || tenantId.isBlank()) {
      return null;
    }
    var trimmed = tenantId.trim();
    if (trimmed.length() > MAX_TENANT_CHARS
        || !TENANT_ID.matcher(trimmed).matches()
        || trimmed.contains("..")) {
      throw FieldsRefused.of(
          "tenant_id",
          "tenant_id must contain only letters, digits, '.', '-', or '_'.",
          TENANT_REMEDY);
    }
    return trimmed;
  }

  static String validateRedirectBaseUrl(String rawUrl) {
    if (rawUrl == null || rawUrl.isBlank()) {
      return null;
    }
    return FieldsRefused.naming(
        "redirect_base_url",
        REDIRECT_REMEDY,
        () -> {
          var trimmed = stripTrailingSlashes(rawUrl.trim());
          ConnectorValidator.requireNoControlChars(trimmed, "redirect_base_url");
          var uri = parseOriginUri(trimmed);
          var scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
          var host = uri.getHost() == null ? "" : uri.getHost().toLowerCase(Locale.ROOT);
          if (host.isEmpty()) {
            throw new IllegalArgumentException("redirect_base_url must include a host.");
          }
          var loopback =
              "127.0.0.1".equals(host) || "localhost".equals(host) || "[::1]".equals(host);
          if (!"https".equals(scheme) && !("http".equals(scheme) && loopback)) {
            throw new IllegalArgumentException(
                "redirect_base_url must use https (or http only for loopback).");
          }
          if (uri.getRawUserInfo() != null
              || (uri.getRawPath() != null && !uri.getRawPath().isEmpty())
              || uri.getRawQuery() != null
              || uri.getRawFragment() != null) {
            throw new IllegalArgumentException(
                "redirect_base_url must be a bare origin without path, query, fragment, or"
                    + " userinfo.");
          }
          return trimmed;
        });
  }

  static List<String> validateScopes(List<String> scopes) {
    if (scopes == null || scopes.isEmpty()) {
      return List.of();
    }
    if (scopes.size() > MAX_SCOPES) {
      throw new IllegalArgumentException("At most " + MAX_SCOPES + " scopes are allowed.");
    }
    var unique = new LinkedHashSet<String>();
    for (var scope : scopes) {
      var trimmed = Strings.requireNonBlank(scope, "scope");
      ConnectorValidator.requireNoControlChars(trimmed, "scope");
      if (trimmed.indexOf(' ') >= 0 || trimmed.indexOf('\t') >= 0) {
        throw new IllegalArgumentException("Scope must not contain whitespace: '" + trimmed + "'.");
      }
      unique.add(trimmed);
    }
    return List.copyOf(unique);
  }

  private static String stripTrailingSlashes(String value) {
    var end = value.length();
    while (end > 0 && value.charAt(end - 1) == '/') {
      end--;
    }
    return value.substring(0, end);
  }

  private static URI parseOriginUri(String trimmed) {
    try {
      return new URI(trimmed);
    } catch (URISyntaxException e) {
      throw new IllegalArgumentException("Invalid redirect_base_url.", e);
    }
  }
}
