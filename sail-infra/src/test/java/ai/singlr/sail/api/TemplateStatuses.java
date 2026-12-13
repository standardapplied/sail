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
        false);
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
        false);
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
        false);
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
