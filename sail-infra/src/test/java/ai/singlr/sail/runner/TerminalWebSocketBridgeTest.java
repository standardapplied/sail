/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.RateLimitGate;
import ai.singlr.sail.api.RateLimiter;
import ai.singlr.sail.config.TrustedProxies;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.channels.Channels;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.WritableByteChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end verification of {@link TerminalWebSocketBridge} mounted on {@link RunnerTunnelDoor} at
 * {@code GET /v1/terminal/ws}: remote runner ticket relay, local {@code sail-pty-host} TCP ticket
 * relay, invalid ticket rejection, RFC 6455 PING keepalive, binary-only enforcement, and pre-auth
 * HTTP {@code 429} + {@code Retry-After} throttling.
 */
class TerminalWebSocketBridgeTest {

  @Test
  void bridgesLocalPtyTcpDoorOverWebSocketBinaryFrames(@TempDir Path tmp) throws Exception {
    var receivedHello = new AtomicReference<String>();
    try (var fakeLocalPty = ServerSocketChannel.open()) {
      fakeLocalPty.bind(new InetSocketAddress("127.0.0.1", 0));
      var localPort = ((InetSocketAddress) fakeLocalPty.getLocalAddress()).getPort();
      var localServer =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try (var conn = fakeLocalPty.accept()) {
                      PtyWire.handshake(conn, conn);
                      var hello = PtyWire.read(conn, 256);
                      if (hello instanceof PtyMessage.Hello(var token)) {
                        receivedHello.set(token);
                        PtyWire.write(conn, new PtyMessage.Ok());
                        var next = PtyWire.read(conn, 256);
                        if (next instanceof PtyMessage.Input(var seq, var bytes)) {
                          PtyWire.write(conn, new PtyMessage.Output(seq, bytes));
                        }
                      }
                    } catch (IOException ignored) {
                      var unused = ignored;
                    }
                  });

      try (var db = Sqlite.open(tmp.resolve("sail.db"))) {
        new SchemaManager(db).migrate();
        var runners =
            new RunnerStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system());
        var registry = RunnerRegistry.defaultSinks(runners::markOffline);
        try (var door =
            new RunnerTunnelDoor(
                new InetSocketAddress("127.0.0.1", 0),
                runners,
                registry,
                Duration.ofSeconds(15),
                Duration.ofSeconds(45),
                Duration.ofSeconds(5),
                16,
                InstantSource.system())) {
          door.setTerminalBridge(
              new TerminalWebSocketBridge(null, new InetSocketAddress("127.0.0.1", localPort)));
          door.start();

          try (var client = new Socket("127.0.0.1", door.port())) {
            client.setSoTimeout(5000);
            var in = new BufferedInputStream(client.getInputStream());
            var out = new BufferedOutputStream(client.getOutputStream());
            var status = upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null);
            assertTrue(status.startsWith("HTTP/1.1 101 "), status);

            writeMaskedClientFrame(
                out, WebSocketCodec.OP_BINARY, "SAILPT10".getBytes(StandardCharsets.US_ASCII));
            var serverMagic = readServerBinary(in, out);
            assertEquals("SAILPT10", new String(serverMagic, StandardCharsets.US_ASCII));

            writeMaskedClientFrame(
                out, WebSocketCodec.OP_BINARY, encodePty(new PtyMessage.Hello("local-ticket-42")));
            var ok = decodePty(readServerBinary(in, out));
            assertInstanceOf(PtyMessage.Ok.class, ok);

            var payload = "hello-ws\n".getBytes(StandardCharsets.UTF_8);
            writeMaskedClientFrame(
                out, WebSocketCodec.OP_BINARY, encodePty(new PtyMessage.Input(7L, payload)));
            var echoed = decodePty(readServerBinary(in, out));
            assertInstanceOf(PtyMessage.Output.class, echoed);
            assertEquals(7L, ((PtyMessage.Output) echoed).lastInputSeq());
            assertArrayEquals(payload, ((PtyMessage.Output) echoed).bytes());

            writeMaskedClientFrame(out, WebSocketCodec.OP_CLOSE, new byte[] {0x03, (byte) 0xE8});
          }
          localServer.join(3000);
          assertEquals("local-ticket-42", receivedHello.get());
        }
      }
    }
  }

  @Test
  void bridgesRemoteRunnerTicketAndRejectsUnknownTicketOverWebSocket(@TempDir Path tmp)
      throws Exception {
    try (var db = Sqlite.open(tmp.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
      var u1 = new FdeStore(db).add("uday", "Uday", "uday@example.com", "admin").id();
      var runners =
          new RunnerStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system());
      var enrolled =
          runners.enroll("mac-runner", RunnerStore.Kind.PERSONAL_MAC, u1, null, u1).value();
      var runnerRow = runners.authenticate(enrolled.token()).orElseThrow();

      var registry = RunnerRegistry.defaultSinks(runners::markOffline);
      try (var door =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              runners,
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(45),
              Duration.ofSeconds(5),
              16,
              InstantSource.system())) {
        door.start();
        var relay =
            new RemoteTerminalRelay(
                registry,
                new InetSocketAddress("127.0.0.1", door.port()),
                "wss://sa.sail.standardapplied.com/v1/terminal/ws");
        door.setTerminalBridge(new TerminalWebSocketBridge(relay, null));

        // 1. Unknown ticket returns PtyMessage.Err cleanly.
        try (var client = new Socket("127.0.0.1", door.port())) {
          client.setSoTimeout(5000);
          var in = new BufferedInputStream(client.getInputStream());
          var out = new BufferedOutputStream(client.getOutputStream());
          assertTrue(
              upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                  .startsWith("HTTP/1.1 101 "));
          writeMaskedClientFrame(
              out, WebSocketCodec.OP_BINARY, "SAILPT10".getBytes(StandardCharsets.US_ASCII));
          assertEquals(
              "SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
          writeMaskedClientFrame(
              out, WebSocketCodec.OP_BINARY, encodePty(new PtyMessage.Hello("rt-invalid")));
          var err = decodePty(readServerBinary(in, out));
          assertInstanceOf(PtyMessage.Err.class, err);
        }

        // 2. Connect a simulated runner on /v1/runner/connect and relay a real rt-* ticket.
        try (var runnerSock = new Socket("127.0.0.1", door.port())) {
          runnerSock.setSoTimeout(5000);
          var rIn = new BufferedInputStream(runnerSock.getInputStream());
          var rOut = new BufferedOutputStream(runnerSock.getOutputStream());
          var rStatus = upgrade(rIn, rOut, WebSocketHandshake.CONNECT_PATH, enrolled.token());
          assertTrue(rStatus.startsWith("HTTP/1.1 101 "), rStatus);

          var deadline = System.nanoTime() + Duration.ofSeconds(3).toNanos();
          while (!registry.isOnline(runnerRow.id()) && System.nanoTime() < deadline) {
            Thread.sleep(10);
          }
          assertTrue(registry.isOnline(runnerRow.id()));

          var runnerLoop =
              Thread.ofVirtual()
                  .start(
                      () -> {
                        try {
                          while (true) {
                            var frame =
                                WebSocketCodec.readFrame(
                                    rIn,
                                    false,
                                    ctrl -> {
                                      if (ctrl.opcode() == WebSocketCodec.OP_PING) {
                                        writeMaskedClientFrame(
                                            rOut, WebSocketCodec.OP_PONG, ctrl.payload());
                                      }
                                    });
                            if (frame == null || frame.opcode() == WebSocketCodec.OP_CLOSE) {
                              break;
                            }
                            if (frame.opcode() == WebSocketCodec.OP_BINARY) {
                              var decoded = RunnerStreamFrame.decode(frame.payload());
                              if (decoded.op() == RunnerStreamFrame.Op.OPEN) {
                                writeMaskedClientFrame(
                                    rOut,
                                    WebSocketCodec.OP_BINARY,
                                    new RunnerStreamFrame(
                                            RunnerStreamFrame.Op.OPENED,
                                            decoded.streamId(),
                                            new byte[0])
                                        .encode());
                              } else if (decoded.op() == RunnerStreamFrame.Op.DATA) {
                                writeMaskedClientFrame(
                                    rOut,
                                    WebSocketCodec.OP_BINARY,
                                    new RunnerStreamFrame(
                                            RunnerStreamFrame.Op.DATA,
                                            decoded.streamId(),
                                            decoded.payload())
                                        .encode());
                              }
                            }
                          }
                        } catch (IOException ignored) {
                          var unused = ignored;
                        }
                      });

          var issued =
              relay.issueTicket(runnerRow.id(), "u1", "uday", "open", "proj", "main", null);
          assertEquals("wss://sa.sail.standardapplied.com/v1/terminal/ws", issued.wsUrl());

          try (var client = new Socket("127.0.0.1", door.port())) {
            client.setSoTimeout(5000);
            var in = new BufferedInputStream(client.getInputStream());
            var out = new BufferedOutputStream(client.getOutputStream());
            assertTrue(
                upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                    .startsWith("HTTP/1.1 101 "));
            writeMaskedClientFrame(
                out, WebSocketCodec.OP_BINARY, "SAILPT10".getBytes(StandardCharsets.US_ASCII));
            assertEquals(
                "SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
            writeMaskedClientFrame(
                out, WebSocketCodec.OP_BINARY, encodePty(new PtyMessage.Hello(issued.ticket())));

            // Trigger server PING keepalive to verify active terminal session handles OP_PING.
            door.reapAndPing();

            var msg = "remote-echo-via-ws".getBytes(StandardCharsets.UTF_8);
            writeMaskedClientFrame(out, WebSocketCodec.OP_BINARY, msg);
            var echoed = readServerBinary(in, out);
            assertArrayEquals(msg, echoed);

            writeMaskedClientFrame(out, WebSocketCodec.OP_CLOSE, new byte[] {0x03, (byte) 0xE8});
          }
          writeMaskedClientFrame(rOut, WebSocketCodec.OP_CLOSE, new byte[] {0x03, (byte) 0xE8});
          runnerLoop.join(2000);
        }
      }
    }
  }

  @Test
  void rateLimitsTerminalWebSocketUpgradeWithRetryAfter(@TempDir Path tmp) throws Exception {
    var fixedClock = InstantSource.fixed(Instant.parse("2026-12-21T12:00:00Z"));
    var authLimiter = RateLimiter.perMinute(1, 1);
    var gate = new RateLimitGate(authLimiter, authLimiter, authLimiter, TrustedProxies.loopback());

    try (var db = Sqlite.open(tmp.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
      var runners =
          new RunnerStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system());
      var registry = RunnerRegistry.defaultSinks(runners::markOffline);
      try (var door =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              runners,
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(45),
              Duration.ofSeconds(5),
              16,
              fixedClock)) {
        door.setTerminalBridge(new TerminalWebSocketBridge(null, null));
        door.setPreAuthRateLimiter(gate::tryAcquireAuthByAddress);
        door.start();

        try (var first = new Socket("127.0.0.1", door.port())) {
          first.setSoTimeout(3000);
          var in = new BufferedInputStream(first.getInputStream());
          var out = new BufferedOutputStream(first.getOutputStream());
          var head =
              upgradeWithHeaders(
                  in,
                  out,
                  WebSocketHandshake.TERMINAL_WS_PATH,
                  List.of("X-Forwarded-For: 203.0.113.50, 127.0.0.1"));
          assertTrue(head.startsWith("HTTP/1.1 101 "), head);
        }

        try (var second = new Socket("127.0.0.1", door.port())) {
          second.setSoTimeout(3000);
          var in = new BufferedInputStream(second.getInputStream());
          var out = new BufferedOutputStream(second.getOutputStream());
          var head =
              upgradeWithHeaders(
                  in,
                  out,
                  WebSocketHandshake.TERMINAL_WS_PATH,
                  List.of("X-Forwarded-For: 203.0.113.50, 127.0.0.1"));
          assertTrue(head.startsWith("HTTP/1.1 429 "), head);
          assertTrue(head.contains("Retry-After: "), head);
        }
      }
    }
  }

  @Test
  void enforcesPreTicketDeadlineRejectsTextAndBoundsControlFrames(@TempDir Path tmp)
      throws Exception {
    try (var db = Sqlite.open(tmp.resolve("sail.db"))) {
      new SchemaManager(db).migrate();
      var runners =
          new RunnerStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system());
      var registry = RunnerRegistry.defaultSinks(runners::markOffline);
      try (var door =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              runners,
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(45),
              Duration.ofSeconds(5),
              16,
              InstantSource.system())) {
        door.setTerminalBridge(new TerminalWebSocketBridge(null, null, 250L));
        door.start();

        // 1. Sending text frame on binary-only /v1/terminal/ws receives WS Close 1003.
        try (var client = new Socket("127.0.0.1", door.port())) {
          client.setSoTimeout(3000);
          var in = new BufferedInputStream(client.getInputStream());
          var out = new BufferedOutputStream(client.getOutputStream());
          assertTrue(
              upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                  .startsWith("HTTP/1.1 101 "));
          assertEquals(
              "SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
          writeMaskedClientFrame(
              out, WebSocketCodec.OP_TEXT, "not-binary".getBytes(StandardCharsets.UTF_8));
          var close = WebSocketCodec.readFrame(in, false, ctrl -> {});
          assertEquals(WebSocketCodec.OP_CLOSE, close.opcode());
          var code = ((close.payload()[0] & 0xFF) << 8) | (close.payload()[1] & 0xFF);
          assertEquals(1003, code);
        }

        // 2. Looping PING frames before Hello(ticket) cannot hold permit past cap/deadline.
        try (var client = new Socket("127.0.0.1", door.port())) {
          client.setSoTimeout(3000);
          var in = new BufferedInputStream(client.getInputStream());
          var out = new BufferedOutputStream(client.getOutputStream());
          assertTrue(
              upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                  .startsWith("HTTP/1.1 101 "));
          assertEquals(
              "SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
          for (var i = 0; i < 6; i++) {
            writeMaskedClientFrame(out, WebSocketCodec.OP_PING, new byte[] {1});
          }
          var close = WebSocketCodec.readFrame(in, false, ctrl -> {});
          assertEquals(WebSocketCodec.OP_CLOSE, close.opcode());
          var code = ((close.payload()[0] & 0xFF) << 8) | (close.payload()[1] & 0xFF);
          assertEquals(1008, code);
        }

        // 3. Silent client without ticket is closed at hard wall-clock deadline (250 ms).
        try (var client = new Socket("127.0.0.1", door.port())) {
          client.setSoTimeout(3000);
          var in = new BufferedInputStream(client.getInputStream());
          var out = new BufferedOutputStream(client.getOutputStream());
          assertTrue(
              upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                  .startsWith("HTTP/1.1 101 "));
          assertEquals(
              "SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
          var frame = WebSocketCodec.readFrame(in, false, ctrl -> {});
          assertTrue(frame == null || frame.opcode() == WebSocketCodec.OP_CLOSE);
        }
      }
    }
  }

  private static String upgrade(InputStream in, OutputStream out, String path, String bearer)
      throws IOException {
    return upgradeWithHeaders(
        in, out, path, bearer != null ? List.of("Authorization: Bearer " + bearer) : List.of());
  }

  private static String upgradeWithHeaders(
      InputStream in, OutputStream out, String path, List<String> extraHeaders) throws IOException {
    var sb = new StringBuilder();
    sb.append("GET ").append(path).append(" HTTP/1.1\r\n");
    sb.append("Host: sa.sail.standardapplied.com\r\n");
    sb.append("Upgrade: websocket\r\n");
    sb.append("Connection: Upgrade\r\n");
    sb.append("Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n");
    sb.append("Sec-WebSocket-Version: 13\r\n");
    for (var h : extraHeaders) {
      sb.append(h).append("\r\n");
    }
    sb.append("\r\n");
    out.write(sb.toString().getBytes(StandardCharsets.US_ASCII));
    out.flush();
    var buf = new ByteArrayOutputStream();
    var delim = new byte[] {'\r', '\n', '\r', '\n'};
    var matched = 0;
    while (matched < delim.length) {
      var b = in.read();
      if (b < 0) {
        break;
      }
      buf.write(b);
      matched = b == delim[matched] ? matched + 1 : (b == '\r' ? 1 : 0);
    }
    return buf.toString(StandardCharsets.ISO_8859_1);
  }

  private static byte[] readServerBinary(InputStream in, OutputStream out) throws IOException {
    var frame =
        WebSocketCodec.readFrame(
            in,
            false,
            control -> {
              if (control.opcode() == WebSocketCodec.OP_PING) {
                writeMaskedClientFrame(out, WebSocketCodec.OP_PONG, control.payload());
              }
            });
    assertEquals(WebSocketCodec.OP_BINARY, frame.opcode());
    return frame.payload();
  }

  private static void writeMaskedClientFrame(OutputStream out, int opcode, byte[] payload)
      throws IOException {
    var mask = new byte[] {0x12, 0x34, 0x56, 0x78};
    out.write(0x80 | (opcode & 0x0F));
    var len = payload.length;
    if (len < 126) {
      out.write(0x80 | len);
    } else {
      out.write(0x80 | 126);
      out.write((len >>> 8) & 0xFF);
      out.write(len & 0xFF);
    }
    out.write(mask);
    var masked = new byte[len];
    for (var i = 0; i < len; i++) {
      masked[i] = (byte) (payload[i] ^ mask[i & 3]);
    }
    out.write(masked);
    out.flush();
  }

  private static byte[] encodePty(PtyMessage msg) throws IOException {
    var baos = new ByteArrayOutputStream();
    try (WritableByteChannel ch = Channels.newChannel(baos)) {
      PtyWire.write(ch, msg);
    }
    return baos.toByteArray();
  }

  private static PtyMessage decodePty(byte[] bytes) throws IOException {
    return PtyWire.read(Channels.newChannel(new ByteArrayInputStream(bytes)), 65536);
  }
}
