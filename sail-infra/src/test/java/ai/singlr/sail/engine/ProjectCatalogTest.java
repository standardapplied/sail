/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ProjectCatalogTest {

  @TempDir Path dir;

  @Test
  void aDefinitionIsRecordedAsTheOperatorTheCallerResolved() {
    var catalog = dir.resolve("sail.db");
    var mady = new Actor("mady", Role.MEMBER, Actor.Lane.CLI);

    assertDoesNotThrow(
        () -> new ProjectCatalog(catalog).create(TestDefinitions.named("web"), mady));

    try (var db = Sqlite.open(catalog)) {
      assertEquals("mady", new ProjectStore(db).findByName("web").orElseThrow().updatedBy());
    }
  }

  @Test
  void aDefinitionTheCatalogDidNotTakeIsNotRecordedAndTheFailureNamesTheProject() throws Exception {
    var unopenable = Files.createDirectory(dir.resolve("not-a-database"));

    var failed =
        assertThrows(
            IllegalStateException.class,
            () ->
                new ProjectCatalog(unopenable)
                    .create(
                        TestDefinitions.named("web"),
                        new Actor("uday", Role.ADMIN, Actor.Lane.CLI)));

    assertTrue(
        failed.getMessage().startsWith("Project 'web' was not recorded in the catalog: "),
        failed.getMessage());
    assertNotNull(failed.getCause(), "the cause rides along");
  }

  @Test
  void aCatalogNotYetMadeHoldsNoDefinitionAndIsNotMadeByTheRead() {
    var missing = dir.resolve("none.db");

    assertEquals(Optional.empty(), new ProjectCatalog(missing).read("web"));
    assertFalse(Files.exists(missing));
  }

  @Test
  void aSecondCreateOfANameIsRefusedAsTheNameTakenAndLeavesTheFirst() {
    var catalog = new ProjectCatalog(dir.resolve("sail.db"));
    var uday = new Actor("uday", Role.ADMIN, Actor.Lane.CLI);
    catalog.create(TestDefinitions.described("web", "first"), uday);

    var taken =
        assertThrows(
            ProjectStore.NameTaken.class,
            () -> catalog.create(TestDefinitions.described("web", "second"), uday));

    assertEquals("A project named web already exists.", taken.getMessage());
    assertEquals("first", catalog.read("web").orElseThrow().description());
  }

  @Test
  void aSectionIsWrittenOverTheVersionItWasReadFromAndRefusedOverAnyOther() {
    var catalog = new ProjectCatalog(dir.resolve("sail.db"));
    var uday = new Actor("uday", Role.ADMIN, Actor.Lane.CLI);
    catalog.create(TestDefinitions.described("web", "Storefront"), uday);
    var read = catalog.read("web").orElseThrow();

    catalog.writeSection("web", Section.IMAGE, read, image(read, "x/1"), uday);
    var stale =
        assertThrows(
            ProjectStore.StaleSection.class,
            () -> catalog.writeSection("web", Section.IMAGE, read, image(read, "x/2"), uday));

    assertEquals(
        "The image section of project 'web' changed since it was read. Read it again, then write"
            + " it.",
        stale.getMessage());
    assertEquals("x/1", catalog.read("web").orElseThrow().image());
    assertEquals("Storefront", catalog.read("web").orElseThrow().description());
  }

  @Test
  void anEditWritesTheSectionsItChangesAndOneThatChangesNothingWritesNone() {
    var catalog = new ProjectCatalog(dir.resolve("sail.db"));
    var uday = new Actor("uday", Role.ADMIN, Actor.Lane.CLI);
    catalog.create(TestDefinitions.described("web", "Storefront"), uday);
    var read = catalog.read("web").orElseThrow();
    var edited =
        ProjectDefinitionJson.withSection(
            image(read, "x/1"), Section.DESCRIPTION, "\"The storefront\"");

    assertEquals(
        List.of(Section.DESCRIPTION, Section.IMAGE), catalog.writeChanged(read, edited, uday));
    assertEquals(List.of(), catalog.writeChanged(edited, edited, uday));

    assertEquals(edited, catalog.read("web").orElseThrow());
    assertThrows(
        ProjectStore.StaleSection.class,
        () -> catalog.writeChanged(read, image(read, "x/2"), uday),
        "an edit of a section written since it was read is refused");
  }

  private static ProjectDefinition image(ProjectDefinition definition, String image) {
    return ProjectDefinitionJson.withSection(definition, Section.IMAGE, "\"" + image + "\"");
  }
}
