/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.ContainerManager.ResourceLimits;
import ai.singlr.sail.store.ProjectStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.LongSupplier;

/**
 * Brings every container of a project that exists on this box into line with the CPU, memory and
 * disk its definition names: its template, each of its workspaces and its own container ({@link
 * BoxInstances.Instance#belongsTo}), so the size a project is given is the size of everything it
 * runs in, whichever door changed it. Nothing is created and nothing is restarted: Incus applies
 * {@code limits.cpu} and {@code limits.memory} to a running container, and a ZFS root quota is a
 * property of its dataset, so a running container is resized in place and a stopped one starts at
 * its new size. Idempotent: a container already at the size is left untouched.
 *
 * <p>Each container is read and written under its config lock, waited for no longer than {@link
 * #BUSY_WAIT}: one a template build or another change holds past that is refused as busy, never
 * queued behind. A container that fails, or whose disk the backend will not shrink (ZFS below used
 * space), is refused by itself and the rest are still sized. A container with no disk quota of its
 * own keeps none.
 *
 * <p>A template that was built from this very definition at the size it had is recorded as built
 * from it at the new one ({@link WorkspaceTemplate#recordBuiltFrom}), so a change of size alone
 * needs no build; one that differs in anything else stays stale.
 */
public final class ProjectResourceReconciler {

  /** How long a container another change holds is waited for before it is said to be busy. */
  static final Duration BUSY_WAIT = Duration.ofSeconds(10);

  private static final Duration LOOKUP = Duration.ofSeconds(BoxInstances.LOOKUP_SECONDS);

  private final ShellExec shell;
  private final BoxInstances box;
  private final ContainerManager reads;
  private final ContainerManager writes;
  private final Path locks;
  private final LongSupplier nanos;

  /**
   * @param observer reads Incus, always for real
   * @param shell writes to Incus, printing instead in a dry run
   * @param nanos the clock a busy container is waited for on
   */
  public ProjectResourceReconciler(ShellExec observer, ShellExec shell, LongSupplier nanos) {
    this.shell = Objects.requireNonNull(shell, "shell");
    this.box = new BoxInstances(observer);
    this.reads = new ContainerManager(observer);
    this.writes = new ContainerManager(shell);
    this.locks = SailPaths.locksDir();
    this.nanos = Objects.requireNonNull(nanos, "nanos");
  }

  public static ProjectResourceReconciler onThisBox(ShellExec observer, ShellExec shell) {
    return new ProjectResourceReconciler(observer, shell, System::nanoTime);
  }

  /** One dimension of a container's size that moved, as Incus held it and as it holds it now. */
  public record Change(String resource, String from, String to) {
    @Override
    public String toString() {
      return resource + " " + from + " -> " + to;
    }
  }

  /**
   * What one container was left as: whether its processes were running, the changes that took, why
   * any did not, and, of a template, whether it still has to be built for the definition.
   */
  public record Sized(
      String container,
      boolean live,
      List<Change> applied,
      List<String> refused,
      boolean staleTemplate) {

    static Sized refused(BoxInstances.Instance listed, String reason) {
      return new Sized(listed.name(), listed.state().live(), List.of(), List.of(reason), false);
    }
  }

  /** What reconciling a whole catalog moved: containers resized, and those that refused. */
  public record FleetOutcome(List<String> resized, List<String> refused) {}

  /**
   * Reconciles every catalogued project that carries resources, returning the containers it resized
   * and those that refused. Projects without a resources block or any container are passed over.
   * When Incus cannot be read (an unprivileged sync) it does nothing, quietly: the sync round is
   * never failed by resource reconciliation.
   */
  public FleetOutcome reconcileCatalog(List<ProjectStore.ProjectRow> projects) {
    var resized = new ArrayList<String>();
    var refused = new ArrayList<String>();
    try {
      var containers = box.containers();
      for (var project : projects) {
        var definition = definitionOf(project);
        if (definition == null) {
          continue;
        }
        for (var sized : reconcile(definition, containers)) {
          if (!sized.applied().isEmpty()) {
            resized.add(sized.container());
          }
          sized.refused().forEach(reason -> refused.add(sized.container() + " — " + reason));
        }
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    } catch (IOException | TimeoutException unreadable) {
      return new FleetOutcome(resized, refused);
    }
    return new FleetOutcome(resized, refused);
  }

  private static ProjectDefinition definitionOf(ProjectStore.ProjectRow project) {
    try {
      return project.definition();
    } catch (RuntimeException e) {
      return null;
    }
  }

  /**
   * Sizes every container of {@code definition}'s project that this box holds, each answered for by
   * itself; none when the definition names no resources or the project has no container here.
   */
  public List<Sized> reconcile(ProjectDefinition definition)
      throws IOException, InterruptedException, TimeoutException {
    return reconcile(definition, box.containers());
  }

  private List<Sized> reconcile(
      ProjectDefinition definition, List<BoxInstances.Instance> containers)
      throws InterruptedException {
    var sized = new ArrayList<Sized>();
    if (definition.resources() == null) {
      return sized;
    }
    for (var listed : containers) {
      if (listed.belongsTo(definition.name())) {
        held(definition, listed).ifPresent(sized::add);
      }
    }
    return sized;
  }

  private Optional<Sized> held(ProjectDefinition definition, BoxInstances.Instance listed)
      throws InterruptedException {
    var container = listed.name();
    try {
      if (shell.isDryRun()) {
        return size(definition, container);
      }
      try (var held =
          FileMutex.acquireUntil(
                  ContainerConfig.lockOf(locks, container),
                  nanos.getAsLong() + BUSY_WAIT.toNanos(),
                  nanos)
              .orElse(null)) {
        return held == null
            ? Optional.of(Sized.refused(listed, "another change of it is under way"))
            : size(definition, container);
      }
    } catch (IOException | TimeoutException failed) {
      return Optional.of(Sized.refused(listed, failed.getMessage()));
    }
  }

  /** Sizes {@code container} as it is read now; none when it is gone or no longer the project's. */
  private Optional<Sized> size(ProjectDefinition definition, String container)
      throws IOException, InterruptedException, TimeoutException {
    var found = box.lookup(container, LOOKUP).filter(i -> i.belongsTo(definition.name()));
    if (found.isEmpty()) {
      return Optional.empty();
    }
    var instance = found.get();
    var desired = definition.resources();
    var limits = instance.info().limits();
    var cpu = limits == null ? null : limits.cpu();
    var memory = limits == null ? null : limits.memory();
    var disk = reads.queryDiskQuota(container).orElse(null);
    var template = instance.kind() instanceof BoxInstances.Template;
    var current = template && WorkspaceTemplate.builtFrom(instance, definition);
    var resizedOnly =
        template
            && !current
            && sizedAs(cpu, memory, disk)
                .filter(as -> WorkspaceTemplate.builtFrom(instance, definition.withResources(as)))
                .isPresent();

    var applied = new ArrayList<Change>();
    var refused = new ArrayList<String>();
    if (disk != null && !sameSize(disk, desired.disk())) {
      try {
        writes.setDiskQuota(container, desired.disk());
        applied.add(new Change("disk", disk, desired.disk()));
      } catch (IOException e) {
        refused.add(e.getMessage());
      }
    }
    var limitChanges = limitChanges(cpu, memory, desired);
    if (!limitChanges.isEmpty()) {
      try {
        writes.setResourceLimits(
            container, new ResourceLimits(String.valueOf(desired.cpu()), desired.memory()));
        applied.addAll(limitChanges);
      } catch (IOException e) {
        refused.add(e.getMessage());
      }
    }
    if (resizedOnly && refused.isEmpty()) {
      try {
        WorkspaceTemplate.recordBuiltFrom(shell, locks, container, definition);
        current = true;
      } catch (IOException e) {
        refused.add(e.getMessage());
      }
    }
    return Optional.of(
        new Sized(
            container,
            instance.state().live(),
            List.copyOf(applied),
            List.copyOf(refused),
            template && !current));
  }

  /**
   * The resources a container holds now, as a definition would name them; none when it holds what
   * no definition could, as a limit never set or a CPU set pinned by hand is.
   */
  private static Optional<ProjectDefinition.Resources> sizedAs(
      String cpu, String memory, String disk) {
    try {
      return Optional.of(new ProjectDefinition.Resources(Integer.parseInt(cpu), memory, disk));
    } catch (IllegalArgumentException noDefinitions) {
      return Optional.empty();
    }
  }

  private static List<Change> limitChanges(
      String cpu, String memory, ProjectDefinition.Resources desired) {
    var changes = new ArrayList<Change>();
    var desiredCpu = String.valueOf(desired.cpu());
    if (!desiredCpu.equals(cpu)) {
      changes.add(new Change("cpu", shown(cpu), desiredCpu));
    }
    if (!sameSize(memory, desired.memory())) {
      changes.add(new Change("memory", shown(memory), desired.memory()));
    }
    return changes;
  }

  private static String shown(String held) {
    return held == null ? "unset" : held;
  }

  private static boolean sameSize(String a, String b) {
    return normalize(a).equals(normalize(b));
  }

  private static String normalize(String value) {
    return value == null ? "" : value.strip().replaceAll("\\s+", "").toUpperCase(Locale.ROOT);
  }
}
