/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import java.util.Set;

/**
 * Single port policy shared by {@code sail _dial}, portal auto-detection and the portal reverse
 * proxy: permits only HTTP/HTTPS ({@code 80}, {@code 443}) and unprivileged TCP ports ({@code
 * 1024..65535}), explicitly blocking system and container-daemon ports.
 */
public final class PortalPorts {

  private static final Set<Integer> BLOCKED = Set.of(22, 25, 53, 111, 2375, 2376);
  private static final int EPHEMERAL_FLOOR = 60_000;

  private PortalPorts() {}

  public static boolean isAllowed(int port) {
    if (BLOCKED.contains(port)) {
      return false;
    }
    return port == 80 || port == 443 || (port >= 1024 && port <= 65_535);
  }

  public static boolean isAutoDetected(int port) {
    return isAllowed(port) && port < EPHEMERAL_FLOOR;
  }

  public static int requireAllowed(int port) {
    if (!isAllowed(port)) {
      throw new IllegalArgumentException("Port " + port + " is not allowed for portal forwarding.");
    }
    return port;
  }

  public static int parseAndValidate(String raw) {
    if (Strings.isBlank(raw)) {
      throw new IllegalArgumentException("Portal port is required.");
    }
    int port;
    try {
      port = Integer.parseInt(raw.strip());
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException("Invalid portal port: " + raw);
    }
    return requireAllowed(port);
  }
}
