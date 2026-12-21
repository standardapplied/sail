/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.Inet6Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.util.List;
import org.junit.jupiter.api.Test;

class TrustedProxiesTest {

  @Test
  void parsesValidCidrsAndRejectsMalformedInput() {
    var proxies = TrustedProxies.parseCsv("127.0.0.1/8, ::1/128, 10.0.0.5");
    assertEquals(List.of("127.0.0.1/8", "::1/128", "10.0.0.5"), proxies.cidrs());
    assertTrue(proxies.isTrusted(InetAddress.ofLiteral("127.0.0.99")));
    assertTrue(proxies.isTrusted(InetAddress.ofLiteral("::1")));
    assertTrue(proxies.isTrusted(InetAddress.ofLiteral("10.0.0.5")));
    assertFalse(proxies.isTrusted(InetAddress.ofLiteral("10.0.0.6")));
    assertFalse(proxies.isTrusted(InetAddress.ofLiteral("203.0.113.10")));

    assertTrue(TrustedProxies.parseCsv("none").isEmpty());
    assertTrue(TrustedProxies.parseCsv("").isEmpty());
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv(","));
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv("not-an-ip/24"));
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv("127.0.0.1/33"));
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv("127.0.0.1/+24"));
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv("127.0.0.1/-0"));
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv("::1/129"));
    assertThrows(IllegalArgumentException.class, () -> TrustedProxies.parseCsv("127.0.0.1/abc"));
  }

  @Test
  void resolvesRightmostUntrustedIpAndIgnoresHeadersFromUntrustedPeers() throws Exception {
    var proxies = TrustedProxies.loopback();
    var loopbackPeer = new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 54321);
    var externalPeer = new InetSocketAddress(InetAddress.ofLiteral("198.51.100.7"), 54321);

    // Untrusted peer cannot spoof X-Forwarded-For or CF-Connecting-IP.
    assertEquals(
        InetAddress.ofLiteral("198.51.100.7"),
        proxies.resolveClientIp(externalPeer, "203.0.113.9", "203.0.113.8"));

    // Right-to-left skips trusted loopback hop and picks Cloudflare's appended real client IP,
    // ignoring any attacker-spoofed left-hand value.
    assertEquals(
        InetAddress.ofLiteral("203.0.113.9"),
        proxies.resolveClientIp(loopbackPeer, "1.2.3.4, 203.0.113.9, 127.0.0.1", "203.0.113.9"));

    // Malformed X-Forwarded-For fails closed to socket peer rather than trusting CF-Connecting-IP.
    assertEquals(
        InetAddress.ofLiteral("127.0.0.1"),
        proxies.resolveClientIp(loopbackPeer, "not-an-ip", "203.0.113.99"));

    // Falls back to CF-Connecting-IP when X-Forwarded-For is absent or contains only trusted hops.
    assertEquals(
        InetAddress.ofLiteral("203.0.113.12"),
        proxies.resolveClientIp(loopbackPeer, "127.0.0.1", "203.0.113.12"));
    assertEquals(
        InetAddress.ofLiteral("2001:db8:abcd::42"),
        proxies.resolveClientIp(loopbackPeer, null, "[2001:db8:abcd::42]"));

    // IPv4-mapped IPv6 loopback peer is normalized and trusted.
    var mappedBytes = new byte[16];
    mappedBytes[10] = (byte) 0xff;
    mappedBytes[11] = (byte) 0xff;
    mappedBytes[12] = 127;
    mappedBytes[15] = 1;
    var mappedLoopback =
        new InetSocketAddress(Inet6Address.getByAddress(null, mappedBytes, 0), 54321);
    assertEquals(
        InetAddress.ofLiteral("203.0.113.20"),
        proxies.resolveClientIp(mappedLoopback, "203.0.113.20", null));

    assertNull(proxies.resolveClientIp(null, "203.0.113.1", null));
  }

  @Test
  void hostYamlAndWebauthnConfigRoundTripTrustedProxiesAndAppleAppIds() {
    var webauthn =
        new WebauthnConfig(
            "sail.standardapplied.com",
            "Sail",
            List.of("https://sa.sail.standardapplied.com"),
            720,
            List.of("5PBCN46VSQ.sh.standardapplied.sail", "TEAM123456.com.example.sail"));
    var host =
        new HostYaml(
                "dir",
                "devpool",
                null,
                "incusbr0",
                "singlr-base",
                "ubuntu/24.04",
                "6.0",
                "127.0.0.1",
                "2026-12-21T00:00:00Z",
                webauthn)
            .withTrustedProxies(TrustedProxies.loopback());

    var roundTripped = HostYaml.fromMap(host.toMap());
    assertEquals(TrustedProxies.loopback(), roundTripped.trustedProxies());
    assertEquals(
        List.of("5PBCN46VSQ.sh.standardapplied.sail", "TEAM123456.com.example.sail"),
        roundTripped.webauthn().resolvedAppleAppIds());
    assertEquals(
        List.of(WebauthnConfig.DEFAULT_APPLE_APP_ID),
        WebauthnConfig.disabled().resolvedAppleAppIds());
  }
}
