/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.ProjectDefinition;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * What a box knows beside the definition, as a test sets it, and what a change or a verb told it: a
 * verb asked forgets the last failure, and a build asked is the template's build from then, as
 * {@link EnvironmentStore.Facts#asks} says.
 */
final class FakeFacts implements EnvironmentStore.Facts {

  /** A verb told to the box: the project, its builder when it is a build, and when. */
  record Asked(String project, String builder, Instant at) {}

  static final List<EnvironmentStore.Group> GROUPS =
      List.of(new EnvironmentStore.Group("container_created", 1));

  EnvironmentStore.Template template = EnvironmentStore.Template.unavailable();
  EnvironmentStore.Sizing sizing;
  EnvironmentStore.Failure failure;
  final List<String> resized = new ArrayList<>();
  final List<ProjectDefinition.Resources> from = new ArrayList<>();
  final List<Asked> asked = new ArrayList<>();

  /** A template in {@code state} at {@code version}, built from the definition unless stale. */
  static EnvironmentStore.Template template(
      EnvironmentStore.State state, String version, boolean stale, boolean running) {
    return new EnvironmentStore.Template(state, version, stale, null, null, null, running, null);
  }

  @Override
  public Optional<EnvironmentStore.Template> template(
      String project, ProjectDefinition definition) {
    return Optional.ofNullable(template);
  }

  @Override
  public Optional<EnvironmentStore.Sizing> sizing(String project) {
    return Optional.ofNullable(sizing);
  }

  @Override
  public void resizes(String project, ProjectDefinition.Resources from) {
    resized.add(project);
    this.from.add(from);
  }

  @Override
  public Optional<EnvironmentStore.Failure> failure(String project) {
    return Optional.ofNullable(failure);
  }

  @Override
  public void asks(String project, String builder, Instant at) {
    asked.add(new Asked(project, builder, at));
    failure = null;
    if (builder != null) {
      template =
          new EnvironmentStore.Template(
              EnvironmentStore.State.BUILDING,
              template.version(),
              template.stale(),
              template.savedBy(),
              template.savedAt(),
              template.note(),
              template.running(),
              new EnvironmentStore.Build(
                  builder, at, 0, 2, List.of("a", "b"), GROUPS, null, null, null));
    }
  }
}
