/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;

/**
 * A test's database as one walked into this release from 0.82.8 at {@code at}, holding the projects
 * it holds now: what migration 1021 records of a box that crosses ({@link SwitchStore#CROSSING}),
 * recorded again after the test seeded its projects, as the walk would have found them.
 */
public final class Crossings {

  private Crossings() {}

  /** Records {@code db} as crossed at {@code at}, holding its catalog's projects. */
  public static Sqlite crossed(Sqlite db, Instant at) {
    db.transaction(
        () -> {
          db.execute("DELETE FROM switch_settled");
          db.execute("DELETE FROM switch_projects");
          db.execute("DELETE FROM switch_crossing");
          SwitchStore.CROSSING.forEach(db::execute);
          db.execute("UPDATE switch_crossing SET at = ?1", at);
        });
    return db;
  }
}
