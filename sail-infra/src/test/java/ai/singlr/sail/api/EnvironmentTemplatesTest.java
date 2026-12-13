/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.store.EnvironmentStore;
import java.io.IOException;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * Each channel's template as the box last read it: kept until read again, judged against the
 * definition as it is now (stale, unless only a size on its way differs), and unavailable when the
 * box's Incus cannot say.
 */
class EnvironmentTemplatesTest {

  private static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");
  private static final ProjectDefinition APP =
      new ProjectDefinition(
          "app",
          null,
          new ProjectDefinition.Resources(4, "8GB", "50GB"),
          null,
          null,
          null,
          null,
          null,
          null,
          null,
          null);

  private final AtomicReference<Object> next = new AtomicReference<>();
  private final EnvironmentTemplates templates =
      new EnvironmentTemplates(
          definitions -> {
            if (next.get() instanceof Exception failure) {
              throw failure;
            }
            return Map.of(definitions.getFirst().name(), (TemplateBuildService.Status) next.get());
          });

  @Test
  void aTemplateIsKeptAsReadAndJudgedAgainstTheDefinitionAsItIsNow() {
    assertEquals(Optional.empty(), templates.template("app", APP, Optional.empty()));
    assertTrue(templates.answeredUnread("app"), "a reader was answered it unread");
    assertFalse(templates.answeredUnread("app"), "and is told so once");
    next.set(TemplateStatuses.ready(APP, "v3", "ada", AT));

    templates.read(List.of(APP));

    assertEquals(
        Optional.of(
            new EnvironmentStore.Template(
                EnvironmentStore.State.READY,
                "v3",
                false,
                "ada",
                AT,
                "Added the toolchain.",
                false,
                null)),
        templates.template("app", APP, Optional.empty()));
    var bigger = APP.withResources(new ProjectDefinition.Resources(8, "16GB", "100GB"));
    assertFalse(
        templates.template("app", bigger, Optional.empty()).orElseThrow().stale(),
        "a size alone, the template read current at the size before, needs no build");
    var unread =
        new EnvironmentTemplates(
            definitions -> Map.of("app", TemplateStatuses.ready(APP, "v3", "ada", AT)));
    unread.read(List.of(APP.withRepos(List.of())));
    assertTrue(
        unread.template("app", bigger, Optional.empty()).orElseThrow().stale(),
        "a template never read current at any size it could be built at is stale");
    assertFalse(
        templates
            .template("app", bigger, Optional.of(new EnvironmentSizes.From(APP.resources())))
            .orElseThrow()
            .stale(),
        "a size on its way needs no build");
    assertTrue(
        templates
            .template(
                "app",
                bigger.withRepos(List.of()),
                Optional.of(new EnvironmentSizes.From(APP.resources())))
            .orElseThrow()
            .stale(),
        "anything more than the size does");
  }

  @Test
  void eachStateABuildLeavesIsSaidWithItsBuildAndAnOpenEdit() {
    var record =
        TemplateRecord.started("ada", AT, TemplateBuild.STEPS)
            .at(7, AT)
            .ended(TemplateRecord.Outcome.FAILED, AT, "The clone failed.", Remedy.of("Try again."));
    for (var state : TemplateBuildService.State.values()) {
      next.set(
          new TemplateBuildService.Status(
              "app",
              state,
              Optional.empty(),
              false,
              Optional.of(record),
              Optional.of(new TemplateEdit.Editing("bob", AT)),
              Optional.empty(),
              false,
              false,
              true,
              true));
      templates.read(List.of(APP));

      var template = templates.template("app", APP, Optional.empty()).orElseThrow();
      assertEquals(state.name(), template.state().name());
      assertTrue(template.running(), "its instance runs, which an open edit is stopped without");
      assertEquals(
          Optional.of(new TemplateEdit.Editing("bob", AT)),
          templates.status("app").orElseThrow().editing(),
          "the engine's mark of an open edit is kept for the pass to reconcile");
      assertEquals(
          new EnvironmentStore.Build(
              "ada",
              AT,
              7,
              TemplateBuild.STEPS,
              TemplateBuild.STEP_NAMES,
              EnvironmentTemplates.GROUPS,
              AT,
              "The clone failed.",
              Remedy.of("Try again.").toMaps()),
          template.build());
    }
  }

  @Test
  void theGroupsABuildsStepsAreShownInAreTheEnginesInItsOrder() {
    assertEquals(
        List.of(
            new EnvironmentStore.Group("container_created", 1),
            new EnvironmentStore.Group("tools_installed", 5),
            new EnvironmentStore.Group("runtimes_installed", 10),
            new EnvironmentStore.Group("repositories_cloned", 11),
            new EnvironmentStore.Group("services_set_up", 13),
            new EnvironmentStore.Group("agents_installed", 15),
            new EnvironmentStore.Group("ready", 17)),
        EnvironmentTemplates.GROUPS);
  }

  @Test
  void aBoxWhoseIncusCannotSaySaysItsTemplatesUnavailableAndAnInterruptedReadKeepsNothing() {
    next.set(new IOException("incus: command not found"));
    templates.read(List.of(APP));
    assertEquals(
        Optional.of(EnvironmentStore.Template.unavailable()),
        templates.template("app", APP, Optional.empty()));

    next.set(TemplateStatuses.ready(APP, "v3", "ada", AT));
    templates.read(List.of(APP));
    next.set(new IOException("Incus stopped answering."));
    templates.read(List.of(APP));
    assertEquals(
        EnvironmentStore.State.UNAVAILABLE,
        templates.template("app", APP, Optional.empty()).orElseThrow().state(),
        "a template readable before and no longer is said unavailable, and logged");
    assertEquals(
        Optional.empty(), templates.status("app"), "and nothing of it is held to reconcile with");
    assertEquals(Optional.empty(), templates.status("unread"));

    var other = APP.withName("web");
    next.set(new InterruptedException());
    templates.read(List.of(other));
    assertTrue(Thread.interrupted(), "the interrupt is kept for the caller");
    assertEquals(Optional.empty(), templates.template("web", other, Optional.empty()));
    assertEquals(
        Optional.of(EnvironmentStore.Template.unavailable()),
        EnvironmentTemplates.unavailable().template("web", other, Optional.empty()),
        "a server with no container engine says every template unavailable, reading none");
  }
}
