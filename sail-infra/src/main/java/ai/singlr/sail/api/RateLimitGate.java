/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.TrustedProxies;
import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.net.Inet6Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.util.HexFormat;
import java.util.Objects;
import java.util.function.Consumer;

/**
 * Tiered rate-limit gate in front of every TCP context:
 *
 * <ul>
 *   <li><strong>Authenticated API</strong> ({@value #DEFAULT_PERMITS_PER_MINUTE}/min): keyed by
 *       verified credential name after {@link ApiAuth#require}, or by resolved client address.
 *   <li><strong>Pre-auth / sign-in / runner upgrades</strong> ({@value #AUTH_PERMITS_PER_MINUTE}
 *       /min): strict per-client-IP budget for {@code /v1/auth/*}, {@code /login}, {@code /enroll},
 *       OAuth callbacks, and runner reverse-tunnel upgrades before authentication.
 *   <li><strong>Terminal WebSocket upgrades</strong> ({@value #TERMINAL_WS_PERMITS_PER_MINUTE}/min,
 *       burst {@value #TERMINAL_WS_BURST}): dedicated per-client-IP budget for {@code GET
 *       /v1/terminal/ws} so Mac wake bursts and shared office NATs can reconnect many terminals at
 *       once while the bridge's 1 KiB / 5 s pre-ticket cap guards each upgrade.
 *   <li><strong>Public probes</strong> ({@value #PUBLIC_PERMITS_PER_MINUTE}/min): isolated
 *       per-client-IP budget for {@code /v1/health} and {@code
 *       /.well-known/apple-app-site-association} so a brute-force burst against sign-in cannot
 *       starve health probes while probes themselves remain bounded.
 * </ul>
 *
 * <p>When {@link TrustedProxies} is configured (for example behind local Caddy + Cloudflare
 * Tunnel), client IPs are extracted right-to-left from {@code X-Forwarded-For} (falling back to
 * {@code CF-Connecting-IP}) <em>only</em> when the immediate socket peer matches a trusted proxy
 * CIDR. IPv6 clients are grouped by {@code /64}; IPv4 and IPv4-mapped IPv6 addresses are keyed
 * exactly.
 */
public final class RateLimitGate {

  static final int DEFAULT_PERMITS_PER_MINUTE = 600;
  static final int DEFAULT_BURST = 600;
  static final int AUTH_PERMITS_PER_MINUTE = 30;
  static final int AUTH_BURST = 30;
  static final int TERMINAL_WS_PERMITS_PER_MINUTE = 300;
  static final int TERMINAL_WS_BURST = 300;
  static final int PUBLIC_PERMITS_PER_MINUTE = 120;
  static final int PUBLIC_BURST = 120;

  private final RateLimiter limiter;
  private final RateLimiter authLimiter;
  private final RateLimiter publicLimiter;
  private final RateLimiter terminalWsLimiter;
  private final TrustedProxies trustedProxies;

  /** A gate with default budgets and no trusted reverse proxies. */
  public RateLimitGate() {
    this(
        RateLimiter.perMinute(DEFAULT_PERMITS_PER_MINUTE, DEFAULT_BURST),
        RateLimiter.perMinute(AUTH_PERMITS_PER_MINUTE, AUTH_BURST),
        RateLimiter.perMinute(PUBLIC_PERMITS_PER_MINUTE, PUBLIC_BURST),
        RateLimiter.perMinute(TERMINAL_WS_PERMITS_PER_MINUTE, TERMINAL_WS_BURST),
        TrustedProxies.none());
  }

  /** A gate with default tiered budgets and the given trusted reverse-proxy CIDRs. */
  public static RateLimitGate withTrustedProxies(TrustedProxies trustedProxies) {
    return new RateLimitGate(
        RateLimiter.perMinute(DEFAULT_PERMITS_PER_MINUTE, DEFAULT_BURST),
        RateLimiter.perMinute(AUTH_PERMITS_PER_MINUTE, AUTH_BURST),
        RateLimiter.perMinute(PUBLIC_PERMITS_PER_MINUTE, PUBLIC_BURST),
        RateLimiter.perMinute(TERMINAL_WS_PERMITS_PER_MINUTE, TERMINAL_WS_BURST),
        trustedProxies);
  }

  /** A gate sharing {@code limiter} across authenticated and auth tiers (isolated public tier). */
  public RateLimitGate(RateLimiter limiter) {
    this(
        limiter,
        limiter,
        RateLimiter.perMinute(PUBLIC_PERMITS_PER_MINUTE, PUBLIC_BURST),
        RateLimiter.perMinute(TERMINAL_WS_PERMITS_PER_MINUTE, TERMINAL_WS_BURST),
        TrustedProxies.none());
  }

  public RateLimitGate(
      RateLimiter limiter,
      RateLimiter authLimiter,
      RateLimiter publicLimiter,
      TrustedProxies trustedProxies) {
    this(
        limiter,
        authLimiter,
        publicLimiter,
        RateLimiter.perMinute(TERMINAL_WS_PERMITS_PER_MINUTE, TERMINAL_WS_BURST),
        trustedProxies);
  }

  public RateLimitGate(
      RateLimiter limiter,
      RateLimiter authLimiter,
      RateLimiter publicLimiter,
      RateLimiter terminalWsLimiter,
      TrustedProxies trustedProxies) {
    this.limiter = Objects.requireNonNull(limiter, "limiter");
    this.authLimiter = Objects.requireNonNull(authLimiter, "authLimiter");
    this.publicLimiter = Objects.requireNonNull(publicLimiter, "publicLimiter");
    this.terminalWsLimiter = Objects.requireNonNull(terminalWsLimiter, "terminalWsLimiter");
    this.trustedProxies = Objects.requireNonNull(trustedProxies, "trustedProxies");
  }

  public TrustedProxies trustedProxies() {
    return trustedProxies;
  }

  /**
   * Charges an <em>authenticated</em> request to its credential, falling back to its client address
   * when the caller has none. Only safe to call after {@link ApiAuth#require} has run on this
   * exchange.
   */
  public void require(HttpExchange exchange) {
    charge(limiter, keyOf(exchange), DEFAULT_PERMITS_PER_MINUTE);
  }

  /** Charges an unauthenticated request by client address against the default tier. */
  public void requireByAddress(HttpExchange exchange) {
    charge(limiter, "address:" + addressKey(exchange), DEFAULT_PERMITS_PER_MINUTE);
  }

  /** Charges an unauthenticated raw-TCP request by remote socket address and optional headers. */
  public void requireByAddress(InetSocketAddress remote, Headers headers) {
    charge(limiter, "address:" + addressKey(remote, headers), DEFAULT_PERMITS_PER_MINUTE);
  }

  /** Charges an unauthenticated pre-auth request against the strict auth tier. */
  public void requireAuthByAddress(HttpExchange exchange) {
    charge(authLimiter, "address:" + addressKey(exchange), AUTH_PERMITS_PER_MINUTE);
  }

  /**
   * Charges an unauthenticated raw-TCP/WebSocket upgrade against the strict auth tier, returning
   * {@code 0} when permitted or the integer {@code Retry-After} delay in seconds when limited.
   */
  public long tryAcquireAuthByAddress(
      InetSocketAddress remote, String xForwardedFor, String cfConnectingIp) {
    return authLimiter.tryAcquireRetryAfterSeconds(
        "address:" + addressKey(remote, xForwardedFor, cfConnectingIp));
  }

  /**
   * Charges a {@code GET /v1/terminal/ws} upgrade against the dedicated high-burst terminal
   * WebSocket tier, returning {@code 0} when permitted or the integer {@code Retry-After} delay in
   * seconds when limited.
   */
  public long tryAcquireTerminalWsByAddress(
      InetSocketAddress remote, String xForwardedFor, String cfConnectingIp) {
    return terminalWsLimiter.tryAcquireRetryAfterSeconds(
        "address:" + addressKey(remote, xForwardedFor, cfConnectingIp));
  }

  /** Charges a public probe ({@code /v1/health}, AASA) against the isolated public tier. */
  public void requirePublic(HttpExchange exchange) {
    charge(publicLimiter, "address:" + addressKey(exchange), PUBLIC_PERMITS_PER_MINUTE);
  }

  /** Wraps an unauthenticated auth/ceremony handler with the strict pre-auth IP budget. */
  public HttpHandler wrap(HttpHandler delegate) {
    return wrapWith(delegate, this::requireAuthByAddress);
  }

  /** Wraps an unauthenticated public probe handler with the isolated public IP budget. */
  public HttpHandler wrapPublic(HttpHandler delegate) {
    return wrapWith(delegate, this::requirePublic);
  }

  private static HttpHandler wrapWith(HttpHandler delegate, Consumer<HttpExchange> check) {
    Objects.requireNonNull(delegate, "delegate");
    return exchange -> {
      try {
        check.accept(exchange);
      } catch (ApiException e) {
        try {
          ApiResponse.sendError(exchange, e);
        } finally {
          exchange.close();
        }
        return;
      }
      delegate.handle(exchange);
    };
  }

  private static void charge(RateLimiter target, String key, int permitsPerMinute) {
    var retryAfter = target.tryAcquireRetryAfterSeconds(key);
    if (retryAfter > 0L) {
      throw ApiException.rateLimited(
          "Rate limit exceeded. Slow down and retry shortly.",
          "This client exceeded " + permitsPerMinute + " requests per minute.",
          retryAfter);
    }
  }

  private String keyOf(HttpExchange exchange) {
    var credential = exchange.getAttribute("token.name");
    if (credential != null) {
      return "credential:" + credential;
    }
    return "address:" + addressKey(exchange);
  }

  private String addressKey(HttpExchange exchange) {
    var remote = exchange.getRemoteAddress();
    if (trustedProxies.isEmpty()
        || remote == null
        || !trustedProxies.isTrusted(remote.getAddress())) {
      return formatAddress(remote == null ? null : remote.getAddress());
    }
    return addressKey(remote, exchange.getRequestHeaders());
  }

  private String addressKey(InetSocketAddress remote, Headers headers) {
    if (headers == null || trustedProxies.isEmpty()) {
      return formatAddress(remote == null ? null : remote.getAddress());
    }
    var xffValues = headers.get("X-Forwarded-For");
    var xff = xffValues == null || xffValues.isEmpty() ? null : String.join(", ", xffValues);
    var cfValues = headers.get("CF-Connecting-IP");
    var cf = cfValues != null && cfValues.size() == 1 ? cfValues.getFirst() : null;
    return addressKey(remote, xff, cf);
  }

  private String addressKey(InetSocketAddress remote, String xForwardedFor, String cfConnectingIp) {
    var resolved = trustedProxies.resolveClientIp(remote, xForwardedFor, cfConnectingIp);
    return formatAddress(resolved);
  }

  private static String formatAddress(InetAddress address) {
    if (address == null) {
      return "unknown";
    }
    var bytes = address.getAddress();
    if (!(address instanceof Inet6Address) || isMappedIpv4(bytes)) {
      return address.getHostAddress();
    }
    return HexFormat.ofDelimiter(":").formatHex(bytes, 0, 8) + "::/64";
  }

  private static boolean isMappedIpv4(byte[] bytes) {
    for (var i = 0; i < 10; i++) {
      if (bytes[i] != 0) {
        return false;
      }
    }
    return (bytes[10] == 0 && bytes[11] == 0)
        || (bytes[10] == (byte) 0xff && bytes[11] == (byte) 0xff);
  }
}
