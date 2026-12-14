/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import java.util.List;
import java.util.Optional;

/**
 * The box's side of the switch to channels ({@link SwitchPass}): every instance as one read of
 * Incus says it, a workspace read again under its lock, and its spec label taken off. The one seam
 * between the pass, which decides, and Incus ({@link IncusSwitchBox}), which a unit test never
 * reaches.
 */
interface SwitchBox {

  /** What is done to a workspace under its lock, given it as Incus says it now: none once gone. */
  @FunctionalInterface
  interface Held {
    void on(Optional<BoxInstances.Instance> now) throws Exception;
  }

  /** Every instance on the box, read in one {@code incus list}. */
  List<BoxInstances.Instance> instances() throws Exception;

  /**
   * Does {@code held} to instance {@code name}, read again under its lock, when nothing else holds
   * that lock now (a start, an entry, a stop): answers whether it did.
   */
  boolean underLock(String name, Held held) throws Exception;

  /**
   * Takes the spec label off instance {@code name}, under its lock, which the caller holds: from
   * then on it is no spec's workspace, so its owner's thread may run in it.
   */
  void unspec(String name) throws Exception;
}
