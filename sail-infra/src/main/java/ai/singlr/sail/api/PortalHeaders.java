/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import com.sun.net.httpserver.Headers;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * Pure HTTP header and cookie sanitization rules for {@link PortalProxy}: strips Sail credentials
 * and forwarding headers on requests, confines upstream cookies to the portal prefix while dropping
 * Sail cookie overwrites, and injects browser framing/MIME security headers.
 */
final class PortalHeaders {

  private static final Set<String> STRIPPED_REQUEST =
      Set.of(
          "authorization",
          "proxy-authorization",
          "host",
          "connection",
          "keep-alive",
          "proxy-connection",
          "transfer-encoding",
          "te",
          "trailer",
          "upgrade",
          "content-length",
          "expect",
          "forwarded");

  private static final Set<String> STRIPPED_RESPONSE =
      Set.of(
          "connection",
          "keep-alive",
          "proxy-connection",
          "transfer-encoding",
          "te",
          "trailer",
          "upgrade",
          "content-length");

  private static final Set<String> SAIL_COOKIES =
      Set.of("sail_session", "__host-sail_session", PortalTokens.COOKIE_NAME);

  private static final Set<String> BODY_METHODS = Set.of("POST", "PUT", "PATCH");

  private PortalHeaders() {}

  static boolean isStrippedResponse(String lowerHeaderName) {
    return STRIPPED_RESPONSE.contains(lowerHeaderName);
  }

  static void applySecurityHeaders(Headers responseHeaders) {
    responseHeaders.set("Referrer-Policy", "no-referrer");
    responseHeaders.set("X-Content-Type-Options", "nosniff");
    responseHeaders.set("Content-Security-Policy", "frame-ancestors 'self'");
  }

  static void requireSafeMethod(String method) {
    if (!isValidHeaderToken(method)) {
      throw new IllegalArgumentException("Invalid HTTP method.");
    }
  }

  static Map<String, List<String>> sanitizeRequest(
      Headers incoming, String method, int port, int bodyLength) {
    var out = new LinkedHashMap<String, List<String>>();
    out.put("Host", List.of("localhost:" + port));
    out.put("Connection", List.of("close"));
    for (var entry : incoming.entrySet()) {
      var name = entry.getKey();
      if (!isValidHeaderToken(name)) {
        continue;
      }
      var lower = name.toLowerCase(Locale.ROOT);
      if (STRIPPED_REQUEST.contains(lower) || lower.startsWith("x-forwarded-")) {
        continue;
      }
      if (lower.equals("cookie")) {
        var filtered = stripSailCookies(entry.getValue());
        if (!filtered.isEmpty()) {
          out.put("Cookie", List.of(filtered));
        }
        continue;
      }
      var safeValues = entry.getValue().stream().filter(v -> !hasControlChars(v)).toList();
      if (!safeValues.isEmpty()) {
        out.put(name, safeValues);
      }
    }
    if (bodyLength > 0 || BODY_METHODS.contains(method.toUpperCase(Locale.ROOT))) {
      out.put("Content-Length", List.of(Integer.toString(bodyLength)));
    }
    return out;
  }

  static String stripSailCookies(List<String> cookieHeaders) {
    var kept = new ArrayList<String>();
    for (var header : cookieHeaders) {
      for (var part : header.split(";")) {
        var trimmed = part.strip();
        if (!trimmed.isEmpty() && !hasControlChars(trimmed)) {
          var eq = trimmed.indexOf('=');
          var cookieName = (eq >= 0 ? trimmed.substring(0, eq) : trimmed).strip();
          if (!isSailCookie(cookieName.toLowerCase(Locale.ROOT))) {
            kept.add(trimmed);
          }
        }
      }
    }
    return String.join("; ", kept);
  }

  static Optional<String> rewriteSetCookie(String setCookie, String threadId, int port) {
    if (setCookie == null || hasControlChars(setCookie)) {
      return Optional.empty();
    }
    var parts = setCookie.split(";");
    var nameValue = parts[0].strip();
    var eq = nameValue.indexOf('=');
    if (eq <= 0) {
      return Optional.empty();
    }
    var cookieName = nameValue.substring(0, eq).strip().toLowerCase(Locale.ROOT);
    if (isSailCookie(cookieName)) {
      return Optional.empty();
    }
    var kept = new ArrayList<String>();
    kept.add(nameValue);
    for (var i = 1; i < parts.length; i++) {
      var attr = parts[i].strip();
      var attrEq = attr.indexOf('=');
      var attrName =
          (attrEq >= 0 ? attr.substring(0, attrEq) : attr).strip().toLowerCase(Locale.ROOT);
      if (attr.isEmpty() || attrName.equals("domain") || attrName.equals("path")) {
        continue;
      }
      kept.add(attr);
    }
    kept.add("Path=" + PortalLocations.portalPrefix(threadId, port));
    return Optional.of(String.join("; ", kept));
  }

  private static boolean isSailCookie(String lowerName) {
    return SAIL_COOKIES.contains(lowerName) || lowerName.startsWith("__host-sail_");
  }

  static boolean isValidHeaderToken(String token) {
    if (token == null || token.isEmpty()) {
      return false;
    }
    for (var i = 0; i < token.length(); i++) {
      var ch = token.charAt(i);
      if (ch <= 0x20 || ch >= 0x7f || ch == ':') {
        return false;
      }
    }
    return true;
  }

  static boolean hasControlChars(String value) {
    for (var i = 0; i < value.length(); i++) {
      var ch = value.charAt(i);
      if ((ch < 0x20 && ch != '\t') || ch == 0x7f) {
        return true;
      }
    }
    return false;
  }
}
