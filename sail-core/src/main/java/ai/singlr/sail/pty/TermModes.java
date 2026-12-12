/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.nio.charset.StandardCharsets;
import java.util.ArrayDeque;
import java.util.Arrays;

/**
 * The {@link InputModes} a terminal byte stream sets, and where each change took effect, so a
 * replay that starts at any offset still inside the journal is preceded by the modes in force
 * there. A client starts its terminal again from nothing before a replay, and a program sets
 * bracketed paste or pushes its Kitty keyboard flags once, at its start: once the journal has let
 * that start go, the client would type to it as to a program that never asked. Restoring the modes
 * of the replay's own first byte, not the stream's last, keeps what the replay itself sets applied
 * once: a push it holds is not doubled, and its output before an alternate screen is not drawn on
 * it.
 *
 * <p>Fed every byte the session's gather reads, like {@link TermBoundary}, through a parser of its
 * own that keeps a sequence split across reads and holds a few numbers, never the bytes: an escape
 * sequence (with intermediates), and a CSI sequence's private marker, intermediate and up to
 * {@value #MAX_PARAMS} parameters, a last one left empty not counted (a longer, sub-parameter or
 * malformed one is skipped); CAN and SUB cancel a sequence, ESC starts one anew wherever it comes
 * and a byte past ASCII or a DEL inside one is passed over, as in libghostty-vt's parser, so a
 * string (OSC, DCS, APC) is read past as text is, ending at the ESC of its terminator. It acts on
 * {@code CSI ? Pm h} and {@code l}, a full reset ({@code ESC c}), a soft reset ({@code CSI ! p}),
 * the keypad's {@code ESC =} and {@code ESC >}, modifyOtherKeys ({@code CSI > 4 ; 2 m}, and any
 * other {@code CSI > … m} or {@code CSI > … n} turning it off) and the Kitty keyboard flags ({@code
 * CSI > flags u} push, {@code CSI < n u} pop, {@code CSI = flags ; mode u} set; a push or a pop
 * given other than one parameter pushes no flags or pops one entry, as the client's does). Mode
 * save and restore ({@code CSI ? Pm s}, {@code r}) are not followed.
 *
 * <p>The changes are kept back to the journal's window, at most {@value #MAX_CHANGES} of them, and
 * the modes in force before the oldest one kept are kept with them: a replay from before it (only a
 * program that changed its modes more often than that within the window makes one) is preceded by
 * those, which hold every mode no later change touched, so a shell turning bracketed paste on and
 * off at each prompt never costs a long-lived program the flags it pushed once.
 *
 * <p>A terminal that shows the stream to a person ({@code sail session attach}) asks it for {@link
 * #leave}, the bytes that take every mode the stream set back off again.
 */
public final class TermModes {

  static final int MAX_PARAMS = 24;
  static final int MAX_CHANGES = 1024;

  private static final int MAX_PARAM_VALUE = 65_535;

  private enum State {
    GROUND,
    ESC,
    ESC_INTERMEDIATE,
    CSI
  }

  private record Change(long from, InputModes modes) {}

  private final long horizon;
  private final ArrayDeque<Change> changes = new ArrayDeque<>();
  private InputModes base = InputModes.DEFAULT;
  private final int[] params = new int[MAX_PARAMS];
  private InputModes modes = InputModes.DEFAULT;
  private State state = State.GROUND;
  private int count;
  private boolean digits;
  private byte marker;
  private byte intermediate;
  private boolean malformed;

  /**
   * Keeps the changes a replay of the newest {@code horizon} bytes can start under; 0 keeps none
   * but the modes in force now.
   */
  public TermModes(long horizon) {
    this.horizon = horizon;
  }

  /** Advances over {@code buf[0..len)}, which starts at {@code offset} of the stream. */
  public void feed(long offset, byte[] buf, int len) {
    for (var i = 0; i < len; i++) {
      var before = modes;
      step(buf[i]);
      if (modes != before && !modes.equals(before)) {
        record(offset + i + 1);
      }
    }
    forgetBefore(offset + len - horizon);
  }

  /** The bytes that bring a terminal just reset to the modes in force at {@code offset}. */
  byte[] restore(long offset) {
    var in = changes.descendingIterator();
    while (in.hasNext()) {
      var change = in.next();
      if (change.from() <= offset) {
        return ascii(change.modes().restore());
      }
    }
    return ascii(base.restore());
  }

  /**
   * The bytes that take a terminal showing the stream fed so far from the modes it set back to a
   * fresh terminal's: its Kitty flags popped, its alternate screen left, the rest reset.
   */
  public byte[] leave() {
    return ascii(modes.leave());
  }

  private static byte[] ascii(String sequences) {
    return sequences.getBytes(StandardCharsets.US_ASCII);
  }

  private void record(long from) {
    if (changes.size() == MAX_CHANGES) {
      base = changes.pollFirst().modes();
    }
    changes.addLast(new Change(from, modes));
  }

  /** Folds into {@link #base} every change in force by {@code start}. */
  private void forgetBefore(long start) {
    while (!changes.isEmpty() && changes.peekFirst().from() <= start) {
      base = changes.pollFirst().modes();
    }
  }

  private void step(byte b) {
    if (b == 0x18 || b == 0x1A) {
      state = State.GROUND;
      return;
    }
    if (b == 0x1B) {
      state = State.ESC;
      return;
    }
    if (b < 0 || b == 0x7F) {
      return;
    }
    switch (state) {
      case GROUND -> {}
      case ESC -> escape(b);
      case ESC_INTERMEDIATE -> {
        if (b >= 0x30 && b <= 0x7E) {
          state = State.GROUND;
        }
      }
      case CSI -> csi(b);
    }
  }

  private void escape(byte b) {
    switch (b) {
      case '[' -> {
        state = State.CSI;
        count = 0;
        digits = false;
        marker = 0;
        intermediate = 0;
        malformed = false;
        Arrays.fill(params, 0);
      }
      case 'c' -> {
        modes = InputModes.DEFAULT;
        state = State.GROUND;
      }
      case '=', '>' -> {
        modes = modes.withMode(66, b == '=');
        state = State.GROUND;
      }
      default -> {
        if (b >= 0x20 && b <= 0x2F) {
          state = State.ESC_INTERMEDIATE;
        } else if (b >= 0x30) {
          state = State.GROUND;
        }
      }
    }
  }

  private void csi(byte b) {
    if (b >= '0' && b <= '9') {
      parameter(b - '0');
    } else if (b == ';') {
      separator();
    } else if (b >= '<' && b <= '?' || b == ':') {
      malformed |= b == ':' || digits || count > 0 || marker != 0 || intermediate != 0;
      marker = b;
    } else if (b >= 0x20 && b <= 0x2F) {
      malformed |= intermediate != 0;
      intermediate = b;
    } else if (b >= 0x40 && b <= 0x7E) {
      state = State.GROUND;
      if (!malformed) {
        dispatch(b);
      }
    }
  }

  private void parameter(int digit) {
    malformed |= intermediate != 0 || count == MAX_PARAMS;
    if (!malformed) {
      params[count] = Math.min(params[count] * 10 + digit, MAX_PARAM_VALUE);
      digits = true;
    }
  }

  private void separator() {
    malformed |= intermediate != 0 || count == MAX_PARAMS;
    if (!malformed) {
      count++;
      digits = false;
    }
  }

  /** Acts on a whole sequence; a last parameter left empty is no parameter. */
  private void dispatch(byte last) {
    if (digits) {
      count++;
    }
    if (intermediate != 0) {
      if (intermediate == '!' && marker == 0 && last == 'p') {
        modes = modes.softReset();
      }
      return;
    }
    switch (marker) {
      case '?' -> {
        if (last == 'h' || last == 'l') {
          for (var i = 0; i < count; i++) {
            modes = modes.withMode(params[i], last == 'h');
          }
        }
      }
      case '>' -> {
        if (last == 'm') {
          modes = modes.withOtherKeys(count == 2 && params[0] == 4 && params[1] == 2);
        } else if (last == 'n') {
          modes = modes.withOtherKeys(false);
        } else if (last == 'u' && (count != 1 || params[0] <= InputModes.KeyFlags.ALL)) {
          modes = modes.withKeys(modes.keys().push(count == 1 ? params[0] : 0));
        }
      }
      case '<' -> {
        if (last == 'u') {
          modes = modes.withKeys(modes.keys().pop(count == 1 ? params[0] : 1));
        }
      }
      case '=' -> {
        var mode = count < 2 ? 1 : params[1];
        if (last == 'u' && params[0] <= InputModes.KeyFlags.ALL && mode >= 1 && mode <= 3) {
          modes = modes.withKeys(modes.keys().set(params[0], mode));
        }
      }
      default -> {}
    }
  }
}
