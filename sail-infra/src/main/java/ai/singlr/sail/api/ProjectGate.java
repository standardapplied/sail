/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.access.Resource;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ProjectStore;
import java.util.Objects;
import java.util.Optional;

/**
 * The one gate of a door that acts on a project: the row of the project in this box's catalog, when
 * the bound actor may act on it. One the catalog does not hold, or the actor may not read, is
 * {@link ProjectReader#absent}, so a caller cannot tell a project it was not granted from one that
 * does not exist; a refusal is its exception.
 */
final class ProjectGate {

  private ProjectGate() {}

  /**
   * The row of {@code project} in {@code catalog}, when the bound actor may take {@code action} on
   * it, its creator's as the row names.
   */
  static ProjectStore.ProjectRow taking(ProjectStore catalog, Action action, String project) {
    var row = held(catalog, project);
    Refusals.enforce(refusing(action, project, row.createdBy()));
    return row;
  }

  /**
   * Why the bound actor may not take {@code action} on {@code project}, as {@link #taking} decides
   * it; empty when it may.
   */
  static Optional<Refusal> refusing(ProjectStore catalog, Action action, String project) {
    return refusing(action, project, held(catalog, project).createdBy());
  }

  private static Optional<Refusal> refusing(Action action, String project, String createdBy) {
    return refusing(action, Resources.project(project, createdBy));
  }

  private static Optional<Refusal> refusing(Action action, Resource project) {
    return switch (Access.decide(Actor.current(), action, project)) {
      case Decision.Allowed allowed -> Optional.empty();
      case Decision.NotFound unread -> throw ProjectReader.absent(project.id());
      case Decision.Refused refused -> Optional.of(refused.refusal());
    };
  }

  /** The row of {@code project} in {@code catalog}, when whoever reads may read it. */
  static ProjectStore.ProjectRow readable(ProjectStore catalog, String project) {
    var row = held(catalog, project);
    requireReads(project);
    return row;
  }

  /**
   * The row of {@code project} in {@code catalog}, when the bound actor, a member of the channel
   * whose Environment it is as its caller found in the store, may read it there (V5 rule 5): their
   * scope does not hide it; their role and lane decide as for anyone.
   */
  static ProjectStore.ProjectRow readableByMember(ProjectStore catalog, String project) {
    var row = held(catalog, project);
    Refusals.enforce(
        refusing(
            Action.READ, Resources.throughChannel(Resources.project(project, row.createdBy()))));
    return row;
  }

  /**
   * Refuses {@code project} when whoever reads may not read it, answered as one this box does not
   * hold ({@link ProjectReader#absent}), so a caller cannot tell a project it was not granted from
   * one that does not exist. A door with no catalog in hand reads the project first this way, so
   * nothing it finds in the project, a run's id included, is named to a caller outside it.
   */
  static void requireReads(String project) {
    if (!ReadFilter.reads(Actor.reader(), () -> project)) {
      throw ProjectReader.absent(project);
    }
  }

  private static ProjectStore.ProjectRow held(ProjectStore catalog, String project) {
    return Objects.requireNonNull(catalog, "catalog")
        .findByName(project)
        .orElseThrow(() -> ProjectReader.absent(project));
  }
}
