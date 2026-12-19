/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.nio.charset.StandardCharsets;
import java.util.Objects;

/**
 * Streaming VT/OSC attention scanner for a raw PTY byte stream (L1/L2).
 *
 * <p>Scans 7-bit ESC-framed PTY output (intentionally ignoring raw 8-bit C1 bytes such as {@code
 * 0x9C} so valid UTF-8 continuation bytes like {@code ✓} never corrupt escape framing), delegates
 * completed OSC payloads to {@link OscAttention}, and tracks dual-slot precedence in {@link
 * AttentionState}.
 *
 * <p>Callers must synchronize {@link #feed} and {@link #clear} externally (under {@link
 * PtySession}'s {@code fanout} lock). {@link #current()} is a lock-free volatile read.
 */
final class TermAttention {

  static final int MAX_OSC_BYTES = 4096;

  private enum State {
    GROUND,
    ESC,
    CSI,
    OSC,
    OSC_ESC,
    STRING,
    STRING_ESC
  }

  /** Result of feeding one output chunk into {@link TermAttention}. */
  record Update(boolean changed, byte[] statusQueryReply) {}

  private final AttentionState slots;
  private final byte[] oscBuf = new byte[MAX_OSC_BYTES];
  private State state = State.GROUND;
  private int oscLen;
  private boolean oscOverflow;
  private boolean hasPersisted;
  private long lastPersistNanos;

  TermAttention() {
    this(PtyMessage.Attention.NONE);
  }

  TermAttention(PtyMessage.Attention initial) {
    this.slots = new AttentionState(initial);
  }

  /** The strongest unread attention currently active, or {@link PtyMessage.Attention#NONE}. */
  PtyMessage.Attention current() {
    return slots.current();
  }

  /** Clears both attention slots. Returns {@code true} if unread attention was cleared. */
  boolean clear() {
    return slots.clear();
  }

  /** Returns whether a gather-thread transition warrants rewriting the sidecar now. */
  boolean shouldPersist(
      PtyMessage.Attention before, PtyMessage.Attention after, long nowNanos, long cooldownNanos) {
    if (before.isEmpty()
        || after.isEmpty()
        || !before.kind().equals(after.kind())
        || !hasPersisted
        || nowNanos - lastPersistNanos >= cooldownNanos) {
      hasPersisted = true;
      lastPersistNanos = nowNanos;
      return true;
    }
    return false;
  }

  /**
   * Advances the VT/OSC parser over {@code buf[0..len)}. Suppresses raising new attention when
   * {@code shown} is {@code true} while still tracking parser state and detecting {@code OSC
   * 7501;?} capability queries.
   */
  Update feed(byte[] buf, int len, boolean shown, long nowMillis) {
    var before = slots.current();
    byte[] queryReply = null;
    for (var i = 0; i < len; i++) {
      var reply = step(buf[i] & 0xFF, shown, nowMillis);
      if (reply != null) {
        queryReply = reply;
      }
    }
    var after = slots.recompute();
    return new Update(!Objects.equals(before, after), queryReply);
  }

  private byte[] step(int b, boolean shown, long nowMillis) {
    return switch (state) {
      case GROUND -> {
        if (b == 0x1B) {
          state = State.ESC;
        } else if (b == 0x07) {
          slots.raiseSignal(new PtyMessage.Attention("bell", "", "", "", nowMillis), shown);
        }
        yield null;
      }
      case ESC -> {
        onEsc(b);
        yield null;
      }
      case CSI -> {
        if (b == 0x1B) {
          state = State.ESC;
        } else if (b == 0x18 || b == 0x1A || b >= 0x40 && b <= 0x7E) {
          state = State.GROUND;
        }
        yield null;
      }
      case OSC -> onOscByte(b, shown, nowMillis);
      case OSC_ESC -> onOscEscByte(b, shown, nowMillis);
      case STRING -> {
        if (b == 0x1B) {
          state = State.STRING_ESC;
        } else if (b == 0x18 || b == 0x1A) {
          state = State.GROUND;
        }
        yield null;
      }
      case STRING_ESC -> {
        if (b == '\\') {
          state = State.GROUND;
        } else if (b != 0x1B) {
          state = State.STRING;
        }
        yield null;
      }
    };
  }

  private void onEsc(int b) {
    switch (b) {
      case '[' -> state = State.CSI;
      case ']' -> {
        oscLen = 0;
        oscOverflow = false;
        state = State.OSC;
      }
      case 'P', 'X', '^', '_' -> state = State.STRING;
      case 0x1B -> state = State.ESC;
      case 'c' -> {
        slots.dropBlocked();
        state = State.GROUND;
      }
      default -> state = State.GROUND;
    }
  }

  private byte[] onOscByte(int b, boolean shown, long nowMillis) {
    if (b == 0x07) {
      state = State.GROUND;
      return finishOsc(false, shown, nowMillis);
    }
    if (b == 0x1B) {
      state = State.OSC_ESC;
      return null;
    }
    if (b == 0x18 || b == 0x1A) {
      oscLen = 0;
      oscOverflow = false;
      state = State.GROUND;
      return null;
    }
    if (!oscOverflow && oscLen < MAX_OSC_BYTES) {
      oscBuf[oscLen++] = (byte) b;
    } else {
      oscOverflow = true;
    }
    return null;
  }

  private byte[] onOscEscByte(int b, boolean shown, long nowMillis) {
    if (b == '\\') {
      state = State.GROUND;
      return finishOsc(true, shown, nowMillis);
    }
    oscLen = 0;
    oscOverflow = false;
    onEsc(b);
    return null;
  }

  private byte[] finishOsc(boolean st, boolean shown, long nowMillis) {
    var overflow = oscOverflow;
    var length = oscLen;
    oscLen = 0;
    oscOverflow = false;
    if (overflow || length == 0) {
      return null;
    }
    var payload = new String(oscBuf, 0, length, StandardCharsets.UTF_8);
    var parsed = OscAttention.parse(payload, st, nowMillis);
    return switch (parsed) {
      case null -> null;
      case OscAttention.Parsed.Query(var reply) -> reply;
      case OscAttention.Parsed.Signal(var attn) -> {
        slots.raiseSignal(attn, shown);
        yield null;
      }
      case OscAttention.Parsed.StatusSet(var id, var attn) -> {
        slots.setStatus(id, attn, shown);
        yield null;
      }
      case OscAttention.Parsed.StatusClear(var id, var all, var blockedOnly) -> {
        slots.clearStatus(id, all, blockedOnly);
        yield null;
      }
      case OscAttention.Parsed.PromptReset ignored -> {
        slots.dropBlocked();
        yield null;
      }
    };
  }
}
