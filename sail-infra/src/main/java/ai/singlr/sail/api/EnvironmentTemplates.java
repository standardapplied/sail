/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.BuildGroup;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.TemplateRecord;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.store.EnvironmentStore;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Stream;

/**
 * Each channel's template as this box last read it, kept in memory so that what renders an
 * Environment never waits on Incus: a read ({@link #read}) asks Incus off every request, Incus
 * listed once for every project it reads, and keeps each answer unless a read begun later kept one
 * first; {@link #template} answers from what was kept, judged against the definition as it is now,
 * and notes a project it could not answer for, so the read that follows is told again. A box whose
 * Incus does not answer, or that has none, keeps its templates as unavailable.
 */
final class EnvironmentTemplates {

  /** How often every channel's Environment is read again for what changed out of band. */
  static final Duration EVERY = Duration.ofSeconds(30);

  /** Reads projects' templates from this box's Incus, listed once, and their builds' records. */
  @FunctionalInterface
  interface Reader {
    Map<String, TemplateBuildService.Status> statuses(List<ProjectDefinition> definitions)
        throws Exception;
  }

  /**
   * A template as read by the read begun {@code begun}-th: its status, or none when Incus could not
   * say.
   */
  private record Known(TemplateBuildService.Status status, long begun) {}

  /** The groups a build's steps are shown in, as the Environment says them. */
  static final List<EnvironmentStore.Group> GROUPS =
      BuildGroup.ALL.stream()
          .map(group -> new EnvironmentStore.Group(group.name(), group.firstStep()))
          .toList();

  private final Reader reader;
  private final boolean engine;
  private final Map<String, Known> known = new ConcurrentHashMap<>();
  private final AtomicLong reads = new AtomicLong();
  private final Set<String> answeredUnread = ConcurrentHashMap.newKeySet();

  /**
   * The size each project's template was last read current at: a size changed since that the
   * workspaces took, or could not take, needs no build, so it never makes the template stale.
   */
  private final Map<String, ProjectDefinition.Resources> currentAt = new ConcurrentHashMap<>();

  EnvironmentTemplates(Reader reader) {
    this(reader, true);
  }

  private EnvironmentTemplates(Reader reader, boolean engine) {
    this.reader = Objects.requireNonNull(reader, "reader");
    this.engine = engine;
  }

  /** The templates of a server with no container engine: every one unavailable, none read. */
  static EnvironmentTemplates unavailable() {
    return new EnvironmentTemplates(definitions -> Map.of(), false);
  }

  /**
   * Reads {@code definitions}' templates now, Incus listed once, and keeps each: unavailable when
   * Incus does not answer, said once to the log when templates read before stop being readable.
   */
  void read(List<ProjectDefinition> definitions) {
    var begun = reads.incrementAndGet();
    Map<String, TemplateBuildService.Status> statuses;
    try {
      statuses = reader.statuses(definitions);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return;
    } catch (Exception unreadable) {
      if (definitions.stream()
          .map(definition -> known.get(definition.name()))
          .anyMatch(before -> before != null && before.status() != null)) {
        ApiLog.unexpected("reading the templates of this box", unreadable);
      }
      statuses = Map.of();
    }
    for (var definition : definitions) {
      var status = statuses.get(definition.name());
      if (status != null) {
        status
            .current()
            .filter(current -> builtFrom(current, definition) && definition.resources() != null)
            .ifPresent(current -> currentAt.put(definition.name(), definition.resources()));
      }
      known.merge(
          definition.name(),
          new Known(status, begun),
          (held, read) -> held.begun() > read.begun() ? held : read);
    }
  }

  /** {@code project}'s template as last read; empty while unread or when Incus could not say. */
  Optional<TemplateBuildService.Status> status(String project) {
    return Optional.ofNullable(known.get(project)).map(Known::status);
  }

  /** Whether {@code project} has been observed by a prior template read. */
  boolean isKnown(String project) {
    return known.containsKey(project);
  }

  /** The current version of {@code project}'s template as last read, or empty when none. */
  Optional<String> currentVersion(String project) {
    return status(project)
        .flatMap(TemplateBuildService.Status::current)
        .map(WorkspaceTemplate.Template::version);
  }

  /** Whether {@code project}'s template ran when it was last read. */
  boolean running(String project) {
    return status(project).filter(TemplateBuildService.Status::running).isPresent();
  }

  /**
   * Whether a reader was answered {@code project}'s Environment without its template since this was
   * last asked: the read that follows tells it again.
   */
  boolean answeredUnread(String project) {
    return answeredUnread.remove(project);
  }

  /**
   * {@code project}'s template as last read, judged against {@code definition}: stale when its
   * version was built from another definition than {@code definition} at any size it was current
   * at: the size it was last read current at, or the size a change on its way moved from ({@code
   * resizedFrom}, none included). A size alone never needs a build. Empty while unread.
   */
  Optional<EnvironmentStore.Template> template(
      String project, ProjectDefinition definition, Optional<EnvironmentSizes.From> resizedFrom) {
    var read = known.get(project);
    if (!engine) {
      return Optional.of(EnvironmentStore.Template.unavailable());
    }
    if (read == null) {
      answeredUnread.add(project);
      return Optional.empty();
    }
    if (read.status() == null) {
      return Optional.of(EnvironmentStore.Template.unavailable());
    }
    var status = read.status();
    var saved = status.saved();
    return Optional.of(
        new EnvironmentStore.Template(
            switch (status.state()) {
              case READY -> EnvironmentStore.State.READY;
              case MISSING -> EnvironmentStore.State.MISSING;
              case BUILDING -> EnvironmentStore.State.BUILDING;
              case FAILED -> EnvironmentStore.State.FAILED;
            },
            status.current().map(WorkspaceTemplate.Template::version).orElse(null),
            status
                .current()
                .map(
                    t ->
                        stale(
                            t,
                            definition,
                            Stream.concat(
                                    resizedFrom.stream()
                                        .map(from -> definition.withResources(from.size())),
                                    Optional.ofNullable(currentAt.get(project)).stream()
                                        .map(definition::withResources))
                                .toList()))
                .orElse(false),
            saved.map(TemplateEdit.Saved::by).orElse(null),
            saved.map(TemplateEdit.Saved::at).orElse(null),
            saved.map(TemplateEdit.Saved::note).orElse(null),
            status.running(),
            status.build().map(EnvironmentTemplates::build).orElse(null)));
  }

  private static boolean stale(
      WorkspaceTemplate.Template current,
      ProjectDefinition definition,
      List<ProjectDefinition> atOtherSizes) {
    return !builtFrom(current, definition)
        && atOtherSizes.stream().noneMatch(sized -> builtFrom(current, sized));
  }

  private static boolean builtFrom(
      WorkspaceTemplate.Template current, ProjectDefinition definition) {
    return current.inputs().equals(ProjectProvisioner.inputs(definition, Optional.empty()));
  }

  private static EnvironmentStore.Build build(TemplateRecord record) {
    return new EnvironmentStore.Build(
        record.by(),
        record.startedAt(),
        record.step(),
        record.steps(),
        TemplateBuild.STEP_NAMES,
        GROUPS,
        record.endedAt(),
        record.reason(),
        record.remedy() == null ? null : record.remedy().toMaps());
  }
}
