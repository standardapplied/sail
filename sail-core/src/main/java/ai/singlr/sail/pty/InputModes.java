/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.util.ArrayList;
import java.util.List;
import java.util.stream.Collectors;

/**
 * The modes a program sets on its terminal that change what the terminal sends it, as the client's
 * libghostty-vt keeps them: the switches (cursor keys, the application keypad, focus events,
 * alternate scroll, bracketed paste, colour-scheme and in-band size reports), the mouse's tracking
 * and its encoding (each one value, the last set; resetting any of its modes turns it off), the
 * screen shown, xterm's modifyOtherKeys, and the Kitty keyboard flags, a stack for each screen.
 *
 * @param switches a bit for each of {@link #SWITCHES} that is on
 * @param mouseEvent the mode that turned mouse tracking on, 0 for none
 * @param mouseFormat the mode that chose the mouse's encoding, 0 for X10's
 * @param screen the mode that switched to the alternate screen, 0 on the primary one
 * @param otherKeys whether modifyOtherKeys is at level 2
 * @param primaryKeys the Kitty keyboard flags of the primary screen
 * @param alternateKeys the Kitty keyboard flags of the alternate screen
 */
record InputModes(
    int switches,
    int mouseEvent,
    int mouseFormat,
    int screen,
    boolean otherKeys,
    KeyFlags primaryKeys,
    KeyFlags alternateKeys) {

  /** The DEC private modes that are each on or off alone. */
  static final List<Integer> SWITCHES = List.of(1, 66, 1004, 1007, 2004, 2031, 2048);

  private static final int CURSOR_KEYS = 1;
  private static final int KEYPAD = 66;
  private static final int LEGACY_ALTERNATE_SCREEN = 47;

  /** A terminal as it starts, and after a full reset: alternate scroll (1007) alone is on. */
  static final InputModes DEFAULT =
      new InputModes(bit(1007), 0, 0, 0, false, KeyFlags.EMPTY, KeyFlags.EMPTY);

  private static int bit(int mode) {
    return 1 << SWITCHES.indexOf(mode);
  }

  /** DEC private mode {@code mode} set ({@code on}) or reset; a mode not kept here changes none. */
  InputModes withMode(int mode, boolean on) {
    return switch (mode) {
      case 9, 1000, 1002, 1003 ->
          new InputModes(
              switches, on ? mode : 0, mouseFormat, screen, otherKeys, primaryKeys, alternateKeys);
      case 1005, 1006, 1015, 1016 ->
          new InputModes(
              switches, mouseEvent, on ? mode : 0, screen, otherKeys, primaryKeys, alternateKeys);
      case 47, 1047, 1049 ->
          new InputModes(
              switches,
              mouseEvent,
              mouseFormat,
              on ? (screen == 0 ? mode : screen) : 0,
              otherKeys,
              primaryKeys,
              alternateKeys);
      default -> {
        if (!SWITCHES.contains(mode)) {
          yield this;
        }
        var bit = bit(mode);
        yield new InputModes(
            on ? switches | bit : switches & ~bit,
            mouseEvent,
            mouseFormat,
            screen,
            otherKeys,
            primaryKeys,
            alternateKeys);
      }
    };
  }

  InputModes withOtherKeys(boolean on) {
    return new InputModes(
        switches, mouseEvent, mouseFormat, screen, on, primaryKeys, alternateKeys);
  }

  /** A soft reset (DECSTR): cursor keys, the keypad and modifyOtherKeys go back to normal. */
  InputModes softReset() {
    return withMode(CURSOR_KEYS, false).withMode(KEYPAD, false).withOtherKeys(false);
  }

  /** The Kitty keyboard flags of the screen shown. */
  KeyFlags keys() {
    return screen == 0 ? primaryKeys : alternateKeys;
  }

  /** {@code flags} as the Kitty keyboard flags of the screen shown. */
  InputModes withKeys(KeyFlags flags) {
    return screen == 0
        ? new InputModes(switches, mouseEvent, mouseFormat, screen, otherKeys, flags, alternateKeys)
        : new InputModes(switches, mouseEvent, mouseFormat, screen, otherKeys, primaryKeys, flags);
  }

  /**
   * The bytes that bring a terminal just reset to these modes, empty for {@link #DEFAULT}: the
   * modes set and reset, modifyOtherKeys, the primary screen's Kitty flags, then the alternate
   * screen with its own; an alternate screen not shown but holding flags is visited without being
   * cleared ({@code 47}) and left again.
   */
  String restore() {
    var set = new ArrayList<Integer>();
    var reset = new ArrayList<Integer>();
    for (var mode : SWITCHES) {
      var on = (switches & bit(mode)) != 0;
      if (on != ((DEFAULT.switches & bit(mode)) != 0)) {
        (on ? set : reset).add(mode);
      }
    }
    if (mouseEvent != 0) {
      set.add(mouseEvent);
    }
    if (mouseFormat != 0) {
      set.add(mouseFormat);
    }
    var out = new StringBuilder();
    out.append(dec(set, 'h')).append(dec(reset, 'l'));
    if (otherKeys) {
      out.append("\u001b[>4;2m");
    }
    out.append(primaryKeys.restore());
    if (screen != 0 || !alternateKeys.isEmpty()) {
      out.append(dec(List.of(screen == 0 ? LEGACY_ALTERNATE_SCREEN : screen), 'h'))
          .append(alternateKeys.restore());
      if (screen == 0) {
        out.append(dec(List.of(LEGACY_ALTERNATE_SCREEN), 'l'));
      }
    }
    return out.toString();
  }

  /**
   * The bytes that take a terminal from these modes, set on a fresh one by what it was shown, back
   * to {@link #DEFAULT}: the alternate screen's Kitty flags popped and the screen left (as its
   * program would on exit), the primary screen's popped, modifyOtherKeys and the mouse turned off,
   * and every switch back to its default.
   */
  String leave() {
    var out = new StringBuilder();
    if (screen != 0 || !alternateKeys.isEmpty()) {
      var alternate = screen == 0 ? LEGACY_ALTERNATE_SCREEN : screen;
      if (screen == 0) {
        out.append(dec(List.of(alternate), 'h'));
      }
      out.append(alternateKeys.leave()).append(dec(List.of(alternate), 'l'));
    }
    out.append(primaryKeys.leave());
    if (otherKeys) {
      out.append("\u001b[>4m");
    }
    var set = new ArrayList<Integer>();
    var reset = new ArrayList<Integer>();
    for (var mode : SWITCHES) {
      var on = (switches & bit(mode)) != 0;
      if (on != ((DEFAULT.switches & bit(mode)) != 0)) {
        (on ? reset : set).add(mode);
      }
    }
    if (mouseEvent != 0) {
      reset.add(mouseEvent);
    }
    if (mouseFormat != 0) {
      reset.add(mouseFormat);
    }
    return out.append(dec(reset, 'l')).append(dec(set, 'h')).toString();
  }

  private static String dec(List<Integer> modes, char action) {
    return modes.isEmpty()
        ? ""
        : modes.stream().map(String::valueOf).collect(Collectors.joining(";", "\u001b[?", ""))
            + action;
  }

  /**
   * One screen's Kitty keyboard flags as libghostty-vt keeps them: eight entries in a ring, the
   * current one at {@code top}; a push past eight overwrites the oldest, a pop clears the current
   * entry and steps back, and a pop of eight or more clears them all.
   *
   * @param slots the eight entries, five bits each, entry {@code i} at bit {@code 5 * i}
   * @param top the current entry
   */
  record KeyFlags(long slots, int top) {

    static final KeyFlags EMPTY = new KeyFlags(0, 0);

    /** The highest flag value the protocol defines: all five flags. */
    static final int ALL = 31;

    private static final int DEPTH = 8;

    int current() {
      return slot(top);
    }

    KeyFlags push(int flags) {
      var next = (top + 1) % DEPTH;
      return new KeyFlags(with(next, flags), next);
    }

    KeyFlags pop(int count) {
      if (count >= DEPTH) {
        return EMPTY;
      }
      var popped = this;
      for (var i = 0; i < count; i++) {
        popped = new KeyFlags(popped.with(popped.top, 0), (popped.top + DEPTH - 1) % DEPTH);
      }
      return popped;
    }

    /**
     * The current entry set to {@code flags} (mode 1), or'ed with them (2), or cleared of them (3).
     */
    KeyFlags set(int flags, int mode) {
      var now = current();
      var next =
          switch (mode) {
            case 1 -> flags;
            case 2 -> now | flags;
            default -> now & ~flags;
          };
      return new KeyFlags(with(top, next), top);
    }

    boolean isEmpty() {
      return slots == 0;
    }

    /**
     * Pushes onto an empty ring that make one that behaves as this one does: its entries from the
     * oldest that holds a flag to the current one. Every operation is relative to the current
     * entry, so the ring's rotation is not part of its behaviour.
     */
    String restore() {
      var out = new StringBuilder();
      for (var age = depth() - 1; age >= 0; age--) {
        out.append("\u001b[>").append(slot((top + DEPTH - age) % DEPTH)).append('u');
      }
      return out.toString();
    }

    /** The pop that takes the entries {@link #restore} pushes off again. */
    String leave() {
      var depth = depth();
      return depth == 0 ? "" : "\u001b[<" + depth + "u";
    }

    /** How many entries, from the oldest that holds a flag to the current one, are in use. */
    private int depth() {
      for (var age = DEPTH - 1; age >= 0; age--) {
        if (slot((top + DEPTH - age) % DEPTH) != 0) {
          return age + 1;
        }
      }
      return 0;
    }

    private int slot(int index) {
      return (int) (slots >>> (5 * index)) & ALL;
    }

    private long with(int index, int flags) {
      return slots & ~((long) ALL << (5 * index)) | (long) flags << (5 * index);
    }
  }
}
