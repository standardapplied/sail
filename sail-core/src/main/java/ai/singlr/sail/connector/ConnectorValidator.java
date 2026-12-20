/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.engine.StageSkill;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Entry-point validator for connector metadata, scope bindings, credentials, and control-character
 * hygiene. Delegates OAuth origin/scope validation to {@link OAuthConfigValidator} and {@code
 * http_api} config/host validation to {@link HttpApiConfigValidator} / {@link HostAllowlist}.
 */
public final class ConnectorValidator {

  private static final int MAX_NAME_CHARS = 128;
  private static final int MAX_CREDENTIAL_VALUE_CHARS = 16_384;

  private ConnectorValidator() {}

  /** Validates connector slug using Sail's standard lowercase slug syntax. */
  public static String requireSlug(String slug) {
    StageSkill.requireName(slug);
    return slug;
  }

  /** Validates human-readable connector display name. */
  public static String requireName(String name) {
    var trimmed = Strings.requireNonBlank(name, "Connector name");
    requireNoControlChars(trimmed, "Connector name");
    if (trimmed.length() > MAX_NAME_CHARS) {
      throw new IllegalArgumentException(
          "Connector name must be at most " + MAX_NAME_CHARS + " characters.");
    }
    return trimmed;
  }

  /** Validates scope invariants linking {@code scope}, {@code channelId}, and {@code personId}. */
  public static void validateScopeBinding(ConnectorScope scope, String channelId, String personId) {
    if (scope == null) {
      throw new IllegalArgumentException("scope is required.");
    }
    var valid =
        switch (scope) {
          case COMPANY -> Strings.isBlank(channelId) && Strings.isBlank(personId);
          case CHANNEL -> !Strings.isBlank(channelId) && Strings.isBlank(personId);
          case PERSON -> Strings.isBlank(channelId) && !Strings.isBlank(personId);
        };
    if (!valid) {
      throw new IllegalArgumentException(
          "Invalid channel_id / person_id binding for scope '" + scope.wire() + "'.");
    }
  }

  /** Validates optional Microsoft Entra tenant identifier. */
  public static String validateTenantId(String tenantId) {
    return OAuthConfigValidator.validateTenantId(tenantId);
  }

  /** Validates optional explicit OAuth redirect base origin. */
  public static String validateRedirectBaseUrl(String rawUrl) {
    return OAuthConfigValidator.validateRedirectBaseUrl(rawUrl);
  }

  /** Validates OAuth scope list. */
  public static List<String> validateScopes(List<String> scopes) {
    return OAuthConfigValidator.validateScopes(scopes);
  }

  /** Validates and normalizes provider-specific non-secret configuration. */
  public static Map<String, Object> validateConfig(
      ConnectorProviderKind provider, Map<String, Object> config) {
    if (provider == ConnectorProviderKind.HTTP_API) {
      return HttpApiConfigValidator.validateConfig(config);
    }
    if (config == null || config.isEmpty()) {
      return Map.of();
    }
    if (config.size() > 16) {
      throw new IllegalArgumentException("config may contain at most 16 entries.");
    }
    var normalized = new LinkedHashMap<String, Object>();
    for (var entry : config.entrySet()) {
      var key = Strings.requireNonBlank(entry.getKey(), "config key");
      requireNoControlChars(key, "config key");
      if (!(entry.getValue() instanceof String text)) {
        throw new IllegalArgumentException("config['" + key + "'] must be a string.");
      }
      requireNoControlChars(text, "config['" + key + "']");
      normalized.put(key, text);
    }
    return Map.copyOf(normalized);
  }

  /** Validates credential key/value map before AES-256-GCM encryption. */
  public static Map<String, String> validateCredentials(
      ConnectorProviderKind provider, Map<String, String> credentials, boolean requireHttpToken) {
    var needsToken = provider == ConnectorProviderKind.HTTP_API && requireHttpToken;
    if (credentials == null || credentials.isEmpty()) {
      if (needsToken) {
        throw new IllegalArgumentException(
            "http_api connectors require credentials.token (opaque secret).");
      }
      return Map.of();
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : credentials.entrySet()) {
      var key = Strings.requireNonBlank(entry.getKey(), "credentials key");
      requireNoControlChars(key, "credentials key");
      var value = entry.getValue();
      if (value == null || value.length() > MAX_CREDENTIAL_VALUE_CHARS) {
        throw new IllegalArgumentException(
            "credentials['" + key + "'] must be a string within the maximum allowed length.");
      }
      requireNoControlChars(value, "credentials['" + key + "']");
      out.put(key, value);
    }
    if (needsToken) {
      var token = out.get("token");
      if (Strings.isBlank(token) || token.trim().length() < 6) {
        throw new IllegalArgumentException(
            "http_api connectors require credentials.token with at least 6 characters.");
      }
    }
    return Map.copyOf(out);
  }

  /** Returns {@code true} iff {@code host} matches a validated {@code allowedHosts} pattern. */
  public static boolean hostMatchesAllowed(String host, List<String> allowedHosts) {
    return HostAllowlist.matches(host, allowedHosts);
  }

  /** Validates an HTTP header name and forbids hop-by-hop or transport-spoofing headers. */
  public static String validateHeaderName(String rawName, String field) {
    return HttpApiConfigValidator.validateHeaderName(rawName, field);
  }

  /** Rejects ASCII control characters (including CR, LF, and NUL) to prevent header injection. */
  public static void requireNoControlChars(String value, String field) {
    if (value == null) {
      return;
    }
    for (var i = 0; i < value.length(); i++) {
      var ch = value.charAt(i);
      if (ch < 0x20 || ch == 0x7F) {
        throw new IllegalArgumentException(field + " must not contain control characters.");
      }
    }
  }
}
