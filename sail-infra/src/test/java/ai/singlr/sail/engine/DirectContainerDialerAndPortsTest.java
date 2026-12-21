/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.runner.PersonalMacComputerExecutor;
import ai.singlr.sail.runner.RemoteDocsAndCheckpoints;
import ai.singlr.sail.store.RunnerStore;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class DirectContainerDialerAndPortsTest {

  @TempDir Path tempDir;

  @Test
  void directDialerConnectsDirectlyCachesIpAndFallsBackWhenRefused() throws Exception {
    try (var server = new ServerSocket(0, 8, InetAddress.getLoopbackAddress())) {
      var port = server.getLocalPort();
      var accepted =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try (var s = server.accept()) {
                      s.getOutputStream().write("hello".getBytes(StandardCharsets.UTF_8));
                      s.getOutputStream().flush();
                    } catch (Exception ignored) {
                      return;
                    }
                  });
      var lookups = new AtomicInteger();
      var fallbacks = new AtomicInteger();
      PortalDialer fallback =
          (c, p) -> {
            fallbacks.incrementAndGet();
            return new PortalDialer.Connection() {
              @Override
              public InputStream input() {
                return new ByteArrayInputStream("fb".getBytes(StandardCharsets.UTF_8));
              }

              @Override
              public OutputStream output() {
                return new ByteArrayOutputStream();
              }

              @Override
              public void close() {}
            };
          };
      InstantSource clock = () -> Instant.parse("2026-12-21T07:00:00Z");
      var dialer =
          new DirectContainerDialer(
              name -> {
                lookups.incrementAndGet();
                return Optional.of("127.0.0.1");
              },
              fallback,
              clock,
              500,
              true);

      try (var conn = dialer.dial("acme-ws", port)) {
        assertTrue(conn.isPoolable());
        assertEquals("hello", new String(conn.input().readAllBytes(), StandardCharsets.UTF_8));
      }
      accepted.join(2_000);
      assertEquals(1, lookups.get());
      assertEquals(0, fallbacks.get());

      // Closed port triggers cache eviction + seamless fallback to IncusPortalDialer
      int closedPort;
      try (var tmp = new ServerSocket(0, 1, InetAddress.getLoopbackAddress())) {
        closedPort = tmp.getLocalPort();
      }
      try (var conn = dialer.dial("acme-ws", closedPort)) {
        assertFalse(conn.isPoolable());
        assertEquals("fb", new String(conn.input().readAllBytes(), StandardCharsets.UTF_8));
      }
      assertEquals(1, fallbacks.get());
      assertEquals(1, lookups.get());

      // Next dial re-resolves because cache was evicted on failure
      try (var conn = dialer.dial("acme-ws", closedPort)) {
        assertFalse(conn.isPoolable());
      }
      assertEquals(2, lookups.get());
    }
  }

  @Test
  void authoritativeIncusBridgeLeaseResolverMatchesHostHwaddrAndRejectsSpoofedHostname() {
    var subnet = IncusBridgeLeases.BridgeSubnet.parse("10.42.0.1/24");
    assertNotNull(subnet);
    assertNull(IncusBridgeLeases.BridgeSubnet.parse("none"));
    assertNull(IncusBridgeLeases.BridgeSubnet.parse("10.42.0.1/31"));
    assertNull(IncusBridgeLeases.BridgeSubnet.parse("8.8.8.1/24"));

    // Attacker sends DHCP Option 12 hostname="acme-ws1" with attacker's own MAC BEFORE legitimate
    // lease; host-authoritative hwaddr lookup MUST ignore the spoofed hostname entry!
    var leasesJson =
        """
        [
          {"hostname":"acme-ws1","address":"10.42.0.99","type":"dynamic","hwaddr":"00:16:3e:de:ad:01"},
          {"hostname":"renamed-guest","address":"10.42.0.17","type":"dynamic","hwaddr":"00:16:3e:aa:bb:cc"},
          {"hostname":"acme","address":"10.42.0.18","type":"static","hwaddr":"00:16:3E:AA:BB:CD"},
          {"hostname":"gateway-spoof","address":"10.42.0.1","type":"dynamic","hwaddr":"00:16:3e:11:11:11"},
          {"hostname":"bcast-spoof","address":"10.42.0.255","type":"dynamic","hwaddr":"00:16:3e:22:22:22"},
          {"hostname":"other-lan","address":"192.168.1.50","type":"dynamic","hwaddr":"00:16:3e:33:33:33"},
          {"hostname":"ignored-type","address":"10.42.0.22","type":"invalid","hwaddr":"00:16:3e:44:44:44"}
        ]
        """;
    assertEquals(
        Optional.of("10.42.0.17"),
        IncusBridgeLeases.findAuthoritativeLease(leasesJson, "00:16:3e:aa:bb:cc", subnet));
    assertEquals(
        Optional.of("10.42.0.18"),
        IncusBridgeLeases.findAuthoritativeLease(leasesJson, "00:16:3e:aa:bb:cd", subnet));
    assertTrue(
        IncusBridgeLeases.findAuthoritativeLease(leasesJson, "00:16:3e:11:11:11", subnet)
            .isEmpty());
    assertTrue(
        IncusBridgeLeases.findAuthoritativeLease(leasesJson, "00:16:3e:22:22:22", subnet)
            .isEmpty());
    assertTrue(
        IncusBridgeLeases.findAuthoritativeLease(leasesJson, "00:16:3e:33:33:33", subnet)
            .isEmpty());
    assertTrue(
        IncusBridgeLeases.findAuthoritativeLease(leasesJson, "00:16:3e:44:44:44", subnet)
            .isEmpty());
    assertTrue(IncusBridgeLeases.findAuthoritativeLease(leasesJson, "not-a-mac", subnet).isEmpty());

    var leaseCalls = new AtomicInteger();
    ShellExec incusShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> cmd) {
            return exec(cmd, null, null);
          }

          @Override
          public Result exec(List<String> cmd, Path workDir, java.time.Duration timeout) {
            if (cmd.contains("ipv4.address")) {
              return new Result(0, "10.42.0.1/24\n", "");
            }
            if (cmd.contains("volatile.eth0.hwaddr")) {
              return "acme-ws1".equals(cmd.get(3))
                  ? new Result(0, "00:16:3e:aa:bb:cc\n", "")
                  : new Result(1, "", "not found");
            }
            leaseCalls.incrementAndGet();
            return new Result(0, leasesJson, "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    InstantSource clock = () -> Instant.parse("2026-12-21T07:00:00Z");
    var resolver = IncusBridgeLeases.resolver(incusShell, "incusbr0", clock);
    assertEquals(Optional.of("10.42.0.17"), resolver.apply("acme-ws1"));
    assertEquals(Optional.empty(), resolver.apply("missing-ws"));
    assertEquals(1, leaseCalls.get());
  }

  @Test
  void safeContainerIpv4RejectsPublicLoopbackLinkLocalAndMalformed() {
    assertNotNull(IncusBridgeLeases.parseSafeContainerIpv4("10.42.0.15", false));
    assertNotNull(IncusBridgeLeases.parseSafeContainerIpv4("192.168.100.7", false));
    assertNotNull(IncusBridgeLeases.parseSafeContainerIpv4("172.16.5.4", false));
    assertNull(IncusBridgeLeases.parseSafeContainerIpv4("127.0.0.1", false));
    assertNull(IncusBridgeLeases.parseSafeContainerIpv4("8.8.8.8", false));
    assertNull(IncusBridgeLeases.parseSafeContainerIpv4("169.254.169.254", false));
    assertNull(IncusBridgeLeases.parseSafeContainerIpv4("224.0.0.1", false));
    assertNull(IncusBridgeLeases.parseSafeContainerIpv4("not-an-ip", false));
    assertNull(IncusBridgeLeases.parseSafeContainerIpv4("", false));
  }

  @Test
  void lsofParserAndPersonalMacRemoteDocsDiscoverAllowedPorts() throws Exception {
    var lsofOut =
        """
        COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        sshd        101 root    3u  IPv4 0x1234567890abcdef      0t0  TCP *:22 (LISTEN)
        node       2042 dev    23u  IPv4 0x1234567890abcde1      0t0  TCP 127.0.0.1:5173 (LISTEN)
        node       2042 dev    24u  IPv6 0x1234567890abcde2      0t0  TCP [::1]:5173 (LISTEN)
        python3    3099 dev     9u  IPv4 0x1234567890abcde3      0t0  TCP *:8000 (LISTEN)
        ephemeral  4000 dev     5u  IPv4 0x1234567890abcde4      0t0  TCP 127.0.0.1:61234 (LISTEN)
        """;
    var parsed = ai.singlr.sail.runner.LocalListeningPorts.parseLsofListeningPorts(lsofOut);
    assertEquals(2, parsed.size());
    assertEquals(5173, parsed.get(0).port());
    assertEquals("node", parsed.get(0).process());
    assertEquals(8000, parsed.get(1).port());
    assertEquals("python3", parsed.get(1).process());

    var ssOut =
        """
        LISTEN 0 128 127.0.0.1:3000 0.0.0.0:* users:(("next-server",pid=99,fd=12))
        LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=1,fd=3))
        """;
    ShellExec fakeShell =
        new ShellExec() {
          @Override
          public Result exec(List<String> cmd) {
            return exec(cmd, null, null);
          }

          @Override
          public Result exec(List<String> cmd, Path workDir, java.time.Duration timeout) {
            if (cmd.getFirst().equals("lsof")) {
              return new Result(0, lsofOut, "");
            }
            return new Result(0, ssOut, "");
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var macExec = new PersonalMacComputerExecutor(tempDir.resolve("mac"));
    var docs =
        new RemoteDocsAndCheckpoints(
            RunnerStore.Kind.PERSONAL_MAC, macExec, fakeShell, tempDir.resolve("locks"));
    var res = docs.handle("docs.ports", Map.of("project", "acme", "workspace", "ws1"));
    var ports = (List<?>) res.get("ports");
    assertFalse(ports.isEmpty());
  }
}
