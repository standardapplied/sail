/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.TrustedProxies;
import com.sun.net.httpserver.Headers;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Base64;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;

/**
 * Short-lived (15-minute) HMAC-SHA256 signed cookies scoped to {@code (person_id, thread_id, port,
 * credential_hash, exp)} for browser portal sessions.
 */
final class PortalTokens {

  static final String COOKIE_NAME = "sail_portal";
  static final Duration TTL = Duration.ofMinutes(15);
  static final String SIGNING_DOMAIN = "sail-portal-token-v1";

  private static final Base64.Encoder ENCODER = Base64.getUrlEncoder().withoutPadding();
  private static final Base64.Decoder DECODER = Base64.getUrlDecoder();

  record Issued(String token, Instant expiresAt) {}

  record Claims(
      String personId, String threadId, int port, String credentialHash, Instant expiresAt) {}

  private final byte[] secret;
  private final InstantSource clock;

  PortalTokens(byte[] secret, InstantSource clock) {
    this.secret = Objects.requireNonNull(secret, "secret").clone();
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  static PortalTokens random(InstantSource clock) {
    return new PortalTokens(Secrets.hex(32).getBytes(StandardCharsets.UTF_8), clock);
  }

  /** Derives a persistent domain-separated HMAC signing key from {@code secrets}. */
  static PortalTokens derivedFrom(IntegrationSecrets secrets, InstantSource clock) {
    Objects.requireNonNull(secrets, "secrets");
    return new PortalTokens(secrets.deriveSubkey(SIGNING_DOMAIN), clock);
  }

  Issued mint(String personId, String threadId, int port, String credentialHash) {
    var expiresAt = clock.instant().plus(TTL);
    var raw =
        personId
            + "|"
            + threadId
            + "|"
            + port
            + "|"
            + credentialHash
            + "|"
            + expiresAt.getEpochSecond();
    var payload = ENCODER.encodeToString(raw.getBytes(StandardCharsets.UTF_8));
    var sig =
        ENCODER.encodeToString(
            Secrets.hmacSha256(secret, payload.getBytes(StandardCharsets.UTF_8)));
    return new Issued(payload + "." + sig, expiresAt);
  }

  Optional<Claims> verify(String token, String expectedThreadId, int expectedPort) {
    if (Strings.isBlank(token)) {
      return Optional.empty();
    }
    var dot = token.indexOf('.');
    if (dot <= 0 || dot != token.lastIndexOf('.') || dot == token.length() - 1) {
      return Optional.empty();
    }
    var payload = token.substring(0, dot);
    var providedSig = decodeBase64(token.substring(dot + 1));
    if (providedSig == null) {
      return Optional.empty();
    }
    var expectedSig = Secrets.hmacSha256(secret, payload.getBytes(StandardCharsets.UTF_8));
    if (!MessageDigest.isEqual(expectedSig, providedSig)) {
      return Optional.empty();
    }
    var decoded = decodeBase64(payload);
    if (decoded == null) {
      return Optional.empty();
    }
    return parseClaims(new String(decoded, StandardCharsets.UTF_8), expectedThreadId, expectedPort);
  }

  private Optional<Claims> parseClaims(String payload, String expectedThreadId, int expectedPort) {
    var parts = payload.split("\\|", -1);
    if (parts.length != 5) {
      return Optional.empty();
    }
    int port;
    long expEpoch;
    try {
      port = Integer.parseInt(parts[2]);
      expEpoch = Long.parseLong(parts[4]);
    } catch (NumberFormatException e) {
      return Optional.empty();
    }
    if (!parts[1].equals(expectedThreadId)
        || port != expectedPort
        || expEpoch <= clock.instant().getEpochSecond()) {
      return Optional.empty();
    }
    return Optional.of(
        new Claims(parts[0], parts[1], port, parts[3], Instant.ofEpochSecond(expEpoch)));
  }

  static String setCookieHeader(String threadId, int port, String token, boolean secure) {
    var base =
        COOKIE_NAME
            + "="
            + token
            + "; Path="
            + PortalLocations.portalPrefix(threadId, port)
            + "; HttpOnly; SameSite=Lax; Max-Age="
            + TTL.toSeconds();
    return secure ? base + "; Secure" : base;
  }

  /**
   * Host-only cookie header for wildcard subdomain portal origins (no {@code Domain} attribute).
   */
  static String setHostCookieHeader(String token, boolean secure) {
    var base =
        COOKIE_NAME + "=" + token + "; Path=/; HttpOnly; SameSite=Lax; Max-Age=" + TTL.toSeconds();
    return secure ? base + "; Secure" : base;
  }

  static boolean isSecureRequest(Headers headers) {
    return isSecureRequest(headers, null, TrustedProxies.none());
  }

  static boolean isSecureRequest(
      Headers headers, InetSocketAddress remote, TrustedProxies trustedProxies) {
    var trustForwarded =
        trustedProxies.isEmpty()
            ? remote == null
                || remote.getAddress() == null
                || remote.getAddress().isLoopbackAddress()
            : remote != null && trustedProxies.isTrusted(remote.getAddress());
    var forwardedValues = trustForwarded ? headers.get("X-Forwarded-Proto") : null;
    if (forwardedValues != null && !forwardedValues.isEmpty()) {
      var joined = String.join(", ", forwardedValues);
      var comma = joined.lastIndexOf(',');
      var proto = (comma >= 0 ? joined.substring(comma + 1) : joined).strip();
      if ("https".equalsIgnoreCase(proto)) {
        return true;
      }
      if ("http".equalsIgnoreCase(proto)) {
        return false;
      }
    }
    var host = headers.getFirst("Host");
    if (host == null) {
      return false;
    }
    var hostOnly = stripHostPort(host.strip()).toLowerCase(Locale.ROOT);
    return !hostOnly.equals("localhost")
        && !hostOnly.equals("127.0.0.1")
        && !hostOnly.equals("[::1]");
  }

  private static String stripHostPort(String host) {
    if (host.startsWith("[")) {
      var close = host.indexOf(']');
      return close >= 0 ? host.substring(0, close + 1) : host;
    }
    var colon = host.indexOf(':');
    return colon >= 0 ? host.substring(0, colon) : host;
  }

  static Optional<String> extractCookie(List<String> cookieHeaders) {
    if (cookieHeaders == null) {
      return Optional.empty();
    }
    for (var header : cookieHeaders) {
      for (var part : header.split(";")) {
        var trimmed = part.strip();
        var eq = trimmed.indexOf('=');
        if (eq > 0 && trimmed.substring(0, eq).strip().equals(COOKIE_NAME)) {
          return Optional.of(trimmed.substring(eq + 1).strip());
        }
      }
    }
    return Optional.empty();
  }

  private static byte[] decodeBase64(String value) {
    try {
      return DECODER.decode(value);
    } catch (IllegalArgumentException e) {
      return null;
    }
  }
}
