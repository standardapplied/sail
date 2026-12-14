/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.IOException;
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
 * bounded pre-auth handshakes and timeouts, 15s Ping / 45s dead-peer reaping, JSON RPC dispatch and
 * binary stream multiplexing.
 */
public final class RunnerTunnelDoor implements AutoCloseable {

  public static final Duration DEFAULT_PING_INTERVAL = Duration.ofSeconds(15);
  public static final Duration DEFAULT_DEAD_PEER_TIMEOUT = Duration.ofSeconds(45);
  public static final Duration DEFAULT_HANDSHAKE_TIMEOUT = Duration.ofSeconds(10);
  public static final int DEFAULT_MAX_PRE_AUTH = 64;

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
    closeQuietly(serverChannel);
    if (pingThread != null) {
      pingThread.interrupt();
    }
    if (acceptThread != null) {
      acceptThread.interrupt();
    }
    registry.closeAll();
    for (var socket : openSockets) {
      closeQuietly(socket);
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
      closeQuietly(client);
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
      Thread.ofVirtual()
          .name("sail-runner-ping-send")
          .start(
              () -> {
                try {
                  session.sendPing(PING_PAYLOAD);
                } catch (IOException e) {
                  session.abort("ping-failed");
                }
              });
    }
  }

  private void handleConnection(SocketChannel socket) {
    var activeSession = new AtomicReference<RunnerSession>();
    var permitHeld = true;
    try (socket) {
      var rawSocket = socket.socket();
      rawSocket.setSoTimeout(handshakeTimeoutMs);
      var in = new BufferedInputStream(rawSocket.getInputStream());
      var out = new BufferedOutputStream(rawSocket.getOutputStream());
      var handshake = authenticateHandshake(in, out);
      if (handshake == null) {
        return;
      }
      var runner = handshake.runner();
      var candidate =
          new RunnerSession(
              runner,
              out,
              () -> closeQuietly(socket),
              clock,
              new RunnerTunnelCallbacks(store, registry));
      var upgraded =
          candidate.runUpgrade(
              () -> {
                var ok =
                    registry.activate(
                        candidate,
                        () ->
                            !closed.get()
                                && store
                                    .markOnline(
                                        runner.id(),
                                        runner.os(),
                                        runner.arch(),
                                        runner.capabilitiesJson(),
                                        runner.activeComputers())
                                    .isPresent());
                if (ok) {
                  activeSession.set(candidate);
                }
                return ok;
              },
              handshake.wsKey());
      if (!upgraded) {
        WebSocketHandshake.writeHttpError(
            out, closed.get() ? 503 : 401, closed.get() ? "Service Unavailable" : "Unauthorized");
        return;
      }
      rawSocket.setSoTimeout(0);
      handshakePermits.release();
      permitHeld = false;
      readLoop(in, candidate);
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      if (permitHeld) {
        handshakePermits.release();
      }
      openSockets.remove(socket);
      var session = activeSession.get();
      if (session != null) {
        session.close("disconnected");
        registry.deactivate(session);
      }
    }
  }

  private record Authenticated(RunnerStore.Runner runner, String wsKey) {}

  private Authenticated authenticateHandshake(BufferedInputStream in, BufferedOutputStream out)
      throws IOException {
    WebSocketHandshake.Request handshake;
    try {
      handshake = WebSocketHandshake.read(in);
    } catch (WebSocketHandshake.Rejected rejected) {
      WebSocketHandshake.writeHttpError(out, rejected.status(), rejected.reason());
      return null;
    }
    var runner = store.authenticate(handshake.bearerToken());
    if (runner.isEmpty()) {
      WebSocketHandshake.writeHttpError(out, 401, "Unauthorized");
      return null;
    }
    return new Authenticated(runner.get(), handshake.wsKey());
  }

  private void readLoop(BufferedInputStream in, RunnerSession session) {
    while (session.isOpen() && !closed.get()) {
      WebSocketCodec.Frame frame;
      try {
        frame = WebSocketCodec.readFrame(in, true, control -> handleControl(session, control));
      } catch (IOException e) {
        session.closeWithCode(1002, "protocol-error");
        return;
      }
      if (frame == null || frame.opcode() == WebSocketCodec.OP_CLOSE) {
        return;
      }
      try {
        if (frame.opcode() == WebSocketCodec.OP_TEXT) {
          session.handleText(frame.text());
        } else if (frame.opcode() == WebSocketCodec.OP_BINARY) {
          session.handleBinary(frame.payload());
        }
      } catch (RuntimeException malformed) {
        session.closeWithCode(1003, "invalid-payload");
        return;
      }
    }
  }

  private void handleControl(RunnerSession session, WebSocketCodec.Frame control)
      throws IOException {
    session.touch();
    if (control.opcode() == WebSocketCodec.OP_PING) {
      session.sendPong(control.payload());
    }
  }

  private static void closeQuietly(AutoCloseable resource) {
    if (resource == null) {
      return;
    }
    try {
      resource.close();
    } catch (Exception ignored) {
      var unused = ignored;
    }
  }
}
