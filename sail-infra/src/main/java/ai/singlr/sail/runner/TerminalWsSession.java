/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.channels.WritableByteChannel;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Per-connection RFC 6455 binary WebSocket state and stream adapters for {@link
 * TerminalWebSocketBridge}. Enforces a hard wall-clock admission deadline, a small pre-ticket frame
 * cap, bounded pre-ticket control frames, non-blocking WS Close handshakes, and unconditional
 * socket teardown on {@link #abort()}.
 */
final class TerminalWsSession {

  static final int PRE_TICKET_MAX_FRAME_BYTES = 1024;
  static final int MAX_PRE_TICKET_IGNORED_FRAMES = 4;
  private static final int MAX_WS_CHUNK_BYTES = 64 * 1024;
  private static final long CLOSE_FRAME_TIMEOUT_MS = 500L;

  private final OutputStream rawOut;
  private final Runnable closeSocket;
  private final InstantSource clock;
  private final Object writeLock = new Object();
  private final AtomicBoolean closing = new AtomicBoolean(false);
  private final AtomicBoolean pingInFlight = new AtomicBoolean(false);
  private volatile long admissionDeadlineNanos;
  private volatile Instant readWaitSince;

  TerminalWsSession(
      OutputStream rawOut, Runnable closeSocket, InstantSource clock, long admissionDeadlineNanos) {
    this.rawOut = Objects.requireNonNull(rawOut, "rawOut");
    this.closeSocket = Objects.requireNonNull(closeSocket, "closeSocket");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.admissionDeadlineNanos = admissionDeadlineNanos;
  }

  void markAdmitted() {
    admissionDeadlineNanos = 0L;
  }

  boolean isAdmitted() {
    return admissionDeadlineNanos == 0L;
  }

  long admissionDeadlineNanos() {
    return admissionDeadlineNanos;
  }

  boolean isAdmissionExpired(long nowNanos) {
    var deadline = admissionDeadlineNanos;
    return deadline != 0L && nowNanos > deadline;
  }

  void beginReadWait() {
    readWaitSince = clock.instant();
  }

  void touchReadWait() {
    readWaitSince = clock.instant();
  }

  void endReadWait() {
    readWaitSince = null;
  }

  boolean isWaitingForRead() {
    return readWaitSince != null;
  }

  /**
   * Returns {@code true} only when the bridge is actively waiting to read from the WebSocket client
   * and no inbound frame or control reply has arrived within {@code deadPeerTimeout}. When the
   * client-to-host pump is blocked writing downstream (back-pressured), {@code readWaitSince} is
   * {@code null} so a live, back-pressured tunnel is never mistakenly reaped.
   */
  boolean isStale(Duration deadPeerTimeout) {
    var since = readWaitSince;
    return since != null && Duration.between(since, clock.instant()).compareTo(deadPeerTimeout) > 0;
  }

  boolean tryBeginPing() {
    return !closing.get() && pingInFlight.compareAndSet(false, true);
  }

  void endPing() {
    pingInFlight.set(false);
  }

  void sendPing(byte[] payload) throws IOException {
    synchronized (writeLock) {
      if (closing.get()) {
        return;
      }
      WebSocketCodec.writePing(rawOut, payload);
    }
  }

  void sendPong(byte[] payload) throws IOException {
    synchronized (writeLock) {
      if (closing.get()) {
        return;
      }
      WebSocketCodec.writePong(rawOut, payload);
    }
  }

  void sendBinary(byte[] data, int off, int len) throws IOException {
    var cursor = off;
    var remaining = len;
    while (remaining > 0) {
      var chunkLen = Math.min(remaining, MAX_WS_CHUNK_BYTES);
      var chunk = new byte[chunkLen];
      System.arraycopy(data, cursor, chunk, 0, chunkLen);
      synchronized (writeLock) {
        if (closing.get()) {
          throw new IOException("Terminal WebSocket session closed.");
        }
        WebSocketCodec.writeBinary(rawOut, chunk);
      }
      cursor += chunkLen;
      remaining -= chunkLen;
    }
  }

  /**
   * Sends a best-effort RFC 6455 Close frame with a bounded timeout so a stalled peer can never pin
   * the connection thread, then closes the underlying socket unconditionally.
   */
  void closeWithCode(int code, String reason) {
    if (closing.compareAndSet(false, true)) {
      var sender =
          Thread.ofVirtual()
              .name("sail-terminal-ws-close")
              .start(
                  () -> {
                    synchronized (writeLock) {
                      try {
                        WebSocketCodec.writeClose(rawOut, code, reason);
                      } catch (IOException ignored) {
                        var unused = ignored;
                      }
                    }
                  });
      try {
        sender.join(CLOSE_FRAME_TIMEOUT_MS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
    closeSocket.run();
  }

  /** Immediately tears down the underlying socket without blocking on {@code writeLock}. */
  void abort() {
    closing.set(true);
    closeSocket.run();
  }

  InputStream inputStream(InputStream rawIn, Socket rawSocket) {
    return new WsInputStream(rawIn, rawSocket, this);
  }

  OutputStream outputStream() {
    return new WsOutputStream(this);
  }

  WritableByteChannel writableChannel(OutputStream out) {
    return new WsWritableChannel(out);
  }

  private static final class WsInputStream extends InputStream {
    private final InputStream deadlineIn;
    private final Socket rawSocket;
    private final TerminalWsSession session;
    private byte[] current = new byte[0];
    private int offset;
    private boolean eof;
    private int preTicketIgnored;

    WsInputStream(InputStream rawIn, Socket rawSocket, TerminalWsSession session) {
      this.rawSocket = rawSocket;
      this.session = session;
      this.deadlineIn =
          new InputStream() {
            @Override
            public int read() throws IOException {
              enforceAdmissionDeadline();
              return rawIn.read();
            }

            @Override
            public int read(byte[] b, int off, int len) throws IOException {
              enforceAdmissionDeadline();
              return rawIn.read(b, off, len);
            }
          };
    }

    @Override
    public int read() throws IOException {
      var one = new byte[1];
      var n = read(one, 0, 1);
      return n < 0 ? -1 : (one[0] & 0xFF);
    }

    @Override
    public int read(byte[] b, int off, int len) throws IOException {
      if (len == 0) {
        return 0;
      }
      while (offset >= current.length) {
        if (eof || !readNextFrame()) {
          return -1;
        }
      }
      var n = Math.min(len, current.length - offset);
      System.arraycopy(current, offset, b, off, n);
      offset += n;
      return n;
    }

    private boolean readNextFrame() throws IOException {
      session.beginReadWait();
      try {
        while (true) {
          enforceAdmissionDeadline();
          var maxBytes =
              session.isAdmitted() ? WebSocketCodec.MAX_FRAME_BYTES : PRE_TICKET_MAX_FRAME_BYTES;
          var frame =
              WebSocketCodec.readFrame(
                  deadlineIn,
                  true,
                  maxBytes,
                  control -> {
                    if (!session.isAdmitted()) {
                      countPreTicketIgnored();
                    } else {
                      session.touchReadWait();
                    }
                    if (control.opcode() == WebSocketCodec.OP_PING) {
                      session.sendPong(control.payload());
                    }
                  });
          if (frame == null || frame.opcode() == WebSocketCodec.OP_CLOSE) {
            eof = true;
            return false;
          }
          if (frame.opcode() != WebSocketCodec.OP_BINARY) {
            session.closeWithCode(1003, "binary-only");
            eof = true;
            return false;
          }
          if (frame.payload().length == 0) {
            if (!session.isAdmitted()) {
              countPreTicketIgnored();
            } else {
              session.touchReadWait();
            }
            continue;
          }
          current = frame.payload();
          offset = 0;
          return true;
        }
      } finally {
        session.endReadWait();
      }
    }

    private void enforceAdmissionDeadline() throws IOException {
      var deadline = session.admissionDeadlineNanos();
      if (deadline == 0L) {
        return;
      }
      var remainingMs = (deadline - System.nanoTime()) / 1_000_000L;
      if (remainingMs <= 0L) {
        session.closeWithCode(1008, "ticket-timeout");
        throw new SocketTimeoutException("No terminal ticket presented within deadline.");
      }
      rawSocket.setSoTimeout((int) Math.min(Integer.MAX_VALUE, Math.max(1L, remainingMs)));
    }

    private void countPreTicketIgnored() throws IOException {
      if (++preTicketIgnored > MAX_PRE_TICKET_IGNORED_FRAMES) {
        session.closeWithCode(1008, "pre-ticket-flood");
        throw new IOException("Too many control or empty frames before terminal ticket.");
      }
    }
  }

  private static final class WsOutputStream extends OutputStream {
    private final TerminalWsSession session;

    WsOutputStream(TerminalWsSession session) {
      this.session = session;
    }

    @Override
    public void write(int b) throws IOException {
      session.sendBinary(new byte[] {(byte) b}, 0, 1);
    }

    @Override
    public void write(byte[] b, int off, int len) throws IOException {
      session.sendBinary(b, off, len);
    }
  }

  private static final class WsWritableChannel implements WritableByteChannel {
    private final OutputStream out;
    private boolean open = true;

    WsWritableChannel(OutputStream out) {
      this.out = out;
    }

    @Override
    public int write(ByteBuffer src) throws IOException {
      var len = src.remaining();
      var bytes = new byte[len];
      src.get(bytes);
      out.write(bytes);
      return len;
    }

    @Override
    public boolean isOpen() {
      return open;
    }

    @Override
    public void close() {
      open = false;
    }
  }
}
