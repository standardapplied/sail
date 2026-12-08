/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.RuntimeCatalog;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.ProjectCatalog;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ProjectRuntimeCommandTest {

  @TempDir Path dir;
  private ProjectMutations mutations;

  @BeforeEach
  void aCatalogHoldingAcme() {
    mutations =
        new ProjectMutations(
            new ProjectCatalog(dir.resolve("sail.db")),
            () -> new Actor("uday", Role.ADMIN, Actor.Lane.CLI));
    mutations
        .catalog()
        .create(
            TestDefinitions.yaml("name: acme\nimage: ubuntu/24.04\ndescription: Storefront\n"),
            new Actor("uday", Role.ADMIN, Actor.Lane.CLI));
  }

  @Test
  void addCopiesStarterRecipeIntoDefinitionInOrderAndPrintsApplyHint() {
    var first = add("acme", "jdk=26");
    var second = add("acme", "bun=1.3.3");

    assertEquals(0, first.exit(), first.err());
    assertEquals(0, second.exit(), second.err());
    assertEquals(
        "  ✓ Added runtime 'jdk' (26) to acme. The template is rebuilt at the next build, or bring"
            + " its container to it with: "
            + OperatorCommand.here().sail("project apply acme")
            + "\n",
        first.out());
    assertEquals(List.of("jdk", "bun"), List.copyOf(acme().runtimes().entries().keySet()));
    assertEquals(RuntimeCatalog.recipe("jdk", "26"), acme().runtimes().entries().get("jdk"));
    assertEquals(RuntimeCatalog.recipe("bun", "1.3.3"), acme().runtimes().entries().get("bun"));
  }

  @Test
  void addSupportsJsonAndDryRunWithoutWriting() {
    var dry = add("acme", "node=24.14.1", "--dry-run");
    assertEquals(0, dry.exit(), dry.err());
    assertEquals("[dry-run] add runtime 'node' to 'acme'\n", dry.out());
    assertNull(acme().runtimes());

    var jsonRun = add("acme", "node=24.14.1", "--json");
    assertEquals(0, jsonRun.exit(), jsonRun.err());
    var parsed = YamlUtil.parseMap(jsonRun.out());
    assertEquals("acme", parsed.get("name"));
    assertEquals("add-runtime", parsed.get("action"));
    assertEquals("node", parsed.get("runtime"));
    assertEquals("24.14.1", parsed.get("version"));
  }

  @Test
  void addRefusesUnknownMissingVersionDuplicateAndViewer() {
    var unknown = add("acme", "rust=1.80");
    assertEquals(1, unknown.exit());
    assertEquals(
        "  ✗ 'rust' is not in the runtime catalog. Available: jdk, maven, node, bun.\n",
        unknown.err());

    var noVersion = add("acme", "jdk");
    assertEquals(1, noVersion.exit());
    assertEquals("  ✗ jdk needs a version: pass jdk=<version>.\n", noVersion.err());

    assertEquals(0, add("acme", "jdk=26").exit());
    var duplicate = add("acme", "jdk=25");
    assertEquals(1, duplicate.exit());
    assertEquals("  ✗ Runtime 'jdk' already exists.\n", duplicate.err());

    mutations =
        new ProjectMutations(
            mutations.catalog(), () -> new Actor("vic", Role.VIEWER, Actor.Lane.CLI));
    var viewer = add("acme", "bun=1.3.3");
    assertEquals(1, viewer.exit());
    assertEquals(1, add("acme", "bun=1.3.3", "--dry-run").exit());
  }

  @Test
  void removeDeletesOneRuntimeAndClearsSectionWhenLastIsRemoved() {
    assertEquals(0, add("acme", "jdk=26").exit());
    assertEquals(0, add("acme", "maven=3.9.14").exit());

    var dry = remove("acme", "jdk", "--dry-run");
    assertEquals(0, dry.exit(), dry.err());
    assertEquals("[dry-run] remove runtime 'jdk' from 'acme'\n", dry.out());
    assertEquals(List.of("jdk", "maven"), List.copyOf(acme().runtimes().entries().keySet()));

    var first = remove("acme", "jdk");
    assertEquals(0, first.exit(), first.err());
    assertEquals(
        "  ✓ Removed runtime 'jdk' from acme. The template is rebuilt at the next build, or bring"
            + " its container to it with: "
            + OperatorCommand.here().sail("project apply acme")
            + "\n",
        first.out());
    assertEquals(List.of("maven"), List.copyOf(acme().runtimes().entries().keySet()));

    var second = remove("acme", "maven", "--json");
    assertEquals(0, second.exit(), second.err());
    var parsed = YamlUtil.parseMap(second.out());
    assertEquals("acme", parsed.get("name"));
    assertEquals("remove-runtime", parsed.get("action"));
    assertEquals("maven", parsed.get("runtime"));
    assertNull(acme().runtimes());
  }

  @Test
  void removeRefusesMissingRuntimeAndViewer() {
    var missing = remove("acme", "bun");
    assertEquals(1, missing.exit());
    assertEquals("  ✗ Runtime 'bun' not found.\n", missing.err());

    assertEquals(0, add("acme", "bun=1.3.3").exit());
    mutations =
        new ProjectMutations(
            mutations.catalog(), () -> new Actor("vic", Role.VIEWER, Actor.Lane.CLI));
    assertEquals(1, remove("acme", "bun").exit());
    assertEquals(1, remove("acme", "bun", "--dry-run").exit());
  }

  private CommandRun add(String... args) {
    return CommandRun.of(new ProjectAddRuntimeCommand(mutations), args);
  }

  private CommandRun remove(String... args) {
    return CommandRun.of(new ProjectRemoveRuntimeCommand(mutations), args);
  }

  private ProjectDefinition acme() {
    return mutations.catalog().read("acme").orElseThrow();
  }
}
