/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.PortalPorts;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Function;

/**
 * High-speed {@link PortalDialer} that connects directly over TCP to a container's authoritative
 * {@code incusbr0} DHCP lease IPv4 address (verified via {@link IncusBridgeLeases}), eliminating
 * the 50–150 ms {@code incus exec python3} spawn cost per request while transparently falling back
 * to {@link IncusPortalDialer} for services bound strictly to {@code 127.0.0.1} inside the
 * container.
 */
public final class DirectContainerDialer implements PortalDialer {

  private static final String DEFAULT_BRIDGE = "incusbr0";
  private static final Duration IP_CACHE_TTL = Duration.ofSeconds(5);
  private static final Duration NEGATIVE_CACHE_TTL = Duration.ofSeconds(5);
  private static final int MAX_CACHED_CONTAINERS = 256;
  private static final int DIRECT_CONNECT_TIMEOUT_MS = 800;

  private record CachedIp(Inet4Address address, Instant expiresAt) {}

  private final Function<String, Optional<String>> ipResolver;
  private final PortalDialer fallback;
  private final InstantSource clock;
  private final int connectTimeoutMs;
  private final boolean allowLoopbackForTest;
  private final Map<String, CachedIp> ipCache = new ConcurrentHashMap<>();

  public DirectContainerDialer(ShellExec shell, PortalDialer fallback, InstantSource clock) {
    this(
        IncusBridgeLeases.resolver(shell, DEFAULT_BRIDGE, clock),
        fallback,
        clock,
        DIRECT_CONNECT_TIMEOUT_MS,
        false);
  }

  DirectContainerDialer(
      Function<String, Optional<String>> ipResolver,
      PortalDialer fallback,
      InstantSource clock,
      int connectTimeoutMs,
      boolean allowLoopbackForTest) {
    this.ipResolver = Objects.requireNonNull(ipResolver, "ipResolver");
    this.fallback = Objects.requireNonNull(fallback, "fallback");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.connectTimeoutMs = connectTimeoutMs;
    this.allowLoopbackForTest = allowLoopbackForTest;
  }

  @Override
  public Connection dial(String containerName, int port) throws IOException {
    NameValidator.requireValidProjectName(containerName);
    PortalPorts.requireAllowed(port);
    var directIp = resolveContainerIp(containerName);
    if (directIp != null) {
      try {
        return openDirectSocket(directIp, port);
      } catch (IOException directFailed) {
        ipCache.remove(containerName);
      }
    }
    return fallback.dial(containerName, port);
  }

  @Override
  public void evict(String containerName) {
    if (containerName != null) {
      ipCache.remove(containerName);
    }
  }

  private Inet4Address resolveContainerIp(String containerName) {
    var now = clock.instant();
    var cached = ipCache.get(containerName);
    if (cached != null && now.isBefore(cached.expiresAt())) {
      return cached.address();
    }
    if (cached != null) {
      ipCache.remove(containerName, cached);
    }
    var raw = ipResolver.apply(containerName).orElse(null);
    var parsed = IncusBridgeLeases.parseSafeContainerIpv4(raw, allowLoopbackForTest);
    evictOldestIfFull(now);
    if (parsed == null) {
      ipCache.put(containerName, new CachedIp(null, now.plus(NEGATIVE_CACHE_TTL)));
      return null;
    }
    ipCache.put(containerName, new CachedIp(parsed, now.plus(IP_CACHE_TTL)));
    return parsed;
  }

  private void evictOldestIfFull(Instant now) {
    if (ipCache.size() < MAX_CACHED_CONTAINERS) {
      return;
    }
    ipCache.entrySet().removeIf(e -> !now.isBefore(e.getValue().expiresAt()));
    if (ipCache.size() < MAX_CACHED_CONTAINERS) {
      return;
    }
    String oldestKey = null;
    Instant oldestExpiry = null;
    for (var entry : ipCache.entrySet()) {
      if (oldestExpiry == null || entry.getValue().expiresAt().isBefore(oldestExpiry)) {
        oldestExpiry = entry.getValue().expiresAt();
        oldestKey = entry.getKey();
      }
    }
    if (oldestKey != null) {
      ipCache.remove(oldestKey);
    }
  }

  private SocketConnection openDirectSocket(Inet4Address ip, int port) throws IOException {
    var socket = new Socket();
    try {
      socket.connect(new InetSocketAddress(ip, port), connectTimeoutMs);
      socket.setTcpNoDelay(true);
      socket.setKeepAlive(true);
      return new SocketConnection(socket);
    } catch (IOException e) {
      try {
        socket.close();
      } catch (IOException suppressed) {
        e.addSuppressed(suppressed);
      }
      throw e;
    }
  }

  static final class SocketConnection implements Connection {

    private final Socket socket;
    private final InputStream in;
    private final OutputStream out;

    SocketConnection(Socket socket) throws IOException {
      this.socket = socket;
      this.in = socket.getInputStream();
      this.out = socket.getOutputStream();
    }

    @Override
    public InputStream input() {
      return in;
    }

    @Override
    public OutputStream output() {
      return out;
    }

    @Override
    public boolean isPoolable() {
      return !socket.isClosed() && socket.isConnected() && !socket.isInputShutdown();
    }

    @Override
    public void close() throws IOException {
      socket.close();
    }
  }
}
