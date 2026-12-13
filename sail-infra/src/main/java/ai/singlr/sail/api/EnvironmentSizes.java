/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ProjectResourceReconciler;
import ai.singlr.sail.store.EnvironmentStore;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;

/**
 * A channel's new size on its way to the project's existing workspaces (rule 23): applied live,
 * through {@link ProjectResourceReconciler}, off the request that changed it, and said meanwhile as
 * pending, then as the workspaces that kept their old size, each with why, until the next change of
 * size. Kept in memory: a restart forgets a size on its way, whose workspaces the next sync's
 * reconcile sizes, and what failed, which the log keeps.
 */
final class EnvironmentSizes {

  /** Sizes every container of a definition's project this box holds. */
  @FunctionalInterface
  interface Resizer {
    List<ProjectResourceReconciler.Sized> reconcile(ProjectDefinition definition) throws Exception;
  }

  /**
   * The size a project's pending size change moved from: {@code size} null when it had none, as a
   * first size moves from.
   */
  record From(ProjectDefinition.Resources size) {}

  /** A project's size change: where it moved from while pending, the workspaces that refused it. */
  private record Resizing(From from, List<EnvironmentStore.Unsized> failed) {}

  private final Resizer resizer;
  private final Map<String, Resizing> resizing = new ConcurrentHashMap<>();

  EnvironmentSizes(Resizer resizer) {
    this.resizer = Objects.requireNonNull(resizer, "resizer");
  }

  /**
   * {@code project}'s size moves from {@code from}, null when it had none: pending until it is
   * {@link #done}. A size moved again while one is pending keeps the size it first moved from,
   * which the template was built at. Answers whether it began one, which {@link #abandon} takes
   * back should the change not commit, rather than one it joined.
   */
  boolean begin(String project, ProjectDefinition.Resources from) {
    var begun = new Resizing(new From(from), null);
    return resizing.merge(
            project, begun, (pending, again) -> pending.from() != null ? pending : again)
        == begun;
  }

  /** The change that began {@code project}'s pending size did not commit: it is not on its way. */
  void abandon(String project) {
    resizing.computeIfPresent(project, (held, pending) -> pending.from() != null ? null : pending);
  }

  /**
   * Applies {@code definition}'s size to its project's containers now, on the caller's thread:
   * answers the workspaces that refused it, each with why, said to the log too. A box whose Incus
   * does not answer sizes nothing and says so to the log.
   */
  List<EnvironmentStore.Unsized> apply(ProjectDefinition definition) {
    var project = definition.name();
    var failed = new ArrayList<EnvironmentStore.Unsized>();
    try {
      for (var sized : resizer.reconcile(definition)) {
        workspaceOf(project, sized.container())
            .ifPresent(
                workspace ->
                    sized
                        .refused()
                        .forEach(
                            reason -> failed.add(new EnvironmentStore.Unsized(workspace, reason))));
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception unreachable) {
      ApiLog.unexpected("applying the size of " + project, unreachable);
    }
    failed.forEach(
        unsized ->
            System.err.println(
                "  [environment] Workspace "
                    + unsized.workspace()
                    + " of "
                    + project
                    + " kept its size: "
                    + unsized.reason()));
    return List.copyOf(failed);
  }

  /**
   * {@code project}'s size is applied: no longer pending, {@code failed} the workspaces that
   * refused it.
   */
  void done(String project, List<EnvironmentStore.Unsized> failed) {
    resizing.put(project, new Resizing(null, failed));
  }

  /** Where {@code project}'s last size change stands; empty when nothing is pending or failed. */
  Optional<EnvironmentStore.Sizing> sizing(String project) {
    return Optional.ofNullable(resizing.get(project))
        .map(
            known ->
                new EnvironmentStore.Sizing(
                    known.from() != null, known.failed() == null ? List.of() : known.failed()))
        .filter(known -> known.pending() || !known.failed().isEmpty());
  }

  /** Where {@code project}'s size moves from while its new one is pending. */
  Optional<From> from(String project) {
    return Optional.ofNullable(resizing.get(project)).map(Resizing::from);
  }

  /**
   * The workspace container {@code container} of {@code project} is, by name; none for the
   * project's template or its own container, whose size the template's staleness says.
   */
  private static Optional<String> workspaceOf(String project, String container) {
    var prefix = project + "-";
    return container.startsWith(prefix) && !container.endsWith(BoxInstances.TEMPLATE_SUFFIX)
        ? Optional.of(container.substring(prefix.length()))
        : Optional.empty();
  }
}
