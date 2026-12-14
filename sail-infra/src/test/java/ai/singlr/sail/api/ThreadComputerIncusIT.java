/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.AbstractIncusIT;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.TestOwners;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.HeldProjects;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * A thread's own computer on a real box (V5b): a ZFS clone of its channel's template's current
 * version, made through the owner's workspace doors as the owner, labelled for them and for its
 * thread; seen, stopped and started again; resting only while nobody is at it, a shell held open in
 * it counted as one running Incus operation; and retired, kept while its repository holds a commit
 * no remote has. Runs only under the {@code integration} profile against a real Incus daemon (the
 * "Incus-backed integration tests" lane of {@code ci.yml}); skips elsewhere.
 */
class ThreadComputerIncusIT extends AbstractIncusIT {

  private static final String PROJECT = "sail-it-thread";
  private static final String THREAD = "00000000-0000-7000-8000-0000000000aa";
  private static final Actor OWNER = new Actor("ana", Role.MEMBER, Actor.Lane.API);

  private static final String YAML =
      """
      name: %s
      repos:
        - url: https://example.invalid/app.git
          path: app
      agent:
        type: claude-code
      """
          .formatted(PROJECT);

  private Path stateDir;
  private final List<String> forgotten = new ArrayList<>();

  /** The terminal host, which says who is at its sessions as each step sets it. */
  private final FakeHost host = new FakeHost();

  @BeforeEach
  void provision() throws Exception {
    ensureIncusOrSkip();
    stateDir = Files.createTempDirectory("thread-computer-it");
    Files.writeString(stateDir.resolve("sail.yaml"), YAML);
    specBox(TestProjects.reading(stateDir.resolve("sail.yaml")).require(PROJECT), template -> {});
  }

  @AfterEach
  void cleanup() {
    removeSpecBox(PROJECT);
    if (stateDir != null) {
      deleteRecursively(stateDir);
    }
  }

  @Test
  void aThreadsComputerIsACloneOfTheTemplateMadeAsItsOwnerAndKeptWhileItHoldsWork()
      throws Exception {
    var definitions = TestProjects.reading(stateDir.resolve("sail.yaml"));
    var workspaces = Workspaces.onThisBox(shell);
    var computers =
        new IncusComputers(
            () ->
                new WorkspaceDoors(
                    workspaces,
                    shell,
                    TestOwners::of,
                    SessionYield.NONE,
                    (p, n) -> {},
                    null,
                    IncusComputersTest.BEGUN),
            workspaces,
            shell,
            stateDir.resolve("locks"),
            HeldProjects.catalog(PROJECT),
            definitions,
            project -> stateDir.resolve("files"),
            (project, name) -> forgotten.add(project + "/" + name),
            new Presence(host, new BoxInstances(shell)));
    var name = ComputerRules.nameOf(THREAD);
    var place = new ComputerMaker.Place(PROJECT, name);
    var instance = PROJECT + "-" + name;

    step(
        "the template is ready at v1",
        STEP_BOUND,
        () -> assertEquals(new ComputerMaker.Ready("v1"), computers.readiness(PROJECT)));
    step(
        "make the thread's computer as ana",
        LAUNCH_BOUND,
        () ->
            assertEquals(
                "v1",
                Actor.call(OWNER, () -> computers.bringUp(place, THREAD, "Build check", false))));
    var made = new BoxInstances(shell).named(instance).orElseThrow();
    assertEquals(Optional.of(THREAD), made.key(BoxInstances.THREAD_KEY));
    assertEquals(Optional.of("ana"), made.key(BoxInstances.OWNER_KEY));
    assertEquals(Boolean.TRUE, computers.seen().running().get(place));

    step(
        "stop it",
        STEP_BOUND,
        () -> computers.ends().stop(place, ComputerMaker.Whose.thread(THREAD)));
    assertEquals(Boolean.FALSE, computers.seen().running().get(place));
    step(
        "start it again as ana",
        LAUNCH_BOUND,
        () ->
            assertEquals(
                "v1",
                Actor.call(OWNER, () -> computers.bringUp(place, THREAD, "Build check", false))));
    assertEquals(Boolean.TRUE, computers.seen().running().get(place));

    assertEquals(
        Optional.of("Build check"),
        new BoxInstances(shell).named(instance).orElseThrow().key(BoxInstances.TITLE_KEY),
        "titled for the owner's Workspaces list");

    var held = holdOpen(instance);
    try {
      assertTrue(computers.seen().attended().contains(place), "a shell held open in it is someone");
      assertFalse(computers.rest(place, THREAD), "so it does not rest");
      host.at(place, 1, 1);
      assertTrue(
          computers.seen().attended().contains(place), "that shell as a session a client is at");
      host.at(place, 1, 0);
      assertFalse(
          computers.seen().attended().contains(place),
          "that shell as a session whose window was closed is nobody");
      step(
          "it rests with nobody at it",
          STEP_BOUND,
          () -> assertTrue(computers.rest(place, THREAD)));
      assertEquals(Boolean.FALSE, computers.seen().running().get(place));
      assertTrue(held.waitFor(STEP_BOUND.toSeconds(), TimeUnit.SECONDS), "the shell ended with it");
    } finally {
      held.destroyForcibly();
      host.attendance = Map.of();
    }

    inRepo(instance, "echo note > NOTES.txt");
    assertKept(computers, place, "an untracked file keeps it");
    inRepo(instance, "rm NOTES.txt && echo changed >> README");
    assertKept(computers, place, "an uncommitted change keeps it");
    inRepo(
        instance,
        "git checkout -- README && echo kept > KEPT && git add KEPT && git commit --quiet -m kept");
    assertKept(computers, place, "a commit no remote has keeps it");
    inRepo(instance, "git reset --quiet --hard origin/main");
    assertEquals(Optional.empty(), computers.retire(place, THREAD), "a clean one is retired");
    assertTrue(new BoxInstances(shell).named(instance).isEmpty());
    assertEquals(List.of(PROJECT + "/" + name), forgotten);
  }

  /**
   * A shell held open in {@code instance} by an {@code incus exec} of its own, as the command line
   * holds one, returned once it runs there.
   */
  private static Process holdOpen(String instance) throws Exception {
    var held =
        new ProcessBuilder("incus", "exec", instance, "--", "sh", "-c", "echo up; exec sleep 600")
            .redirectErrorStream(true)
            .start();
    var first =
        CompletableFuture.supplyAsync(
            () -> {
              try {
                return held.inputReader().readLine();
              } catch (IOException unread) {
                return unread.getMessage();
              }
            });
    try {
      assertEquals("up", first.get(STEP_BOUND.toSeconds(), TimeUnit.SECONDS));
      return held;
    } catch (Exception | AssertionError unheld) {
      held.destroyForcibly();
      throw unheld;
    }
  }

  /** Runs {@code script} in the computer's repository as the dev user, starting it when stopped. */
  private void inRepo(String instance, String script) throws Exception {
    step(
        script,
        STEP_BOUND,
        () -> {
          shell.exec(List.of("incus", "start", instance));
          var ran =
              shell.exec(
                  ContainerExec.asDevUser(
                      instance, List.of("sh", "-c", "cd /home/dev/workspace/app && " + script)));
          assertTrue(ran.ok(), ran.stderr());
        });
  }

  private void assertKept(IncusComputers computers, ComputerMaker.Place place, String why)
      throws Exception {
    var kept = computers.retire(place, THREAD);
    assertTrue(kept.isPresent(), why);
    assertTrue(computers.seen().kept().contains(place), why);
    assertEquals(Boolean.FALSE, computers.seen().running().get(place), why);
    assertEquals(List.of(), forgotten, why);
  }
}
