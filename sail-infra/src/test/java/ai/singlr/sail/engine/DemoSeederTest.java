/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChangeLog;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class DemoSeederTest {

  @TempDir Path dir;
  private Sqlite db;
  private ProjectStore store;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(dir.resolve("test.db"));
    new SchemaManager(db).migrate();
    store = new ProjectStore(db);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void aPreparedDatabaseHoldsNoDemoUntilItIsAskedFor() {
    assertEquals(List.of(), store.list());
    assertNull(store.latestRev(DemoProject.NAME));
  }

  @Test
  void askingForTheDemoEntersTheBundledOneAsThisBoxsMachinery() {
    assertEquals(Optional.of(DemoProject.DEFINITION), DemoSeeder.definition(db, false, true));

    assertEquals(
        DemoProject.DEFINITION, store.findByName(DemoProject.NAME).orElseThrow().definition());
    assertEquals(
        List.of(Actor.SYSTEM_HANDLE),
        new ChangeLog(db)
            .history("project", DemoProject.NAME).stream().map(ChangeLog.Entry::actor).toList());
  }

  @Test
  void aDryRunShowsTheBundledDemoAndWritesNothing() {
    assertEquals(Optional.of(DemoProject.DEFINITION), DemoSeeder.definition(db, true, true));

    assertTrue(store.findByName(DemoProject.NAME).isEmpty());
    assertNull(store.latestRev(DemoProject.NAME));
  }

  @Test
  void aNodeNeverEntersTheDemoForItComesFromMainLikeAnyProject() {
    assertEquals(Optional.empty(), DemoSeeder.definition(db, false, false));

    assertTrue(store.findByName(DemoProject.NAME).isEmpty());
    assertNull(store.latestRev(DemoProject.NAME), "nothing for its next round to drop");
  }

  @Test
  void aNodeIsGivenTheDemoMainSentIt() {
    Acting.system(() -> store.upsert(DemoProject.DEFINITION));
    var held = store.latestRev(DemoProject.NAME);

    assertEquals(Optional.of(DemoProject.DEFINITION), DemoSeeder.definition(db, false, false));
    assertEquals(held, store.latestRev(DemoProject.NAME));
  }

  @Test
  void aDemoAlreadyThereIsGivenAsItIsAndNeverClobbered() {
    Acting.system(() -> store.upsert(TestDefinitions.yaml("name: demo\ndescription: mine\n")));
    var held = store.latestRev(DemoProject.NAME);

    assertEquals(
        Optional.of(TestDefinitions.described("demo", "mine")),
        DemoSeeder.definition(db, false, true));
    assertEquals(held, store.latestRev(DemoProject.NAME), "a customised demo is left untouched");
  }

  @Test
  void aPurgedDemoIsNotResurrected() {
    DemoSeeder.definition(db, false, true);
    assertTrue(Acting.system(() -> store.delete(DemoProject.NAME)), "purge tombstones the demo");

    assertEquals(Optional.empty(), DemoSeeder.definition(db, false, true));
    assertEquals(Optional.empty(), DemoSeeder.definition(db, true, true), "nor shown by a dry run");
    assertTrue(
        store.findByName(DemoProject.NAME).isEmpty(),
        "and the tombstone stands, so sync keeps it gone");
  }

  @Test
  void bundlesTheOutlineSetupScript() {
    assertTrue(DemoProject.files().containsKey("outline/setup.sh"));
    assertTrue(DemoProject.files().get("outline/setup.sh").contains("Outline Dev Environment"));
  }
}
