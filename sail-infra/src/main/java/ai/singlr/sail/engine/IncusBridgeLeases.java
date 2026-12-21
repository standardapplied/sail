/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Function;
import java.util.regex.Pattern;

/**
 * Authoritative host-side Incus bridge CIDR, container {@code volatile.eth0.hwaddr}, and DHCP lease
 * resolver for {@link DirectContainerDialer}. Queries {@code incus network get <bridge>
 * ipv4.address}, {@code incus config get <container> volatile.eth0.hwaddr}, and {@code incus
 * network list-leases <bridge> --format json} so both plain project and {@code
 * <project>-<workspace>} containers resolve strictly by host-authoritative MAC without trusting
 * guest-reported {@code eth0} addresses or DHCP Option 12 hostnames.
 */
final class IncusBridgeLeases {

  private static final Duration NEGATIVE_CACHE_TTL = Duration.ofSeconds(5);
  private static final Duration SUBNET_CACHE_TTL = Duration.ofMinutes(5);
  private static final Duration INCUS_CMD_TIMEOUT = Duration.ofSeconds(3);
  private static final Pattern MAC_ADDR = Pattern.compile("^[0-9a-f]{2}(?::[0-9a-f]{2}){5}$");

  private record CachedSubnet(BridgeSubnet subnet, Instant expiresAt) {}

  /** Parsed {@code incusbr0} IPv4 CIDR + gateway (e.g. {@code 10.12.34.1/24}). */
  record BridgeSubnet(int network, int mask, int gateway, int broadcast, int prefixLen) {

    static BridgeSubnet parse(String cidr) {
      if (Strings.isBlank(cidr)) {
        return null;
      }
      var text = cidr.strip();
      var slash = text.indexOf('/');
      if (slash <= 0 || slash == text.length() - 1) {
        return null;
      }
      var parsedIp = parseSafeContainerIpv4(text.substring(0, slash), false);
      if (parsedIp == null) {
        return null;
      }
      int prefix;
      try {
        prefix = Integer.parseInt(text.substring(slash + 1));
      } catch (NumberFormatException e) {
        return null;
      }
      if (prefix < 8 || prefix > 30) {
        return null;
      }
      var mask = ~((1 << (32 - prefix)) - 1);
      var gw = toInt(parsedIp);
      var net = gw & mask;
      var bcast = net | ~mask;
      return new BridgeSubnet(net, mask, gw, bcast, prefix);
    }

    boolean containsContainerIp(Inet4Address candidate) {
      var ip = toInt(candidate);
      return (ip & mask) == network && ip != gateway && ip != network && ip != broadcast;
    }

    private static int toInt(Inet4Address addr) {
      var b = addr.getAddress();
      return ((b[0] & 0xFF) << 24) | ((b[1] & 0xFF) << 16) | ((b[2] & 0xFF) << 8) | (b[3] & 0xFF);
    }
  }

  private IncusBridgeLeases() {}

  static Inet4Address parseSafeContainerIpv4(String raw, boolean allowLoopback) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var text = raw.strip();
    if (!text.matches("\\d{1,3}(?:\\.\\d{1,3}){3}")) {
      return null;
    }
    try {
      var addr = InetAddress.getByName(text);
      if (!(addr instanceof Inet4Address ipv4)) {
        return null;
      }
      if (ipv4.isAnyLocalAddress() || ipv4.isMulticastAddress() || ipv4.isLinkLocalAddress()) {
        return null;
      }
      if (!allowLoopback && (!ipv4.isSiteLocalAddress() || ipv4.isLoopbackAddress())) {
        return null;
      }
      return ipv4;
    } catch (IOException e) {
      return null;
    }
  }

  static String normalizeMac(String raw) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var lower = raw.strip().toLowerCase(Locale.ROOT);
    return MAC_ADDR.matcher(lower).matches() ? lower : null;
  }

  static Function<String, Optional<String>> resolver(
      ShellExec shell, String bridge, InstantSource clock) {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(bridge, "bridge");
    Objects.requireNonNull(clock, "clock");
    var subnetCache = new AtomicReference<CachedSubnet>();
    return containerName -> {
      try {
        var subnet = resolveBridgeSubnet(shell, bridge, clock, subnetCache);
        if (subnet == null) {
          return Optional.empty();
        }
        var macRes =
            shell.exec(
                List.of("incus", "config", "get", containerName, "volatile.eth0.hwaddr"),
                null,
                INCUS_CMD_TIMEOUT);
        var expectedMac = macRes.ok() ? normalizeMac(macRes.stdout()) : null;
        if (expectedMac == null) {
          return Optional.empty();
        }
        var leaseRes =
            shell.exec(
                List.of("incus", "network", "list-leases", bridge, "--format", "json"),
                null,
                INCUS_CMD_TIMEOUT);
        if (!leaseRes.ok() || Strings.isBlank(leaseRes.stdout())) {
          return Optional.empty();
        }
        return findAuthoritativeLease(leaseRes.stdout(), expectedMac, subnet);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        return Optional.empty();
      } catch (IOException | TimeoutException | IllegalArgumentException ignored) {
        return Optional.empty();
      }
    };
  }

  private static BridgeSubnet resolveBridgeSubnet(
      ShellExec shell, String bridge, InstantSource clock, AtomicReference<CachedSubnet> cache)
      throws IOException, InterruptedException, TimeoutException {
    var now = clock.instant();
    var existing = cache.get();
    if (existing != null && now.isBefore(existing.expiresAt())) {
      return existing.subnet();
    }
    var res =
        shell.exec(
            List.of("incus", "network", "get", bridge, "ipv4.address"), null, INCUS_CMD_TIMEOUT);
    var parsed = res.ok() ? BridgeSubnet.parse(res.stdout()) : null;
    var ttl = parsed != null ? SUBNET_CACHE_TTL : NEGATIVE_CACHE_TTL;
    cache.set(new CachedSubnet(parsed, now.plus(ttl)));
    return parsed;
  }

  /**
   * Finds the authoritative DHCP lease matching the container's host-assigned {@code hwaddr} inside
   * {@code subnet}, ignoring guest-supplied DHCP Option 12 {@code hostname}.
   */
  static Optional<String> findAuthoritativeLease(
      String leasesJson, String expectedMac, BridgeSubnet subnet) {
    var normalizedExpected = normalizeMac(expectedMac);
    if (normalizedExpected == null) {
      return Optional.empty();
    }
    var entries = YamlUtil.parseList(leasesJson);
    for (var entry : entries) {
      var hwaddr = entry.get("hwaddr") instanceof String s ? normalizeMac(s) : null;
      if (!normalizedExpected.equals(hwaddr)) {
        continue;
      }
      var type = entry.get("type");
      if (!"dynamic".equals(type) && !"static".equals(type)) {
        continue;
      }
      var address = entry.get("address") instanceof String s ? s.strip() : null;
      var parsed = parseSafeContainerIpv4(address, false);
      if (parsed != null && subnet.containsContainerIp(parsed)) {
        return Optional.of(parsed.getHostAddress());
      }
    }
    return Optional.empty();
  }
}
