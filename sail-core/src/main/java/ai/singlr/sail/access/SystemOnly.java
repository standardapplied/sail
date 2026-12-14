/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.access;

import ai.singlr.sail.identity.Actor;

/** Guards reserved system-owned resources that only Sail itself may mutate. */
public final class SystemOnly {

  private SystemOnly() {}

  /** Throws {@link IllegalArgumentException} unless {@code actor} is Sail itself. */
  public static void requireSail(Actor actor, String message) {
    if (!actor.isSail()) {
      throw new IllegalArgumentException(message);
    }
  }
}
