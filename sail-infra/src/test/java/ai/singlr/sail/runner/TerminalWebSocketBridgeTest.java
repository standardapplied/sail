/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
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

  @Test
  void backPressuredTunnelIsNotReapedWhileHostWriteBlocksAndDeadIdlePeerStillReaps()
      throws Exception {
    var clock = new AtomicReference<>(Instant.parse("2026-12-22T05:00:00Z"));
    var sessionOut = new ByteArrayOutputStream();
    var aborted = new java.util.concurrent.atomic.AtomicBoolean();
    var session = new TerminalWsSession(sessionOut, () -> aborted.set(true), clock::get, 0L);

    // 1. Unit invariant: when not inside a WebSocket read wait (pump blocked writing to host),
    // advancing the clock past 45s dead-peer timeout never marks the session stale.
    clock.set(clock.get().plusSeconds(120));
    assertFalse(session.isStale(Duration.ofSeconds(45)));

    // 2. While waiting to read from the client, silence past 45s marks the session stale;
    // any control reply or frame refreshes the wait clock; exiting read clears it.
    session.beginReadWait();
    assertFalse(session.isStale(Duration.ofSeconds(45)));
    clock.set(clock.get().plusSeconds(30));
    session.touchReadWait();
    clock.set(clock.get().plusSeconds(30));
    assertFalse(session.isStale(Duration.ofSeconds(45)));
    clock.set(clock.get().plusSeconds(20));
    assertTrue(session.isStale(Duration.ofSeconds(45)));
    session.endReadWait();
    assertFalse(session.isStale(Duration.ofSeconds(45)));
    assertFalse(aborted.get());

    // 3. End-to-end back-pressure over RunnerStreamMux (deterministic 256 KiB flow-control window
    // independent of OS kernel TCP buffer sizes): runner stops sending WINDOW_UPDATE so the
    // bridge's client-to-mux pump deterministically blocks in stream.outputStream().write(...);
    // advance clock +120s (> 45s dead-peer timeout) and invoke reapAndPing() twice. The tunnel must
    // stay alive and deliver traffic once the runner grants window credit again.
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var u1 = new FdeStore(db).add("uday", "Uday", "uday@example.com", "admin").id();
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var runners = new RunnerStore(db, log, clock::get);
    var enrolled = runners.enroll("bp-runner", RunnerStore.Kind.PERSONAL_MAC, u1, null, u1).value();
    var runnerRow = runners.authenticate(enrolled.token()).orElseThrow();
    var registry = RunnerRegistry.defaultSinks(runners::markOffline);

    try (db;
        var door =
            new RunnerTunnelDoor(
                new InetSocketAddress("127.0.0.1", 0),
                runners,
                registry,
                Duration.ofSeconds(60),
                Duration.ofSeconds(45),
                Duration.ofSeconds(5),
                16,
                clock::get)) {
      door.start();
      var relay =
          new RemoteTerminalRelay(
              registry,
              new InetSocketAddress("127.0.0.1", door.port()),
              "wss://sa.sail.standardapplied.com/v1/terminal/ws");
      var bridge = new TerminalWebSocketBridge(relay, null);
      door.setTerminalBridge(bridge);

      try (var runnerSock = new Socket("127.0.0.1", door.port())) {
        runnerSock.setSoTimeout(5000);
        var rIn = new BufferedInputStream(runnerSock.getInputStream());
        var rOut = new BufferedOutputStream(runnerSock.getOutputStream());
        assertTrue(
            upgrade(rIn, rOut, WebSocketHandshake.CONNECT_PATH, enrolled.token())
                .startsWith("HTTP/1.1 101 "));
        var deadline = System.nanoTime() + Duration.ofSeconds(3).toNanos();
        while (!registry.isOnline(runnerRow.id()) && System.nanoTime() < deadline) {
          Thread.sleep(10);
        }
        assertTrue(registry.isOnline(runnerRow.id()));

        var receivedBytes = new java.util.concurrent.atomic.AtomicInteger();
        var windowFilled = new java.util.concurrent.CountDownLatch(1);
        var allDrained = new java.util.concurrent.CountDownLatch(1);
        var streamIdRef = new java.util.concurrent.atomic.AtomicInteger(-1);
        var runnerWriteLock = new Object();
        var totalToSend = 320 * 1024;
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
                                      synchronized (runnerWriteLock) {
                                        writeMaskedClientFrame(
                                            rOut, WebSocketCodec.OP_PONG, ctrl.payload());
                                      }
                                    }
                                  });
                          if (frame == null || frame.opcode() == WebSocketCodec.OP_CLOSE) {
                            break;
                          }
                          if (frame.opcode() != WebSocketCodec.OP_BINARY) {
                            continue;
                          }
                          var sf = RunnerStreamFrame.decode(frame.payload());
                          if (sf.op() == RunnerStreamFrame.Op.OPEN) {
                            streamIdRef.set(sf.streamId());
                            synchronized (runnerWriteLock) {
                              writeMaskedClientFrame(
                                  rOut,
                                  WebSocketCodec.OP_BINARY,
                                  new RunnerStreamFrame(
                                          RunnerStreamFrame.Op.OPENED, sf.streamId(), new byte[0])
                                      .encode());
                            }
                          } else if (sf.op() == RunnerStreamFrame.Op.DATA) {
                            var total = receivedBytes.addAndGet(sf.payloadCopy().length);
                            if (total >= 256 * 1024) {
                              windowFilled.countDown();
                            }
                            if (total >= totalToSend) {
                              synchronized (runnerWriteLock) {
                                writeMaskedClientFrame(
                                    rOut,
                                    WebSocketCodec.OP_BINARY,
                                    new RunnerStreamFrame(
                                            RunnerStreamFrame.Op.DATA,
                                            sf.streamId(),
                                            "ALIVE".getBytes(StandardCharsets.UTF_8))
                                        .encode());
                              }
                              allDrained.countDown();
                            }
                          }
                        }
                      } catch (IOException ignored) {
                        var unused = ignored;
                      }
                    });

        var issued = relay.issueTicket(runnerRow.id(), u1, "uday", "files", "acme", "ws-1", "");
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

          // Send 320 KiB (> 256 KiB mux window) so the bridge's clientToMux pump blocks on
          // stream.outputStream().write() waiting for WINDOW credit.
          var chunk = new byte[16 * 1024];
          java.util.Arrays.fill(chunk, (byte) 'x');
          var clientWriteLock = new Object();
          var writer =
              Thread.ofVirtual()
                  .start(
                      () -> {
                        try {
                          for (var i = 0; i < totalToSend / chunk.length; i++) {
                            synchronized (clientWriteLock) {
                              writeMaskedClientFrame(out, WebSocketCodec.OP_BINARY, chunk);
                            }
                          }
                        } catch (IOException ignored) {
                          var unused = ignored;
                        }
                      });

          assertTrue(windowFilled.await(5, java.util.concurrent.TimeUnit.SECONDS));
          // Deterministically confirm clientToMux has exited wsIn.read() and is blocked on write.
          awaitCondition(() -> !bridge.hasWaitingReader(), "bridge pump blocked on downstream");
          // Advance clock +120s (well past 45s deadPeerTimeout) while keeping the runner alive;
          // reapAndPing must NOT abort the back-pressured terminal WebSocket tunnel.
          var runnerSession = registry.get(runnerRow.id()).orElseThrow();
          clock.set(clock.get().plusSeconds(60));
          runnerSession.touch();
          door.reapAndPing();
          clock.set(clock.get().plusSeconds(60));
          runnerSession.touch();
          door.reapAndPing();

          // Grant 256 KiB window credit from runner so the blocked write completes cleanly.
          var sid = streamIdRef.get();
          assertTrue(sid > 0);
          var credit = java.nio.ByteBuffer.allocate(4).putInt(256 * 1024).array();
          synchronized (runnerWriteLock) {
            writeMaskedClientFrame(
                rOut,
                WebSocketCodec.OP_BINARY,
                new RunnerStreamFrame(RunnerStreamFrame.Op.WINDOW, sid, credit).encode());
          }
          assertTrue(allDrained.await(5, java.util.concurrent.TimeUnit.SECONDS));
          writer.join(2000);
          assertEquals("ALIVE", new String(readServerBinary(in, out), StandardCharsets.UTF_8));
        }
        runnerSock.close();
        runnerLoop.join(2000);
        var offlineDeadline = System.nanoTime() + Duration.ofSeconds(3).toNanos();
        while (registry.isOnline(runnerRow.id()) && System.nanoTime() < offlineDeadline) {
          Thread.sleep(10);
        }
      }

      // 4. Conversely, a genuinely idle dead peer (bridge waiting in wsIn.read) IS reaped.
      var idleServer = ServerSocketChannel.open();
      idleServer.bind(new InetSocketAddress("127.0.0.1", 0));
      var idleAddr = (InetSocketAddress) idleServer.getLocalAddress();
      var idleReady = new java.util.concurrent.CountDownLatch(1);
      var idleDone = new java.util.concurrent.CountDownLatch(1);
      var idleHost =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try (idleServer;
                        var peer = idleServer.accept()) {
                      PtyWire.handshake(peer, peer);
                      PtyWire.read(peer, 256);
                      PtyWire.write(peer, new PtyMessage.Ok());
                      idleReady.countDown();
                      while (peer.read(java.nio.ByteBuffer.allocate(64)) >= 0) {
                        // wait for bridge teardown
                      }
                    } catch (Exception ignored) {
                      var unused = ignored;
                    } finally {
                      idleDone.countDown();
                    }
                  });
      var idleBridge = new TerminalWebSocketBridge(null, idleAddr);
      door.setTerminalBridge(idleBridge);
      try (var deadClient = new Socket("127.0.0.1", door.port())) {
        deadClient.setSoTimeout(5000);
        var in = new BufferedInputStream(deadClient.getInputStream());
        var out = new BufferedOutputStream(deadClient.getOutputStream());
        assertTrue(
            upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                .startsWith("HTTP/1.1 101 "));
        assertEquals("SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
        writeMaskedClientFrame(
            out, WebSocketCodec.OP_BINARY, "SAILPT10".getBytes(StandardCharsets.US_ASCII));
        writeMaskedClientFrame(
            out, WebSocketCodec.OP_BINARY, encodePty(new PtyMessage.Hello("idle-dead-tkt")));
        assertEquals(new PtyMessage.Ok(), decodePty(readServerBinary(in, out)));
        assertTrue(idleReady.await(5, java.util.concurrent.TimeUnit.SECONDS));
        awaitCondition(idleBridge::hasWaitingReader, "idle bridge entered read wait");
        clock.set(clock.get().plusSeconds(50));
        door.reapAndPing();
        assertTrue(idleDone.await(5, java.util.concurrent.TimeUnit.SECONDS));
      }
      idleHost.join(2000);
    }
  }

  @Test
  void terminalPreTicketPoolIsolationAndPerByteSlowlorisDeadlineWork() throws Exception {
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var now = Instant.parse("2026-12-22T05:00:00Z");
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var runners = new RunnerStore(db, log, () -> now);
    var registry = RunnerRegistry.defaultSinks(runners::markOffline);

    // Bridge has only 2 pre-ticket permits and a 250ms per-byte admission deadline, while door has
    // 16 handshake permits.
    try (db;
        var door =
            new RunnerTunnelDoor(
                new InetSocketAddress("127.0.0.1", 0),
                runners,
                registry,
                Duration.ofSeconds(60),
                Duration.ofSeconds(60),
                Duration.ofSeconds(5),
                16,
                () -> now)) {
      door.setTerminalBridge(new TerminalWebSocketBridge(null, null, 250L, 2));
      door.start();

      // Saturate the bridge's 2 pre-ticket permits with unticketed /v1/terminal/ws sockets.
      try (var hold1 = new Socket("127.0.0.1", door.port());
          var hold2 = new Socket("127.0.0.1", door.port())) {
        hold1.setSoTimeout(3000);
        hold2.setSoTimeout(3000);
        assertTrue(
            upgrade(
                    new BufferedInputStream(hold1.getInputStream()),
                    new BufferedOutputStream(hold1.getOutputStream()),
                    WebSocketHandshake.TERMINAL_WS_PATH,
                    null)
                .startsWith("HTTP/1.1 101 "));
        assertTrue(
            upgrade(
                    new BufferedInputStream(hold2.getInputStream()),
                    new BufferedOutputStream(hold2.getOutputStream()),
                    WebSocketHandshake.TERMINAL_WS_PATH,
                    null)
                .startsWith("HTTP/1.1 101 "));

        // 3rd /v1/terminal/ws gets 503 from the bridge's own pre-ticket pool...
        try (var overflow = new Socket("127.0.0.1", door.port())) {
          overflow.setSoTimeout(3000);
          var status =
              upgrade(
                  new BufferedInputStream(overflow.getInputStream()),
                  new BufferedOutputStream(overflow.getOutputStream()),
                  WebSocketHandshake.TERMINAL_WS_PATH,
                  null);
          assertTrue(status.startsWith("HTTP/1.1 503 "), status);
        }

        // ...while /v1/runner/connect is NOT starved (gets normal 401 auth check, never 503).
        try (var runnerProbe = new Socket("127.0.0.1", door.port())) {
          runnerProbe.setSoTimeout(3000);
          var status =
              upgrade(
                  new BufferedInputStream(runnerProbe.getInputStream()),
                  new BufferedOutputStream(runnerProbe.getOutputStream()),
                  WebSocketHandshake.CONNECT_PATH,
                  "invalid-token");
          assertTrue(status.startsWith("HTTP/1.1 401 "), status);
        }
      }

      // Per-byte slowloris pre-ticket deadline: trickle 1 byte every 50ms of an incomplete WS
      // frame; server must close at the 250ms wall-clock deadline rather than resetting SO_TIMEOUT.
      door.setTerminalBridge(new TerminalWebSocketBridge(null, null, 250L, 2));
      try (var slow = new Socket("127.0.0.1", door.port())) {
        slow.setSoTimeout(3000);
        var in = new BufferedInputStream(slow.getInputStream());
        var out = new BufferedOutputStream(slow.getOutputStream());
        assertTrue(
            upgrade(in, out, WebSocketHandshake.TERMINAL_WS_PATH, null)
                .startsWith("HTTP/1.1 101 "));
        assertEquals("SAILPT10", new String(readServerBinary(in, out), StandardCharsets.US_ASCII));
        // Header for a 100-byte masked binary frame, followed by 1 byte every 50ms.
        out.write(new byte[] {(byte) 0x82, (byte) (0x80 | 100), 1, 2, 3, 4});
        out.flush();
        var started = System.nanoTime();
        var trickler =
            Thread.ofVirtual()
                .start(
                    () -> {
                      try {
                        for (var i = 0; i < 40; i++) {
                          Thread.sleep(50);
                          out.write('a');
                          out.flush();
                        }
                      } catch (Exception ignored) {
                        var unused = ignored;
                      }
                    });
        var close = WebSocketCodec.readFrame(in, false, ctrl -> {});
        var elapsedMs = Duration.ofNanos(System.nanoTime() - started).toMillis();
        assertTrue(close == null || close.opcode() == WebSocketCodec.OP_CLOSE);
        assertTrue(elapsedMs < 2000, "slowloris must close near 250ms deadline, took " + elapsedMs);
        trickler.interrupt();
        trickler.join(1000);
      }
    }
  }

  private static void awaitCondition(
      java.util.function.BooleanSupplier condition, String description)
      throws InterruptedException {
    var deadline = System.nanoTime() + Duration.ofSeconds(5).toNanos();
    while (!condition.getAsBoolean()) {
      if (System.nanoTime() > deadline) {
        throw new AssertionError("Timed out waiting for: " + description);
      }
      Thread.sleep(10);
    }
  }

  @Test
  void terminalWsUsesDedicatedHighBurstLimiterIsolatedFromStrictAuthTier() throws Exception {
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var now = Instant.parse("2026-12-22T05:00:00Z");
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var runners = new RunnerStore(db, log, () -> now);
    var registry = RunnerRegistry.defaultSinks(runners::markOffline);
    var gate =
        new RateLimitGate(
            RateLimiter.perMinute(600, 600),
            RateLimiter.perMinute(2, 2),
            RateLimiter.perMinute(120, 120),
            RateLimiter.perMinute(40, 40),
            TrustedProxies.loopback());

    try (db;
        var door =
            new RunnerTunnelDoor(
                new InetSocketAddress("127.0.0.1", 0),
                runners,
                registry,
                Duration.ofSeconds(60),
                Duration.ofSeconds(60),
                Duration.ofSeconds(5),
                256,
                () -> now)) {
      door.setPreAuthRateLimiter(gate::tryAcquireAuthByAddress);
      door.setTerminalWsRateLimiter(gate::tryAcquireTerminalWsByAddress);
      door.setTerminalBridge(new TerminalWebSocketBridge(null, null));
      door.start();

      // Strict runner auth tier caps at 2 upgrades from the office IP.
      var officeHeaders = List.of("X-Forwarded-For: 203.0.113.50");
      for (var i = 0; i < 2; i++) {
        try (var s = new Socket("127.0.0.1", door.port())) {
          s.setSoTimeout(3000);
          var status =
              upgradeWithHeaders(
                  new BufferedInputStream(s.getInputStream()),
                  new BufferedOutputStream(s.getOutputStream()),
                  WebSocketHandshake.CONNECT_PATH,
                  List.of("X-Forwarded-For: 203.0.113.50", "Authorization: Bearer invalid"));
          assertTrue(status.startsWith("HTTP/1.1 401 "), status);
        }
      }
      try (var s = new Socket("127.0.0.1", door.port())) {
        s.setSoTimeout(3000);
        var status =
            upgradeWithHeaders(
                new BufferedInputStream(s.getInputStream()),
                new BufferedOutputStream(s.getOutputStream()),
                WebSocketHandshake.CONNECT_PATH,
                List.of("X-Forwarded-For: 203.0.113.50", "Authorization: Bearer invalid"));
        assertTrue(status.startsWith("HTTP/1.1 429 "), status);
      }

      // Terminal WS upgrade tier from the exact same office IP sustains a 40-upgrade burst and
      // rate-limits with Retry-After on the 41st.
      for (var i = 0; i < 40; i++) {
        try (var s = new Socket("127.0.0.1", door.port())) {
          s.setSoTimeout(3000);
          var status =
              upgradeWithHeaders(
                  new BufferedInputStream(s.getInputStream()),
                  new BufferedOutputStream(s.getOutputStream()),
                  WebSocketHandshake.TERMINAL_WS_PATH,
                  officeHeaders);
          assertTrue(status.startsWith("HTTP/1.1 101 "), "upgrade " + i + ": " + status);
        }
      }
      try (var s = new Socket("127.0.0.1", door.port())) {
        s.setSoTimeout(3000);
        var limited =
            upgradeWithHeaders(
                new BufferedInputStream(s.getInputStream()),
                new BufferedOutputStream(s.getOutputStream()),
                WebSocketHandshake.TERMINAL_WS_PATH,
                officeHeaders);
        assertTrue(limited.startsWith("HTTP/1.1 429 "), limited);
        assertTrue(limited.contains("Retry-After: "), limited);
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
