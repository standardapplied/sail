/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import ai.singlr.sail.common.Strings;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

/**
 * Validated CIDR allowlist of reverse proxies whose {@code X-Forwarded-For}, {@code
 * CF-Connecting-IP}, and {@code X-Forwarded-Proto} headers Sail trusts when resolving a caller's
 * real client IP and transport scheme.
 *
 * <p>When empty ({@link #none()}), no proxy headers are ever trusted and the immediate TCP socket
 * peer address is used directly. When non-empty (for example {@link #loopback()} behind a local
 * Caddy + Cloudflare Tunnel), proxy headers are honored <em>only</em> when the immediate socket
 * peer falls within one of the configured CIDR blocks; {@code X-Forwarded-For} is then walked from
 * right to left to find the rightmost untrusted client IP, preventing callers from spoofing
 * left-hand entries.
 */
public final class TrustedProxies {

  private static final TrustedProxies NONE = new TrustedProxies(List.of(), List.of());
  private static final TrustedProxies LOOPBACK = parse(List.of("127.0.0.1/8", "::1/128"));

  private final List<String> cidrs;
  private final List<CidrBlock> matchers;

  private TrustedProxies(List<String> cidrs, List<CidrBlock> matchers) {
    this.cidrs = List.copyOf(cidrs);
    this.matchers = List.copyOf(matchers);
  }

  /** Trusts no proxy headers; uses the direct TCP socket peer address. */
  public static TrustedProxies none() {
    return NONE;
  }

  /** Trusts local loopback proxies ({@code 127.0.0.1/8} and {@code ::1/128}). */
  public static TrustedProxies loopback() {
    return LOOPBACK;
  }

  /** Parses and validates a list of IPv4/IPv6 addresses or CIDR blocks. */
  public static TrustedProxies parse(List<String> rawCidrs) {
    if (rawCidrs == null || rawCidrs.isEmpty()) {
      return NONE;
    }
    var normalized = new ArrayList<String>(rawCidrs.size());
    var parsed = new ArrayList<CidrBlock>(rawCidrs.size());
    for (var entry : rawCidrs) {
      if (entry != null && !entry.isBlank()) {
        var trimmed = entry.strip();
        parsed.add(CidrBlock.parse(trimmed));
        normalized.add(trimmed);
      }
    }
    return normalized.isEmpty() ? NONE : new TrustedProxies(normalized, parsed);
  }

  /** Parses a YAML value (list of CIDR strings or single comma-separated string). */
  public static TrustedProxies fromYaml(Object value) {
    if (value == null) {
      return NONE;
    }
    if (value instanceof List<?> list) {
      return parse(list.stream().filter(Objects::nonNull).map(Object::toString).toList());
    }
    return parseCsv(value.toString());
  }

  /** Parses a comma-separated list of CIDRs, or {@code "none"} for empty. */
  public static TrustedProxies parseCsv(String csv) {
    if (Strings.isBlank(csv) || ListenConfig.NONE.equals(csv.strip())) {
      return NONE;
    }
    var parsed = parse(List.of(csv.split(",")));
    if (parsed.isEmpty()) {
      throw new IllegalArgumentException(
          "Invalid trusted proxies list '" + csv + "'. Expected CIDRs or 'none'.");
    }
    return parsed;
  }

  public List<String> cidrs() {
    return cidrs;
  }

  public boolean isEmpty() {
    return matchers.isEmpty();
  }

  /** Returns true when {@code peer} matches one of the configured trusted proxy CIDRs. */
  public boolean isTrusted(InetAddress peer) {
    if (peer == null || matchers.isEmpty()) {
      return false;
    }
    for (var cidr : matchers) {
      if (cidr.matches(peer)) {
        return true;
      }
    }
    return false;
  }

  /**
   * Resolves the effective client IP for an HTTP or WebSocket connection. Returns the socket peer
   * unchanged when it is not a trusted proxy; otherwise walks {@code X-Forwarded-For} from right to
   * left to pick the rightmost untrusted IP literal, falling back to {@code CF-Connecting-IP} and
   * finally the socket peer.
   */
  public InetAddress resolveClientIp(
      InetSocketAddress remote, String xForwardedFor, String cfConnectingIp) {
    var peer = remote == null ? null : remote.getAddress();
    if (peer == null || !isTrusted(peer)) {
      return peer;
    }
    if (Strings.isNotBlank(xForwardedFor)) {
      var parts = xForwardedFor.split(",");
      for (var i = parts.length - 1; i >= 0; i--) {
        var candidate = parseIpLiteral(parts[i]);
        if (candidate == null) {
          return peer;
        }
        if (!isTrusted(candidate)) {
          return candidate;
        }
      }
    }
    var cf = parseIpLiteral(cfConnectingIp);
    return cf != null && !isTrusted(cf) ? cf : peer;
  }

  private static InetAddress parseIpLiteral(String raw) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var candidate = raw.strip();
    if (candidate.startsWith("[") && candidate.endsWith("]") && candidate.length() > 2) {
      candidate = candidate.substring(1, candidate.length() - 1);
    }
    try {
      return InetAddress.ofLiteral(candidate);
    } catch (IllegalArgumentException ignored) {
      return null;
    }
  }

  @Override
  public boolean equals(Object other) {
    return this == other || (other instanceof TrustedProxies tp && cidrs.equals(tp.cidrs));
  }

  @Override
  public int hashCode() {
    return cidrs.hashCode();
  }

  @Override
  public String toString() {
    return cidrs.toString();
  }
}
