/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.TrustedProxies;
import ai.singlr.sail.config.WebauthnConfig;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.util.List;
import org.junit.jupiter.api.Test;

class PublicConfigCommandTest {

  @Test
  void derivesPublicWssUrlsForRunnerAndTerminalTunnel() {
    var bound = new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 7071);
    assertEquals(
        "wss://sa.sail.standardapplied.com/v1/runner/connect",
        PublicTunnelUrls.runnerConnectUrl(bound, "https://sa.sail.standardapplied.com/"));
    assertEquals(
        "wss://sa.sail.standardapplied.com/v1/terminal/ws",
        PublicTunnelUrls.terminalWsUrl("https://sa.sail.standardapplied.com"));
    assertEquals(
        "ws://127.0.0.1:7071/v1/runner/connect", PublicTunnelUrls.runnerConnectUrl(bound, null));
    assertNull(PublicTunnelUrls.terminalWsUrl("http://100.64.0.7:7070"));
  }

  @Test
  void hostConfigSetValidatesTrustedProxiesAndAppleAppIds() {
    var base =
        new HostYaml(
            "dir",
            "devpool",
            null,
            "incusbr0",
            "singlr-base",
            "ubuntu/24.04",
            "6.0",
            "127.0.0.1",
            "2026-12-21T00:00:00Z");

    var withProxies =
        HostConfigSetCommand.applyChange(base, "trusted-proxies", "127.0.0.1/8,::1/128");
    assertEquals(TrustedProxies.loopback(), withProxies.trustedProxies());
    assertTrue(
        HostConfigSetCommand.applyChange(withProxies, "trusted-proxies", "none")
            .trustedProxies()
            .isEmpty());

    var withApps =
        HostConfigSetCommand.applyChange(
            base, "webauthn-apple-app-id", WebauthnConfig.DEFAULT_APPLE_APP_ID);
    assertEquals(List.of(WebauthnConfig.DEFAULT_APPLE_APP_ID), withApps.webauthn().appleAppIds());
    assertTrue(
        HostConfigSetCommand.applyChange(withApps, "webauthn-apple-app-id", "none")
            .webauthn()
            .appleAppIds()
            .isEmpty());

    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("webauthn-apple-app-id", "bad-id"));
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("trusted-proxies", "999.999.999.999/8"));
  }
}
