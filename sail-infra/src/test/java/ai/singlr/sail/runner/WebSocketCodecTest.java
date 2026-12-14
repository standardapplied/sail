/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;

class WebSocketCodecTest {

  @Test
  void rejectsUnmaskedFramesOversizedFramesBadRsvReservedOpcodeAndFragmentedControl()
      throws Exception {
    var unmasked = new byte[] {(byte) 0x81, 0x02, 'h', 'i'};
    assertThrows(
        IOException.class,
        () -> WebSocketCodec.readFrame(new ByteArrayInputStream(unmasked), true, frame -> {}));

    var rsvSet = maskedFrame(true, 0x1, 0x40, "hi".getBytes(StandardCharsets.UTF_8));
    assertThrows(
        IOException.class,
        () -> WebSocketCodec.readFrame(new ByteArrayInputStream(rsvSet), true, frame -> {}));

    var reservedOpcode = maskedFrame(true, 0x3, 0, new byte[0]);
    assertThrows(
        IOException.class,
        () ->
            WebSocketCodec.readFrame(new ByteArrayInputStream(reservedOpcode), true, frame -> {}));

    var fragmentedPing = maskedFrame(false, WebSocketCodec.OP_PING, 0, new byte[0]);
    assertThrows(
        IOException.class,
        () ->
            WebSocketCodec.readFrame(new ByteArrayInputStream(fragmentedPing), true, frame -> {}));

    var oversizedControl = maskedFrame(true, WebSocketCodec.OP_PING, 0, new byte[126]);
    assertThrows(
        IOException.class,
        () ->
            WebSocketCodec.readFrame(
                new ByteArrayInputStream(oversizedControl), true, frame -> {}));

    var over4MibHeader = new ByteArrayOutputStream();
    over4MibHeader.write(0x82);
    over4MibHeader.write(0x80 | 127);
    long overCap = WebSocketCodec.MAX_FRAME_BYTES + 1L;
    for (var shift = 56; shift >= 0; shift -= 8) {
      over4MibHeader.write((int) ((overCap >>> shift) & 0xFF));
    }
    assertThrows(
        IOException.class,
        () ->
            WebSocketCodec.readFrame(
                new ByteArrayInputStream(over4MibHeader.toByteArray()), true, frame -> {}));
  }

  @Test
  void fragmentedMessageWithInterleavedPingPreservesPayloadAndRejectsNestedDataFrame()
      throws Exception {
    var wire = new ByteArrayOutputStream();
    wire.write(
        maskedFrame(false, WebSocketCodec.OP_TEXT, 0, "hel".getBytes(StandardCharsets.UTF_8)));
    wire.write(maskedFrame(true, WebSocketCodec.OP_PING, 0, "hb".getBytes(StandardCharsets.UTF_8)));
    wire.write(
        maskedFrame(
            true, WebSocketCodec.OP_CONTINUATION, 0, "lo".getBytes(StandardCharsets.UTF_8)));

    var controls = new ArrayList<String>();
    var assembled =
        WebSocketCodec.readFrame(
            new ByteArrayInputStream(wire.toByteArray()),
            true,
            control -> controls.add(control.opcode() + ":" + control.text()));

    assertEquals(WebSocketCodec.OP_TEXT, assembled.opcode());
    assertEquals("hello", assembled.text());
    assertEquals(List.of(WebSocketCodec.OP_PING + ":hb"), controls);

    var badNested = new ByteArrayOutputStream();
    badNested.write(
        maskedFrame(false, WebSocketCodec.OP_TEXT, 0, "a".getBytes(StandardCharsets.UTF_8)));
    badNested.write(
        maskedFrame(true, WebSocketCodec.OP_TEXT, 0, "b".getBytes(StandardCharsets.UTF_8)));
    assertThrows(
        IOException.class,
        () ->
            WebSocketCodec.readFrame(
                new ByteArrayInputStream(badNested.toByteArray()), true, frame -> {}));
  }

  @Test
  void handshakeRejectsOversizedHeadersBadHttpVersionAndEnforcesTimeoutAndPreAuthCap()
      throws Exception {
    var hugeHeader = "GET /v1/runner/connect HTTP/1.1\r\nX-Pad: " + "a".repeat(17_000) + "\r\n\r\n";
    var rejected431 =
        assertThrows(
            WebSocketHandshake.Rejected.class,
            () ->
                WebSocketHandshake.read(
                    new ByteArrayInputStream(hugeHeader.getBytes(StandardCharsets.ISO_8859_1))));
    assertEquals(431, rejected431.status());

    var http10 = "GET /v1/runner/connect HTTP/1.0\r\n\r\n";
    var rejected10 =
        assertThrows(
            WebSocketHandshake.Rejected.class,
            () ->
                WebSocketHandshake.read(
                    new ByteArrayInputStream(http10.getBytes(StandardCharsets.ISO_8859_1))));
    assertEquals(400, rejected10.status());

    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var log = new StreamLog(db, StreamLog.Listener.NONE);
      var runners = new RunnerStore(db, log, InstantSource.system());
      new FdeStore(db).add("admin", "Admin", "admin@example.com", "admin");
      var registry = new RunnerRegistry((id, ev) -> {}, (id, frame) -> {}, runners::markOffline);
      try (var door =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              runners,
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(45),
              Duration.ofMillis(150),
              1,
              InstantSource.system())) {
        door.start();
        try (var stalled = new Socket("127.0.0.1", door.port())) {
          stalled.setSoTimeout(3000);
          stalled.getOutputStream().write("GET /v1/runner".getBytes(StandardCharsets.US_ASCII));
          stalled.getOutputStream().flush();

          try (var second = new Socket("127.0.0.1", door.port())) {
            second.setSoTimeout(3000);
            var buf = new byte[256];
            var read = second.getInputStream().read(buf);
            if (read > 0) {
              assertTrue(
                  new String(buf, 0, read, StandardCharsets.US_ASCII).startsWith("HTTP/1.1 503 "));
            }
          }

          assertEquals(
              -1,
              stalled.getInputStream().read(),
              "stalled pre-auth handshake is closed by SO_TIMEOUT");
        }
      }
    }
  }

  @Test
  void endpointNormalizerRejectsBlankHostUserinfoFragmentAndQuery() {
    assertEquals(
        URI.create("wss://sail.example.com/v1/runner/connect"),
        RunnerEndpoint.normalize("https://sail.example.com"));
    assertThrows(IllegalArgumentException.class, () -> RunnerEndpoint.normalize("wss:///nohost"));
    assertThrows(
        IllegalArgumentException.class,
        () -> RunnerEndpoint.normalize("wss://user:pass@sail.example.com/v1/runner/connect"));
    assertThrows(
        IllegalArgumentException.class,
        () -> RunnerEndpoint.normalize("wss://sail.example.com/v1/runner/connect#frag"));
    assertThrows(
        IllegalArgumentException.class,
        () -> RunnerEndpoint.normalize("wss://sail.example.com/v1/runner/connect?token=secret"));
  }

  private static byte[] maskedFrame(boolean fin, int opcode, int rsv, byte[] payload) {
    var out = new ByteArrayOutputStream();
    out.write((fin ? 0x80 : 0x00) | (rsv & 0x70) | (opcode & 0x0F));
    if (payload.length < 126) {
      out.write(0x80 | payload.length);
    } else {
      out.write(0x80 | 126);
      out.write((payload.length >>> 8) & 0xFF);
      out.write(payload.length & 0xFF);
    }
    var mask = new byte[] {0x12, 0x34, 0x56, 0x78};
    out.writeBytes(mask);
    for (var i = 0; i < payload.length; i++) {
      out.write(payload[i] ^ mask[i & 3]);
    }
    return out.toByteArray();
  }
}
