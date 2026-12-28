/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.store.EnvironmentStore;
import java.time.Instant;
import java.util.LinkedHashSet;
import java.util.Optional;
import java.util.Set;

/**
 * Per-request view of what this box knows beside a project's definition: its cached template
 * status, any in-flight build or failure note, and any pending container resize.
 */
final class EnvironmentFacts implements EnvironmentStore.Facts {

  private final EnvironmentTemplates templates;
  private final EnvironmentSizes sizes;
  private final TemplateNotes notes;
  boolean resized;
  String building;
  final Set<String> unread = new LinkedHashSet<>();
  final Set<String> asking = new LinkedHashSet<>();

  EnvironmentFacts(EnvironmentTemplates templates, EnvironmentSizes sizes, TemplateNotes notes) {
    this.templates = templates;
    this.sizes = sizes;
    this.notes = notes;
  }

  @Override
  public Optional<EnvironmentStore.Template> template(
      String project, ProjectDefinition definition) {
    var template = templates.template(project, definition, sizes.from(project));
    if (template.isEmpty()) {
      unread.add(project);
    }
    var asked = notes.building(project);
    return asked.isEmpty()
        ? template
        : template.map(
            read ->
                new EnvironmentStore.Template(
                    EnvironmentStore.State.BUILDING,
                    read.version(),
                    read.stale(),
                    read.savedBy(),
                    read.savedAt(),
                    read.note(),
                    read.running(),
                    asked.get()));
  }

  @Override
  public Optional<EnvironmentStore.Failure> failure(String project) {
    return asking.contains(project) ? Optional.empty() : notes.failure(project);
  }

  @Override
  public void asks(String project, String builder, Instant at) {
    asking.add(project);
    if (builder != null) {
      building = project;
      notes.builds(
          project,
          new EnvironmentStore.Build(
              builder,
              at,
              0,
              TemplateBuild.STEPS,
              TemplateBuild.STEP_NAMES,
              EnvironmentTemplates.GROUPS,
              null,
              null,
              null));
    }
  }

  @Override
  public Optional<EnvironmentStore.Sizing> sizing(String project) {
    return sizes.sizing(project);
  }

  @Override
  public void resizes(String project, ProjectDefinition.Resources from) {
    resized = sizes.begin(project, from);
  }
}
