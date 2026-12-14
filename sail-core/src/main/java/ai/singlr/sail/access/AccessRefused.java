/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.access;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.util.Objects;

/**
 * Thrown by a store when {@link Access} refuses the bound {@link ai.singlr.sail.identity.Actor}'s
 * write, carrying the structured {@link Refusal} so every door translates it to its own envelope.
 */
public final class AccessRefused extends RuntimeException implements Remedied {

  private final transient Refusal refusal;

  public AccessRefused(Refusal refusal) {
    super(Remedied.message(Objects.requireNonNull(refusal, "refusal").message(), refusal.fix()));
    this.refusal = refusal;
  }

  public Refusal refusal() {
    return refusal;
  }

  @Override
  public String reason() {
    return refusal.message();
  }

  @Override
  public Remedy remedy() {
    return refusal.fix();
  }
}
