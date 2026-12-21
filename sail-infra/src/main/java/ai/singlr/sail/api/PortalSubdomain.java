/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.PortalPorts;
import ai.singlr.sail.common.Strings;
import java.util.Locale;
import java.util.Optional;
import java.util.regex.Pattern;

/**
 * Wildcard-subdomain portal host formatting/parsing ({@code p-<port>-<32hex>.<portalDomain>}) and
 * path-prefix fallback parsing.
 */
public final class PortalSubdomain {

  private static final Pattern DOMAIN_LABEL =
      Pattern.compile("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$");
  private static final Pattern SUBDOMAIN_LABEL =
      Pattern.compile("^p-([1-9][0-9]{0,4})-([0-9a-f]{32})$");
  private static final Pattern UUID_HEX = Pattern.compile("^[0-9a-f]{32}$");

  record RouteTarget(String threadId, int port, boolean subdomain) {}

  private PortalSubdomain() {}

  /** Normalizes a configured portal base domain, or returns {@code null} if blank/invalid. */
  public static String normalizeDomain(String raw) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var trimmed = raw.strip().toLowerCase(Locale.ROOT);
    if (trimmed.length() > 200 || !trimmed.contains(".")) {
      return null;
    }
    for (var label : trimmed.split("\\.", -1)) {
      if (!DOMAIN_LABEL.matcher(label).matches()) {
        return null;
      }
    }
    return trimmed;
  }

  /** Formats {@code https://p-<port>-<32hex>.<portalDomain>/} when {@code portalDomain} is set. */
  static Optional<String> subdomainUrl(
      String portalDomain, String threadId, int port, boolean secure) {
    if (Strings.isBlank(portalDomain)
        || Strings.isBlank(threadId)
        || !PortalPorts.isAllowed(port)) {
      return Optional.empty();
    }
    var hex = compactUuid(threadId);
    if (hex == null) {
      return Optional.empty();
    }
    var scheme = secure ? "https" : "http";
    return Optional.of(scheme + "://p-" + port + "-" + hex + "." + portalDomain + "/");
  }

  /** Parses {@code Host: p-<port>-<32hex>.<portalDomain>[:port]} into a portal route target. */
  static Optional<RouteTarget> parseHost(String hostHeader, String portalDomain) {
    if (Strings.isBlank(hostHeader) || Strings.isBlank(portalDomain)) {
      return Optional.empty();
    }
    var hostOnly = stripPort(hostHeader.strip()).toLowerCase(Locale.ROOT);
    var suffix = "." + portalDomain.toLowerCase(Locale.ROOT);
    if (!hostOnly.endsWith(suffix)) {
      return Optional.empty();
    }
    var label = hostOnly.substring(0, hostOnly.length() - suffix.length());
    var match = SUBDOMAIN_LABEL.matcher(label);
    if (!match.matches()) {
      return Optional.empty();
    }
    var port = Integer.parseInt(match.group(1));
    if (!PortalPorts.isAllowed(port)) {
      return Optional.empty();
    }
    var threadId = expandUuid(match.group(2));
    return Optional.of(new RouteTarget(threadId, port, true));
  }

  /** Parses path-prefix portal requests {@code /v1/threads/{thread}/portals/{port}[/...]}. */
  static Optional<RouteTarget> parsePath(String rawPath) {
    if (Strings.isBlank(rawPath)) {
      return Optional.empty();
    }
    var normalized = rawPath.replaceAll("/+", "/");
    if (!normalized.startsWith("/v1/threads/")) {
      return Optional.empty();
    }
    var parts = normalized.split("/", -1);
    if (parts.length < 6 || !"portals".equals(parts[4])) {
      return Optional.empty();
    }
    var threadId = parts[3];
    if (Strings.isBlank(threadId)) {
      return Optional.empty();
    }
    int port;
    try {
      port = Integer.parseInt(parts[5]);
    } catch (NumberFormatException e) {
      return Optional.empty();
    }
    if (!PortalPorts.isAllowed(port)) {
      return Optional.empty();
    }
    return Optional.of(new RouteTarget(threadId, port, false));
  }

  static String compactUuid(String threadId) {
    var compact = threadId.replace("-", "").toLowerCase(Locale.ROOT);
    return UUID_HEX.matcher(compact).matches() ? compact : null;
  }

  static String expandUuid(String hex32) {
    return hex32.substring(0, 8)
        + "-"
        + hex32.substring(8, 12)
        + "-"
        + hex32.substring(12, 16)
        + "-"
        + hex32.substring(16, 20)
        + "-"
        + hex32.substring(20, 32);
  }

  static String stripPort(String host) {
    if (host.startsWith("[")) {
      var close = host.indexOf(']');
      return close >= 0 ? host.substring(0, close + 1) : host;
    }
    var colon = host.indexOf(':');
    return colon >= 0 ? host.substring(0, colon) : host;
  }
}
