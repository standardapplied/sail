/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.nio.file.Path;
import java.util.Optional;

/**
 * Prepares this box's database when it is opened: on {@code sail server start} and {@code sail
 * migrate}.
 */
public final class BoxDatabase {

  private BoxDatabase() {}

  /**
   * Creates or migrates {@code db}'s schema: answers the copy of the database taken before its
   * schema moved, none when it did not move.
   */
  public static Optional<Path> prepare(Sqlite db) {
    return new SchemaManager(db).migrate();
  }
}
