/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import java.net.URI;
import java.net.URISyntaxException;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** Parses and validates outbound {@code http_api} tool requests before host execution. */
final class HttpApiRequestParser {

  private static final int MAX_REQUEST_BODY_CHARS = 512 * 1024;
  private static final int HTTPS_PORT = 443;
  private static final Set<String> READ_METHODS = Set.of("GET", "HEAD");
  private static final Set<String> WRITE_METHODS = Set.of("POST", "PUT", "PATCH", "DELETE");

  private HttpApiRequestParser() {}

  static boolean isReadMethod(String method) {
    return READ_METHODS.contains(method);
  }

  static String parseMethod(Map<String, Object> args) {
    var raw = requireStringArg(args, "method").toUpperCase(Locale.ROOT);
    if (!READ_METHODS.contains(raw) && !WRITE_METHODS.contains(raw)) {
      throw new IllegalArgumentException(
          "Unsupported HTTP method '" + raw + "'; use GET, HEAD, POST, PUT, PATCH, or DELETE.");
    }
    return raw;
  }

  static URI parseHttpsUri(String rawUrl) {
    ConnectorValidator.requireNoControlChars(rawUrl, "url");
    URI uri;
    try {
      uri = new URI(rawUrl);
    } catch (URISyntaxException e) {
      throw new IllegalArgumentException("Invalid request url.", e);
    }
    var port = uri.getPort();
    if (!"https".equalsIgnoreCase(uri.getScheme())
        || Strings.isBlank(uri.getHost())
        || uri.getRawUserInfo() != null
        || (port != -1 && port != HTTPS_PORT)) {
      throw new IllegalArgumentException(
          "http_api requests require an https:// URL on port 443 with a host and no userinfo.");
    }
    return uri;
  }

  static Map<String, String> buildHeaders(
      Map<String, Object> config, Map<String, Object> args, String token) {
    var authHeader = config.get("auth_header") instanceof String h ? h : "Authorization";
    var authScheme = config.get("auth_scheme") instanceof String s ? s : "Bearer";
    var headers = new LinkedHashMap<String, String>();
    if (config.get("default_headers") instanceof Map<?, ?> defaults) {
      defaults.forEach(
          (k, v) -> {
            if (k instanceof String key && v instanceof String val) {
              headers.put(key, val);
            }
          });
    }
    mergeCallerHeaders(args, authHeader, headers);
    headers.put(authHeader, authScheme.isEmpty() ? token : authScheme + " " + token);
    return headers;
  }

  static String parseBody(String method, Map<String, Object> args) {
    if (args == null || args.get("body") == null) {
      return null;
    }
    if (READ_METHODS.contains(method)) {
      throw new IllegalArgumentException(
          "Request body is not allowed for " + method + " requests.");
    }
    if (!(args.get("body") instanceof String text)) {
      throw new IllegalArgumentException("body must be a UTF-8 string.");
    }
    if (text.length() > MAX_REQUEST_BODY_CHARS) {
      throw new IllegalArgumentException("body exceeds maximum size of 512 KiB.");
    }
    return text;
  }

  static String requireStringArg(Map<String, Object> args, String key) {
    if (args == null || !(args.get(key) instanceof String text) || text.isBlank()) {
      throw new IllegalArgumentException("Missing required argument '" + key + "'.");
    }
    return text.trim();
  }

  private static void mergeCallerHeaders(
      Map<String, Object> args, String authHeader, Map<String, String> target) {
    if (args == null || args.get("headers") == null) {
      return;
    }
    if (!(args.get("headers") instanceof Map<?, ?> callerHeaders)) {
      throw new IllegalArgumentException("headers must be a map of strings.");
    }
    for (var entry : callerHeaders.entrySet()) {
      if (!(entry.getKey() instanceof String k) || !(entry.getValue() instanceof String v)) {
        throw new IllegalArgumentException("headers keys and values must be strings.");
      }
      var validName = ConnectorValidator.validateHeaderName(k, "headers");
      if (validName.equalsIgnoreCase(authHeader)) {
        throw new IllegalArgumentException(
            "Request headers must not override the connector's auth header.");
      }
      ConnectorValidator.requireNoControlChars(v, "headers['" + validName + "']");
      target.put(validName, v);
    }
  }
}
