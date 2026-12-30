/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import java.net.URI;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Validates and normalizes non-secret configuration for host-brokered {@code custom_mcp} connectors
 * (MCP Streamable HTTP / JSON-RPC 2.0). Enforces HTTPS-only public host URLs via {@link
 * HostAllowlist}, safe header names, and bounded cached tool metadata.
 */
final class CustomMcpConfigValidator {

  private static final int MAX_URL_CHARS = 2048;
  private static final String URL_REMEDY =
      "Enter a public HTTPS URL on port 443 (for example, 'https://mcp.example.com/sse').";
  private static final Set<String> RESERVED_MCP_HEADERS =
      Set.of("content-type", "accept", "mcp-session-id");
  private static final Set<String> ALLOWED_FIELDS =
      Set.of("url", "auth_header", "auth_scheme", "default_headers", "cached_tools");

  private CustomMcpConfigValidator() {}

  static Map<String, Object> validateConfig(Map<String, Object> config) {
    if (config == null || config.isEmpty()) {
      throw FieldsRefused.of(
          "config.url",
          "custom_mcp connectors require config.url (HTTPS MCP endpoint).",
          URL_REMEDY);
    }
    for (var key : config.keySet()) {
      if (!ALLOWED_FIELDS.contains(key)) {
        throw new IllegalArgumentException("Unknown custom_mcp config field: '" + key + "'.");
      }
    }
    var normalized = new LinkedHashMap<String, Object>();
    normalized.put("url", validateUrl(config.get("url")));
    var authHeader =
        config.containsKey("auth_header")
            ? FieldsRefused.naming(
                "config.auth_header",
                "Use a valid HTTP header name (letters, digits, and hyphens).",
                () ->
                    HttpApiConfigValidator.validateHeaderName(
                        asString(config.get("auth_header"), "config.auth_header"),
                        "config.auth_header"))
            : "Authorization";
    normalized.put("auth_header", authHeader);
    normalized.put("auth_scheme", HttpApiConfigValidator.validateAuthScheme(config));
    if (config.containsKey("default_headers") && config.get("default_headers") != null) {
      var headers =
          HttpApiConfigValidator.validateDefaultHeaders(config.get("default_headers"), authHeader);
      for (var name : headers.keySet()) {
        if (RESERVED_MCP_HEADERS.contains(name.toLowerCase(Locale.ROOT))) {
          throw FieldsRefused.of(
              "config.default_headers",
              "config.default_headers must not override reserved MCP header '" + name + "'.",
              "Remove '" + name + "' from config.default_headers.");
        }
      }
      normalized.put("default_headers", headers);
    }
    if (config.containsKey("cached_tools") && config.get("cached_tools") != null) {
      normalized.put(
          "cached_tools", CustomMcpToolCodec.sanitizeCachedTools(config.get("cached_tools")));
    }
    return Map.copyOf(normalized);
  }

  static String validateUrl(Object raw) {
    return FieldsRefused.naming(
        "config.url",
        URL_REMEDY,
        () -> {
          var text = asString(raw, "config.url").trim();
          if (text.isEmpty() || text.length() > MAX_URL_CHARS) {
            throw new IllegalArgumentException("config.url must be a valid HTTPS URL.");
          }
          ConnectorValidator.requireNoControlChars(text, "config.url");
          var uri = URI.create(text);
          if (!"https".equalsIgnoreCase(uri.getScheme())) {
            throw new IllegalArgumentException("config.url must use https://.");
          }
          if (uri.getRawUserInfo() != null || uri.getRawFragment() != null) {
            throw new IllegalArgumentException(
                "config.url must not contain userinfo or fragments.");
          }
          if (uri.getPort() != -1 && uri.getPort() != 443) {
            throw new IllegalArgumentException("config.url must use standard HTTPS port 443.");
          }
          var host = uri.getHost();
          if (Strings.isBlank(host) || host.contains("*")) {
            throw new IllegalArgumentException("config.url must include a concrete public host.");
          }
          try {
            HostAllowlist.validate(List.of(host));
          } catch (IllegalArgumentException badHost) {
            var msg = badHost.getMessage();
            throw FieldsRefused.of(
                "config.url",
                msg == null
                    ? "config.url host is not allowed."
                    : msg.replace("allowed_hosts entry", "config.url host"),
                URL_REMEDY);
          }
          return uri.toString();
        });
  }

  private static String asString(Object raw, String field) {
    if (!(raw instanceof String text)) {
      throw new IllegalArgumentException(field + " must be a string.");
    }
    return text;
  }
}
