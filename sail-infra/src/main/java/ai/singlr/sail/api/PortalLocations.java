/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.net.URI;
import java.util.ArrayDeque;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;

/**
 * URL, request-target and {@code Location} redirect confinement rules for {@link PortalProxy}:
 * strips the portal path prefix on requests and confines container redirects under that prefix.
 */
final class PortalLocations {

  private PortalLocations() {}

  static String portalPrefix(String threadId, int port) {
    return "/v1/threads/" + threadId + "/portals/" + port;
  }

  static String upstreamTarget(URI uri, String threadId, int port) {
    var prefix = portalPrefix(threadId, port);
    var rawPath = Objects.requireNonNullElse(uri.getRawPath(), "/").replaceAll("/+", "/");
    var stripped = rawPath.startsWith(prefix) ? rawPath.substring(prefix.length()) : rawPath;
    if (stripped.isEmpty()) {
      stripped = "/";
    } else if (!stripped.startsWith("/")) {
      stripped = "/" + stripped;
    }
    var rawQuery = uri.getRawQuery();
    return rawQuery != null && !rawQuery.isEmpty() ? stripped + "?" + rawQuery : stripped;
  }

  static Optional<String> rewriteLocation(String location, String threadId, int port) {
    if (location == null || location.isBlank() || PortalHeaders.hasControlChars(location)) {
      return Optional.empty();
    }
    var trimmed = location.strip();
    URI uri;
    try {
      uri = URI.create(trimmed);
    } catch (IllegalArgumentException e) {
      return Optional.empty();
    }
    var prefix = portalPrefix(threadId, port);
    if (uri.getScheme() != null) {
      return rewriteAbsolute(uri, trimmed, prefix, port);
    }
    if (trimmed.startsWith("//")) {
      return Optional.empty();
    }
    if (trimmed.startsWith("/")) {
      return Optional.of(
          confinePath(prefix, uri.getRawPath(), uri.getRawQuery(), uri.getRawFragment()));
    }
    return normalizeRelative(uri.getRawPath(), trimmed);
  }

  private static Optional<String> rewriteAbsolute(
      URI uri, String trimmed, String prefix, int port) {
    var scheme = uri.getScheme().toLowerCase(Locale.ROOT);
    if (!scheme.equals("http") && !scheme.equals("https")) {
      return Optional.empty();
    }
    var host = uri.getHost() == null ? "" : uri.getHost().toLowerCase(Locale.ROOT);
    if (host.equals("localhost") || host.equals("127.0.0.1") || host.equals("[::1]")) {
      var effectivePort = uri.getPort() != -1 ? uri.getPort() : (scheme.equals("https") ? 443 : 80);
      if (effectivePort != port) {
        return Optional.empty();
      }
      return Optional.of(
          confinePath(prefix, uri.getRawPath(), uri.getRawQuery(), uri.getRawFragment()));
    }
    return Optional.of(trimmed);
  }

  private static Optional<String> normalizeRelative(String rawPath, String trimmed) {
    var depth = 0;
    for (var segment : rawPath.split("/")) {
      if (segment.equals("..")) {
        depth--;
        if (depth < 0) {
          return Optional.empty();
        }
      } else if (!segment.isEmpty() && !segment.equals(".")) {
        depth++;
      }
    }
    return Optional.of(trimmed);
  }

  private static String confinePath(
      String prefix, String rawPath, String rawQuery, String rawFragment) {
    var normalized = normalizeAbsolutePath(rawPath);
    if (normalized.equals(prefix)) {
      normalized = "/";
    } else if (normalized.startsWith(prefix + "/")) {
      normalized = normalized.substring(prefix.length());
    }
    var out = new StringBuilder(prefix).append(normalized);
    if (rawQuery != null) {
      out.append('?').append(rawQuery);
    }
    if (rawFragment != null) {
      out.append('#').append(rawFragment);
    }
    return out.toString();
  }

  private static String normalizeAbsolutePath(String rawPath) {
    var stack = new ArrayDeque<String>();
    for (var segment : rawPath.split("/")) {
      if (segment.equals("..")) {
        stack.pollLast();
      } else if (!segment.isEmpty() && !segment.equals(".")) {
        stack.addLast(segment);
      }
    }
    if (stack.isEmpty()) {
      return "/";
    }
    var joined = "/" + String.join("/", stack);
    return rawPath.endsWith("/") ? joined + "/" : joined;
  }
}
