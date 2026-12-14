/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.ContainerAgentProcess;
import ai.singlr.sail.engine.Databases;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.store.FdeSshKeyStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Exercises the host-side catalog and identity lanes wired through {@link HostLanes}. */
@ActingAs
class HostLanesTest {

  private static final Actor ADMIN = new Actor("ada", Role.ADMIN, Actor.Lane.CLI);

  private final Databases databases = new Databases();
  @TempDir Path tempDir;

  @AfterEach
  void tearDown() {
    databases.close();
  }

  private Sqlite openMigrated() {
    var db = databases.open(tempDir.resolve("sail-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    return db;
  }

  @Test
  void catalogLaneReadsRenamesUndoesAndDestroysProjects() {
    var db = openMigrated();
    var projectStore = new ProjectStore(db);
    var fdeStore = new FdeStore(db);
    fdeStore.add("ada", "Ada", "ada@x.dev", "admin");
    var shell = new ScriptedShellExecutor();
    var ops =
        new SailOperations(
                shell,
                ProjectReader.ofCatalog(projectStore),
                projectStore,
                fdeStore,
                SessionYield.NONE,
                new ContainerAgentProcess(shell),
                Workspaces.onThisBox(shell),
                () -> "ada")
            .useControlPlane(db, tempDir.resolve("projects"), () -> "ada");

    Actor.run(
        ADMIN,
        () -> {
          projectStore.upsert(TestDefinitions.yaml("name: acme\nimage: ubuntu/24.04\n"));
          new FileStore(db)
              .put(
                  "acme",
                  "notes.md",
                  new ByteArrayInputStream("hello".getBytes(StandardCharsets.UTF_8)),
                  0644);
        });

    var catalog = ops.catalog();
    assertEquals(List.of("acme"), Acting.by(ADMIN, catalog::projectsWithFiles));
    assertEquals("acme", Acting.by(ADMIN, () -> catalog.readable("acme").name()));
    assertEquals("acme", Acting.by(ADMIN, () -> catalog.definitions().require("acme").name()));

    var renamed = catalog.rename("acme", "globex");
    assertEquals("globex", renamed.to());
    catalog.undoRename(renamed);
    assertEquals("acme", Acting.by(ADMIN, () -> catalog.readable("acme").name()));

    assertFalse(catalog.destroy("acme", false).purged());
    assertTrue(catalog.destroy("acme", true).purged());
    assertFalse(catalog.destroy("acme", true).purged());
  }

  @Test
  void identityLaneResolvesActivePeopleKeysGitTokensAndGatewayDecisions() {
    var db = openMigrated();
    var projectStore = new ProjectStore(db);
    var fdeStore = new FdeStore(db);
    var ada = fdeStore.add("ada", "Ada", "ada@x.dev", "admin");
    var key =
        SshPublicKey.parse(
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl"
                + " ada@host");
    new FdeSshKeyStore(db).add(ada.id(), key);
    fdeStore.logins().storeGit(ada.id(), "github.com", "ghp_1234567890abcdef");

    var shell = new ScriptedShellExecutor();
    var ops =
        new SailOperations(
                shell,
                ProjectReader.ofCatalog(projectStore),
                projectStore,
                fdeStore,
                SessionYield.NONE,
                new ContainerAgentProcess(shell),
                Workspaces.onThisBox(shell),
                () -> "ada")
            .useControlPlane(db, tempDir.resolve("projects"), () -> "ada");

    var identity = ops.identity();
    assertTrue(identity.activePerson(ada.id()));
    assertFalse(identity.activePerson("missing-id"));
    assertEquals(1, identity.sshKeys().size());
    assertEquals("ghp_1234567890abcdef", identity.gitTokens().orElseThrow().get("github.com"));
    assertNotNull(identity.authorizeGateway("sail project list", "ada"));
    assertNotNull(identity.authorizeGatewayById("sail project list", ada.id()));
    assertEquals("ada", ops.boxFde());
  }

  @Test
  void hostFacetsFailClearlyWithoutControlPlane() {
    var ops = new SailOperations(new ScriptedShellExecutor(), ProjectReader.ofCatalog(null));
    var ex = assertThrows(IllegalStateException.class, ops::catalog);
    assertTrue(ex.getMessage().contains("no control-plane database"));
  }
}
