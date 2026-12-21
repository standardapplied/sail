/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/**
 * Pure-JDK RFC 6455 frame reader and writer for server-side runner tunnel sockets. Enforces 4 MiB
 * message limits, zero RSV bits, valid opcodes, unfragmented <=125-byte control frames, and
 * preserves in-progress fragmented data messages across interleaved PING/PONG control frames.
 */
public final class WebSocketCodec {

  public static final int OP_CONTINUATION = 0x0;
  public static final int OP_TEXT = 0x1;
  public static final int OP_BINARY = 0x2;
  public static final int OP_CLOSE = 0x8;
  public static final int OP_PING = 0x9;
  public static final int OP_PONG = 0xA;

  public static final int MAX_FRAME_BYTES = 4 * 1024 * 1024;
  private static final int MAX_CONTROL_BYTES = 125;

  @FunctionalInterface
  public interface ControlHandler {
    void onControl(Frame frame) throws IOException;
  }

  public record Frame(int opcode, byte[] payload) {
    public String text() {
      return new String(payload, StandardCharsets.UTF_8);
    }
  }

  private WebSocketCodec() {}

  public static Frame readFrame(InputStream in, boolean requireMasked, ControlHandler onControl)
      throws IOException {
    return readFrame(in, requireMasked, MAX_FRAME_BYTES, onControl);
  }

  public static Frame readFrame(
      InputStream in, boolean requireMasked, int maxFrameBytes, ControlHandler onControl)
      throws IOException {
    var limit = Math.min(Math.max(1, maxFrameBytes), MAX_FRAME_BYTES);
    var assembled = new ByteArrayOutputStream();
    var messageOpcode = -1;
    while (true) {
      var first = in.read();
      if (first < 0) {
        return null;
      }
      var second = readByte(in);
      if ((first & 0x70) != 0) {
        throw new IOException("WebSocket RSV bits must be zero.");
      }
      var fin = (first & 0x80) != 0;
      var opcode = validateOpcode(first & 0x0F);
      var masked = (second & 0x80) != 0;
      if (requireMasked && !masked) {
        throw new IOException("Client WebSocket frames must be masked.");
      }
      var length = readPayloadLength(in, second & 0x7F, limit);
      if ((opcode & 0x08) != 0) {
        var control = readControlFrame(in, fin, opcode, masked, length);
        if (opcode == OP_CLOSE) {
          return control;
        }
        onControl.onControl(control);
        continue;
      }
      messageOpcode = resolveDataOpcode(messageOpcode, opcode);
      var payload = readPayload(in, masked, length);
      if (assembled.size() + payload.length > limit) {
        throw new IOException("WebSocket message exceeds maximum size.");
      }
      assembled.write(payload);
      if (fin) {
        return new Frame(messageOpcode, assembled.toByteArray());
      }
    }
  }

  public static void writeText(OutputStream out, String text) throws IOException {
    writeFrame(out, OP_TEXT, text.getBytes(StandardCharsets.UTF_8));
  }

  public static void writeBinary(OutputStream out, byte[] payload) throws IOException {
    writeFrame(out, OP_BINARY, payload);
  }

  public static void writePing(OutputStream out, byte[] payload) throws IOException {
    writeFrame(out, OP_PING, payload == null ? new byte[0] : payload);
  }

  public static void writePong(OutputStream out, byte[] payload) throws IOException {
    writeFrame(out, OP_PONG, payload == null ? new byte[0] : payload);
  }

  public static void writeClose(OutputStream out, int code, String reason) throws IOException {
    var reasonBytes = reason == null ? new byte[0] : reason.getBytes(StandardCharsets.UTF_8);
    var payload = new byte[2 + Math.min(reasonBytes.length, 123)];
    payload[0] = (byte) ((code >> 8) & 0xFF);
    payload[1] = (byte) (code & 0xFF);
    System.arraycopy(reasonBytes, 0, payload, 2, payload.length - 2);
    writeFrame(out, OP_CLOSE, payload);
  }

  public static void writeFrame(OutputStream out, int opcode, byte[] payload) throws IOException {
    var body = payload == null ? new byte[0] : payload;
    out.write(0x80 | (opcode & 0x0F));
    writeLength(out, body.length);
    out.write(body);
    out.flush();
  }

  private static int validateOpcode(int opcode) throws IOException {
    return switch (opcode) {
      case OP_CONTINUATION, OP_TEXT, OP_BINARY, OP_CLOSE, OP_PING, OP_PONG -> opcode;
      default -> throw new IOException("Reserved WebSocket opcode: " + opcode);
    };
  }

  private static Frame readControlFrame(
      InputStream in, boolean fin, int opcode, boolean masked, int length) throws IOException {
    if (!fin) {
      throw new IOException("Control frame must not be fragmented.");
    }
    if (length > MAX_CONTROL_BYTES) {
      throw new IOException("Control frame payload exceeds 125 bytes.");
    }
    return new Frame(opcode, readPayload(in, masked, length));
  }

  private static int resolveDataOpcode(int current, int incoming) throws IOException {
    if (incoming == OP_CONTINUATION) {
      if (current < 0) {
        throw new IOException("Unexpected continuation frame.");
      }
      return current;
    }
    if (current >= 0) {
      throw new IOException("Unexpected data frame during fragmented message.");
    }
    return incoming;
  }

  private static int readPayloadLength(InputStream in, int lenByte, int limit) throws IOException {
    long length = lenByte;
    if (lenByte == 126) {
      length = (readByte(in) << 8) | readByte(in);
    } else if (lenByte == 127) {
      length = 0L;
      for (var i = 0; i < 8; i++) {
        length = (length << 8) | readByte(in);
      }
    }
    if (length < 0 || length > limit) {
      throw new IOException("WebSocket frame exceeds maximum size: " + length);
    }
    return (int) length;
  }

  private static byte[] readPayload(InputStream in, boolean masked, int length) throws IOException {
    var mask = masked ? readFully(in, 4) : null;
    var payload = readFully(in, length);
    if (mask != null) {
      for (var i = 0; i < payload.length; i++) {
        payload[i] = (byte) (payload[i] ^ mask[i & 3]);
      }
    }
    return payload;
  }

  private static int readByte(InputStream in) throws IOException {
    var b = in.read();
    if (b < 0) {
      throw new EOFException("Unexpected EOF in WebSocket frame.");
    }
    return b;
  }

  private static byte[] readFully(InputStream in, int length) throws IOException {
    var bytes = new byte[length];
    var offset = 0;
    while (offset < length) {
      var read = in.read(bytes, offset, length - offset);
      if (read < 0) {
        throw new EOFException("Unexpected EOF reading WebSocket payload.");
      }
      offset += read;
    }
    return bytes;
  }

  private static void writeLength(OutputStream out, int length) throws IOException {
    if (length < 126) {
      out.write(length);
    } else if (length <= 0xFFFF) {
      out.write(126);
      out.write((length >>> 8) & 0xFF);
      out.write(length & 0xFF);
    } else {
      out.write(127);
      long longLen = length;
      for (var shift = 56; shift >= 0; shift -= 8) {
        out.write((int) ((longLen >>> shift) & 0xFF));
      }
    }
  }
}
