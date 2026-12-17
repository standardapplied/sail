/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import java.util.Locale;
import java.util.Optional;

/**
 * Policy governing which company mutations execute automatically and which pause for Sail Inbox
 * approval.
 */
public enum ApprovalPolicy {
  AUTO("auto"),
  ASK_BLUEPRINT("ask_blueprint"),
  ASK_OUTBOUND("ask_outbound"),
  ASK_ALL("ask_all");

  private final String wire;

  ApprovalPolicy(String wire) {
    this.wire = wire;
  }

  public String wire() {
    return wire;
  }

  public static Optional<ApprovalPolicy> of(String wire) {
    if (wire == null || wire.isBlank()) {
      return Optional.empty();
    }
    var normalized = wire.strip().toLowerCase(Locale.ROOT);
    for (var policy : values()) {
      if (policy.wire.equals(normalized)) {
        return Optional.of(policy);
      }
    }
    return Optional.empty();
  }
}
