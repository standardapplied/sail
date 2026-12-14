/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TestOwners;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * V5 rule 13 at the workspace's own doors: a thread's computer is started on ONE path, its thread's
 * (Start Computer, its Terminal, its agent's turn), which the store decides under its owner's cap
 * of computers running. The doors that start a workspace by its name (a terminal or a chat entering
 * it, the API's and the command line's start, the command line's shell) start a stopped thread's
 * computer only once its thread began that start; otherwise they refuse it in words that send its
 * owner to the thread, and Incus is asked to start nothing. A running one is entered as before.
 */
class ThreadComputerStartDoorsTest {

  private static final ProjectDefinition ACME = TestDefinitions.named("acme");

  /** The cap Ada's five computers were made under, before the box lowered it to four. */
  private static final int MADE_UNDER = 64;

  private Sqlite db;
  private ComputerStore computers;
  private ScriptedShellExecutor box;
  private HostLanes.Pty lane;
  private final List<String> computerNames = new ArrayList<>();
  private final List<String> threads = new ArrayList<>();
  private final PtyIdentity.Person ada =
      new PtyIdentity.Person(new Actor("ada", Role.MEMBER, Actor.Lane.API));

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'member', 'active', 1)");
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var channels = new ChannelStore(db, log);
    var channel = channels.createChannel("fde_ada", "c-acme", "acme").value().id();
    new EnvironmentStore(db, log, InstantSource.system()).link(channel, "acme");
    computers = new ComputerStore(db, log, InstantSource.system());
    box = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
    box.onOk("incus storage list --format json", TestWorkspaces.POOL);
    var listed = new ArrayList<String>();
    for (var i = 1; i <= ComputerRules.RUNNING_CAP + 1; i++) {
      var thread =
          new ThreadStore(db, log)
              .createThread(
                  "fde_ada",
                  channel,
                  "t" + i,
                  "Thread " + i,
                  "Hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      var name = ComputerRules.nameOf(thread);
      threads.add(thread);
      computerNames.add(name);
      var attempt = computers.begin("fde_ada", thread, List.of(name), MADE_UNDER, true);
      computers.ran(thread, attempt.value().attempt(), "v1");
      listed.add(listed(name, thread, i <= ComputerRules.RUNNING_CAP ? "Running" : "Stopped"));
    }
    box.onOk("incus list --format json", "[" + String.join(",", listed) + "]");
    computers.moved(threads.getLast(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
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
  void aTerminalOrAChatEnteringAStoppedThreadsComputerAtTheCapStartsNothing() {
    var stopped = computerNames.getLast();

    var refused =
        (Remedied)
            assertThrows(
                Exception.class,
                () -> lane.enterWorkspace("acme", stopped, ada, WorkspaceDoors.TERMINAL));

    assertEquals(
        "Thread computer "
            + stopped
            + " is stopped, and only its thread starts it, so no terminal opens in it.",
        refused.reason());
    assertEquals(
        "Start it in its thread: Start Computer, or open the thread's Terminal.",
        refused.remedy().plain());
    assertEquals(List.of(), starts());
  }

  @Test
  void theApisAndTheCommandLinesStartAndShellStartNothingAtTheCap() {
    var stopped = computerNames.getLast();

    for (var doors : List.of(doors(true), doors(false))) {
      var started = refusal(() -> doors.start(ACME, stopped));
      var shell = refusal(() -> doors.startExisting(ACME, stopped));

      assertEquals(ErrorCode.CONFLICT, started.failure().errorCode());
      assertEquals(
          "Thread computer "
              + stopped
              + " is stopped, and only its thread starts it, so it is not started.",
          started.reason());
      assertEquals(
          "Thread computer "
              + stopped
              + " is stopped, and only its thread starts it, so no terminal opens in it.",
          shell.reason());
    }
    assertEquals(List.of(), starts());
  }

  /** A chat's agent entering it is refused for what it is: no agent starts there. */
  @Test
  void aChatsAgentIsToldNoAgentStartsInIt() {
    var stopped = computerNames.getLast();

    var refused =
        (Remedied)
            assertThrows(
                Exception.class,
                () -> lane.enterWorkspace("acme", stopped, ada, WorkspaceDoors.AGENT));

    assertEquals(
        "Thread computer "
            + stopped
            + " is stopped, and only its thread starts it, so no agent starts in it.",
        refused.reason());
    assertEquals(List.of(), starts());
  }

  /**
   * Its Terminal's ticket began a start that then failed: the host's enter, in that very Terminal,
   * says it could not start, and that Start Computer tries again.
   */
  @Test
  void aStartItsThreadBeganThatFailedIsSaidFailed() {
    computers.moved(threads.getFirst(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    var last = threads.getLast();
    var begun =
        computers.begin(
            "fde_ada", last, List.of(computerNames.getLast()), ComputerRules.RUNNING_CAP, false);
    computers.failed(last, begun.value().attempt(), "The pool is full.", null);

    var refused =
        (Remedied)
            assertThrows(
                Exception.class,
                () ->
                    lane.enterWorkspace(
                        "acme", computerNames.getLast(), ada, WorkspaceDoors.TERMINAL));

    assertEquals(
        "Thread computer "
            + computerNames.getLast()
            + " could not start, so no terminal opens in it.",
        refused.reason());
    assertEquals("Start Computer in its thread tries again.", refused.remedy().plain());
    assertEquals(List.of(), starts());
  }

  /**
   * Anyone but its owner who reaches such a door is told only its owner starts it: never sent to a
   * button they do not have.
   */
  @Test
  void anyoneButItsOwnerIsToldOnlyItsOwnerStartsIt() throws Exception {
    var stopped = computerNames.getLast();
    var found = TestWorkspaces.over(box).find("acme", stopped).orElseThrow();

    var refused =
        assertThrows(
            ApiException.class,
            () ->
                WorkspaceDoors.requireStartedByItsThread(
                    WorkspaceDoors.Members.of(new ChannelComputers(db)),
                    "bob",
                    "acme",
                    stopped,
                    found,
                    WorkspaceDoors.STARTED));

    assertEquals(
        "Thread computer "
            + stopped
            + " is stopped, and only its thread starts it, so it is not"
            + " started.",
        refused.reason());
    assertEquals("Only its thread's owner starts it, from the thread.", refused.remedy().plain());
  }

  /**
   * Under the cap too a door that names the workspace sends its owner to the thread: the store says
   * nothing started it, so it is not started past the store's count.
   */
  @Test
  void underTheCapAStoppedThreadsComputerIsStartedOnlyByItsThread() {
    computers.moved(threads.getFirst(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    var stopped = computerNames.getLast();

    assertThrows(
        Exception.class, () -> lane.enterWorkspace("acme", stopped, ada, WorkspaceDoors.TERMINAL));
    refusal(() -> doors(true).start(ACME, stopped));
    assertEquals(List.of(), starts());
  }

  /**
   * The thread's own start: its Terminal begins it in the store ({@code starting}), then the
   * terminal host enters it, and that starts it; the make it scheduled starts it the same way. A
   * running one is entered as before: a reconnect starts nothing.
   */
  @Test
  void aStartItsThreadBeganAndARunningComputerAreEnteredAsBefore() throws Exception {
    var running = computerNames.getFirst();
    lane.enterWorkspace("acme", running, ada, WorkspaceDoors.TERMINAL);
    assertEquals(List.of(), starts(), "a reconnect to a running computer starts nothing");

    computers.moved(threads.getFirst(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    var last = threads.getLast();
    computers.begin(
        "fde_ada", last, List.of(computerNames.getLast()), ComputerRules.RUNNING_CAP, false);

    lane.enterWorkspace("acme", computerNames.getLast(), ada, WorkspaceDoors.TERMINAL);
    Actor.call(ada.actor(), () -> doors(true).start(ACME, computerNames.getLast()).instance());

    assertEquals(
        List.of(
            "incus start acme-" + computerNames.getLast(),
            "incus start acme-" + computerNames.getLast()),
        starts());
  }

  /**
   * The doors of this box, as the API's server wires them ({@code store}: whose a thread's computer
   * is and whether it started, by the store) or as the command line does (by Incus alone).
   */
  private WorkspaceDoors doors(boolean store) {
    return new WorkspaceDoors(
        TestWorkspaces.over(box),
        box,
        TestOwners::of,
        SessionYield.NONE,
        (project, name) -> {},
        null,
        store ? WorkspaceDoors.Members.of(new ChannelComputers(db)) : WorkspaceDoors.Members.NONE);
  }

  private ApiException refusal(WorkspaceCall call) {
    return assertThrows(ApiException.class, () -> Actor.call(ada.actor(), call::run));
  }

  @FunctionalInterface
  private interface WorkspaceCall {
    Object run() throws Exception;
  }

  /** The starts Incus was asked. */
  private List<String> starts() {
    return box.invocations().stream().filter(call -> call.startsWith("incus start")).toList();
  }

  /**
   * Workspace {@code name} of acme, Ada's, the computer of thread {@code thread}, {@code status},
   * as Incus answers for it by name: answers it as listed.
   */
  private String listed(String name, String thread, String status) {
    var json =
        """
        {"name": "acme-%s", "status": "%s", "type": "container",
         "config": {"user.sail.project": "acme", "user.sail.workspace": "%s",
                    "user.sail.ready": "1762941601000", "user.sail.owner": "ada",
                    "user.sail.owner_id": "fde_ada", "user.sail.thread": "%s"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
            .formatted(name, status, name, thread);
    box.onOk("incus query /1.0/instances/acme-" + name, json)
        .onOk("incus list ^acme-" + name + "$", "[" + json + "]");
    return json;
  }
}
