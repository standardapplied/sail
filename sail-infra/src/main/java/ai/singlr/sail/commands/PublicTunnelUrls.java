/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.config.WebauthnConfig;
import ai.singlr.sail.runner.WebSocketHandshake;
import java.net.InetSocketAddress;

/** Derives public {@code wss://} runner and terminal tunnel URLs from configured HTTPS origins. */
final class PublicTunnelUrls {

  private PublicTunnelUrls() {}

  static String firstHttpsOrigin(WebauthnConfig webauthn) {
    return webauthn.origins().stream()
        .filter(o -> o != null && o.strip().regionMatches(true, 0, "https://", 0, 8))
        .map(String::strip)
        .findFirst()
        .orElse(null);
  }

  static String runnerConnectUrl(InetSocketAddress bound, String publicHttpsOrigin) {
    var publicWs = wssOrigin(publicHttpsOrigin);
    if (publicWs != null) {
      return publicWs + WebSocketHandshake.CONNECT_PATH;
    }
    return "ws://" + ListenConfig.hostPort(bound) + WebSocketHandshake.CONNECT_PATH;
  }

  static String terminalWsUrl(String publicHttpsOrigin) {
    var publicWs = wssOrigin(publicHttpsOrigin);
    return publicWs != null ? publicWs + WebSocketHandshake.TERMINAL_WS_PATH : null;
  }

  private static String wssOrigin(String publicHttpsOrigin) {
    if (publicHttpsOrigin == null) {
      return null;
    }
    var trimmed = publicHttpsOrigin.strip();
    while (trimmed.endsWith("/")) {
      trimmed = trimmed.substring(0, trimmed.length() - 1);
    }
    if (!trimmed.regionMatches(true, 0, "https://", 0, 8) || trimmed.length() <= 8) {
      return null;
    }
    return "wss://" + trimmed.substring(8);
  }
}
