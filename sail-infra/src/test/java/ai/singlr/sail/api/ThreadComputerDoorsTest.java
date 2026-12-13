/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.access.Action;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TestOwners;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * V5 rule 5 at the workspace's doors: a thread's own computer admits its owner, a member of the
 * thread's channel, whatever their scope, for a terminal (the project, then Use a workspace), its
 * files and its agent's turn (Enter a workspace); and no one else, nowhere else. The store says
 * whose the thread is and that they are still a member; the instance's label only names the thread.
 */
class ThreadComputerDoorsTest {

  private static final String PROJECT_ABSENT = "Project 'acme' is not in the catalog.";

  private Sqlite db;
  private ChannelStore channels;
  private String channel;
  private String thread;
  private String computer;
  private HostLanes.Pty lane;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    HeldProjects.hold(db, "web");
    for (var person : List.of("ada", "bob", "carol", "root")) {
      db.execute(
          "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
              + " VALUES ('fde_' || ?1, ?1, ?1, ?1 || '@example.com', 'member', 'active', 1)",
          person);
    }
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    var environments = new EnvironmentStore(db, log, InstantSource.system());
    channel = channels.createChannel("fde_ada", "c-acme", "acme").value().id();
    environments.link(channel, "acme");
    channels.addMember("fde_ada", channel, "fde_bob");
    var web = channels.createChannel("fde_carol", "c-web", "web").value().id();
    environments.link(web, "web");
    thread =
        new ThreadStore(db, log)
            .createThread(
                "fde_ada", channel, "t1", "Ship", "Hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    computer = ComputerRules.nameOf(thread);
    new ComputerStore(db, log, InstantSource.system())
        .begin("fde_ada", thread, List.of(computer), 4, true);
    var labels =
        ", \"user.sail.owner\": \"ada\", \"user.sail.owner_id\": \"fde_ada\","
            + " \"user.sail.thread\": \""
            + thread
            + "\"";
    var owner = ", \"user.sail.owner\": \"ada\", \"user.sail.owner_id\": \"fde_ada\"";
    var box = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    box.onOk("incus storage list --format json", TestWorkspaces.POOL);
    for (var instance :
        List.of(List.of(computer, labels), List.of("ada", owner), List.of("forged", labels))) {
      var json = acme(instance.get(0), instance.get(1));
      box.onOk("incus query /1.0/instances/acme-" + instance.get(0), json)
          .onOk("incus list ^acme-" + instance.get(0) + "$", "[" + json + "]");
    }
    lane =
        new HostLanes.Pty(
            db,
            TestAuth.roles(db, new SyncConfig("main", null, "root", "box")),
            null,
            new BoxInstances(box),
            TestWorkspaces.over(box),
            project -> Optional.of(TestDefinitions.named(project)),
            TestOwners::of,
            box);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void theThreadsOwnerInItsChannelGetsATerminalFilesAndATurnWhateverTheirScope() throws Exception {
    var ada = scoped("ada", Role.MEMBER);

    lane.admitProject("acme", computer, ada);
    lane.admitWorkspace("acme", computer, Action.USE_WORKSPACE, ada);
    lane.admitWorkspace("acme", computer, Action.ENTER_WORKSPACE, ada);
    lane.admitFiles("acme", computer, ada);
  }

  @Test
  void nothingElseOfTheProjectWidensForTheScopedOwner() {
    var ada = scoped("ada", Role.MEMBER);

    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitProject("acme", ada)));
    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitProject("acme", "ada", ada)));
    assertEquals(
        PROJECT_ABSENT,
        refused(() -> lane.admitWorkspace("acme", "ada", Action.USE_WORKSPACE, ada)),
        "another workspace of the project, hers but no thread's computer");
    assertEquals(
        PROJECT_ABSENT,
        refused(() -> lane.admitWorkspace("acme", "forged", Action.USE_WORKSPACE, ada)),
        "an instance labelled for the thread that the store does not name its computer");
  }

  @Test
  void theOwnerWhoLeftTheChannelANonOwnerAnotherChannelsMemberAndAnAdminAreRefused() {
    var bob = scoped("bob", Role.MEMBER);
    var carol = scoped("carol", Role.MEMBER);
    var root = new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API));

    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitProject("acme", computer, bob)));
    assertEquals(
        PROJECT_ABSENT,
        refused(() -> lane.admitWorkspace("acme", computer, Action.USE_WORKSPACE, bob)));
    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitFiles("acme", computer, carol)));
    assertEquals(
        "Workspace '" + computer + "' belongs to 'ada', not you.",
        refused(() -> lane.admitWorkspace("acme", computer, Action.USE_WORKSPACE, root)),
        "an admin has no way into a thread's computer");
    channels.removeMember("fde_ada", channel, "fde_ada");
    var ada = scoped("ada", Role.MEMBER);
    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitProject("acme", computer, ada)));
    assertEquals(
        PROJECT_ABSENT,
        refused(() -> lane.admitWorkspace("acme", computer, Action.USE_WORKSPACE, ada)));
    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitFiles("acme", computer, ada)));
  }

  @Test
  void aSharedComputerIsNoThreadsOwnAndAViewerStillWritesNothing() throws Exception {
    db.execute("UPDATE thread_computers SET shared = 1 WHERE thread_id = ?1", thread);
    var ada = scoped("ada", Role.MEMBER);

    assertEquals(PROJECT_ABSENT, refused(() -> lane.admitProject("acme", computer, ada)));
    db.execute("UPDATE thread_computers SET shared = 0 WHERE thread_id = ?1", thread);
    var viewer = scoped("ada", Role.VIEWER);
    lane.admitProject("acme", computer, viewer);
    assertEquals(
        Remedied.Io.class,
        assertThrows(
                Remedied.Io.class,
                () -> lane.admitWorkspace("acme", computer, Action.USE_WORKSPACE, viewer))
            .getClass(),
        "a viewer's role refuses Use a workspace as it does everywhere");
  }

  private static PtyIdentity.Person scoped(String handle, Role role) {
    return new PtyIdentity.Person(
        new Actor(handle, role, Actor.Lane.API).withScope(ProjectScope.of(List.of("beta"))));
  }

  private static String refused(ThrowingCall call) {
    return ((Remedied) assertThrows(Exception.class, call::run)).reason();
  }

  @FunctionalInterface
  private interface ThrowingCall {
    void run() throws Exception;
  }

  /** Workspace {@code name} of acme as Incus lists it, running, labelled {@code label}. */
  private static String acme(String name, String label) {
    return """
        {"name": "acme-%s", "status": "Running", "type": "container",
         "config": {"user.sail.project": "acme", "user.sail.workspace": "%s",
                    "user.sail.ready": "1762941601000"%s},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(name, name, label);
  }
}
