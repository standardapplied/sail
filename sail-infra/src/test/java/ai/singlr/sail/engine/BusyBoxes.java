/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

/** A busy box's refusal as the workspaces say it, for tests outside their package. */
public final class BusyBoxes {

  private BusyBoxes() {}

  /** What a create waited past {@link Workspaces#CREATE_WAIT} for another is refused with. */
  public static Workspaces.Busy creating() {
    return Workspaces.Busy.creating();
  }
}
