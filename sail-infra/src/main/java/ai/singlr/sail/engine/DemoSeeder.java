/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import java.util.Optional;

/**
 * Enters the bundled {@link DemoProject} into the control-plane catalog when {@code sail project
 * demo} asks for it, and at no other time: a box holds no demo until someone runs that command.
 * Only main or a box that syncs with nobody enters it ({@link NodeIdentity#authoritative}): a node
 * gets the demo from main like any project, once an admin grants it, and one entered there would be
 * dropped by its next round.
 */
public final class DemoSeeder {

  private DemoSeeder() {}

  /**
   * The definition {@code sail project demo} provisions: the catalog's, or the bundled one, entered
   * first unless {@code dryRun}, when the catalog has never recorded a demo. The check is the
   * change-log history, not just the live row, so a demo that was purged ({@code project destroy
   * demo --purge} leaves a deletion tombstone) is not resurrected, which would undo the team-wide
   * purge on the next sync. Empty when this box has no demo and may not enter one.
   */
  public static Optional<ProjectDefinition> definition(Sqlite db, boolean dryRun) {
    return definition(db, dryRun, NodeIdentity.authoritative());
  }

  /** As {@link #definition(Sqlite, boolean)} on a box that is main or standalone when asked. */
  static Optional<ProjectDefinition> definition(Sqlite db, boolean dryRun, boolean authoritative) {
    var store = new ProjectStore(db);
    if (authoritative && store.latestRev(DemoProject.NAME) == null) {
      if (!dryRun) {
        Actor.run(Actor.system(), () -> store.upsert(DemoProject.DEFINITION));
      }
      return Optional.of(DemoProject.DEFINITION);
    }
    return store.findByName(DemoProject.NAME).map(ProjectStore.ProjectRow::definition);
  }
}
