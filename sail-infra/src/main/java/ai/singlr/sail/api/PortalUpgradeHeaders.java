/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.runner.WebSocketHandshake;
import com.sun.net.httpserver.Headers;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * WebSocket {@code 101 Switching Protocols} header allowlist, RFC 6455 accept verification, and
 * request sanitizer for {@link PortalTcpDoor}, keeping Sail credentials and cookies stripped while
 * forwarding handshake headers.
 */
final class PortalUpgradeHeaders {

  private static final Set<String> UPGRADE_RESPONSE_HEADERS =
      Set.of(
          "upgrade",
          "connection",
          "sec-websocket-accept",
          "sec-websocket-protocol",
          "sec-websocket-extensions");

  private static final Set<String> UPGRADE_REQUEST_PASSTHROUGH =
      Set.of(
          "sec-websocket-key",
          "sec-websocket-version",
          "sec-websocket-protocol",
          "sec-websocket-extensions");

  private PortalUpgradeHeaders() {}

  static boolean isAllowedResponseHeader(String lowerHeaderName) {
    return UPGRADE_RESPONSE_HEADERS.contains(lowerHeaderName);
  }

  /** Verifies that an upstream {@code 101} response completes RFC 6455 WebSocket handshake. */
  static boolean isValidUpgradeResponse(String clientKey, Headers respHeaders) {
    if (clientKey == null || clientKey.isBlank()) {
      return false;
    }
    var upgrade = respHeaders.getFirst("Upgrade");
    var connection = respHeaders.getFirst("Connection");
    var accept = respHeaders.getFirst("Sec-WebSocket-Accept");
    return upgrade != null
        && "websocket".equalsIgnoreCase(upgrade.strip())
        && connection != null
        && connection.toLowerCase(Locale.ROOT).contains("upgrade")
        && accept != null
        && WebSocketHandshake.computeAccept(clientKey.strip()).equals(accept.strip());
  }

  static Map<String, List<String>> sanitizeUpgradeRequest(Headers incoming, int port) {
    var out = new LinkedHashMap<String, List<String>>();
    out.put("Host", List.of("localhost:" + port));
    out.put("Connection", List.of("Upgrade"));
    out.put("Upgrade", List.of("websocket"));
    copySafeRequestHeaders(incoming, out, PortalHeaders.strippedRequestHeaders());
    for (var entry : incoming.entrySet()) {
      var name = entry.getKey();
      if (!PortalHeaders.isValidHeaderToken(name)) {
        continue;
      }
      var lower = name.toLowerCase(Locale.ROOT);
      if (UPGRADE_REQUEST_PASSTHROUGH.contains(lower)) {
        var safeValues =
            entry.getValue().stream().filter(v -> !PortalHeaders.hasControlChars(v)).toList();
        if (!safeValues.isEmpty()) {
          out.put(name, safeValues);
        }
      }
    }
    return out;
  }

  static void copySafeRequestHeaders(
      Headers incoming, Map<String, List<String>> out, Set<String> strippedRequest) {
    for (var entry : incoming.entrySet()) {
      var name = entry.getKey();
      if (!PortalHeaders.isValidHeaderToken(name)) {
        continue;
      }
      var lower = name.toLowerCase(Locale.ROOT);
      if (strippedRequest.contains(lower) || lower.startsWith("x-forwarded-")) {
        continue;
      }
      if (lower.equals("cookie")) {
        var filtered = PortalHeaders.stripSailCookies(entry.getValue());
        if (!filtered.isEmpty()) {
          out.put("Cookie", List.of(filtered));
        }
        continue;
      }
      var safeValues =
          entry.getValue().stream().filter(v -> !PortalHeaders.hasControlChars(v)).toList();
      if (!safeValues.isEmpty()) {
        out.put(name, safeValues);
      }
    }
  }
}
