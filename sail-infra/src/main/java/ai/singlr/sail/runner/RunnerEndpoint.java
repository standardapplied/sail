/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import java.net.URI;
import java.util.Locale;

/** Normalizes and validates runner tunnel WebSocket URLs (forbidding query-string credentials). */
public final class RunnerEndpoint {

  private RunnerEndpoint() {}

  public static URI normalize(String rawUrl) {
    var trimmed = rawUrl == null ? "" : rawUrl.strip();
    if (trimmed.isEmpty()) {
      throw new IllegalArgumentException("Runner server URL is required.");
    }
    var uri = URI.create(trimmed);
    var scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
    var wsScheme =
        switch (scheme) {
          case "ws", "wss" -> scheme;
          case "http" -> "ws";
          case "https" -> "wss";
          default -> throw new IllegalArgumentException("Unsupported URL scheme: " + rawUrl);
        };
    if (Strings.isBlank(uri.getHost())) {
      throw new IllegalArgumentException("Runner server URL must include a host: " + rawUrl);
    }
    if (uri.getRawUserInfo() != null) {
      throw new IllegalArgumentException("Runner server URL must not contain userinfo.");
    }
    if (uri.getRawFragment() != null) {
      throw new IllegalArgumentException("Runner server URL must not contain a fragment.");
    }
    if (uri.getRawQuery() != null) {
      throw new IllegalArgumentException(
          "Runner URL must not contain query parameters; pass the token via --token-file.");
    }
    var path = uri.getPath();
    if (path == null || path.isEmpty() || "/".equals(path)) {
      path = WebSocketHandshake.CONNECT_PATH;
    }
    return URI.create(
        wsScheme + "://" + uri.getHost() + (uri.getPort() > 0 ? ":" + uri.getPort() : "") + path);
  }
}
