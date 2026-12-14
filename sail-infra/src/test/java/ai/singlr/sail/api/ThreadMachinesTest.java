/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.nio.file.Path;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The box's side of threads' computers as {@link SailOperations} builds it: the catalog's projects
 * and each person acting as the role rule says, while they may act on this box.
 */
class ThreadMachinesTest {

  @TempDir Path dir;

  @Test
  void theBoxsMachinesReadItsCatalogAndActAsEachPersonTheRoleRuleSays() throws Exception {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");
      var ada = new FdeStore(db).add("ada", "Ada", "ada@example.com", "member").id();
      try (var operations =
          OperationsFactory.create(
                  db,
                  new ScriptedShellExecutor(),
                  null,
                  SyncScheduler.disabled(),
                  SessionYield.NONE)
              .useControlPlane(
                  db,
                  dir,
                  new SyncOperations(
                      db,
                      "main",
                      dir,
                      SyncConfig::unset,
                      target -> {
                        throw new IOException("main unavailable");
                      }))) {
        var machines = operations.threadMachines(() -> false);

        assertTrue(machines.maker().hasProject("acme"));
        assertFalse(machines.maker().hasProject("beta"));
        assertEquals(Optional.of("ada"), machines.people().apply(ada).map(Actor::handle));
        assertEquals(Optional.empty(), machines.people().apply("fde_nobody"));
        assertEquals(ComputerRules.RUNNING_CAP, machines.runningCap(), "no computers block");
        assertEquals(
            "A person has at least one computer running.",
            assertThrows(
                    IllegalArgumentException.class,
                    () -> new ThreadMachines(machines.maker(), machines.people(), 0, () -> false))
                .getMessage());
      }
    }
  }
}
