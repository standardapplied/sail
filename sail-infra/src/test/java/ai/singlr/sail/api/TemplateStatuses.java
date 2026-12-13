/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.engine.WorkspaceTemplate;
import java.time.Instant;
import java.util.Optional;

/** A project's template as its box would read it, for a test to hand an Environment. */
final class TemplateStatuses {

  private TemplateStatuses() {}

  /** Version {@code version} built from {@code definition}, saved by hand by {@code savedBy}. */
  static TemplateBuildService.Status ready(
      ProjectDefinition definition, String version, String savedBy, Instant at) {
    return new TemplateBuildService.Status(
        definition.name(),
        TemplateBuildService.State.READY,
        Optional.of(current(definition, version)),
        false,
        Optional.empty(),
        Optional.empty(),
        Optional.of(new TemplateEdit.Saved(savedBy, at, "Added the toolchain.")),
        false,
        false,
        false,
        true);
  }

  /** No version yet, a build of {@code by}'s at step {@code step}. */
  static TemplateBuildService.Status building(String project, String by, int step, Instant at) {
    return new TemplateBuildService.Status(
        project,
        TemplateBuildService.State.BUILDING,
        Optional.empty(),
        false,
        Optional.of(TemplateRecord.started(by, at, TemplateBuild.STEPS).at(step, at)),
        Optional.empty(),
        Optional.empty(),
        false,
        false,
        true,
        true);
  }

  /**
   * Version {@code version} of {@code definition} that {@code by}'s build just made at step {@code
   * step}.
   */
  static TemplateBuildService.Status built(
      ProjectDefinition definition, String version, String by, int step, Instant at) {
    return new TemplateBuildService.Status(
        definition.name(),
        TemplateBuildService.State.READY,
        Optional.of(current(definition, version)),
        false,
        Optional.of(
            TemplateRecord.started(by, at, TemplateBuild.STEPS)
                .at(step, at)
                .ended(TemplateRecord.Outcome.BUILT, at, null, Remedy.NONE)),
        Optional.empty(),
        Optional.empty(),
        false,
        false,
        false,
        true);
  }

  /**
   * {@code definition}'s template as a box holds it: version {@code version} current (null for
   * none), its last build, the engine's mark of an open edit, the hand-saved facts and whether its
   * instance runs, and whether the box has its instance at all ({@code present}). Its state is as
   * the build service reads it: building while its build runs, else ready with a version, else
   * failed after a build that built none, else missing.
   */
  static TemplateBuildService.Status held(
      ProjectDefinition definition,
      String version,
      Optional<TemplateRecord> build,
      Optional<TemplateEdit.Editing> editing,
      Optional<TemplateEdit.Saved> saved,
      boolean running,
      boolean present) {
    TemplateBuildService.State state;
    if (build.filter(TemplateRecord::running).isPresent()) {
      state = TemplateBuildService.State.BUILDING;
    } else if (version != null) {
      state = TemplateBuildService.State.READY;
    } else {
      state =
          build.filter(last -> last.outcome() != TemplateRecord.Outcome.BUILT).isPresent()
              ? TemplateBuildService.State.FAILED
              : TemplateBuildService.State.MISSING;
    }
    return new TemplateBuildService.Status(
        definition.name(),
        state,
        Optional.ofNullable(version).map(current -> current(definition, current)),
        false,
        build,
        editing,
        version == null ? Optional.empty() : saved,
        false,
        false,
        running,
        present);
  }

  private static WorkspaceTemplate.Template current(ProjectDefinition definition, String version) {
    return new WorkspaceTemplate.Template(
        definition.name(),
        WorkspaceTemplate.nameOf(definition.name()),
        version,
        ProjectProvisioner.inputs(definition, Optional.empty()),
        "default",
        false);
  }
}
