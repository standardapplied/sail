/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import java.util.BitSet;

/** Parses one field of a 5-field cron expression into its matched integer bit set. */
final class CronField {

  private CronField() {}

  static BitSet parse(String field, int min, int max, boolean foldSevenToZero, String label) {
    var bits = new BitSet(max + 1);
    for (var item : field.split(",", -1)) {
      if (item.isEmpty()) {
        throw new IllegalArgumentException(
            "Empty token in cron " + label + " field: '" + field + "'.");
      }
      parseItem(item, min, max, foldSevenToZero, label, bits);
    }
    if (bits.isEmpty()) {
      throw new IllegalArgumentException(
          "Cron " + label + " field matched no values: '" + field + "'.");
    }
    return bits;
  }

  private static void parseItem(
      String item, int min, int max, boolean foldSevenToZero, String label, BitSet bits) {
    var slash = item.indexOf('/');
    var step = 1;
    var rangePart = item;
    if (slash >= 0) {
      if (item.indexOf('/', slash + 1) >= 0) {
        throw new IllegalArgumentException(
            "Invalid step in cron " + label + " field: '" + item + "'.");
      }
      step = parseNumber(item.substring(slash + 1), 1, max, label);
      rangePart = item.substring(0, slash);
    }
    var upper = foldSevenToZero ? 6 : max;
    int start;
    int end;
    if (rangePart.equals("*")) {
      start = min;
      end = upper;
    } else {
      var dash = rangePart.indexOf('-');
      if (dash >= 0) {
        if (rangePart.indexOf('-', dash + 1) >= 0) {
          throw new IllegalArgumentException(
              "Invalid range in cron " + label + " field: '" + item + "'.");
        }
        start = parseNumber(rangePart.substring(0, dash), min, max, label);
        end = parseNumber(rangePart.substring(dash + 1), min, max, label);
        if (start > end) {
          throw new IllegalArgumentException(
              "Reversed range in cron " + label + " field: '" + item + "'.");
        }
      } else {
        start = parseNumber(rangePart, min, max, label);
        if (slash >= 0 && foldSevenToZero && start == 7) {
          start = 0;
        }
        end = slash >= 0 ? upper : start;
      }
    }
    for (var value = start; value <= end; value += step) {
      bits.set(foldSevenToZero && value == 7 ? 0 : value);
    }
  }

  private static int parseNumber(String raw, int min, int max, String label) {
    if (raw.isEmpty()) {
      throw new IllegalArgumentException("Missing number in cron " + label + " field.");
    }
    int value;
    try {
      value = Integer.parseInt(raw);
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException(
          "Invalid number '" + raw + "' in cron " + label + " field.", e);
    }
    if (value < min || value > max) {
      throw new IllegalArgumentException(
          "Value "
              + value
              + " out of range ["
              + min
              + ", "
              + max
              + "] in cron "
              + label
              + " field.");
    }
    return value;
  }
}
