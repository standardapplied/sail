/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.PushbackInputStream;
import java.net.InetSocketAddress;
import java.nio.channels.ClosedChannelException;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.time.Duration;
import java.time.InstantSource;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Pure-JDK {@link ServerSocketChannel} + virtual-thread WebSocket door accepting outbound runner
 * reverse tunnels on {@code GET /v1/runner/connect} with {@code Authorization: Bearer} credentials,
 * optional {@code SAILPT10} raw terminal/files ticket demuxing on the same listener, bounded
 * pre-auth handshakes and timeouts, 15s Ping / 45s dead-peer reaping, bidirectional JSON RPC
 * dispatch, and binary stream multiplexing.
 */
public final class RunnerTunnelDoor implements AutoCloseable {

  /** Optional handler invoked when an incoming TCP connection starts with {@code SAIL} magic. */
  @FunctionalInterface
  public interface RawProtocolHandler {
    void handle(SocketChannel socket, InputStream in, OutputStream out) throws IOException;
  }

  /**
   * Optional pre-auth rate limiter invoked before runner authentication or terminal WebSocket
   * upgrade. Returns {@code 0} when permitted or the integer {@code Retry-After} delay in seconds.
   */
  @FunctionalInterface
  public interface PreAuthRateLimiter {
    long tryAcquire(InetSocketAddress remote, String xForwardedFor, String cfConnectingIp);
  }

  public static final Duration DEFAULT_PING_INTERVAL = Duration.ofSeconds(15);
  public static final Duration DEFAULT_DEAD_PEER_TIMEOUT = Duration.ofSeconds(45);
  public static final Duration DEFAULT_HANDSHAKE_TIMEOUT = Duration.ofSeconds(10);
  public static final int DEFAULT_MAX_PRE_AUTH = 256;

  private static final InstantSource SYSTEM_CLOCK = InstantSource.system();
  private static final byte[] PING_PAYLOAD = new byte[] {'s', 'a', 'i', 'l'};

  private final InetSocketAddress bindAddress;
  private final RunnerStore store;
  private final RunnerRegistry registry;
  private final Duration pingInterval;
  private final Duration deadPeerTimeout;
  private final int handshakeTimeoutMs;
  private final Semaphore handshakePermits;
  private final InstantSource clock;
  private final AtomicReference<RawProtocolHandler> rawHandler = new AtomicReference<>();
  private final AtomicReference<TerminalWebSocketBridge> terminalBridge = new AtomicReference<>();
  private final AtomicReference<PreAuthRateLimiter> preAuthRateLimiter = new AtomicReference<>();
  private final AtomicReference<PreAuthRateLimiter> terminalWsRateLimiter = new AtomicReference<>();
  private final Set<SocketChannel> openSockets = ConcurrentHashMap.newKeySet();
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private volatile ServerSocketChannel serverChannel;
  private volatile Thread acceptThread;
  private volatile Thread pingThread;

  public RunnerTunnelDoor(
      InetSocketAddress bindAddress, RunnerStore store, RunnerRegistry registry) {
    this(
        bindAddress,
        store,
        registry,
        DEFAULT_PING_INTERVAL,
        DEFAULT_DEAD_PEER_TIMEOUT,
        DEFAULT_HANDSHAKE_TIMEOUT,
        DEFAULT_MAX_PRE_AUTH,
        SYSTEM_CLOCK);
  }

  public RunnerTunnelDoor(
      InetSocketAddress bindAddress,
      RunnerStore store,
      RunnerRegistry registry,
      Duration pingInterval,
      Duration deadPeerTimeout,
      Duration handshakeTimeout,
      int maxPreAuth,
      InstantSource clock) {
    this.bindAddress = Objects.requireNonNull(bindAddress, "bindAddress");
    this.store = Objects.requireNonNull(store, "store");
    this.registry = Objects.requireNonNull(registry, "registry");
    this.pingInterval = Objects.requireNonNull(pingInterval, "pingInterval");
    this.deadPeerTimeout = Objects.requireNonNull(deadPeerTimeout, "deadPeerTimeout");
    this.handshakeTimeoutMs =
        Math.max(1, (int) Math.min(Integer.MAX_VALUE, handshakeTimeout.toMillis()));
    this.handshakePermits = new Semaphore(Math.max(1, maxPreAuth));
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  public void setRawProtocolHandler(RawProtocolHandler handler) {
    rawHandler.set(handler);
  }

  public void setTerminalBridge(TerminalWebSocketBridge bridge) {
    terminalBridge.set(bridge);
  }

  public void setPreAuthRateLimiter(PreAuthRateLimiter limiter) {
    preAuthRateLimiter.set(limiter);
  }

  /**
   * Optional dedicated pre-auth rate limiter for {@code GET /v1/terminal/ws} upgrades; falls back
   * to {@link #setPreAuthRateLimiter} when unset.
   */
  public void setTerminalWsRateLimiter(PreAuthRateLimiter limiter) {
    terminalWsRateLimiter.set(limiter);
  }

  public void start() throws IOException {
    var channel = ServerSocketChannel.open();
    channel.bind(bindAddress);
    this.serverChannel = channel;
    this.acceptThread = Thread.ofVirtual().name("sail-runner-door").start(this::acceptLoop);
    this.pingThread = Thread.ofVirtual().name("sail-runner-ping").start(this::pingLoop);
  }

  public int port() throws IOException {
    var channel = serverChannel;
    if (channel == null) {
      throw new IllegalStateException("RunnerTunnelDoor is not started.");
    }
    return ((InetSocketAddress) channel.getLocalAddress()).getPort();
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    RunnerTunnelConnection.closeQuietly(serverChannel);
    if (pingThread != null) {
      pingThread.interrupt();
    }
    if (acceptThread != null) {
      acceptThread.interrupt();
    }
    registry.closeAll();
    var bridge = terminalBridge.get();
    if (bridge != null) {
      bridge.closeAll();
    }
    for (var socket : openSockets) {
      RunnerTunnelConnection.closeQuietly(socket);
    }
  }

  private void acceptLoop() {
    while (!closed.get()) {
      try {
        var client = serverChannel.accept();
        if (client != null) {
          acceptClient(client);
        }
      } catch (ClosedChannelException e) {
        break;
      } catch (IOException e) {
        if (closed.get()) {
          break;
        }
      }
    }
  }

  private void acceptClient(SocketChannel client) {
    openSockets.add(client);
    if (closed.get()) {
      openSockets.remove(client);
      RunnerTunnelConnection.closeQuietly(client);
      return;
    }
    if (!handshakePermits.tryAcquire()) {
      rejectBusy(client);
      return;
    }
    Thread.ofVirtual().name("sail-runner-conn").start(() -> handleConnection(client));
  }

  private void rejectBusy(SocketChannel client) {
    Thread.ofVirtual()
        .name("sail-runner-busy")
        .start(
            () -> {
              try (client) {
                var raw = client.socket();
                raw.setSoTimeout(1000);
                WebSocketHandshake.writeHttpError(
                    raw.getOutputStream(), 503, "Service Unavailable");
              } catch (IOException ignored) {
                var unused = ignored;
              } finally {
                openSockets.remove(client);
              }
            });
  }

  private void pingLoop() {
    var sleepMs = Math.max(5L, pingInterval.toMillis());
    while (!closed.get()) {
      try {
        Thread.sleep(sleepMs);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        break;
      }
      reapAndPing();
    }
  }

  void reapAndPing() {
    for (var session : registry.activeSessions()) {
      if (session.isStale(deadPeerTimeout)) {
        session.abort("dead-peer");
        continue;
      }
      if (!session.tryBeginPing()) {
        continue;
      }
      Thread.ofVirtual()
          .name("sail-runner-ping-send")
          .start(
              () -> {
                try {
                  session.sendPing(PING_PAYLOAD);
                } catch (IOException e) {
                  session.abort("ping-failed");
                } finally {
                  session.endPing();
                }
              });
    }
    var bridge = terminalBridge.get();
    if (bridge != null) {
      bridge.reapAndPing(deadPeerTimeout, PING_PAYLOAD);
    }
  }

  private void handleConnection(SocketChannel socket) {
    var activeSession = new AtomicReference<RunnerSession>();
    var permitHeld = new AtomicBoolean(true);
    try (socket) {
      var rawSocket = socket.socket();
      rawSocket.setSoTimeout(handshakeTimeoutMs);
      var remote = socket.getRemoteAddress() instanceof InetSocketAddress isa ? isa : null;
      var in = new PushbackInputStream(new BufferedInputStream(rawSocket.getInputStream()), 4);
      var out = new BufferedOutputStream(rawSocket.getOutputStream());
      if (RunnerTunnelConnection.tryHandleRaw(
          rawHandler.get(),
          preAuthRateLimiter.get(),
          socket,
          remote,
          in,
          out,
          () -> releasePermit(permitHeld))) {
        return;
      }
      var bridge = terminalBridge.get();
      var deadlineNanos = System.nanoTime() + handshakeTimeoutMs * 1_000_000L;
      var handshake =
          RunnerTunnelConnection.readHandshake(
              in,
              out,
              bridge != null,
              deadlineNanos,
              ms -> {
                try {
                  rawSocket.setSoTimeout(ms);
                } catch (IOException ignored) {
                  var unused = ignored;
                }
              });
      if (handshake == null) {
        return;
      }
      var isTerminalWs =
          WebSocketHandshake.TERMINAL_WS_PATH.equals(handshake.rawTarget()) && bridge != null;
      var limiter =
          isTerminalWs && terminalWsRateLimiter.get() != null
              ? terminalWsRateLimiter.get()
              : preAuthRateLimiter.get();
      if (RunnerTunnelConnection.isRateLimited(limiter, out, remote, handshake)) {
        return;
      }
      if (isTerminalWs) {
        bridge.acceptUpgrade(
            socket,
            in,
            out,
            handshake.wsKey(),
            clock,
            closed::get,
            () -> releasePermit(permitHeld));
        return;
      }
      RunnerTunnelConnection.serveRunner(
          socket,
          in,
          out,
          handshake,
          store,
          registry,
          clock,
          closed::get,
          activeSession,
          () -> releasePermit(permitHeld),
          () -> RunnerTunnelConnection.closeQuietly(socket));
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      releasePermit(permitHeld);
      openSockets.remove(socket);
      var session = activeSession.get();
      if (session != null) {
        session.close("disconnected");
        registry.deactivate(session);
      }
    }
  }

  private void releasePermit(AtomicBoolean permitHeld) {
    if (permitHeld.compareAndSet(true, false)) {
      handshakePermits.release();
    }
  }
}
