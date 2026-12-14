/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;

/**
 * Wires a hand-built {@link SailOperations} to its control-plane database, as {@link
 * OperationsFactory} wires every production instance.
 */
public final class TestControlPlane {

  private TestControlPlane() {}

  /** {@code operations} over {@code db}. */
  public static SailOperations standalone(SailOperations operations, Sqlite db, Path projects) {
    return operations.useControlPlane(db, projects);
  }

  /** {@code operations} over {@code db} as the box whose operator is {@code boxHandle}. */
  public static SailOperations on(
      SailOperations operations, Sqlite db, Path projects, String boxHandle) {
    return operations.useControlPlane(db, projects, () -> boxHandle);
  }
}
