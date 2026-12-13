/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.ProjectDefinition;
import java.io.IOException;
import java.nio.file.Path;
import java.util.Collection;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.TreeMap;
import java.util.concurrent.TimeoutException;
import java.util.function.LongSupplier;
import java.util.function.Predicate;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;

/**
 * A project's template: the instance {@code <project>--tmpl}, launched with {@value
 * BoxInstances#TEMPLATE_OF_KEY} on the box's ZFS pool and built by the project's own provisioner,
 * then stopped, recorded and snapshotted once per version, {@code v<n>}, which its workspaces
 * clone. The record ({@value #CURRENT_KEY}, {@value #INPUTS_KEY}, {@value #LAST_KEY}) is written
 * before the snapshot, so a version's snapshot carries its own record; a version is current only
 * when it is recorded and its snapshot exists (W7). A stale template is converged on its disk, as
 * {@code project apply} converges a container, not built again from nothing.
 */
public final class WorkspaceTemplate {

  static final String CURRENT_KEY = "user.sail.template.current";
  static final String INPUTS_KEY = "user.sail.template.inputs";
  static final String LAST_KEY = "user.sail.template.last";

  /**
   * Set on a template whose build failed or was cut short and that could not be shown to hold none
   * of its builder's tokens: no build ever resumes on what it holds. Workspaces clone a version's
   * snapshot, made only once its build's strip and check passed, never the template as it stands.
   */
  static final String UNPROVEN_KEY = "user.sail.template.unproven";

  private static final int MAX_INSTANCE_NAME = 63;
  private static final Pattern VERSION = Pattern.compile("v([1-9][0-9]{0,8})");

  /**
   * Provisions the project's template into the instance it is handed, {@code fresh} when that
   * instance does not exist yet, so no progress recorded for an earlier one is resumed.
   */
  @FunctionalInterface
  public interface Build {
    void into(ProjectProvisioner.Instance template, boolean fresh) throws Exception;
  }

  /**
   * What is told of a build the lane runs, under the template's lock: that it started, and how it
   * ended, its last step (strip, check, stop, record and snapshot) included.
   */
  public interface Recorder {
    /** Told nothing. */
    Recorder NONE = new Recorder() {};

    /** A build begins, the lock held. */
    default void started() {}

    /** The build ended with {@code template} current. */
    default void built(Template template) {}

    /** The build failed with {@code failure}, which is thrown after this returns. */
    default void failed(Exception failure) {}
  }

  /**
   * What a project's template is built from on this box: the base profile's pool ({@code host.yaml}
   * names it), the digest of the definition and key a build provisions from ({@link
   * ProjectProvisioner#inputs}), whether the catalog holds a project by a name, the build, the
   * tokens the build is given, which its check searches the template for ({@link #toString} never
   * shows them), and what is told of a build ({@link Recorder}).
   */
  public record Source(
      String basePool,
      String inputs,
      Predicate<String> held,
      Build build,
      Collection<String> tokens,
      Recorder recorder) {
    public Source {
      Objects.requireNonNull(basePool, "basePool");
      Objects.requireNonNull(inputs, "inputs");
      Objects.requireNonNull(held, "held");
      Objects.requireNonNull(build, "build");
      tokens = List.copyOf(tokens);
      Objects.requireNonNull(recorder, "recorder");
    }

    /** A source whose builds are told to no one. */
    public Source(
        String basePool,
        String inputs,
        Predicate<String> held,
        Build build,
        Collection<String> tokens) {
      this(basePool, inputs, held, build, tokens, Recorder.NONE);
    }

    @Override
    public String toString() {
      return "Source[" + basePool + " " + inputs + ", " + tokens.size() + " tokens]";
    }
  }

  /**
   * A project's template as it stands: its instance, the version workspaces clone, the inputs it
   * was built from, the pool it is on, and whether this call built it.
   */
  public record Template(
      String project, String instance, String version, String inputs, String pool, boolean built) {}

  private final ShellExec observer;
  private final ShellExec shell;
  private final Path locks;

  /**
   * @param observer reads Incus, always for real
   * @param shell makes every change, narrating it instead in a dry run
   * @param locks the box's lock directory, where a build holds its template's lock
   */
  public WorkspaceTemplate(ShellExec observer, ShellExec shell, Path locks) {
    this.observer = Objects.requireNonNull(observer, "observer");
    this.shell = Objects.requireNonNull(shell, "shell");
    this.locks = Objects.requireNonNull(locks, "locks");
  }

  /**
   * What a workspace made from {@code project}'s template is told when the template is older than
   * the project's definition: it was cloned as it is, since only a person can build it again.
   */
  public record Stale(String project) implements Remedied {
    @Override
    public String reason() {
      return "This spec's workspace was created from "
          + project
          + "'s template as it was last built, which is older than the project's definition.";
    }

    @Override
    public Remedy remedy() {
      return Remedy.of(
          "Build it again for the next workspace: ",
          Remedy.sail("project template build", project),
          ".");
    }
  }

  /** The name of project {@code project}'s template instance. */
  public static String nameOf(String project) {
    return project + BoxInstances.TEMPLATE_SUFFIX;
  }

  /**
   * Builds {@code config}'s template unless its current version was built from {@code source}'s
   * inputs, which leaves it as it is.
   */
  public Template ensure(ProjectDefinition config, Source source) throws Exception {
    NameValidator.requireValidProjectName(config.name());
    var template = requireName(config.name(), source);
    return ensure(config, source, template, requireZfs(observer));
  }

  /**
   * As {@link #ensure(ProjectDefinition, Source)} on a box whose ZFS pools are {@code zfs}: under
   * the template's lock, the template is read as Incus has it then, so of two creates that find it
   * stale or missing the second clones what the first built rather than build it again. An existing
   * template stays on its pool; a new one goes on the base profile's pool when it is ZFS, else on
   * the one ZFS pool beside it.
   */
  Template ensure(ProjectDefinition config, Source source, String template, List<String> zfs)
      throws Exception {
    if (shell.isDryRun()) {
      return buildIfStale(config, source, template, zfs);
    }
    try (var held = ContainerConfig.hold(locks, template)) {
      return buildIfStale(config, source, template, zfs);
    }
  }

  private Template buildIfStale(
      ProjectDefinition config, Source source, String template, List<String> zfs) throws Exception {
    var found = new BoxInstances(observer).named(template);
    if (found.isPresent()
        && !(found.get().kind() instanceof BoxInstances.Template(var of)
            && of.equals(config.name()))) {
      throw Remedied.state(
          "Instance '"
              + template
              + "' carries no "
              + BoxInstances.TEMPLATE_OF_KEY
              + " of project "
              + config.name()
              + ", so it is not "
              + config.name()
              + "'s template and nothing is built into it.",
          Remedy.of(
              "Move it aside, so the next build makes the template: ",
              Remedy.program("incus", "rename", template, template + "-aside"),
              "."));
    }
    var pool = found.isPresent() ? found.get().pool() : choose(zfs, source.basePool());
    if (!zfs.contains(pool)) {
      throw Remedied.state(
          template
              + " is on pool '"
              + pool
              + "', which is not ZFS, so a copy of it would be a full copy, not a clone.",
          Remedy.of(
              "Delete it so the next create builds it on ZFS: ",
              Remedy.program("incus", "delete", "--force", template)));
    }
    requireUsable(observer, pool);
    var project = config.name();
    var versions = found.isPresent() ? versionNumbers(observer, template) : List.<Integer>of();
    var current = found.flatMap(i -> i.key(CURRENT_KEY));
    if (current.isPresent()
        && found.get().key(INPUTS_KEY).equals(Optional.of(source.inputs()))
        && versions.stream().anyMatch(n -> current.get().equals("v" + n))) {
      return new Template(project, template, current.get(), source.inputs(), pool, false);
    }
    var editing = found.flatMap(TemplateEdit::editingOf);
    if (editing.isPresent()) {
      throw TemplateEdit.notBuiltWhileEditing(project, editing.get());
    }
    var version = nextVersion(versions, found);
    source.recorder().started();
    try {
      var unproven = found.flatMap(i -> i.key(UNPROVEN_KEY)).isPresent();
      var from = unproven ? rollBack(template, versions, found.get()) : found;
      build(source, project, template, pool, from, from.isEmpty() || unproven);
      var recorded =
          new ContainerConfig(shell, locks)
              .set(
                  template,
                  List.of(
                      CURRENT_KEY + "=" + version,
                      INPUTS_KEY + "=" + source.inputs(),
                      LAST_KEY + "=" + version,
                      TemplateEdit.SAVED_BY_KEY + "=",
                      TemplateEdit.SAVED_AT_KEY + "=",
                      TemplateEdit.NOTE_KEY + "="));
      if (!recorded.ok()) {
        throw new IOException(
            "Failed to record "
                + version
                + " as "
                + project
                + "'s current template, so the version before stays current: "
                + recorded.reason());
      }
      new SnapshotManager(shell).create(template, version);
      var built = new Template(project, template, version, source.inputs(), pool, true);
      source.recorder().built(built);
      return built;
    } catch (Exception failure) {
      source.recorder().failed(failure);
      throw failure;
    }
  }

  /**
   * Project {@code project}'s template as its workspaces clone it now, built by nothing: its
   * current version when one is recorded and its snapshot exists, on a ZFS pool among {@code zfs};
   * empty when the project has no such template. What a dispatch clones, since only a person can
   * build a template (its repos' tokens are theirs to give); {@code inputs()} is what it was built
   * from, which a definition edited since no longer matches. It is read under the template's lock,
   * so a read while a build is under way waits for it and answers what it built (W7), for at most
   * {@link Workspaces#CREATE_WAIT} on {@code nanos}; past it, {@link Workspaces.Busy}.
   */
  Optional<Template> current(String project, List<String> zfs, LongSupplier nanos)
      throws IOException, InterruptedException, TimeoutException {
    var template = nameOf(project);
    if (shell.isDryRun()) {
      return recorded(project, template, zfs);
    }
    try (var held =
        FileMutex.acquireUntil(
                ContainerConfig.lockOf(locks, template),
                nanos.getAsLong() + Workspaces.CREATE_WAIT.toNanos(),
                nanos)
            .orElseThrow(() -> Workspaces.Busy.building(project))) {
      return recorded(project, template, zfs);
    }
  }

  /** Whether {@code template} records {@code definition} as what it was built from. */
  static boolean builtFrom(BoxInstances.Instance template, ProjectDefinition definition) {
    return template
        .key(INPUTS_KEY)
        .equals(Optional.of(ProjectProvisioner.inputs(definition, Optional.empty())));
  }

  /**
   * Records {@code definition} as what {@code template} was built from, with no build: for the one
   * change a template takes without one, its size, which {@link ProjectResourceReconciler} has put
   * on it and every clone states for itself ({@link Workspaces}). Its versions' snapshots keep the
   * record they were made with, so one restored is stale again until it is resized again.
   */
  static void recordBuiltFrom(
      ShellExec shell, Path locks, String template, ProjectDefinition definition)
      throws IOException, InterruptedException, TimeoutException {
    var recorded =
        new ContainerConfig(shell, locks)
            .set(
                template,
                List.of(
                    INPUTS_KEY + "=" + ProjectProvisioner.inputs(definition, Optional.empty())));
    if (!recorded.ok()) {
      throw new IOException(
          "Failed to record "
              + template
              + " as built for its new size, so it stays stale: "
              + recorded.reason());
    }
  }

  /** One read of a project's template: its current version and its Incus instance, when present. */
  record Inspection(Optional<Template> current, Optional<BoxInstances.Instance> instance) {}

  /**
   * {@code project}'s current template as Incus has it now, read without its lock, so a read never
   * waits on a build: empty when it has none, or on a box with no ZFS pool.
   */
  public Optional<Template> peek(String project)
      throws IOException, InterruptedException, TimeoutException {
    return inspect(project).current();
  }

  /**
   * {@code project}'s template instance and current version from one Incus read, without its lock.
   */
  Inspection inspect(String project) throws IOException, InterruptedException, TimeoutException {
    var zfs = zfsPools(observer);
    var named = new BoxInstances(observer).named(nameOf(project));
    var owned =
        named.filter(i -> i.kind() instanceof BoxInstances.Template(var of) && of.equals(project));
    return new Inspection(recorded(project, named, zfs), owned);
  }

  /**
   * Each project's current template on this box, by project, as {@link #peek} reads one: Incus
   * listed once, and each template's versions.
   */
  public Map<String, Template> peekAll()
      throws IOException, InterruptedException, TimeoutException {
    var zfs = zfsPools(observer);
    var all = new TreeMap<String, Template>();
    for (var instance : new BoxInstances(observer).all()) {
      if (instance.kind() instanceof BoxInstances.Template(var project)
          && instance.name().equals(nameOf(project))) {
        recorded(project, Optional.of(instance), zfs)
            .ifPresent(current -> all.put(project, current));
      }
    }
    return all;
  }

  private Optional<Template> recorded(String project, String template, List<String> zfs)
      throws IOException, InterruptedException, TimeoutException {
    return recorded(project, new BoxInstances(observer).named(template), zfs);
  }

  private Optional<Template> recorded(
      String project, Optional<BoxInstances.Instance> named, List<String> zfs)
      throws IOException, InterruptedException, TimeoutException {
    var template = nameOf(project);
    var found =
        named
            .filter(i -> i.kind() instanceof BoxInstances.Template(var of) && of.equals(project))
            .filter(i -> zfs.contains(i.pool()));
    var version = found.flatMap(i -> i.key(CURRENT_KEY));
    if (version.isEmpty()
        || new SnapshotManager(observer)
            .list(template).stream().noneMatch(s -> s.name().equals(version.get()))) {
      return Optional.empty();
    }
    return Optional.of(
        new Template(
            project,
            template,
            version.get(),
            found.get().key(INPUTS_KEY).orElse(""),
            found.get().pool(),
            false));
  }

  /**
   * Provisions {@code template} and stops it. One this call starts, by launching it or starting it
   * stopped, is stopped again when the build fails, so a failed build leaves no template running.
   * The check runs before the stop, not after the record, so a failed check leaves the version
   * before current (W7); a failed build is stripped too, so no builder's token waits in it.
   */
  private void build(
      Source source,
      String project,
      String template,
      String pool,
      Optional<BoxInstances.Instance> found,
      boolean fresh)
      throws Exception {
    var containers = new ContainerManager(shell);
    var startedHere = found.isEmpty() || !(found.get().state() instanceof ContainerState.Running);
    try {
      if (found.isPresent() && startedHere) {
        containers.start(template);
      }
      source
          .build()
          .into(
              new ProjectProvisioner.Instance(
                  template, Optional.of(pool), Map.of(BoxInstances.TEMPLATE_OF_KEY, project)),
              fresh);
      WorkspaceCredentials.clean(shell, template, source.tokens());
    } catch (Exception failure) {
      if (failure instanceof WorkspaceCredentials.Unsettled) {
        markUnproven(shell, locks, template).ifPresent(failure::addSuppressed);
      } else {
        try {
          WorkspaceCredentials.clean(shell, template, source.tokens());
        } catch (IOException | TimeoutException unproven) {
          failure.addSuppressed(unproven);
          markUnproven(shell, locks, template).ifPresent(failure::addSuppressed);
        }
      }
      if (startedHere) {
        try {
          containers.stop(template);
        } catch (IOException | TimeoutException stopping) {
          failure.addSuppressed(stopping);
        }
      }
      throw failure;
    }
    containers.stop(template);
  }

  /** The version numbers of {@code template}'s {@code vN} snapshots. */
  static List<Integer> versionNumbers(ShellExec observer, String template)
      throws IOException, InterruptedException, TimeoutException {
    return new SnapshotManager(observer)
        .list(template).stream()
            .map(SnapshotManager.SnapshotInfo::name)
            .map(VERSION::matcher)
            .filter(Matcher::matches)
            .map(matcher -> Integer.parseInt(matcher.group(1)))
            .toList();
  }

  /**
   * The next version label for a template whose snapshots are {@code versions} and whose instance
   * is {@code found}: {@code v(max(versions, last) + 1)}, so a version number is never given twice.
   */
  static String nextVersion(List<Integer> versions, Optional<BoxInstances.Instance> found) {
    var given = found.flatMap(i -> i.key(LAST_KEY)).map(VERSION::matcher).filter(Matcher::matches);
    return "v"
        + (Stream.concat(
                    versions.stream(),
                    given.map(matcher -> Integer.parseInt(matcher.group(1))).stream())
                .mapToInt(Integer::intValue)
                .max()
                .orElse(0)
            + 1);
  }

  /**
   * Stops {@code template} if it is live, restores snapshot {@code v<newest>}, and clears {@link
   * #UNPROVEN_KEY} and the edit mark in one config write, leaving the template stopped. Answers
   * {@code v<newest>}.
   */
  static String restoreNewest(
      ShellExec shell, Path locks, String template, BoxInstances.Instance found, int newest)
      throws IOException, InterruptedException, TimeoutException {
    if (found.state().live()) {
      new ContainerManager(shell).stop(template);
    }
    var version = "v" + newest;
    new SnapshotManager(shell, locks).restore(template, version);
    var cleared =
        new ContainerConfig(shell, locks)
            .set(
                template,
                Stream.concat(Stream.of(UNPROVEN_KEY + "="), TemplateEdit.CLOSED.stream())
                    .toList());
    if (!cleared.ok()) {
      throw new IOException(
          "Could not clear "
              + UNPROVEN_KEY
              + " and the edit mark on "
              + template
              + ": "
              + cleared.reason());
    }
    return version;
  }

  /**
   * {@code found}, a template marked {@link #UNPROVEN_KEY}, set back to what was last shown to hold
   * no one's token: its newest version's snapshot, restored, the mark gone with it; or, with no
   * version to restore, deleted, so the build launches it anew. Answers the template to build into,
   * empty when it was deleted.
   */
  private Optional<BoxInstances.Instance> rollBack(
      String template, List<Integer> versions, BoxInstances.Instance found)
      throws IOException, InterruptedException, TimeoutException {
    var newest = versions.stream().mapToInt(Integer::intValue).max();
    if (newest.isEmpty()) {
      if (found.state().live()) {
        new ContainerManager(shell).stop(template);
      }
      var deleted = shell.exec(List.of("incus", "delete", "--force", template));
      if (!deleted.ok()) {
        throw new IOException(
            "Could not delete " + template + ", which may hold a token: " + deleted.reason());
      }
      return Optional.empty();
    }
    restoreNewest(shell, locks, template, found, newest.getAsInt());
    return new BoxInstances(observer).named(template);
  }

  /** Marks {@code template} {@link #UNPROVEN_KEY}; the failure to, when it could not. */
  static Optional<IOException> markUnproven(ShellExec shell, Path locks, String template)
      throws InterruptedException {
    try {
      var marked = new ContainerConfig(shell, locks).set(template, List.of(UNPROVEN_KEY + "=1"));
      return marked.ok()
          ? Optional.empty()
          : Optional.of(new IOException("Could not mark " + template + ": " + marked.reason()));
    } catch (IOException | TimeoutException e) {
      return Optional.of(new IOException("Could not mark " + template, e));
    }
  }

  /**
   * The ZFS pools Incus has; refused before anything changes on a box with none (W8), naming the
   * command that adds one.
   */
  public static List<String> requireZfs(ShellExec observer)
      throws IOException, InterruptedException, TimeoutException {
    var zfs = zfsPools(observer);
    if (zfs.isEmpty()) {
      throw Remedied.state(
          "This box has no ZFS pool, and a workspace is a ZFS clone of its project's template.",
          Remedy.of(
              "Add one beside the box's pool with: ",
              Remedy.sail("host init", "--storage", "zfs", "--pool", "tank", "--disk", "<device>"),
              ", or with --pool-file-size <size> in place of --disk to try ZFS in a file."));
    }
    return zfs;
  }

  private static List<String> zfsPools(ShellExec observer)
      throws IOException, InterruptedException, TimeoutException {
    return new IncusStorage(observer)
        .pools().stream()
            .filter(pool -> HostYaml.BACKEND_ZFS.equals(pool.driver()))
            .map(IncusStorage.Pool::name)
            .toList();
  }

  /**
   * Refuses a change on {@code pool}, when it is a mirror, unless ZFS says it is online or
   * degraded, naming its state and the {@code zpool status} that says more; a mirror whose health
   * zpool does not tell (it cannot be run, does not answer in time or fails) is refused as one
   * whose health Sail cannot tell. A degraded mirror is said once, on stderr, with the {@code zpool
   * replace} that mends it. A pool of one device or a file, whose health {@code host status} shows,
   * is left to Incus as it always was.
   */
  static void requireUsable(ShellExec observer, String pool)
      throws IOException, InterruptedException, TimeoutException {
    usable(observer, pool).ifPresent(degraded -> System.err.println("  ! " + degraded));
  }

  /**
   * As {@link #requireUsable}, answering what it would say of a degraded mirror instead of saying
   * it: what a door that answers in its own words (a dispatch's answer, a spec's room) says once.
   */
  static Optional<String> usable(ShellExec observer, String pool)
      throws IOException, InterruptedException, TimeoutException {
    var held =
        pool == null
            ? Optional.<IncusStorage.Pool>empty()
            : new IncusStorage(observer)
                .find(pool)
                .filter(found -> IncusStorage.devices(found.source()).size() == 2);
    if (held.isEmpty()) {
      return Optional.empty();
    }
    var zpool = Objects.requireNonNullElse(held.get().zpool(), pool);
    var health = PoolHealth.of(observer, zpool);
    if (health.isEmpty() || !health.get().usable()) {
      throw new IllegalStateException(
          "Pool "
              + pool
              + (health.isEmpty()
                  ? " is a mirror whose health Sail cannot tell: zpool cannot be run"
                  : health.get().answered()
                      ? " is " + health.get().said() + ", as zpool status says"
                      : " is a mirror whose health Sail cannot tell: zpool status "
                          + health.get().state())
              + ", so no workspace or template is changed on it. See sudo zpool status "
              + zpool
              + ".");
    }
    return health.get().degraded()
        ? Optional.of(health.get().degradedNotice(zpool))
        : Optional.empty();
  }

  /** {@code project}'s template instance name, when it is one Incus can have and no project's. */
  static String requireName(String project, Source source) {
    var template = nameOf(project);
    requireLength(template, project + "'s template");
    if (source.held().test(template)) {
      throw new IllegalArgumentException(
          project
              + "'s template would be the instance '"
              + template
              + "', which is the name of project '"
              + template
              + "' on this box, so "
              + project
              + " has no workspaces here.");
    }
    return template;
  }

  /** Refuses {@code instance}, {@code what}'s name, when Incus cannot name an instance so. */
  static void requireLength(String instance, String what) {
    if (instance.length() > MAX_INSTANCE_NAME) {
      throw new IllegalArgumentException(
          what
              + " would be the instance '"
              + instance
              + "', "
              + instance.length()
              + " characters, and Incus names an instance in at most "
              + MAX_INSTANCE_NAME
              + ". Use a shorter name.");
    }
  }

  private static String choose(List<String> zfs, String basePool) {
    if (zfs.contains(basePool)) {
      return basePool;
    }
    if (zfs.size() == 1) {
      return zfs.getFirst();
    }
    throw Remedied.state(
        "Incus has the ZFS pools "
            + String.join(", ", zfs)
            + " and the base profile's pool '"
            + basePool
            + "' is none of them, so Sail cannot tell which one workspaces go on.",
        Remedy.of(
            "Keep one ZFS pool beside the base profile's, or put the base profile on the one to"
                + " use."));
  }
}
