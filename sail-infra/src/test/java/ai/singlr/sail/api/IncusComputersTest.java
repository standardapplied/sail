/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.WorkspaceDoorsTest.ACME;
import static ai.singlr.sail.api.WorkspaceDoorsTest.box;
import static ai.singlr.sail.api.WorkspaceDoorsTest.templated;
import static ai.singlr.sail.api.WorkspaceDoorsTest.workspace;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TestOwners;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Actors;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.HeldProjects;
import java.io.IOException;
import java.lang.reflect.Proxy;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A thread's computer on a scripted Incus: made and started through the owner's own doors as the
 * bound actor, labelled for its thread; seen, stopped and retired as the box's machinery. The real
 * clone is {@code ThreadComputerIncusIT}'s.
 */
class IncusComputersTest {

  private static final ComputerMaker.Place TRY = new ComputerMaker.Place("acme", "try");
  private static final String ADAS =
      ", \"user.sail.owner\": \"ada\", \"user.sail.owner_id\": \"fde_ada\"";

  /** Ada's workspace, the computer of thread {@code th-1}. */
  private static final String OWN = ADAS + ", \"user.sail.thread\": \"th-1\"";

  /** What Incus says of a computer that will not start for the look, as the look says it. */
  private static final String UNSTARTED = "Failed to start container 'acme-try': no room";

  private static final String EXEC_IN_IT =
      "[{\"status\": \"Running\", \"description\": \"Executing command\","
          + " \"resources\": {\"instances\": [\"/1.0/instances/acme-try?project=default\","
          + " \"/1.0/instances/acme?project=default\"]}}]";

  @TempDir Path dir;
  private final List<String> forgotten = new ArrayList<>();
  private final FakeHost host = new FakeHost();

  /** Whether a project is the box's is the catalog's word. */
  @Test
  void aProjectIsTheCatalogs() {
    var computers = computers(new ScriptedShellExecutor());
    assertTrue(computers.hasProject("acme"));
    assertFalse(computers.hasProject("beta"));
  }

  /**
   * What a project's computers are made from: its current template's version, none, or a box that
   * makes none, in words: no ZFS pool, an Incus that does not answer, an interrupt.
   */
  @Test
  void readinessIsTheCurrentTemplatesVersionOrWhyNone() {
    assertEquals(new ComputerMaker.Ready("v1"), computers(templated()).readiness("acme"));
    var noTemplate =
        new ScriptedShellExecutor()
            .onOk("incus list --format json", "[]")
            .onOk("incus storage list --format json", TestWorkspaces.POOL);
    assertEquals(new ComputerMaker.NoTemplate(), computers(noTemplate).readiness("acme"));
    var noPool =
        new ScriptedShellExecutor()
            .onOk("incus storage list --format json", "[{\"name\": \"d\", \"driver\": \"dir\"}]");
    assertTrue(
        ((ComputerMaker.Unavailable) computers(noPool).readiness("acme"))
            .words()
            .startsWith("This box has no ZFS pool"));
    var down =
        new ScriptedShellExecutor().onThrow("incus storage", new IOException("no incus here"));
    assertEquals(
        new ComputerMaker.Unavailable(IncusComputers.UNREACHABLE),
        computers(down).readiness("acme"));
    var interrupting =
        (ShellExec)
            Proxy.newProxyInstance(
                ShellExec.class.getClassLoader(),
                new Class<?>[] {ShellExec.class},
                (proxy, method, args) -> {
                  throw new InterruptedException("stop");
                });
    assertEquals(
        new ComputerMaker.Unavailable("Interrupted while reading Incus."),
        computers(interrupting).readiness("acme"));
    assertTrue(Thread.interrupted(), "the interrupt is kept");
  }

  /** A computer none holds is made as the bound actor, labelled for them and for its thread. */
  @Test
  void aComputerIsMadeAsTheBoundActorLabelledForItsThread() throws Exception {
    var box = templated();

    var version =
        Actor.call(
            Actors.OWNER_API, () -> computers(box).bringUp(TRY, "th-1", "Build check", false));

    assertEquals("v1", version);
    assertTrue(
        box.invocations().stream()
            .anyMatch(
                command ->
                    command.startsWith("incus copy")
                        && command.contains("user.sail.owner=ada")
                        && command.contains("user.sail.thread=th-1")
                        && command.contains("user.sail.title=Build check")),
        box.invocations().toString());
  }

  /**
   * A whole computer is started, not made: the thread's own only while it is labelled for that
   * thread, a shared one whatever thread it is labelled for; a shared one that is gone is Gone.
   */
  @Test
  void aWholeComputerIsStartedAndASharedOneGoneIsGone() throws Exception {
    var labelled = queried(workspace("Stopped", ADAS + ", \"user.sail.thread\": \"th-1\""));
    assertNull(
        Actor.call(
            Actors.OWNER_API,
            () -> computers(labelled).bringUp(TRY, "th-1", "Build check", false)));
    assertTrue(labelled.invocations().contains("incus start acme-try"));

    var kept = ADAS + ", \"user.sail.thread\": \"th-1\", \"user.sail.kept\": \"app holds a stash\"";
    var keptOne =
        box(
            workspace("Stopped", kept),
            first ->
                first
                    .onOk("incus query /1.0/instances/acme-try", workspace("Stopped", kept))
                    .onOk("incus config set acme-try user.sail.kept"));
    Actor.call(
        Actors.OWNER_API, () -> computers(keptOne).bringUp(TRY, "th-1", "Build check", false));
    assertTrue(
        keptOne.invocations().contains("incus config set acme-try user.sail.kept="),
        "started, its kept mark cleared");
    var stuck =
        box(
            workspace("Stopped", kept),
            first ->
                first
                    .onOk("incus query /1.0/instances/acme-try", workspace("Stopped", kept))
                    .on(
                        "incus config set acme-try user.sail.kept",
                        new ShellExec.Result(1, "", "locked")));
    Actor.call(Actors.OWNER_API, () -> computers(stuck).bringUp(TRY, "th-1", "Build check", false));
    assertTrue(
        stuck.invocations().contains("incus start acme-try"), "a mark left does not stop a start");

    var anothers = queried(workspace("Stopped", ADAS + ", \"user.sail.thread\": \"th-2\""));
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                Actor.call(
                    Actors.OWNER_API,
                    () -> computers(anothers).bringUp(TRY, "th-1", "Build check", false)));
    assertEquals("Workspace try of acme is not this thread's computer.", refused.getMessage());
    assertFalse(anothers.invocations().contains("incus start acme-try"));

    var shared = queried(workspace("Stopped", ADAS));
    assertNull(
        Actor.call(
            Actors.OWNER_API, () -> computers(shared).bringUp(TRY, "th-1", "Build check", true)));
    assertTrue(shared.invocations().contains("incus start acme-try"));

    var anothers2 =
        queried(
            workspace(
                "Stopped", ", \"user.sail.owner\": \"bob\", \"user.sail.owner_id\": \"fde_bob\""));
    assertThrows(
        ComputerMaker.Gone.class,
        () ->
            Actor.call(
                Actors.OWNER_API,
                () -> computers(anothers2).bringUp(TRY, "th-1", "Build check", true)),
        "a shared workspace now another person's is gone to this thread");
    assertFalse(anothers2.invocations().contains("incus start acme-try"));

    var beingMade =
        queried(
            workspace("Running", ADAS)
                .replace("\"user.sail.ready\": \"1762941601000\"", "\"user.sail.made\": \"1\""));
    var unfinished =
        assertThrows(
            IllegalStateException.class,
            () ->
                Actor.call(
                    Actors.OWNER_API,
                    () -> computers(beingMade).bringUp(TRY, "th-1", "Build check", true)));
    assertEquals(
        "Workspace try of acme is still being created: start this thread's computer again once it is.",
        unfinished.getMessage());

    var none =
        new ScriptedShellExecutor()
            .on("incus query", new ShellExec.Result(1, "", "Error: Instance not found"));
    var gone =
        assertThrows(
            ComputerMaker.Gone.class,
            () ->
                Actor.call(
                    Actors.OWNER_API,
                    () -> computers(none).bringUp(TRY, "th-1", "Build check", true)));
    assertEquals("Workspace try of acme is gone.", gone.getMessage());
    var unread =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                computers(none)
                    .bringUp(new ComputerMaker.Place("beta", "t-1"), "th-1", "Build check", false));
    assertEquals("This channel's Environment, project beta, cannot be read.", unread.getMessage());
  }

  /**
   * One read of the box: each workspace and whether it runs, those someone is at, those kept; an
   * instance that is no workspace is none of them.
   */
  @Test
  void theBoxIsSeenInOneRead() throws Exception {
    var box =
        new ScriptedShellExecutor()
            .onOk(
                "incus list --format json",
                "["
                    + workspace(
                        "Running",
                        ADAS
                            + ", \"user.sail.kept\": \"app holds a commit\""
                            + ", \"user.sail.thread\": \"th-1\"")
                    + ", "
                    + workspace("Stopped", ADAS)
                        .replace("acme-try", "acme-old")
                        .replace(
                            "\"user.sail.workspace\": \"try\"", "\"user.sail.workspace\": \"old\"")
                    + ", "
                    + TestWorkspaces.currentTemplate(project -> Optional.of(ACME), "acme")
                    + "]")
            .onOk("incus operation list --format json", EXEC_IN_IT);

    var seen = computers(box).seen();

    assertEquals(Map.of(TRY, true, new ComputerMaker.Place("acme", "old"), false), seen.running());
    assertEquals(Set.of(TRY), seen.attended());
    assertEquals(Optional.empty(), seen.unattended());
    assertEquals(Set.of(TRY), seen.kept());
    assertEquals(Map.of(TRY, "th-1"), seen.threads());
  }

  /**
   * Who is at each computer is the terminal host's word and Incus's together ({@link Presence}):
   * the one exec in acme-try is a shell held open outside the host, someone; the same exec as a
   * host session whose window was closed, nobody; with a client attached to it, someone. A host
   * that cannot be asked leaves who is at them unsaid, saying why, and the rest of the read stands.
   */
  @Test
  void whoIsAtEachComputerIsTheHostsWordAndIncussTogether() throws Exception {
    var box =
        box(workspace("Running", ADAS), first -> first.onOk("incus operation list", EXEC_IN_IT));
    var computers = computers(box);

    assertEquals(Set.of(TRY), computers.seen().attended(), "a shell held open outside the host");
    host.at(TRY, 1, 0);
    assertEquals(Set.of(), computers.seen().attended(), "a session whose window was closed");
    host.at(TRY, 1, 1);
    assertEquals(Set.of(TRY), computers.seen().attended(), "a client attached to it");

    host.unread = new IOException("the host does not answer");
    var unread = computers.seen();
    assertEquals(Optional.of("java.io.IOException: the host does not answer"), unread.unattended());
    assertEquals(Set.of(), unread.attended());
    assertEquals(Map.of(TRY, true), unread.running());
  }

  /**
   * A rest asks who is at the computer again under the workspace's lock, with its stop: nobody, and
   * it stops; someone who came since the pass read the box, and it is left running; a host that
   * cannot say then leaves it running and says so. One stopped already is stopped, asking nothing;
   * one no longer the thread's is refused.
   */
  @Test
  void aRestAsksWhoIsAtItUnderTheLockWithItsStop() throws Exception {
    var box =
        box(workspace("Running", OWN), first -> first.onOk("incus operation list", EXEC_IN_IT));
    var computers = computers(box);

    host.at(TRY, 1, 1);
    assertFalse(computers.rest(TRY, "th-1"), "a client is attached");
    host.unread = new IOException("the host does not answer");
    var unread = assertThrows(IOException.class, () -> computers.rest(TRY, "th-1"));
    assertEquals("the host does not answer", unread.getMessage());
    assertFalse(box.invocations().contains("incus stop acme-try"));

    host.unread = null;
    host.at(TRY, 1, 0);
    assertTrue(computers.rest(TRY, "th-1"), "nobody: its one exec is a session nobody is at");
    assertTrue(box.invocations().contains("incus stop acme-try"));

    var stopped = box(workspace("Stopped", OWN));
    host.unread = new IOException("never asked");
    assertTrue(computers(stopped).rest(TRY, "th-1"));
    assertFalse(stopped.invocations().contains("incus stop acme-try"));

    var anothers = box(workspace("Running", ADAS + ", \"user.sail.thread\": \"th-2\""));
    var refused =
        assertThrows(ComputerMaker.Gone.class, () -> computers(anothers).rest(TRY, "th-1"));
    assertEquals("Workspace try of acme is gone.", refused.getMessage());
    assertFalse(anothers.invocations().contains("incus stop acme-try"));
  }

  /**
   * A stop is the workspace's stop, as the box's machinery, while it is still whose it was: a
   * thread's own by its label, a shared one by its owner's id.
   */
  @Test
  void aStopStopsTheWorkspaceWhileItIsStillWhoseItWas() throws Exception {
    var box = box(workspace("Running", ADAS));
    computers(box).ends().stop(TRY, ComputerMaker.Whose.sharedOf("fde_ada"));
    assertTrue(box.invocations().contains("incus stop acme-try"));

    var anothers = box(workspace("Running", ADAS + ", \"user.sail.thread\": \"th-2\""));
    assertThrows(
        ComputerMaker.Gone.class,
        () -> computers(anothers).ends().stop(TRY, ComputerMaker.Whose.thread("th-1")));
    var bobs = box(workspace("Running", ADAS));
    assertThrows(
        ComputerMaker.Gone.class,
        () -> computers(bobs).ends().stop(TRY, ComputerMaker.Whose.sharedOf("fde_bob")));
    assertFalse(anothers.invocations().contains("incus stop acme-try"));
    assertFalse(bobs.invocations().contains("incus stop acme-try"));
    var own = box(workspace("Running", OWN));
    computers(own).ends().stop(TRY, ComputerMaker.Whose.thread("th-1"));
    assertTrue(own.invocations().contains("incus stop acme-try"));
  }

  /**
   * V8 rule 16: a look at a stopped computer, under the workspace's lock, starts it for the look,
   * reads every repository under the dev user's home as a retire does, and stops it again,
   * answering what each holds by name and by count; a look that cannot be made answers why, and
   * stops it again too. One running, or no longer whose it was, or gone, is refused, and nothing is
   * started.
   */
  @Test
  void aLookStartsAStoppedComputerReadsWhatItHoldsAndStopsItAgain() throws Exception {
    var box =
        box(
            workspace("Stopped", OWN),
            first ->
                first
                    .onOk("sail-repos", "./workspace/app/.git\0")
                    .onOk(
                        "sail-left",
                        "changes workspace/app\0+changes workspace/app\0src/a.txt\0"
                            + "#changes workspace/app\0"
                            + "1\0"
                            + "commits workspace/app\0+commits workspace/app\0abc1234 Fix it\0"
                            + "#commits workspace/app\0"
                            + "3\0"));

    var holdings = computers(box).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1"));

    var none = new Holdings.Listed(List.of(), 0);
    assertEquals(
        new Holdings(
            List.of(
                new Holdings.Repository(
                    "workspace/app",
                    false,
                    new Holdings.Listed(List.of("src/a.txt"), 1),
                    none,
                    none,
                    new Holdings.Listed(List.of("abc1234 Fix it"), 3),
                    "")),
            Optional.empty()),
        holdings);
    var commands = box.invocations();
    assertTrue(commands.indexOf("incus start acme-try") >= 0, commands.toString());
    assertTrue(
        commands.indexOf("incus stop acme-try") > commands.indexOf("incus start acme-try"),
        commands.toString());

    var clean =
        box(
            workspace("Stopped", ADAS),
            first -> first.onOk("sail-repos", "").onOk("sail-left", ""));
    assertEquals(
        new Holdings(List.of(), Optional.empty()),
        computers(clean).ends().holdings(TRY, ComputerMaker.Whose.sharedOf("fde_ada")));
    assertTrue(clean.invocations().contains("incus stop acme-try"));

    var unread =
        box(
            workspace("Stopped", OWN),
            first -> first.on("sail-repos", new ShellExec.Result(1, "", "find: timed out")));
    assertEquals(
        Optional.of("The workspace's repositories could not be listed: find: timed out"),
        computers(unread).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")).unread());
    assertTrue(unread.invocations().contains("incus stop acme-try"));

    var unstarted =
        box(
            workspace("Stopped", OWN),
            first -> first.on("start acme-try", new ShellExec.Result(1, "", "no room")));
    assertEquals(
        Holdings.unreadFor(UNSTARTED),
        computers(unstarted).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")),
        "a computer that will not start for the look is a look that could not be made");
    assertFalse(unstarted.invocations().contains("incus stop acme-try"), "nothing to stop");
    var unready =
        box(
            workspace("Stopped", OWN),
            first -> first.on("run/user/1000/bus", new ShellExec.Result(1, "", "no bus")));
    assertEquals(
        Holdings.unreadFor("Workspace 'acme-try' did not come up: no bus"),
        computers(unready).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")));
    assertTrue(
        unready.invocations().contains("incus stop acme-try"),
        "one that started and did not come up is stopped again");

    var running = box(workspace("Running", OWN));
    assertThrows(
        ComputerMaker.Running.class,
        () -> computers(running).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")));
    var frozen = box(workspace("Frozen", OWN));
    assertThrows(
        ComputerMaker.Running.class,
        () -> computers(frozen).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")),
        "a paused computer's processes live: a look would end them");
    var anothers = box(workspace("Stopped", ADAS + ", \"user.sail.thread\": \"th-2\""));
    assertThrows(
        ComputerMaker.Gone.class,
        () -> computers(anothers).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")));
    var gone =
        new ScriptedShellExecutor()
            .onOk("incus list", "[]")
            .onOk("incus storage list --format json", TestWorkspaces.POOL);
    assertThrows(
        ComputerMaker.Gone.class,
        () -> computers(gone).ends().holdings(TRY, ComputerMaker.Whose.thread("th-1")));
    for (var refused : List.of(running, frozen, anothers, gone)) {
      assertFalse(refused.invocations().contains("incus start acme-try"));
    }
  }

  /**
   * A computer that will not start for the look a delete makes again is a look that could not be
   * made, as the owner's look said it: a delete confirmed as that deletes it, unstarted; one not
   * confirmed leaves it, started for nothing. A paused computer is refused as running.
   */
  @Test
  void aDeleteOfAComputerThatWillNotStartIsConfirmedAsALookThatCouldNotBeMade() throws Exception {
    var confirmed =
        box(
            workspace("Stopped", OWN),
            first -> first.on("start acme-try", new ShellExec.Result(1, "", "no room")));
    var looked = new ArrayList<Holdings>();

    computers(confirmed).ends().delete(TRY, ComputerMaker.Whose.thread("th-1"), looked::add);

    assertEquals(List.of(Holdings.unreadFor(UNSTARTED)), looked);
    assertTrue(
        confirmed.invocations().stream().anyMatch(c -> c.startsWith("incus delete acme-try")));
    assertEquals(List.of("acme/try"), forgotten);

    var unconfirmed =
        box(
            workspace("Stopped", OWN),
            first -> first.on("start acme-try", new ShellExec.Result(1, "", "no room")));
    assertThrows(
        ComputerMaker.Unconfirmed.class,
        () ->
            computers(unconfirmed)
                .ends()
                .delete(TRY, ComputerMaker.Whose.thread("th-1"), found -> false));
    var frozen = box(workspace("Frozen", OWN), IncusComputersTest::holdsNothing);
    assertThrows(
        ComputerMaker.Running.class,
        () ->
            computers(frozen)
                .ends()
                .delete(TRY, ComputerMaker.Whose.thread("th-1"), found -> true));
    for (var left : List.of(unconfirmed, frozen)) {
      assertFalse(left.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));
      assertFalse(left.invocations().contains("incus stop acme-try"));
    }
    assertEquals(List.of("acme/try"), forgotten, "nothing left is forgotten");
  }

  /**
   * A delete of a stopped computer, still whose it was, deletes its workspace as the box's
   * machinery and forgets what the box kept of it; one running, another's or gone is refused and
   * nothing is deleted.
   */
  @Test
  void aDeleteDeletesAStoppedComputerStillWhoseItWas() throws Exception {
    var box = box(workspace("Stopped", OWN), IncusComputersTest::holdsNothing);
    var looked = new ArrayList<Holdings>();
    computers(box)
        .ends()
        .delete(TRY, ComputerMaker.Whose.thread("th-1"), found -> looked.add(found));
    assertEquals(List.of(new Holdings(List.of(), Optional.empty())), looked, "looked at once more");
    var commands = box.invocations();
    assertTrue(commands.contains("incus start acme-try"), "started for the look");
    assertTrue(commands.stream().anyMatch(c -> c.startsWith("incus delete acme-try")));
    assertEquals(List.of("acme/try"), forgotten);

    var unconfirmed =
        box(
            workspace("Stopped", OWN),
            first ->
                first
                    .onOk("sail-repos", "./workspace/app/.git\0")
                    .onOk("sail-left", "untracked workspace/app\0=digest workspace/app\0ab12\0")
                    .onOk("incus stop acme-try"));
    var held = new ArrayList<Holdings>();
    assertThrows(
        ComputerMaker.Unconfirmed.class,
        () ->
            computers(unconfirmed)
                .ends()
                .delete(TRY, ComputerMaker.Whose.thread("th-1"), found -> !held.add(found)));
    var none = new Holdings.Listed(List.of(), 0);
    assertEquals(
        List.of(
            new Holdings(
                List.of(
                    new Holdings.Repository(
                        "workspace/app", false, none, none, none, none, "ab12")),
                Optional.empty())),
        held,
        "the look again reads what changed since, its content's digest among it");
    assertTrue(unconfirmed.invocations().contains("incus stop acme-try"), "stopped again");

    var running = box(workspace("Running", OWN));
    assertThrows(
        ComputerMaker.Running.class,
        () ->
            computers(running)
                .ends()
                .delete(TRY, ComputerMaker.Whose.thread("th-1"), found -> true));
    var bobs = box(workspace("Stopped", ADAS));
    assertThrows(
        ComputerMaker.Gone.class,
        () ->
            computers(bobs)
                .ends()
                .delete(TRY, ComputerMaker.Whose.sharedOf("fde_bob"), found -> true));
    var gone =
        new ScriptedShellExecutor()
            .onOk("incus list", "[]")
            .onOk("incus storage list --format json", TestWorkspaces.POOL);
    assertThrows(
        ComputerMaker.Gone.class,
        () ->
            computers(gone).ends().delete(TRY, ComputerMaker.Whose.thread("th-1"), found -> true));
    for (var refused : List.of(unconfirmed, running, bobs, gone)) {
      assertFalse(refused.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));
    }
    assertEquals(List.of("acme/try"), forgotten, "nothing refused is forgotten");
  }

  /** A box whose computer's home holds no repository. */
  private static void holdsNothing(ScriptedShellExecutor first) {
    first.onOk("sail-repos", "").onOk("sail-left", "");
  }

  /**
   * A read whose words Sail cannot read is a look that could not be made: an entry with no value
   * after it, a count that is no number, an item of a kind it does not know.
   */
  @Test
  void aReadSailCannotParseIsALookThatCouldNotBeMade() throws Exception {
    for (var said :
        List.of(
            "changes app\0#changes app\0",
            "changes app\0#changes app\0abc\0",
            "changes app\0+bogus app\0v\0",
            "changes app\0=digest app\0")) {
      var box =
          box(
              workspace("Stopped", ADAS),
              first -> first.onOk("sail-repos", "./app/.git\0").onOk("sail-left", said));
      var unread =
          computers(box).ends().holdings(TRY, ComputerMaker.Whose.sharedOf("fde_ada")).unread();
      assertTrue(
          unread.orElseThrow().startsWith("git said what Sail cannot read: "), unread.toString());
    }
  }

  /**
   * A retire deletes a workspace that holds nothing and forgets its chats; one that holds work, or
   * misses a repository its definition names, is marked kept with why and stopped; one someone is
   * at is left as it is, neither deleted nor kept, but not for a session whose window was closed; a
   * mark that cannot be written fails.
   */
  @Test
  void aRetireDeletesWhatHoldsNothingAndKeepsTheRest() throws Exception {
    var empty = box(workspace("Running", OWN));
    assertEquals(Optional.empty(), computers(empty).retire(TRY, "th-1"));
    assertTrue(empty.invocations().stream().anyMatch(c -> c.startsWith("incus delete acme-try")));
    assertEquals(List.of("acme/try"), forgotten);

    var holding =
        box(
            workspace("Stopped", OWN),
            first ->
                first
                    .onOk("sail-left", "changes workspace/app\0untracked workspace/app\0")
                    .onOk("incus config set acme-try user.sail.kept"));
    var kept = computers(holding).retire(TRY, "th-1");
    assertEquals(
        Optional.of(
            new ComputerMaker.Kept(
                ComputerMaker.Why.UNSAVED,
                "workspace/app holds uncommitted changes and untracked files")),
        kept);
    assertTrue(
        holding.invocations().stream()
            .anyMatch(c -> c.startsWith("incus config set acme-try user.sail.kept=")),
        holding.invocations().toString());
    assertFalse(holding.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));

    var missing =
        box(
            workspace("Running", OWN),
            first ->
                first
                    .onOk("sail-left", "missing workspace/app\0")
                    .onOk("incus config set acme-try user.sail.kept"));
    assertEquals(
        Optional.of(
            new ComputerMaker.Kept(
                ComputerMaker.Why.MISSING, "workspace/app is not in the workspace")),
        computers(missing).retire(TRY, "th-1"));

    var busy =
        box(workspace("Running", OWN), first -> first.onOk("incus operation list", EXEC_IN_IT));
    assertThrows(IllegalStateException.class, () -> computers(busy).retire(TRY, "th-1"));
    assertFalse(busy.invocations().stream().anyMatch(c -> c.contains("user.sail.kept")));
    assertFalse(busy.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));

    var unmarked =
        box(
            workspace("Running", OWN),
            first ->
                first
                    .onOk("sail-left", "stash workspace/app\0")
                    .on(
                        "incus config set acme-try user.sail.kept",
                        new ShellExec.Result(1, "", "denied")));
    var failed = assertThrows(IOException.class, () -> computers(unmarked).retire(TRY, "th-1"));
    assertTrue(failed.getMessage().startsWith("could not mark acme-try kept"), failed.getMessage());
    assertEquals(List.of("acme/try"), forgotten, "nothing kept is forgotten");

    host.at(TRY, 1, 0);
    var detached =
        box(workspace("Running", OWN), first -> first.onOk("incus operation list", EXEC_IN_IT));
    assertEquals(
        Optional.empty(),
        computers(detached).retire(TRY, "th-1"),
        "a session whose window was closed holds nothing back");
    assertTrue(detached.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));

    host.unread = new IOException("the host does not answer");
    var unread =
        box(workspace("Running", OWN), first -> first.onOk("incus operation list", EXEC_IN_IT));
    var left =
        assertThrows(IllegalStateException.class, () -> computers(unread).retire(TRY, "th-1"));
    assertEquals(
        "who is at it could not be read, so it is left for the next pass: the host does not answer",
        left.getMessage());
    assertFalse(unread.invocations().stream().anyMatch(c -> c.contains("user.sail.kept")));
    assertFalse(unread.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));
  }

  /** {@code box(workspace)}, answering Incus's query for it as one instance too. */
  private static ScriptedShellExecutor queried(String workspace) {
    return box(workspace, first -> first.onOk("incus query /1.0/instances/acme-try", workspace));
  }

  /**
   * A retire lists, as root, every repository under the dev user's home, the home itself included,
   * and reads each one, the definition's and any cloned by hand, one inside another too; a listing
   * that fails, Incus silent, or a start for the look that fails keeps the computer as unread,
   * stopped, never deleted. Each script is bounded inside the workspace, before Sail's own wait
   * ends, so none is left running there.
   */
  @Test
  void aRetireReadsEveryRepositoryAndALookThatFailsKeepsIt() throws Exception {
    var box =
        box(
            workspace("Running", OWN),
            first ->
                first
                    .onOk(
                        "sail-repos",
                        "./workspace/notes/.git\0./workspace/app/vendor/lib/.git\0./workspace/app/.git\0"
                            + "./.git\0")
                    .onOk("sail-left", ""));
    assertEquals(Optional.empty(), computers(box).retire(TRY, "th-1"));
    var listed =
        box.invocations().stream().filter(c -> c.contains("sail-repos")).findFirst().orElseThrow();
    assertTrue(listed.startsWith("incus exec acme-try -- timeout -k 5 165 bash -c"), listed);
    assertTrue(listed.endsWith("sail-repos /home/dev"), listed);
    var read =
        box.invocations().stream().filter(c -> c.contains("sail-left")).findFirst().orElseThrow();
    assertTrue(read.contains(" timeout -k 5 165 bash -c"), read);
    assertTrue(
        read.endsWith(
            "sail-left /home/dev  workspace/app . workspace/app/vendor/lib workspace/notes"),
        read);

    for (var failing :
        List.<Consumer<ScriptedShellExecutor>>of(
            first -> first.on("sail-repos", new ShellExec.Result(1, "", "find: timed out")),
            first -> first.onThrow("sail-repos", new IOException("incus is down")))) {
      var unread =
          box(
              workspace("Running", OWN),
              first -> {
                failing.accept(first);
                first.onOk("incus config set acme-try user.sail.kept");
              });
      var kept = computers(unread).retire(TRY, "th-1").orElseThrow();
      assertEquals(ComputerMaker.Why.UNREAD, kept.why());
      assertTrue(kept.detail().startsWith("could not look at what it holds: "), kept.detail());
      assertTrue(
          unread.invocations().contains("incus stop acme-try"), unread.invocations().toString());
      assertFalse(unread.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));
    }

    var unstarted =
        box(
            workspace("Stopped", OWN),
            first ->
                first
                    .on("start acme-try", new ShellExec.Result(1, "", "no room"))
                    .onOk("incus config set acme-try user.sail.kept"));
    assertEquals(
        ComputerMaker.Why.UNREAD, computers(unstarted).retire(TRY, "th-1").orElseThrow().why());
  }

  /** An untitled thread's computer carries no title label: the list shows its name. */
  @Test
  void anUntitledThreadsComputerCarriesNoTitle() throws Exception {
    var box = templated();
    Actor.call(Actors.OWNER_API, () -> computers(box).bringUp(TRY, "th-1", " ", false));
    assertTrue(
        box.invocations().stream()
            .anyMatch(c -> c.startsWith("incus copy") && c.contains("user.sail.thread=th-1")));
    assertFalse(box.invocations().stream().anyMatch(c -> c.contains("user.sail.title")));
  }

  private IncusComputers computers(ShellExec shell) {
    return over(shell, dir, host, (project, name) -> forgotten.add(project + "/" + name));
  }

  /**
   * The store's word to the doors as a thread's make or start runs: its computer is starting, begun
   * by its thread ({@link WorkspaceDoors#requireStartedByItsThread}); whose it is is not asked of a
   * door the make passes as its owner.
   */
  static final WorkspaceDoors.Members BEGUN =
      new WorkspaceDoors.Members() {
        @Override
        public boolean owns(String handle, String project, String workspace, String threadId) {
          return false;
        }

        @Override
        public Optional<ComputerStore.State> state(
            String project, String workspace, String threadId) {
          return Optional.of(ComputerStore.State.STARTING);
        }
      };

  /**
   * Thread computers on {@code shell}'s Incus, the box's locks in {@code dir}, the terminal host's
   * sessions {@code sessions}, each workspace a retire deletes told to {@code forget}.
   */
  static IncusComputers over(
      ShellExec shell, Path dir, SessionYield sessions, BiConsumer<String, String> forget) {
    var workspaces = TestWorkspaces.over(shell, System::nanoTime, dir);
    return new IncusComputers(
        () ->
            new WorkspaceDoors(
                workspaces, shell, TestOwners::of, SessionYield.NONE, forget, null, BEGUN),
        workspaces,
        shell,
        dir,
        HeldProjects.catalog("acme"),
        project -> project.equals("acme") ? Optional.of(ACME) : Optional.empty(),
        project -> dir.resolve(project),
        forget,
        new Presence(sessions, new BoxInstances(shell)));
  }
}
