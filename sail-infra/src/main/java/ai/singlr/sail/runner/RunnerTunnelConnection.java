/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.store.RunnerStore;
import java.io.BufferedOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.PushbackInputStream;
import java.nio.channels.SocketChannel;
import java.util.function.BooleanSupplier;

/**
 * Per-connection handshake, protocol peek, and WebSocket frame loop for {@link RunnerTunnelDoor}.
 */
final class RunnerTunnelConnection {

  private static final byte[] SAIL_PREFIX = new byte[] {'S', 'A', 'I', 'L'};

  record Authenticated(RunnerStore.Runner runner, String wsKey) {}

  private RunnerTunnelConnection() {}

  static WebSocketHandshake.Request readHandshake(
      InputStream in,
      BufferedOutputStream out,
      boolean allowTerminalPath,
      long deadlineNanos,
      java.util.function.IntConsumer setTimeoutMs)
      throws IOException {
    var boundedIn =
        new InputStream() {
          @Override
          public int read() throws IOException {
            var remainingMs = (deadlineNanos - System.nanoTime()) / 1_000_000L;
            if (remainingMs <= 0L) {
              throw new java.net.SocketTimeoutException("WebSocket handshake exceeded deadline.");
            }
            setTimeoutMs.accept((int) Math.min(Integer.MAX_VALUE, Math.max(1L, remainingMs)));
            return in.read();
          }
        };
    try {
      return WebSocketHandshake.read(boundedIn, allowTerminalPath);
    } catch (WebSocketHandshake.Rejected rejected) {
      WebSocketHandshake.writeHttpError(out, rejected.status(), rejected.reason());
      return null;
    }
  }

  static void serveRunner(
      SocketChannel socket,
      InputStream in,
      BufferedOutputStream out,
      WebSocketHandshake.Request handshake,
      RunnerStore store,
      RunnerRegistry registry,
      java.time.InstantSource clock,
      BooleanSupplier isClosed,
      java.util.concurrent.atomic.AtomicReference<RunnerSession> activeSession,
      Runnable releasePermit,
      Runnable closeSocket)
      throws IOException {
    var authenticated = authenticateRunner(store, handshake, out);
    if (authenticated == null) {
      return;
    }
    var runner = authenticated.runner();
    var candidate =
        new RunnerSession(
            runner, out, closeSocket, clock, new RunnerTunnelCallbacks(store, registry));
    var upgraded =
        candidate.runUpgrade(
            () -> {
              var ok =
                  registry.activate(
                      candidate,
                      () ->
                          !isClosed.getAsBoolean()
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
            authenticated.wsKey());
    if (!upgraded) {
      WebSocketHandshake.writeHttpError(
          out,
          isClosed.getAsBoolean() ? 503 : 401,
          isClosed.getAsBoolean() ? "Service Unavailable" : "Unauthorized");
      return;
    }
    socket.socket().setSoTimeout(0);
    releasePermit.run();
    readLoop(in, candidate, isClosed);
  }

  static boolean isRateLimited(
      RunnerTunnelDoor.PreAuthRateLimiter limiter,
      BufferedOutputStream out,
      java.net.InetSocketAddress remote,
      WebSocketHandshake.Request handshake)
      throws IOException {
    if (limiter == null) {
      return false;
    }
    var retryAfter =
        limiter.tryAcquire(remote, handshake.xForwardedFor(), handshake.cfConnectingIp());
    if (retryAfter <= 0L) {
      return false;
    }
    WebSocketHandshake.writeHttpError(out, 429, "Too Many Requests", retryAfter);
    return true;
  }

  static boolean tryHandleRaw(
      RunnerTunnelDoor.RawProtocolHandler rawProtocol,
      RunnerTunnelDoor.PreAuthRateLimiter limiter,
      SocketChannel socket,
      java.net.InetSocketAddress remote,
      PushbackInputStream in,
      BufferedOutputStream out,
      Runnable releasePermit)
      throws IOException {
    if (rawProtocol == null || !peekMatchesSailPrefix(in)) {
      return false;
    }
    if (limiter != null && limiter.tryAcquire(remote, null, null) > 0L) {
      return true;
    }
    releasePermit.run();
    rawProtocol.handle(socket, in, out);
    return true;
  }

  static Authenticated authenticateRunner(
      RunnerStore store, WebSocketHandshake.Request handshake, BufferedOutputStream out)
      throws IOException {
    var runner = store.authenticate(handshake.bearerToken());
    if (runner.isEmpty()) {
      WebSocketHandshake.writeHttpError(out, 401, "Unauthorized");
      return null;
    }
    return new Authenticated(runner.get(), handshake.wsKey());
  }

  static void readLoop(InputStream in, RunnerSession session, BooleanSupplier isClosed) {
    while (session.isOpen() && !isClosed.getAsBoolean()) {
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

  static boolean peekMatchesSailPrefix(PushbackInputStream in) throws IOException {
    var buf = new byte[SAIL_PREFIX.length];
    var read = 0;
    while (read < buf.length) {
      var n = in.read(buf, read, buf.length - read);
      if (n < 0) {
        if (read > 0) {
          in.unread(buf, 0, read);
        }
        return false;
      }
      read += n;
    }
    in.unread(buf, 0, read);
    for (int i = 0; i < SAIL_PREFIX.length; i++) {
      if (buf[i] != SAIL_PREFIX[i]) {
        return false;
      }
    }
    return true;
  }

  static void closeQuietly(AutoCloseable resource) {
    if (resource == null) {
      return;
    }
    try {
      resource.close();
    } catch (Exception ignored) {
      var unused = ignored;
    }
  }

  private static void handleControl(RunnerSession session, WebSocketCodec.Frame control)
      throws IOException {
    session.touch();
    if (control.opcode() == WebSocketCodec.OP_PING) {
      session.sendPong(control.payload());
    }
  }
}
