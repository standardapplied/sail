/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The box's side of channels' Environments as {@link SailOperations} builds it: a template read as
 * this box's builds keep it, a project's containers sized as its definition says, and the one place
 * this server tells the templates it moves.
 */
class EnvironmentBoxTest {

  private static final ProjectDefinition APP =
      new ProjectDefinition(
          "app",
          null,
          new ProjectDefinition.Resources(2, "4GB", "30GB"),
          null,
          null,
          null,
          null,
          null,
          null,
          null,
          null);

  @TempDir Path dir;

  @Test
  void theBoxReadsItsTemplatesSizesItsContainersAndTellsItsMovesInOnePlace() throws Exception {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      try (var operations =
          OperationsFactory.create(
                  db,
                  new ScriptedShellExecutor(new ShellExec.Result(0, "[]", "")),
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
        var box = operations.environmentBox();
        var told = new ArrayList<String>();
        box.moves().listen(told::add);

        assertEquals(
            TemplateBuildService.State.MISSING,
            box.templates().statuses(List.of(APP)).get("app").state());
        assertEquals(
            List.of(), box.resizer().reconcile(APP), "this box holds none of its containers");
        assertSame(box.moves(), operations.environmentBox().moves());
        operations.environmentBox().moves().steps("app").onStep(1, 18, "Container created");
        assertEquals(List.of("app"), told);
      }
    }
  }
}
