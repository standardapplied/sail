/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.common.Strings;
import java.net.InetAddress;
import java.net.URI;
import java.net.URISyntaxException;
import java.net.UnknownHostException;
import java.util.Locale;

/**
 * Validates {@code mcp_http} URLs and blocks private, loopback, link-local, or unsafe IP ranges.
 */
final class SsrfGuard {

  private SsrfGuard() {}

  static void validateUrl(
      String url, TransportValidator.HostResolver resolver, boolean allowLocal) {
    if (allowLocal) {
      var uri = parseHttpUri(url);
      if (Strings.isBlank(uri.getHost())) {
        throw new IllegalArgumentException("mcp_http URL must include a host.");
      }
      return;
    }
    resolveAndValidate(url, resolver, false);
  }

  static InetAddress[] resolveAndValidate(
      String url, TransportValidator.HostResolver resolver, boolean allowLocal) {
    var uri = parseHttpUri(url);
    var host = uri.getHost();
    if (Strings.isBlank(host)) {
      throw new IllegalArgumentException("mcp_http URL must include a host.");
    }
    if (allowLocal) {
      return resolveHost(host, resolver);
    }
    var lowerHost = stripTrailingDots(host.toLowerCase(Locale.ROOT));
    if (lowerHost.isEmpty()
        || lowerHost.equals("localhost")
        || lowerHost.endsWith(".localhost")
        || lowerHost.endsWith(".local")
        || lowerHost.endsWith(".internal")) {
      throw new IllegalArgumentException(
          "mcp_http URL host '" + host + "' is a private or local host and is refused.");
    }
    var addresses = resolveHost(host, resolver);
    for (var addr : addresses) {
      if (BlockedAddresses.isBlocked(addr)) {
        throw new IllegalArgumentException(
            "mcp_http URL host '"
                + host
                + "' resolves to a blocked private, loopback, or link-local address.");
      }
    }
    return addresses;
  }

  private static URI parseHttpUri(String url) {
    URI uri;
    try {
      uri = new URI(url);
    } catch (URISyntaxException e) {
      throw new IllegalArgumentException("Invalid mcp_http URL: '" + url + "'.", e);
    }
    var scheme = uri.getScheme();
    if (scheme == null || (!scheme.equalsIgnoreCase("https") && !scheme.equalsIgnoreCase("http"))) {
      throw new IllegalArgumentException("mcp_http URL must use http or https scheme.");
    }
    return uri;
  }

  private static InetAddress[] resolveHost(String host, TransportValidator.HostResolver resolver) {
    try {
      var addresses = resolver.resolve(host);
      if (addresses == null || addresses.length == 0) {
        throw new IllegalArgumentException(
            "mcp_http URL host '" + host + "' resolved to no addresses.");
      }
      return addresses;
    } catch (UnknownHostException e) {
      throw new IllegalArgumentException(
          "mcp_http URL host '" + host + "' could not be resolved.", e);
    }
  }

  private static String stripTrailingDots(String host) {
    var end = host.length();
    while (end > 0 && host.charAt(end - 1) == '.') {
      end--;
    }
    return host.substring(0, end);
  }
}
