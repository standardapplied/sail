/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

/**
 * The access level a room agent holds — full write access or read-only. The canonical wire form is
 * snake_case ({@code full} / {@code read_only}), the one spelling every surface uses.
 */
public enum EngagementMode {
  FULL("full"),
  READ_ONLY("read_only");

  private final String wire;

  EngagementMode(String wire) {
    this.wire = wire;
  }

  /** The canonical wire form. */
  public String wire() {
    return wire;
  }

  /** Whether this is the full-access mode. */
  public boolean isFull() {
    return this == FULL;
  }

  /**
   * The mode for a wire string, {@code full} or {@code read_only}. Throws on a blank or
   * unrecognized value; callers apply their own default for an absent mode.
   */
  public static EngagementMode of(String mode) {
    if (FULL.wire.equals(mode)) {
      return FULL;
    }
    if (READ_ONLY.wire.equals(mode)) {
      return READ_ONLY;
    }
    throw new IllegalArgumentException(
        "Engagement mode must be '"
            + FULL.wire
            + "' or '"
            + READ_ONLY.wire
            + "', got '"
            + mode
            + "'.");
  }
}
