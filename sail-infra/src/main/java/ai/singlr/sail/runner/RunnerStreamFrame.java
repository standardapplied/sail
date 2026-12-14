/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.Objects;

/**
 * Binary stream multiplexing frame carried over a runner WebSocket tunnel: {@code [1B op][4B
 * big-endian stream_id][payload...]}.
 */
public record RunnerStreamFrame(Op op, int streamId, byte[] payload) {

  public static final int HEADER_BYTES = 5;

  public enum Op {
    OPEN((byte) 1),
    OPENED((byte) 2),
    DATA((byte) 3),
    WINDOW((byte) 4),
    CLOSE((byte) 5);

    private final byte code;

    Op(byte code) {
      this.code = code;
    }

    public byte code() {
      return code;
    }

    public static Op of(byte code) {
      for (var value : values()) {
        if (value.code == code) {
          return value;
        }
      }
      throw new IllegalArgumentException("Unknown runner stream op: " + (code & 0xFF));
    }
  }

  public RunnerStreamFrame {
    Objects.requireNonNull(op, "op");
    payload = payload == null ? new byte[0] : Arrays.copyOf(payload, payload.length);
  }

  public byte[] payloadCopy() {
    return Arrays.copyOf(payload, payload.length);
  }

  public byte[] encode() {
    var buffer = ByteBuffer.allocate(HEADER_BYTES + payload.length);
    buffer.put(op.code());
    buffer.putInt(streamId);
    buffer.put(payload);
    return buffer.array();
  }

  public static RunnerStreamFrame decode(byte[] bytes) {
    if (bytes == null || bytes.length < HEADER_BYTES) {
      throw new IllegalArgumentException(
          "Runner stream frame must be at least " + HEADER_BYTES + " bytes.");
    }
    var buffer = ByteBuffer.wrap(bytes);
    var op = Op.of(buffer.get());
    var streamId = buffer.getInt();
    var body = new byte[bytes.length - HEADER_BYTES];
    buffer.get(body);
    return new RunnerStreamFrame(op, streamId, body);
  }
}
