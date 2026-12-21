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
import ai.singlr.sail.pty.PtyMessage;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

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

    var withApns =
        HostConfigSetCommand.applyChange(
            HostConfigSetCommand.applyChange(
                HostConfigSetCommand.applyChange(
                    HostConfigSetCommand.applyChange(base, "apns-key-id", "KEY1234567"),
                    "apns-team-id",
                    "5PBCN46VSQ"),
                "apns-key-path",
                "/etc/sail/AuthKey.p8"),
            "apns-topic",
            "sh.standardapplied.sail");
    assertTrue(withApns.apns().isConfigured());
    assertEquals("KEY1234567", withApns.apns().keyId());
    assertEquals("5PBCN46VSQ", withApns.apns().teamId());
    assertThrows(
        IllegalArgumentException.class, () -> HostConfigSetCommand.validate("apns-key-id", "bad"));
    assertThrows(
        IllegalArgumentException.class, () -> HostConfigSetCommand.validate("apns-topic", "bad"));
    assertThrows(
        IllegalArgumentException.class,
        () -> HostConfigSetCommand.validate("apns-key-path", "/nonexistent/AuthKey.p8"));
    HostConfigSetCommand.validate("apns-key-path", "none");
  }

  @Test
  void hostConfigSetAcceptsReadableApnsKeyPathAndServerPushFiltersOwnedNonSignInSessions(
      @TempDir Path tmp) throws Exception {
    var key = tmp.resolve("AuthKey.p8");
    Files.writeString(key, "dummy");
    HostConfigSetCommand.validate("apns-key-path", key.toString());

    var att = new PtyMessage.Attention("blocked", "permission", "Claude", "trust?", 100L);
    var ownMain =
        new PtyMessage.SessionInfo(
            "s-own",
            "inst-1",
            true,
            0,
            "",
            "",
            List.of("claude"),
            "proj",
            "",
            "ada",
            1L,
            "",
            PtyMessage.Agent.NONE,
            PtyMessage.Program.NONE,
            att);
    var otherPerson =
        new PtyMessage.SessionInfo(
            "s-other",
            "inst-2",
            true,
            0,
            "",
            "",
            List.of("claude"),
            "proj",
            "",
            "bob",
            1L,
            "",
            PtyMessage.Agent.NONE,
            PtyMessage.Program.NONE,
            att);
    var signIn =
        new PtyMessage.SessionInfo(
            "s-signin",
            "inst-3",
            true,
            0,
            "",
            "",
            List.of("claude"),
            "proj",
            "",
            "ada",
            1L,
            "",
            new PtyMessage.Agent("claude", "", true, true),
            PtyMessage.Program.NONE,
            att);
    var wrongPlace =
        new PtyMessage.SessionInfo(
            "s-ws",
            "inst-4",
            true,
            0,
            "",
            "",
            List.of("claude"),
            "proj",
            "feat-1",
            "ada",
            1L,
            "",
            PtyMessage.Agent.NONE,
            PtyMessage.Program.NONE,
            att);

    var filtered =
        ServerPush.filterOwnedTerminalSnapshots(
            List.of(ownMain, otherPerson, signIn, wrongPlace),
            "ada",
            "proj",
            "",
            "Thread Title",
            Map.of("s-own", "API server"));
    assertEquals(1, filtered.size());
    assertEquals("s-own", filtered.getFirst().sessionName());
    assertEquals("API server", filtered.getFirst().sessionTitle());

    // Offline remote runner returns Optional.empty() (never List.of()) so transient disconnects
    // do not trigger spurious push withdrawals.
    var offlineRelay =
        new ai.singlr.sail.runner.RemoteTerminalRelay(
            new ai.singlr.sail.runner.RunnerRegistry((id, msg) -> {}, (id, frame) -> {}, id -> {}),
            new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 7071));
    assertTrue(offlineRelay.tryListSessions("runner-offline", "ada", "proj", "").isEmpty());
  }
}
