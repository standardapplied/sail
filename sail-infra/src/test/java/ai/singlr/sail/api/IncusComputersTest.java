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
    var own = ADAS + ", \"user.sail.thread\": \"th-1\"";
    var box =
        box(workspace("Running", own), first -> first.onOk("incus operation list", EXEC_IN_IT));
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

    var stopped = box(workspace("Stopped", own));
    host.unread = new IOException("never asked");
    assertTrue(computers(stopped).rest(TRY, "th-1"));
    assertFalse(stopped.invocations().contains("incus stop acme-try"));

    var anothers = box(workspace("Running", ADAS + ", \"user.sail.thread\": \"th-2\""));
    var refused =
        assertThrows(IllegalStateException.class, () -> computers(anothers).rest(TRY, "th-1"));
    assertEquals("acme-try is no longer this thread's computer.", refused.getMessage());
    assertFalse(anothers.invocations().contains("incus stop acme-try"));
  }

  /** A stop is the workspace's stop, as the box's machinery. */
  @Test
  void aStopStopsTheWorkspace() throws Exception {
    var box = box(workspace("Running", ADAS));
    computers(box).stop(TRY, null);
    assertTrue(box.invocations().contains("incus stop acme-try"));

    var anothers = box(workspace("Running", ADAS + ", \"user.sail.thread\": \"th-2\""));
    var refused =
        assertThrows(IllegalStateException.class, () -> computers(anothers).stop(TRY, "th-1"));
    assertEquals("acme-try is no longer this thread's computer.", refused.getMessage());
    assertFalse(anothers.invocations().contains("incus stop acme-try"));
    var own = box(workspace("Running", ADAS + ", \"user.sail.thread\": \"th-1\""));
    computers(own).stop(TRY, "th-1");
    assertTrue(own.invocations().contains("incus stop acme-try"));
  }

  /**
   * A retire deletes a workspace that holds nothing and forgets its chats; one that holds work, or
   * misses a repository its definition names, is marked kept with why and stopped; one someone is
   * at is left as it is, neither deleted nor kept, but not for a session whose window was closed; a
   * mark that cannot be written fails.
   */
  @Test
  void aRetireDeletesWhatHoldsNothingAndKeepsTheRest() throws Exception {
    var empty = box(workspace("Running", ADAS));
    assertEquals(Optional.empty(), computers(empty).retire(TRY, null));
    assertTrue(empty.invocations().stream().anyMatch(c -> c.startsWith("incus delete acme-try")));
    assertEquals(List.of("acme/try"), forgotten);

    var holding =
        box(
            workspace("Stopped", ADAS),
            first ->
                first
                    .onOk("sail-left", "changes workspace/app\0untracked workspace/app\0")
                    .onOk("incus config set acme-try user.sail.kept"));
    var kept = computers(holding).retire(TRY, null);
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
            workspace("Running", ADAS),
            first ->
                first
                    .onOk("sail-left", "missing workspace/app\0")
                    .onOk("incus config set acme-try user.sail.kept"));
    assertEquals(
        Optional.of(
            new ComputerMaker.Kept(
                ComputerMaker.Why.MISSING, "workspace/app is not in the workspace")),
        computers(missing).retire(TRY, null));

    var busy =
        box(workspace("Running", ADAS), first -> first.onOk("incus operation list", EXEC_IN_IT));
    assertThrows(IllegalStateException.class, () -> computers(busy).retire(TRY, null));
    assertFalse(busy.invocations().stream().anyMatch(c -> c.contains("user.sail.kept")));
    assertFalse(busy.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));

    var unmarked =
        box(
            workspace("Running", ADAS),
            first ->
                first
                    .onOk("sail-left", "stash workspace/app\0")
                    .on(
                        "incus config set acme-try user.sail.kept",
                        new ShellExec.Result(1, "", "denied")));
    var failed = assertThrows(IOException.class, () -> computers(unmarked).retire(TRY, null));
    assertTrue(failed.getMessage().startsWith("could not mark acme-try kept"), failed.getMessage());
    assertEquals(List.of("acme/try"), forgotten, "nothing kept is forgotten");

    host.at(TRY, 1, 0);
    var detached =
        box(workspace("Running", ADAS), first -> first.onOk("incus operation list", EXEC_IN_IT));
    assertEquals(
        Optional.empty(),
        computers(detached).retire(TRY, null),
        "a session whose window was closed holds nothing back");
    assertTrue(detached.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));

    host.unread = new IOException("the host does not answer");
    var unread =
        box(workspace("Running", ADAS), first -> first.onOk("incus operation list", EXEC_IN_IT));
    var left = assertThrows(IllegalStateException.class, () -> computers(unread).retire(TRY, null));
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
            workspace("Running", ADAS),
            first ->
                first
                    .onOk(
                        "sail-repos",
                        "./workspace/notes/.git\0./workspace/app/vendor/lib/.git\0./workspace/app/.git\0"
                            + "./.git\0")
                    .onOk("sail-left", ""));
    assertEquals(Optional.empty(), computers(box).retire(TRY, null));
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
              workspace("Running", ADAS),
              first -> {
                failing.accept(first);
                first.onOk("incus config set acme-try user.sail.kept");
              });
      var kept = computers(unread).retire(TRY, null).orElseThrow();
      assertEquals(ComputerMaker.Why.UNREAD, kept.why());
      assertTrue(kept.detail().startsWith("could not look at what it holds: "), kept.detail());
      assertTrue(
          unread.invocations().contains("incus stop acme-try"), unread.invocations().toString());
      assertFalse(unread.invocations().stream().anyMatch(c -> c.startsWith("incus delete")));
    }

    var unstarted =
        box(
            workspace("Stopped", ADAS),
            first ->
                first
                    .on("start acme-try", new ShellExec.Result(1, "", "no room"))
                    .onOk("incus config set acme-try user.sail.kept"));
    assertEquals(
        ComputerMaker.Why.UNREAD, computers(unstarted).retire(TRY, null).orElseThrow().why());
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
