/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.Objects;

/** Thrown when a message's {@code mentions} list breaks a mention rule. */
public final class MessagingMentionException extends RuntimeException {

  public enum Why {
    UNKNOWN("unknown"),
    DUPLICATE("duplicate"),
    NOT_IN_CHANNEL("not_in_channel"),
    TOO_MANY("too_many");

    private final String wire;

    Why(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }
  }

  private final Why why;

  public MessagingMentionException(Why why, String message) {
    super(message);
    this.why = Objects.requireNonNull(why, "why");
  }

  public Why why() {
    return why;
  }
}
