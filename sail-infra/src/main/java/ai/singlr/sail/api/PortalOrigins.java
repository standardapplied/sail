/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import java.net.URI;
import java.util.List;
import java.util.Locale;

/**
 * Strict RFC 6454 origin tuple {@code (scheme, host, effectivePort)} validation for Cross-Site
 * WebSocket Hijacking (CSWSH) protection on {@link PortalTcpDoor}.
 */
final class PortalOrigins {

  private record OriginTuple(String scheme, String host, int port) {}

  private PortalOrigins() {}

  /**
   * Verifies that a WebSocket upgrade's {@code Origin} matches either the request's own origin
   * tuple or one of the configured {@code apiOrigins}. Cookie-authenticated upgrades MUST provide a
   * single valid {@code Origin} header; Bearer-authenticated non-browser clients may omit it.
   */
  static boolean isAllowedWebSocketOrigin(
      List<String> originHeaders,
      String requestHost,
      boolean secureRequest,
      List<String> apiOrigins,
      boolean cookieAuth) {
    if (originHeaders != null && originHeaders.size() > 1) {
      return false;
    }
    var origin = originHeaders == null || originHeaders.isEmpty() ? null : originHeaders.getFirst();
    if (Strings.isBlank(origin)) {
      return !cookieAuth;
    }
    var parsedOrigin = parseOriginUri(origin);
    if (parsedOrigin == null) {
      return false;
    }
    var requestOrigin = parseHostOrigin(requestHost, secureRequest);
    if (requestOrigin != null && parsedOrigin.equals(requestOrigin)) {
      return true;
    }
    if (apiOrigins != null) {
      for (var allowed : apiOrigins) {
        var parsedAllowed = parseOriginUri(allowed);
        if (parsedAllowed != null && parsedOrigin.equals(parsedAllowed)) {
          return true;
        }
      }
    }
    return false;
  }

  private static OriginTuple parseOriginUri(String raw) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    URI uri;
    try {
      uri = URI.create(raw.strip());
    } catch (IllegalArgumentException e) {
      return null;
    }
    var scheme = uri.getScheme();
    var host = uri.getHost();
    if (host == null || scheme == null) {
      return null;
    }
    var lowerScheme = scheme.toLowerCase(Locale.ROOT);
    if (!"http".equals(lowerScheme) && !"https".equals(lowerScheme)) {
      return null;
    }
    var effectivePort = uri.getPort() >= 0 ? uri.getPort() : defaultPort(lowerScheme);
    return new OriginTuple(lowerScheme, host.toLowerCase(Locale.ROOT), effectivePort);
  }

  private static OriginTuple parseHostOrigin(String requestHost, boolean secure) {
    if (Strings.isBlank(requestHost)) {
      return null;
    }
    var scheme = secure ? "https" : "http";
    return parseOriginUri(scheme + "://" + requestHost.strip());
  }

  private static int defaultPort(String lowerScheme) {
    return "https".equals(lowerScheme) ? 443 : 80;
  }
}
