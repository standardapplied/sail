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
import java.util.function.BooleanSupplier;

/**
 * Per-connection handshake, protocol peek, and WebSocket frame loop for {@link RunnerTunnelDoor}.
 */
final class RunnerTunnelConnection {

  private static final byte[] SAIL_PREFIX = new byte[] {'S', 'A', 'I', 'L'};

  record Authenticated(RunnerStore.Runner runner, String wsKey) {}

  private RunnerTunnelConnection() {}

  static Authenticated authenticateHandshake(
      RunnerStore store, InputStream in, BufferedOutputStream out) throws IOException {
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

  private static void handleControl(RunnerSession session, WebSocketCodec.Frame control)
      throws IOException {
    session.touch();
    if (control.opcode() == WebSocketCodec.OP_PING) {
      session.sendPong(control.payload());
    }
  }
}
