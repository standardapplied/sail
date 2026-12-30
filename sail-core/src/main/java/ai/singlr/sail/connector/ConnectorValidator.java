/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.FieldsRefused;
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
  private static final String SLUG_REMEDY =
      "Use lowercase letters, digits, and hyphens (for example, 'stripe-api').";
  private static final String NAME_REMEDY = "Enter a display name of 1 to 128 characters.";
  private static final String TOKEN_REMEDY =
      "Provide credentials.token with at least 6 printable characters.";

  private ConnectorValidator() {}

  /** Validates connector slug using Sail's standard lowercase slug syntax. */
  public static String requireSlug(String slug) {
    if (!StageSkill.isName(slug)) {
      throw FieldsRefused.of(
          "slug",
          "Connector slug '"
              + slug
              + "' must be 1 to 64 lowercase letters, digits, and hyphens, with no hyphen first,"
              + " last, or next to another.",
          SLUG_REMEDY);
    }
    return slug;
  }

  /** Validates human-readable connector display name. */
  public static String requireName(String name) {
    return FieldsRefused.naming(
        "name",
        NAME_REMEDY,
        () -> {
          var trimmed = Strings.requireNonBlank(name, "Connector name");
          requireNoControlChars(trimmed, "Connector name");
          if (trimmed.length() > MAX_NAME_CHARS) {
            throw new IllegalArgumentException(
                "Connector name must be at most " + MAX_NAME_CHARS + " characters.");
          }
          return trimmed;
        });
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
    return switch (provider) {
      case HTTP_API -> HttpApiConfigValidator.validateConfig(config);
      case CUSTOM_MCP -> CustomMcpConfigValidator.validateConfig(config);
      case GOOGLE_WORKSPACE, MICROSOFT_365 -> ConnectorCodec.validateStringConfig(config);
    };
  }

  /** Validates credential key/value map before AES-256-GCM encryption. */
  public static Map<String, String> validateCredentials(
      ConnectorProviderKind provider, Map<String, String> credentials, boolean requireHttpToken) {
    var needsToken = provider == ConnectorProviderKind.HTTP_API && requireHttpToken;
    if (credentials == null || credentials.isEmpty()) {
      if (needsToken) {
        throw FieldsRefused.of(
            "credentials.token",
            "http_api connectors require credentials.token (opaque secret).",
            TOKEN_REMEDY);
      }
      return Map.of();
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : credentials.entrySet()) {
      var key =
          FieldsRefused.naming(
              "credentials",
              "Use non-blank credential keys without control characters.",
              () -> {
                var k = Strings.requireNonBlank(entry.getKey(), "credentials key");
                requireNoControlChars(k, "credentials key");
                return k;
              });
      var field = "credentials." + key;
      var value = entry.getValue();
      if (value == null || value.length() > MAX_CREDENTIAL_VALUE_CHARS) {
        throw FieldsRefused.of(
            field,
            "credentials['" + key + "'] must be a string within the maximum allowed length.",
            "Provide a string value of at most " + MAX_CREDENTIAL_VALUE_CHARS + " characters.");
      }
      FieldsRefused.checking(
          field,
          "Remove control characters from credentials." + key + ".",
          () -> requireNoControlChars(value, "credentials['" + key + "']"));
      if ((provider == ConnectorProviderKind.HTTP_API
              || provider == ConnectorProviderKind.CUSTOM_MCP)
          && !Strings.isBlank(value)
          && value.trim().length() < 6) {
        throw FieldsRefused.of(
            field, "credentials['" + key + "'] must be at least 6 characters.", TOKEN_REMEDY);
      }
      out.put(key, value);
    }
    if (needsToken) {
      var token = out.get("token");
      if (Strings.isBlank(token) || token.trim().length() < 6) {
        throw FieldsRefused.of(
            "credentials.token",
            "http_api connectors require credentials.token with at least 6 characters.",
            TOKEN_REMEDY);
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
