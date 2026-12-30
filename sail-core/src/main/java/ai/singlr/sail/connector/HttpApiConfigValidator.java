/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/** Strict configuration and HTTP header validator for {@code http_api} connectors. */
final class HttpApiConfigValidator {

  private static final int MAX_DEFAULT_HEADERS = 24;
  private static final Pattern HEADER_NAME = Pattern.compile("[A-Za-z0-9-]+");

  private static final Set<String> CONFIG_FIELDS =
      Set.of("allowed_hosts", "auth_header", "auth_scheme", "default_headers");

  private static final Set<String> FORBIDDEN_HEADERS =
      Set.of(
          "host",
          "content-length",
          "transfer-encoding",
          "connection",
          "keep-alive",
          "proxy-authorization",
          "proxy-connection",
          "te",
          "trailer",
          "upgrade",
          "cookie",
          "origin",
          "referer",
          "x-forwarded-for",
          "forwarded",
          "accept-encoding");

  private static final String HEADER_REMEDY =
      "Use a valid header name (letters, digits, and hyphens) other than restricted headers like"
          + " Host or Cookie.";
  private static final String SCHEME_REMEDY =
      "Use a single token such as 'Bearer' or 'Basic', or leave empty for a raw header value.";

  private HttpApiConfigValidator() {}

  static Map<String, Object> validateConfig(Map<String, Object> config) {
    if (config == null || config.isEmpty()) {
      throw FieldsRefused.of(
          "config.allowed_hosts",
          "http_api config is required and must declare allowed_hosts.",
          HostAllowlist.REMEDY);
    }
    for (var key : config.keySet()) {
      if (!CONFIG_FIELDS.contains(key)) {
        throw new IllegalArgumentException("Unknown http_api config field '" + key + "'.");
      }
    }
    var allowedHosts = HostAllowlist.validate(config.get("allowed_hosts"));
    var authHeader =
        config.containsKey("auth_header")
            ? FieldsRefused.naming(
                "config.auth_header",
                HEADER_REMEDY,
                () ->
                    validateHeaderName(
                        requireString(config.get("auth_header"), "auth_header"), "auth_header"))
            : "Authorization";
    var authScheme = validateAuthScheme(config);
    var normalized = new LinkedHashMap<String, Object>();
    normalized.put("allowed_hosts", allowedHosts);
    normalized.put("auth_header", authHeader);
    normalized.put("auth_scheme", authScheme);
    if (config.containsKey("default_headers") && config.get("default_headers") != null) {
      var headers = validateDefaultHeaders(config.get("default_headers"), authHeader);
      if (!headers.isEmpty()) {
        normalized.put("default_headers", headers);
      }
    }
    return Map.copyOf(normalized);
  }

  static String validateHeaderName(String rawName, String field) {
    var name = Strings.requireNonBlank(rawName, field);
    if (name.length() > 128 || !HEADER_NAME.matcher(name).matches()) {
      throw new IllegalArgumentException(field + " must be a valid HTTP header token.");
    }
    if (FORBIDDEN_HEADERS.contains(name.toLowerCase(Locale.ROOT))) {
      throw new IllegalArgumentException(field + " header '" + name + "' is not allowed.");
    }
    return name;
  }

  static String validateAuthScheme(Map<String, Object> config) {
    if (!config.containsKey("auth_scheme")) {
      return "Bearer";
    }
    return FieldsRefused.naming(
        "config.auth_scheme",
        SCHEME_REMEDY,
        () -> {
          if (!(config.get("auth_scheme") instanceof String scheme)) {
            throw new IllegalArgumentException("config.auth_scheme must be a string.");
          }
          ConnectorValidator.requireNoControlChars(scheme, "config.auth_scheme");
          if (scheme.length() > 64 || scheme.indexOf(' ') >= 0) {
            throw new IllegalArgumentException(
                "config.auth_scheme must be a single token (or empty for raw header value).");
          }
          return scheme.trim();
        });
  }

  static Map<String, String> validateDefaultHeaders(Object raw, String authHeader) {
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException("config.default_headers must be a map of header strings.");
    }
    if (map.size() > MAX_DEFAULT_HEADERS) {
      throw new IllegalArgumentException(
          "config.default_headers may contain at most " + MAX_DEFAULT_HEADERS + " entries.");
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : map.entrySet()) {
      if (!(entry.getKey() instanceof String k) || !(entry.getValue() instanceof String v)) {
        throw new IllegalArgumentException(
            "config.default_headers keys and values must be strings.");
      }
      var header = validateHeaderName(k, "config.default_headers");
      if (header.equalsIgnoreCase(authHeader)) {
        throw new IllegalArgumentException(
            "config.default_headers must not include auth_header '" + authHeader + "'.");
      }
      ConnectorValidator.requireNoControlChars(v, "config.default_headers['" + header + "']");
      out.put(header, v);
    }
    return Map.copyOf(out);
  }

  private static String requireString(Object raw, String field) {
    if (!(raw instanceof String text) || text.isBlank()) {
      throw new IllegalArgumentException("config." + field + " must be a non-blank string.");
    }
    return text.trim();
  }
}
