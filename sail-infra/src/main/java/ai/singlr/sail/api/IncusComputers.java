/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerConfig;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ProjectStore;
import java.io.IOException;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.function.Predicate;
import java.util.function.Supplier;

/**
 * A thread's computer on this box's Incus: made and started through the person's own workspace
 * doors ({@link WorkspaceDoors}), as the bound actor, so Access decides it there as for any
 * workspace they make; stopped and retired as this box's machinery, as {@link SpecWorkspaces} keeps
 * spec workspaces. Proved on a real box by {@code ThreadComputerIncusIT}.
 */
final class IncusComputers implements ComputerMaker {

  /** What a person is told when Incus does not answer; why is the server log's. */
  static final String UNREACHABLE = "Sail cannot reach Incus on this box: an admin looks at it.";

  /** No run of a spec lives in a thread's computer: it is no spec's workspace. */
  private static final Predicate<String> NO_LIVE_RUN = Predicate.isEqual(null);

  private final Supplier<WorkspaceDoors> doors;
  private final Workspaces workspaces;
  private final ShellExec shell;
  private final BoxInstances box;
  private final ContainerConfig labels;
  private final ComputerRetirement retirement;
  private final WorkspaceTemplate templates;
  private final ProjectStore catalog;
  private final ProjectReader definitions;
  private final Function<String, Path> files;

  /**
   * @param doors a person's doors to their workspaces, as the box now is
   * @param shell reads Incus and runs in a workspace, always for real
   * @param locks the box's lock directory
   * @param files where a project's shared files are, by project
   * @param forget erases what this box keeps of a workspace it deleted, by project and name
   */
  IncusComputers(
      Supplier<WorkspaceDoors> doors,
      Workspaces workspaces,
      ShellExec shell,
      Path locks,
      ProjectStore catalog,
      ProjectReader definitions,
      Function<String, Path> files,
      BiConsumer<String, String> forget) {
    this.doors = Objects.requireNonNull(doors, "doors");
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.shell = Objects.requireNonNull(shell, "shell");
    this.box = new BoxInstances(shell);
    this.labels = new ContainerConfig(shell, locks);
    this.templates = new WorkspaceTemplate(shell, shell, locks);
    this.catalog = Objects.requireNonNull(catalog, "catalog");
    this.definitions = Objects.requireNonNull(definitions, "definitions");
    this.files = Objects.requireNonNull(files, "files");
    this.retirement =
        new ComputerRetirement(
            workspaces, shell, labels, box, Objects.requireNonNull(forget, "forget"));
  }

  @Override
  public boolean hasProject(String project) {
    return catalog.findByName(project).isPresent();
  }

  @Override
  public Readiness readiness(String project) {
    try {
      WorkspaceTemplate.requireZfs(shell);
      return templates
          .peek(project)
          .<Readiness>map(current -> new Ready(current.version()))
          .orElseGet(NoTemplate::new);
    } catch (IllegalStateException noPool) {
      return new Unavailable(noPool.getMessage());
    } catch (IOException | TimeoutException unreachable) {
      ApiLog.unexpected("reading the template of " + project, unreachable);
      return new Unavailable(UNREACHABLE);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return new Unavailable("Interrupted while reading Incus.");
    }
  }

  @Override
  public String bringUp(Place place, String threadId, String title, boolean shared)
      throws Exception {
    var config = definition(place.project());
    var found =
        workspaces
            .findOne(place.project(), place.workspace())
            .filter(instance -> !shared || ownersOwn(instance));
    if (found.isEmpty() || !whole(found.get())) {
      if (!shared) {
        return made(config, place, threadId, title);
      }
      if (found.isEmpty()) {
        throw new Gone(place);
      }
      throw new IllegalStateException(
          "Workspace "
              + place.workspace()
              + " of "
              + place.project()
              + " is still being created: start this thread's computer again once it is.");
    }
    if (!shared && !theThreads(found.get(), threadId)) {
      throw new IllegalArgumentException(
          "Workspace "
              + place.workspace()
              + " of "
              + place.project()
              + " is not this thread's computer.");
    }
    doors.get().start(config, place.workspace());
    if (found.get().key(BoxInstances.KEPT_KEY).filter(Strings::isNotBlank).isPresent()) {
      unkept(found.get().name());
    }
    return found.get().key(Workspaces.TEMPLATE_KEY).orElse(null);
  }

  /**
   * Clears the kept mark of {@code instance}, started again: the next retire looks at once. One
   * that cannot be cleared is logged and left, which only holds that look back a day.
   */
  private void unkept(String instance) throws InterruptedException {
    try {
      var cleared = labels.set(instance, List.of(BoxInstances.KEPT_KEY + "="));
      if (!cleared.ok()) {
        throw new IOException(cleared.reason());
      }
    } catch (IOException | TimeoutException unwritten) {
      ApiLog.unexpected("clearing the kept mark of " + instance, unwritten);
    }
  }

  private String made(ProjectDefinition config, Place place, String threadId, String title)
      throws Exception {
    return doors
        .get()
        .create(
            config,
            place.workspace(),
            files.apply(place.project()),
            held -> catalog.findByName(held).isPresent(),
            titled(threadId, title))
        .template()
        .version();
  }

  @Override
  public Seen seen() throws Exception {
    var running = new HashMap<Place, Boolean>();
    var kept = new HashSet<Place>();
    var threads = new HashMap<Place, String>();
    var named = new HashMap<String, Place>();
    for (var instance : box.all()) {
      if (instance.kind() instanceof BoxInstances.Workspace workspace) {
        var place = new Place(workspace.project(), workspace.workspace());
        running.put(place, instance.state() instanceof ContainerState.Running);
        named.put(instance.name(), place);
        if (instance.key(BoxInstances.KEPT_KEY).filter(Strings::isNotBlank).isPresent()) {
          kept.add(place);
        }
        instance.key(BoxInstances.THREAD_KEY).ifPresent(thread -> threads.put(place, thread));
      }
    }
    var inUse = new HashSet<Place>();
    for (var name : box.inUse()) {
      Optional.ofNullable(named.get(name)).ifPresent(inUse::add);
    }
    return new Seen(running, inUse, kept, threads);
  }

  @Override
  public void stop(Place place, String threadId) throws Exception {
    workspaces.stop(
        place.project(),
        place.workspace(),
        NO_LIVE_RUN,
        found -> requireThe(found, threadId),
        Workspaces.Entry.ANY);
  }

  @Override
  public Optional<Kept> retire(Place place, String threadId) throws Exception {
    var config = definition(place.project());
    var declared =
        Objects.requireNonNullElse(config.repos(), List.<ProjectDefinition.Repo>of()).stream()
            .map(ProjectDefinition.Repo::path)
            .toList();
    return retirement.retire(place, declared, found -> requireThe(found, threadId));
  }

  private ProjectDefinition definition(String project) {
    return definitions
        .read(project)
        .orElseThrow(
            () ->
                new IllegalArgumentException(
                    "This channel's Environment, project " + project + ", cannot be read."));
  }

  /**
   * The labels of thread {@code threadId}'s computer: its thread, and the thread's title on one
   * line when it has one, which the owner's Workspaces list shows in place of its name.
   */
  private static List<String> titled(String threadId, String title) {
    var oneLine = title == null ? "" : Strings.oneLine(title).strip();
    return oneLine.isEmpty()
        ? List.of(BoxInstances.THREAD_KEY + "=" + threadId)
        : List.of(BoxInstances.THREAD_KEY + "=" + threadId, BoxInstances.TITLE_KEY + "=" + oneLine);
  }

  /** Refuses {@code found} unless it is thread {@code threadId}'s computer (any, for null). */
  private static void requireThe(BoxInstances.Instance found, String threadId) {
    if (threadId != null && !theThreads(found, threadId)) {
      throw new IllegalStateException(found.name() + " is no longer this thread's computer.");
    }
  }

  private static boolean theThreads(BoxInstances.Instance found, String threadId) {
    return found.key(BoxInstances.THREAD_KEY).equals(Optional.of(threadId));
  }

  /** Whether {@code found} is labelled for the bound actor, its owner. */
  private static boolean ownersOwn(BoxInstances.Instance found) {
    return found.key(BoxInstances.OWNER_KEY).equals(Optional.ofNullable(Actor.current().handle()));
  }

  private static boolean whole(BoxInstances.Instance found) {
    return ((BoxInstances.Workspace) found.kind()).ready();
  }
}
