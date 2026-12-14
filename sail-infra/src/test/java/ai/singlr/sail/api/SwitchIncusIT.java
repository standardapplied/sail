/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.engine.AbstractIncusIT;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Crossings;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.SwitchStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The switch to channels on a real box (V8): workspaces Incus holds, labelled as releases before
 * channels labelled them, become their owner's private threads, a spec workspace losing its spec
 * label on Incus first, each in the state Incus says; an ownerless one stays as it is; and nothing
 * is deleted. Runs only under the {@code integration} profile against a real Incus daemon (the
 * "Incus-backed integration tests" lane of {@code ci.yml}); skips elsewhere.
 */
class SwitchIncusIT extends AbstractIncusIT {

  private static final String PROJECT = "sail-it-switch";
  private static final String TRY = PROJECT + "-try";
  private static final String FIX = PROJECT + "-fix";
  private static final String OLD = PROJECT + "-old";
  private static final String BASE = PROJECT + "-base";
  private static final String COPY = PROJECT + "-copy";

  private Path dir;
  private Sqlite db;

  @BeforeEach
  void open() throws Exception {
    ensureIncusOrSkip();
    dir = Files.createTempDirectory("switch-it");
    db = Sqlite.open(dir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, PROJECT);
  }

  @AfterEach
  void cleanup() {
    for (var instance : List.of(TRY, FIX, OLD, BASE, COPY)) {
      deleteContainerQuietly(instance);
    }
    if (db != null) {
      db.close();
    }
    if (dir != null) {
      deleteRecursively(dir);
    }
  }

  @Test
  void workspacesBecomeTheirOwnersThreadsAndNothingIsDeleted() throws Exception {
    var fdes = new FdeStore(db);
    var ana = fdes.add("ana", "Ana", "ana@example.dev", "admin").id();
    launchPrepared(TRY, labels("try", ana, List.of()));
    launchPrepared(FIX, labels("fix", ana, List.of("--config", "user.sail.spec=fix-login")));
    launchPrepared(OLD, labels("old", null, List.of()));
    step("stop the spec's workspace", STEP_BOUND, () -> assertTrue(ok("incus", "stop", FIX)));
    Crossings.crossed(db, Instant.parse("2999-01-01T00:00:00Z"));
    var pass = pass(fdes);

    step("the switch's first pass", STEP_BOUND, pass::pass);
    step("and the next", STEP_BOUND, pass::pass);
    assertConverted(ana);
  }

  /** The switch of this test's database, over this box's Incus. */
  private SwitchPass pass(FdeStore fdes) {
    var roles = new RoleRule(SyncConfig::unset, fdes);
    return new SwitchPass(
        new SwitchStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.system()),
        new ProjectStore(db),
        fdes,
        id ->
            fdes.byId(id)
                .flatMap(
                    fde ->
                        roles.principal(RoleRule.Credential.person(fde.handle(), Actor.Lane.API))),
        new IncusSwitchBox(
            shell,
            TestWorkspaces.over(shell, System::nanoTime, dir.resolve("locks")),
            dir.resolve("locks")),
        line -> System.out.println("[switch] " + line));
  }

  private void assertConverted(String ana) throws Exception {
    assertEquals(
        List.of("fix|stopped|1", "try|running|1"),
        db.query(
            "SELECT h.workspace || '|' || h.state || '|' || h.shared FROM thread_computers h"
                + " JOIN threads t ON t.id = h.thread_id"
                + " WHERE t.owner_id = ?1 AND t.visibility = 'restricted' ORDER BY h.workspace",
            row -> row.text(0),
            ana));
    var box = new BoxInstances(shell);
    assertEquals(Optional.empty(), box.named(FIX).orElseThrow().key(BoxInstances.SPEC_KEY));
    for (var instance : List.of(TRY, FIX, OLD)) {
      assertTrue(box.named(instance).isPresent(), instance + " is deleted");
    }
    assertEquals(
        0L,
        db.queryOne(
                "SELECT COUNT(*) FROM switched_workspaces WHERE workspace = 'old'",
                row -> row.integer(0))
            .orElseThrow(),
        "an ownerless workspace stays as it is");
    assertEquals(
        ComputerStore.State.RUNNING.wire(),
        db.queryOne(
                "SELECT state FROM thread_computers WHERE workspace = 'try'", row -> row.text(0))
            .orElseThrow());
  }

  /**
   * Incus's own {@code created_at} tells a workspace the box held as it crossed from one copied
   * since: a copy of a snapshot made before the crossing is made when it is copied, so the switch
   * leaves it, and converts the one it was copied from.
   */
  @Test
  void aWorkspaceCopiedAfterTheCrossingIsNotConverted() throws Exception {
    var fdes = new FdeStore(db);
    var ana = fdes.add("ana", "Ana", "ana@example.dev", "admin").id();
    launchPrepared(BASE, labels("base", ana, List.of()));
    step(
        "snapshot it",
        STEP_BOUND,
        () -> assertTrue(ok("incus", "snapshot", "create", BASE, "before")));
    Crossings.crossed(db, DateTimeUtils.now());
    step(
        "copy the snapshot to a new workspace after the crossing",
        LAUNCH_BOUND,
        () -> {
          assertTrue(ok("incus", "copy", BASE + "/before", COPY));
          assertTrue(ok("incus", "config", "set", COPY, BoxInstances.WORKSPACE_KEY + "=copy"));
        });
    var pass = pass(fdes);

    step("the switch's first pass", STEP_BOUND, pass::pass);
    step("and the next", STEP_BOUND, pass::pass);

    assertEquals(
        List.of("base"),
        db.query(
            "SELECT workspace FROM switched_workspaces ORDER BY workspace", row -> row.text(0)));
    assertTrue(new BoxInstances(shell).named(COPY).isPresent(), "the copy is kept");
  }

  /** The launch options that label a workspace of {@link #PROJECT} as releases before V8 did. */
  private static String[] labels(String workspace, String ownerId, List<String> more) {
    var options = new ArrayList<String>();
    for (var label :
        List.of(
            BoxInstances.PROJECT_KEY + "=" + PROJECT,
            BoxInstances.WORKSPACE_KEY + "=" + workspace,
            BoxInstances.READY_KEY + "=1762941601000")) {
      options.add("--config");
      options.add(label);
    }
    if (ownerId != null) {
      options.addAll(
          List.of(
              "--config",
              BoxInstances.OWNER_KEY + "=ana",
              "--config",
              BoxInstances.OWNER_ID_KEY + "=" + ownerId));
    }
    options.addAll(more);
    return options.toArray(String[]::new);
  }

  private boolean ok(String... argv) throws Exception {
    return shell.exec(List.of(argv)).ok();
  }
}
