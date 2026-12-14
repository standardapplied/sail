/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.engine.AbstractIncusIT;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TestOwners;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import ai.singlr.sail.store.HeldProjects;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * A channel's template edited on a real box through the box's own verbs (V5a2, {@link
 * BoxTemplates}): opened, left alone, resumed, taken over, saved as the next version and discarded,
 * beside threads' computers, each of which keeps the version it was cloned from (rule 16). Runs
 * only under the {@code integration} profile against a real Incus daemon (the "Incus-backed
 * integration tests" lane of {@code ci.yml}); skips elsewhere.
 */
class TemplateEditIncusIT extends AbstractIncusIT {

  private static final String PROJECT = "sail-it-tmpl-edit";
  private static final String TEMPLATE = WorkspaceTemplate.nameOf(PROJECT);
  private static final String BEFORE = "00000000-0000-7000-8000-0000000000b1";
  private static final String AFTER = "00000000-0000-7000-8000-0000000000b2";
  private static final String MARKER = "/home/dev/edit-marker";

  /** What stands for a git token of ana's: a save searches the template for it, whoever saves. */
  private static final String ANAS_MARKER = "left-by-ana-marker-0001";

  private static final String LEFT = "/home/dev/left-by-ana";
  private static final Instant TAKEN = Instant.parse("2026-12-13T10:00:00Z");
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

  @BeforeEach
  void provision() throws Exception {
    ensureIncusOrSkip();
    stateDir = Files.createTempDirectory("template-edit-it");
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
  void anEditIsLeftResumedTakenOverSavedAndDiscardedAndEachComputerKeepsTheVersionItWasMadeAt()
      throws Exception {
    var definitions = TestProjects.reading(stateDir.resolve("sail.yaml"));
    var locks = stateDir.resolve("locks");
    var projects = stateDir.resolve("projects");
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
                    WorkspaceDoors.Members.NONE),
            workspaces,
            shell,
            locks,
            HeldProjects.catalog(PROJECT),
            definitions,
            project -> stateDir.resolve("files"),
            (project, name) -> {},
            new Presence(SessionYield.NONE, new BoxInstances(shell)));
    var builds = new TemplateBuild(locks, projects, DateTimeUtils::now);
    var box =
        new BoxTemplates(
            new TestOperations(),
            () ->
                new TemplateEdit(
                    shell, shell, locks, projects, DateTimeUtils::now, System::nanoTime),
            () -> builds,
            new BoxTemplates.Reads(
                handle -> "ana".equals(handle) ? List.of(ANAS_MARKER) : List.of(),
                new Presence(SessionYield.NONE, new BoxInstances(shell)),
                handle -> Optional.empty()));
    var mark = new AtomicReference<TemplateEdit.Editing>();
    var service =
        new TemplateBuildService(
            builds,
            new WorkspaceTemplate(shell, shell, locks),
            shell,
            handle -> List.of(),
            failure -> {},
            project -> {});
    var definition = definitions.require(PROJECT);
    var before = new ComputerMaker.Place(PROJECT, ComputerRules.nameOf(BEFORE));
    var after = new ComputerMaker.Place(PROJECT, ComputerRules.nameOf(AFTER));

    step(
        "the built template does not run",
        STEP_BOUND,
        () -> assertFalse(service.status(definition).running()));
    step(
        "make a thread's computer at v1",
        LAUNCH_BOUND,
        () -> assertEquals("v1", bringUp(computers, before, BEFORE)));

    step(
        "open an edit as ana",
        STEP_BOUND,
        () -> {
          var opened = box.open(PROJECT, "ana");
          assertFalse(opened.alreadyOpen());
          assertEquals("ana", opened.editing().by());
          mark.set(opened.editing());
        });
    assertEquals(
        TEMPLATE,
        new PtySession.Origin(
                "edit", "i-1", "ana", PROJECT, "", List.of("bash"), PtyMessage.TEMPLATE_PLACE)
            .instance(),
        "the terminal's target is the template's instance");
    step(
        "it runs, its edit open and nothing in it",
        STEP_BOUND,
        () -> {
          assertTrue(service.status(definition).running());
          assertEquals(TemplateEdit.Held.OPEN, box.held(PROJECT, mark.get()));
          assertEquals(
              TemplateEdit.Held.ANOTHER,
              box.held(PROJECT, new TemplateEdit.Editing("erin", mark.get().since())),
              "and it is ana's, no one else's");
          assertFalse(box.attended(PROJECT));
        });
    step("it takes its editor's shell", STEP_BOUND, () -> inTemplate("true"));

    step(
        "left alone it is stopped, its edit still open",
        STEP_BOUND,
        () -> {
          assertThrows(
              TemplateEdit.NotThatEdit.class,
              () -> box.rest(PROJECT, new TemplateEdit.Editing("erin", mark.get().since()), false),
              "not for an edit that is not the one open");
          assertTrue(service.status(definition).running());
          assertTrue(box.rest(PROJECT, mark.get(), false));
          var rested = service.status(definition);
          assertFalse(rested.running());
          assertEquals(Optional.of("ana"), rested.editing().map(TemplateEdit.Editing::by));
        });
    step(
        "its editor's terminal starts it again",
        STEP_BOUND,
        () -> {
          box.resume(PROJECT, mark.get());
          assertTrue(service.status(definition).running());
        });

    step(
        "a take-over stops it and marks its new editor",
        STEP_BOUND,
        () -> {
          box.takeOver(PROJECT, "erin", TAKEN, mark.get());
          var taken = service.status(definition);
          assertFalse(taken.running());
          assertEquals(Optional.of(new TemplateEdit.Editing("erin", TAKEN)), taken.editing());
          assertThrows(
              TemplateEdit.NotThatEdit.class,
              () -> box.resume(PROJECT, mark.get()),
              "its first editor's terminal no longer starts it");
          assertFalse(service.status(definition).running());
          mark.set(new TemplateEdit.Editing("erin", TAKEN));
        });
    step("its new editor's terminal starts it", STEP_BOUND, () -> box.resume(PROJECT, mark.get()));
    step("change it", STEP_BOUND, () -> inTemplate("printf 'kept\\n' > " + MARKER));
    step(
        "what its first editor left is found by its new editor's save",
        STEP_BOUND,
        () -> {
          inTemplate("printf '%s\\n' " + ANAS_MARKER + " > " + LEFT);
          var refused =
              assertThrows(
                  IllegalStateException.class,
                  () -> box.save(PROJECT, "erin", "Added a marker.", mark.get()));
          assertEquals(
              TEMPLATE
                  + " was not snapshotted: it still holds a token this build was given in "
                  + LEFT
                  + ".",
              Remedied.reasonOf(refused));
          assertEquals(Optional.of(mark.get()), service.status(definition).editing());
          inTemplate("rm " + LEFT);
        });
    step(
        "save it as v2",
        STEP_BOUND,
        () -> {
          box.save(PROJECT, "erin", "Added a marker.", mark.get());
          var saved = service.status(definition);
          assertEquals("v2", saved.current().orElseThrow().version());
          assertEquals(Optional.empty(), saved.editing());
          assertEquals("erin", saved.saved().orElseThrow().by());
          assertEquals("Added a marker.", saved.saved().orElseThrow().note());
          assertFalse(saved.running());
          assertEquals(TemplateEdit.Held.NONE, box.held(PROJECT, mark.get()));
        });

    step(
        "the computer made before still says v1",
        LAUNCH_BOUND,
        () -> assertEquals("v1", bringUp(computers, before, BEFORE)));
    step(
        "a computer made after says v2",
        LAUNCH_BOUND,
        () -> assertEquals("v2", bringUp(computers, after, AFTER)));
    step(
        "only the one made after holds the change",
        STEP_BOUND,
        () -> {
          assertFalse(holdsMarker(PROJECT + "-" + before.workspace()));
          assertTrue(holdsMarker(PROJECT + "-" + after.workspace()));
        });

    step("open another edit", STEP_BOUND, () -> mark.set(box.open(PROJECT, "erin").editing()));
    step("change it", STEP_BOUND, () -> inTemplate("printf 'dropped\\n' > /home/dev/dropped"));
    step(
        "discard it",
        STEP_BOUND,
        () -> {
          box.discard(PROJECT, mark.get());
          var restored = service.status(definition);
          assertEquals("v2", restored.current().orElseThrow().version());
          assertEquals(Optional.empty(), restored.editing());
          assertFalse(restored.running());
          assertEquals(TemplateEdit.Held.NONE, box.held(PROJECT, mark.get()));
        });
    step(
        "open it once more to look inside",
        STEP_BOUND,
        () -> mark.set(box.open(PROJECT, "erin").editing()));
    step(
        "the newest version is back without the discarded change",
        STEP_BOUND,
        () -> {
          inTemplate("test -e " + MARKER + " && test ! -e /home/dev/dropped");
          box.discard(PROJECT, mark.get());
          assertEquals(TemplateEdit.Held.NONE, box.held(PROJECT, mark.get()));
        });
  }

  private static String bringUp(IncusComputers computers, ComputerMaker.Place place, String thread)
      throws Exception {
    return Actor.call(OWNER, () -> computers.bringUp(place, thread, "Template edit", false));
  }

  /** Runs {@code script} in the template as the dev user, as its editor's terminal does. */
  private void inTemplate(String script) throws Exception {
    var ran = shell.exec(ContainerExec.asDevUser(TEMPLATE, List.of("sh", "-c", script)));
    assertTrue(ran.ok(), ran.stderr());
  }

  private boolean holdsMarker(String instance) throws Exception {
    return shell.exec(ContainerExec.asDevUser(instance, List.of("test", "-e", MARKER))).ok();
  }
}
