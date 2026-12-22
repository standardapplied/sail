/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.StandardSocketOptions;
import java.nio.channels.Channels;
import java.nio.channels.SocketChannel;
import java.nio.channels.WritableByteChannel;
import java.time.Duration;
import java.time.InstantSource;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.function.BooleanSupplier;

/**
 * Bridges RFC 6455 binary WebSocket connections on {@code GET /v1/terminal/ws} speaking the {@code
 * SAILPT10} protocol to either:
 *
 * <ul>
 *   <li>{@link RemoteTerminalRelay} when the {@code Hello(ticket)} token starts with {@code rt-},
 *       tunneling over {@link RunnerStreamMux} to an outbound runner without exposing runner ports.
 *   <li>The local box's {@code sail-pty-host} TCP door ({@code listen.terminal}) for all other
 *       tickets, keeping the box's terminal port strictly on loopback/private interfaces and
 *       bounding concurrent pre-admission loopback dials below {@code PtyTcpDoor.PER_PEER}.
 * </ul>
 *
 * <p>Every bridged session registers with {@link RunnerTunnelDoor}'s ping/reap loop so RFC 6455
 * PING frames keep long-lived idle terminals alive well beneath Cloudflare Tunnel's 100 s idle
 * timeout while enforcing a hard wall-clock admission deadline and reaping dead peers promptly.
 */
public final class TerminalWebSocketBridge {

  private static final int TICKET_FRAME_LIMIT = 256;
  private static final int DEFAULT_UNTICKETED_TIMEOUT_MS = 5000;
  private static final int LOCAL_CONNECT_TIMEOUT_MS = 5000;
  private static final int MAX_LOCAL_PRE_AUTH_DIALS = 4;
  private static final int DEFAULT_MAX_PRE_TICKET_SESSIONS = 256;
  private static final int BUFFER_BYTES = 16 * 1024;

  private final RemoteTerminalRelay remoteRelay;
  private final InetSocketAddress localTerminalAddress;
  private final long unticketedTimeoutMs;
  private final Semaphore preTicketPermits;
  private final Semaphore localDialPermits = new Semaphore(MAX_LOCAL_PRE_AUTH_DIALS);
  private final Set<TerminalWsSession> activeSessions = ConcurrentHashMap.newKeySet();

  public TerminalWebSocketBridge(
      RemoteTerminalRelay remoteRelay, InetSocketAddress localTerminalAddress) {
    this(
        remoteRelay,
        localTerminalAddress,
        DEFAULT_UNTICKETED_TIMEOUT_MS,
        DEFAULT_MAX_PRE_TICKET_SESSIONS);
  }

  TerminalWebSocketBridge(
      RemoteTerminalRelay remoteRelay,
      InetSocketAddress localTerminalAddress,
      long unticketedTimeoutMs) {
    this(remoteRelay, localTerminalAddress, unticketedTimeoutMs, DEFAULT_MAX_PRE_TICKET_SESSIONS);
  }

  TerminalWebSocketBridge(
      RemoteTerminalRelay remoteRelay,
      InetSocketAddress localTerminalAddress,
      long unticketedTimeoutMs,
      int maxPreTicketSessions) {
    this.remoteRelay = remoteRelay;
    this.localTerminalAddress = localTerminalAddress;
    this.unticketedTimeoutMs = Math.max(50L, unticketedTimeoutMs);
    this.preTicketPermits = new Semaphore(Math.max(1, maxPreTicketSessions));
  }

  /** Returns whether any active session is currently blocked waiting to read WebSocket frames. */
  boolean hasWaitingReader() {
    for (var terminal : activeSessions) {
      if (terminal.isWaitingForRead()) {
        return true;
      }
    }
    return false;
  }

  /** Pings active terminal sessions and reaps any that expired pre-admission or went stale. */
  void reapAndPing(Duration deadPeerTimeout, byte[] pingPayload) {
    var nowNanos = System.nanoTime();
    for (var terminal : activeSessions) {
      if (terminal.isAdmissionExpired(nowNanos) || terminal.isStale(deadPeerTimeout)) {
        terminal.abort();
        continue;
      }
      if (!terminal.tryBeginPing()) {
        continue;
      }
      Thread.ofVirtual()
          .name("sail-terminal-ping-send")
          .start(
              () -> {
                try {
                  terminal.sendPing(pingPayload);
                } catch (IOException e) {
                  terminal.abort();
                } finally {
                  terminal.endPing();
                }
              });
    }
  }

  /** Aborts every active terminal WebSocket session on door shutdown. */
  void closeAll() {
    for (var terminal : activeSessions) {
      terminal.abort();
    }
  }

  /**
   * Upgrades {@code socket} to RFC 6455 and serves {@code SAILPT10} until disconnect. Releases the
   * door's shared HTTP handshake permit immediately after acquiring the bridge's own pre-ticket
   * permit so unticketed {@code /v1/terminal/ws} connections can never starve {@code
   * /v1/runner/connect} or raw {@code SAIL} TCP demuxing.
   */
  void acceptUpgrade(
      SocketChannel socket,
      InputStream rawIn,
      OutputStream rawOut,
      String wsKey,
      InstantSource clock,
      BooleanSupplier isClosed,
      Runnable releaseDoorPermit)
      throws IOException {
    if (isClosed.getAsBoolean() || !preTicketPermits.tryAcquire()) {
      WebSocketHandshake.writeHttpError(rawOut, 503, "Service Unavailable");
      return;
    }
    releaseDoorPermit.run();
    var preTicketHeld = new java.util.concurrent.atomic.AtomicBoolean(true);
    Runnable releasePreTicket =
        () -> {
          if (preTicketHeld.compareAndSet(true, false)) {
            preTicketPermits.release();
          }
        };
    try {
      if (isClosed.getAsBoolean()) {
        WebSocketHandshake.writeHttpError(rawOut, 503, "Service Unavailable");
        return;
      }
      WebSocketHandshake.writeSwitchingProtocols(rawOut, wsKey);
      var deadlineNanos = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(unticketedTimeoutMs);
      var session = new TerminalWsSession(rawOut, () -> closeQuietly(socket), clock, deadlineNanos);
      activeSessions.add(session);
      try {
        if (isClosed.getAsBoolean()) {
          session.abort();
          return;
        }
        serve(socket, rawIn, session, releasePreTicket);
      } finally {
        activeSessions.remove(session);
        session.abort();
      }
    } finally {
      releasePreTicket.run();
    }
  }

  private void serve(
      SocketChannel socket, InputStream rawIn, TerminalWsSession session, Runnable releasePermit)
      throws IOException {
    var rawSocket = socket.socket();
    rawSocket.setSoTimeout((int) Math.min(Integer.MAX_VALUE, unticketedTimeoutMs));
    try {
      socket.setOption(StandardSocketOptions.TCP_NODELAY, true);
    } catch (IOException | UnsupportedOperationException ignored) {
      var unused = ignored;
    }
    var wsIn = session.inputStream(rawIn, rawSocket);
    var wsOut = session.outputStream();
    var rbc = Channels.newChannel(wsIn);
    var wbc = session.writableChannel(wsOut);
    String presented;
    try {
      PtyWire.handshake(rbc, wbc);
      if (!(PtyWire.read(rbc, TICKET_FRAME_LIMIT) instanceof PtyMessage.Hello(var token))) {
        session.closeWithCode(1002, "expected-hello");
        return;
      }
      presented = token;
    } catch (IOException protocolErr) {
      session.closeWithCode(1002, "protocol-error");
      return;
    }
    Runnable onAdmitted =
        () -> {
          session.markAdmitted();
          clearTimeoutQuietly(rawSocket);
          releasePermit.run();
        };
    if (presented.startsWith("rt-")) {
      if (remoteRelay == null) {
        PtyWire.write(wbc, new PtyMessage.Err("Remote terminal relay is unavailable."));
        session.closeWithCode(1000, "");
        return;
      }
      remoteRelay.bridgeTicket(presented, wsIn, wsOut, wbc, onAdmitted, session::abort);
      session.closeWithCode(1000, "");
      return;
    }
    if (localTerminalAddress != null) {
      bridgeLocal(presented, wsIn, wsOut, wbc, session, onAdmitted);
      session.closeWithCode(1000, "");
      return;
    }
    PtyWire.write(wbc, new PtyMessage.Err("Invalid or expired terminal ticket."));
    session.closeWithCode(1000, "");
  }

  private void bridgeLocal(
      String presented,
      InputStream wsIn,
      OutputStream wsOut,
      WritableByteChannel wbc,
      TerminalWsSession session,
      Runnable onAdmitted)
      throws IOException {
    if (!tryAcquireLocalDialPermit()) {
      PtyWire.write(wbc, new PtyMessage.Err("Local terminal host is busy; retry shortly."));
      return;
    }
    var dialPermitHeld = true;
    try (var local = SocketChannel.open()) {
      try {
        local.socket().connect(localTerminalAddress, LOCAL_CONNECT_TIMEOUT_MS);
        local.socket().setSoTimeout((int) Math.min(Integer.MAX_VALUE, unticketedTimeoutMs));
        try {
          local.setOption(StandardSocketOptions.TCP_NODELAY, true);
        } catch (IOException | UnsupportedOperationException ignored) {
          var unused = ignored;
        }
        PtyWire.handshake(local, local);
        PtyWire.write(local, new PtyMessage.Hello(presented));
        local.socket().setSoTimeout(0);
      } finally {
        localDialPermits.release();
        dialPermitHeld = false;
      }
      onAdmitted.run();
      var localIn = local.socket().getInputStream();
      var localOut = local.socket().getOutputStream();
      var wsToLocal =
          Thread.ofVirtual()
              .name("sail-pty-ws-to-local")
              .start(() -> pump(wsIn, localOut, () -> closeQuietly(local)));
      try {
        pump(localIn, wsOut, () -> closeQuietly(local));
      } finally {
        closeQuietly(local);
        session.closeWithCode(1000, "");
        try {
          wsToLocal.join(1000);
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
        }
      }
    } catch (IOException unreachable) {
      if (dialPermitHeld) {
        localDialPermits.release();
      }
      PtyWire.write(
          wbc,
          new PtyMessage.Err("Could not reach local terminal host: " + unreachable.getMessage()));
    }
  }

  private boolean tryAcquireLocalDialPermit() {
    try {
      return localDialPermits.tryAcquire(unticketedTimeoutMs, TimeUnit.MILLISECONDS);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return false;
    }
  }

  private static void pump(InputStream in, OutputStream out, Runnable onExit) {
    try {
      var buf = new byte[BUFFER_BYTES];
      int n;
      while ((n = in.read(buf)) != -1) {
        out.write(buf, 0, n);
        out.flush();
      }
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      onExit.run();
    }
  }

  private static void clearTimeoutQuietly(Socket socket) {
    try {
      socket.setSoTimeout(0);
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static void closeQuietly(SocketChannel channel) {
    try {
      channel.close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
