/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.Arrays;
import java.util.Objects;
import java.util.Optional;

/**
 * The last stop or delete that left a thread's computer unchanged: which verb was asked, and why it
 * changed nothing, kept for the computer's owner until the next state change.
 */
public record ComputerEnd(Verb verb, String reason) {

  public enum Verb {
    STOP("stop"),
    DELETE("delete");

    private final String wire;

    Verb(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Verb> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  public ComputerEnd {
    Objects.requireNonNull(verb, "verb");
    Strings.requireNonBlank(reason, "Reason");
  }

  static ComputerEnd of(String verb, String reason) {
    if (verb == null || reason == null) {
      return null;
    }
    return new ComputerEnd(Verb.of(verb).orElseThrow(), reason);
  }
}
