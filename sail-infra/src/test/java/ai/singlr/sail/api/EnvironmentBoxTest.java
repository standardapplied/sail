/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The box's side of channels' Environments as {@link SailOperations} builds it: a template read as
 * this box's builds keep it, a project's containers sized as its definition says, and the one place
 * this server tells the templates it moves.
 */
class EnvironmentBoxTest {

  private static final TemplateEdit.Editing ERINS =
      new TemplateEdit.Editing("erin", Instant.parse("2026-12-12T09:00:00Z"));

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
          operations(db, new ScriptedShellExecutor(new ShellExec.Result(0, "[]", "")))) {
        var box = operations.environmentBox();
        var told = new ArrayList<String>();
        box.moves().listen(told::add);

        assertEquals(
            TemplateBuildService.State.MISSING,
            box.templates().statuses(List.of(APP)).get("app").state());
        assertEquals(
            List.of(), box.resizer().reconcile(APP), "this box holds none of its containers");
        assertSame(box.moves(), operations.environmentBox().moves());
        assertFalse(box.verbs().attended("app"), "its verbs read this box's own Incus");
        assertEquals(
            "app's template has no edit open. Open one first: sail project template edit app.",
            assertThrows(IllegalStateException.class, () -> box.verbs().rest("app", ERINS, false))
                .getMessage(),
            "and are the engine's, under the template's lock");
        assertEquals(
            Optional.empty(),
            box.verbs().acting("erin"),
            "and nobody its roster does not hold acts on it");
        operations.environmentBox().moves().steps("app").onStep(1, 18, "Container created");
        assertEquals(List.of("app"), told);
      }
    }
  }

  /**
   * A save through the box's verbs searches the template for the git tokens its saver stored on
   * this box, read from the roster by their handle.
   */
  @Test
  void aSaveThroughTheBoxSearchesTheTemplateForTheGitTokensItsSaverStored() throws Exception {
    try (var db = Sqlite.open(dir.resolve("box.db"))) {
      new SchemaManager(db).migrate();
      var fdes = new FdeStore(db);
      fdes.logins()
          .storeGit(
              fdes.add("erin", null, "erin@x", "admin").id(),
              "git.example",
              "erins-own-stored-token");
      var incus =
          new ScriptedShellExecutor(new ShellExec.Result(0, "", ""))
              .onOk("incus storage list --format json", TestWorkspaces.POOL)
              .onOk(
                  "incus list --format json",
                  TestWorkspaces.template(
                      "app", "Running", "erin", Instant.parse("2026-12-12T09:00:00Z")))
              .onOk(
                  "incus snapshot list app--tmpl --format json",
                  "[{\"name\": \"v1\", \"created_at\": \"2026-11-12T08:00:00Z\"}]");
      try (var operations = operations(db, incus)) {
        var verbs = operations.environmentBox().verbs();
        verbs.save("app", "erin", "Added jq.", ERINS);
        assertEquals(
            Optional.of(new Actor("erin", Role.ADMIN, Actor.Lane.API)),
            verbs.acting("erin"),
            "whom a person acts as is read from this box's roster too");
      }

      assertEquals(List.of("erins-own-stored-token\n"), incus.inputs());
      assertTrue(
          incus.invocations().contains("incus snapshot create app--tmpl v2"),
          String.join("\n", incus.invocations()));
    }
  }

  private SailOperations operations(Sqlite db, ScriptedShellExecutor incus) {
    return OperationsFactory.create(db, incus, null, SyncScheduler.disabled(), SessionYield.NONE)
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
                }));
  }
}
