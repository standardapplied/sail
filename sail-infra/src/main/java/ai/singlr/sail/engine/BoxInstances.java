/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;
import java.util.function.Predicate;
import java.util.regex.Pattern;

/**
 * What every instance on this box is (W10), read from Incus in one {@code incus list} and told from
 * its keys alone: a workspace, the one instance named {@code <project>-<workspace>} that carries
 * {@value #PROJECT_KEY} and {@value #WORKSPACE_KEY} of that pair; a template, the one named {@code
 * <project>--tmpl} that carries {@value #TEMPLATE_OF_KEY} from its launch; a stray, an instance
 * carrying either under another name (a hand copy); or plain, carrying neither, which is the
 * container of the project it is named after when the box holds one and otherwise not Sail's. Sail
 * launches a project's own container carrying {@value #PROJECT_KEY} of its own name, so it is told
 * positively from any other plain instance ({@link Instance#projectsOwn}). Every command that walks
 * the box's instances reads them here, so none takes a workspace, a template or a stray for a
 * project.
 */
public final class BoxInstances {

  /**
   * The project an instance belongs to: a workspace's, set at its copy, and a project's own
   * container's, set at its launch.
   */
  public static final String PROJECT_KEY = "user.sail.project";

  /** The workspace an instance is. */
  public static final String WORKSPACE_KEY = "user.sail.workspace";

  /** The project a template instance is the template of, set when it is launched. */
  public static final String TEMPLATE_OF_KEY = "user.sail.template.of";

  /** The spec whose runs live in a workspace: set at the copy, on a spec's workspace only. */
  public static final String SPEC_KEY = "user.sail.spec";

  /**
   * The person a workspace belongs to: set at the copy, and set again when its runs change hands.
   */
  public static final String OWNER_KEY = "user.sail.owner";

  /**
   * The owner's id on this box, beside the handle: a handle main gives someone new arrives under a
   * new id, so a workspace labelled with the old one is no one's, whatever the handle says.
   */
  public static final String OWNER_ID_KEY = "user.sail.owner_id";

  /**
   * Why the box's pass could not leave a workspace labelled for a person it does not hold nobody's,
   * and when it tries again ({@link Workspaces.Unreached}); cleared by every write of its label.
   */
  public static final String UNREACHED_KEY = "user.sail.unreached";

  /**
   * Why a spec's workspace is kept though its spec is done: what deleting it would lose. Written by
   * the sweep that keeps it ({@code SpecWorkspaces}) once it has said so in the spec's room; the
   * sweep never starts, reads or deletes a workspace carrying it again. A run of the spec entering
   * the workspace clears it.
   */
  public static final String KEPT_KEY = "user.sail.kept";

  /**
   * The title of the thread whose own computer a workspace is, which the Workspaces list shows for
   * it: set at the copy (V5; a thread's title does not change).
   */
  public static final String TITLE_KEY = "user.sail.title";

  /** The thread whose own computer a workspace is: set at the copy (V5). */
  public static final String THREAD_KEY = "user.sail.thread";

  /** Written last when a workspace is made, so one without it is not whole (W12). */
  public static final String READY_KEY = "user.sail.ready";

  /** What a template's instance name ends with after its project's name. */
  public static final String TEMPLATE_SUFFIX = "--tmpl";

  /** What an instance is. */
  public sealed interface Kind {}

  /**
   * Carries no workspace or template key: the container of the project it is named after when the
   * box holds that project, and otherwise not Sail's.
   */
  public record Plain() implements Kind {}

  /** Workspace {@code workspace} of {@code project}, {@code ready} once it was made whole. */
  public record Workspace(String project, String workspace, boolean ready) implements Kind {}

  /** The template of {@code project}. */
  public record Template(String project) implements Kind {}

  /**
   * Carries the keys of workspace {@code workspace} of {@code project} (null for a template's)
   * under a name that is not that workspace's or template's: a copy, which is none of them.
   */
  public record Stray(String project, String workspace) implements Kind {}

  /**
   * An instance as Incus lists it: its name, state and limits, its type, the pool its root disk is
   * on (null when it names none), its own configuration keys, when Incus created it and last
   * started it ({@code last_used_at}), and its kind.
   */
  public record Instance(
      ContainerManager.ContainerInfo info,
      String type,
      String pool,
      Map<String, String> config,
      String createdAt,
      String lastUsedAt) {

    /** When Incus last started this instance; the epoch when it says none, or nothing it reads. */
    public Instant lastStarted() {
      try {
        return lastUsedAt == null ? Instant.EPOCH : Instant.parse(lastUsedAt);
      } catch (DateTimeParseException unreadable) {
        return Instant.EPOCH;
      }
    }

    public String name() {
      return info.name();
    }

    public ContainerState state() {
      return info.state();
    }

    /** The value of configuration key {@code key}, empty when the instance carries none. */
    public Optional<String> key(String key) {
      return Optional.ofNullable(config.get(key)).filter(value -> !value.isBlank());
    }

    /** What this instance is, from its keys and its name. */
    public Kind kind() {
      var project = key(PROJECT_KEY);
      var workspace = key(WORKSPACE_KEY);
      if (project.isPresent() && workspace.isPresent()) {
        return name().equals(project.get() + "-" + workspace.get())
            ? new Workspace(project.get(), workspace.get(), key(READY_KEY).isPresent())
            : new Stray(project.get(), workspace.get());
      }
      var templateOf = key(TEMPLATE_OF_KEY);
      if (templateOf.isPresent()) {
        return name().equals(templateOf.get() + TEMPLATE_SUFFIX)
            ? new Template(templateOf.get())
            : new Stray(templateOf.get(), null);
      }
      return new Plain();
    }

    /** Whether this is {@code place}'s workspace by its keys, whichever spec or person it is of. */
    public boolean isWorkspaceOf(RunPlace.SpecWorkspace place) {
      return kind() instanceof Workspace(var project, var workspace, var ready)
          && project.equals(place.project())
          && workspace.equals(place.workspace());
    }

    /** Whether this is spec {@code place}'s own workspace: {@code place}'s, carrying its spec. */
    public boolean isTheSpecs(RunPlace.SpecWorkspace place) {
      return isWorkspaceOf(place) && key(SPEC_KEY).filter(place.specId()::equals).isPresent();
    }

    /**
     * Whether this is the own container of the project it is named after, told positively: plain,
     * and carrying {@value #PROJECT_KEY} of its own name, as Sail's launch writes it. An instance
     * Incus lists without its config, as it lists one it cannot render, never is.
     */
    public boolean projectsOwn() {
      return kind() instanceof Plain && key(PROJECT_KEY).filter(name()::equals).isPresent();
    }

    /** Whether this is a plain instance, the only kind a project's own container is. */
    public boolean plain() {
      return kind() instanceof Plain;
    }

    /**
     * Whether this is project {@code project}'s own container, its template or a workspace of it.
     */
    public boolean belongsTo(String project) {
      return switch (kind()) {
        case Plain ignored -> name().equals(project);
        case Workspace workspace -> workspace.project().equals(project);
        case Template template -> template.project().equals(project);
        case Stray ignored -> false;
      };
    }
  }

  /** How long a one-name lookup waits for Incus. */
  public static final int LOOKUP_SECONDS = 3;

  private static final Duration LOOKUP_TIMEOUT = Duration.ofSeconds(LOOKUP_SECONDS);

  private final ShellExec shell;

  public BoxInstances(ShellExec shell) {
    this.shell = Objects.requireNonNull(shell, "shell");
  }

  /** Every instance Incus has, read in one {@code incus list}. */
  public List<Instance> all() throws IOException, InterruptedException, TimeoutException {
    var result = shell.exec(List.of("incus", "list", "--format", "json"));
    if (!result.ok()) {
      throw new IOException("incus list failed: " + result.stderr());
    }
    return YamlUtil.parseList(result.stdout()).stream().map(BoxInstances::instance).toList();
  }

  /** Every instance that is a system container, not a virtual machine: sail provisions none. */
  public List<Instance> containers() throws IOException, InterruptedException, TimeoutException {
    return all().stream().filter(instance -> "container".equals(instance.type())).toList();
  }

  /**
   * Every whole workspace the person whose id is {@code ownerId} owns, by the id its label stores,
   * running or not: what reaches a person's workspaces when their key or git token changes.
   */
  public List<Instance> wholeWorkspacesOf(String ownerId)
      throws IOException, InterruptedException, TimeoutException {
    return all().stream()
        .filter(
            i ->
                i.kind() instanceof Workspace workspace
                    && workspace.ready()
                    && i.key(OWNER_ID_KEY).filter(id -> id.equals(ownerId)).isPresent())
        .toList();
  }

  /** Whether an instance is a whole workspace {@code handle} owns. */
  public static Predicate<Instance> wholeWorkspaceOf(String handle) {
    return i ->
        i.kind() instanceof Workspace workspace
            && workspace.ready()
            && i.key(OWNER_KEY).filter(handle::equals).isPresent();
  }

  /** Every plain instance, the only kind that can be a project's own container. */
  public List<Instance> plain() throws IOException, InterruptedException, TimeoutException {
    return all().stream().filter(Instance::plain).toList();
  }

  /**
   * The instances something is acting in now: each one a running Incus operation names, an {@code
   * incus exec} above all, however it was opened ({@code workspace shell}, {@code agent attach}, a
   * live member's process, or by hand), read in one {@code incus operation list}.
   */
  public Set<String> inUse() throws IOException, InterruptedException, TimeoutException {
    return operations().keySet();
  }

  /**
   * How many running Incus operations name each instance now, read in one {@code incus operation
   * list}: an instance nothing acts in is not among them.
   */
  public Map<String, Integer> operations()
      throws IOException, InterruptedException, TimeoutException {
    var result = shell.exec(List.of("incus", "operation", "list", "--format", "json"));
    if (!result.ok()) {
      throw new IOException("incus operation list failed: " + result.stderr());
    }
    var counts = new HashMap<String, Integer>();
    for (var operation : YamlUtil.parseList(result.stdout())) {
      if (!"Running".equals(operation.get("status"))
          || !(operation.get("resources") instanceof Map<?, ?> resources)
          || !(resources.get("instances") instanceof List<?> instances)) {
        continue;
      }
      for (var url : instances) {
        var path = String.valueOf(url).replaceFirst("\\?.*$", "");
        counts.merge(path.substring(path.lastIndexOf('/') + 1), 1, Integer::sum);
      }
    }
    return counts;
  }

  /** The instance named {@code name}, when Incus has one. */
  public Optional<Instance> named(String name)
      throws IOException, InterruptedException, TimeoutException {
    return all().stream().filter(instance -> instance.name().equals(name)).findFirst();
  }

  /**
   * The instance named {@code name}, asked of Incus as that one instance ({@code incus query
   * /1.0/instances/<name>}), never as a list of every instance's state: its status, config and
   * devices, its addresses left out; none when Incus has no such instance, one longer than Incus
   * lets an instance's name be among them, answered within {@code timeout} or refused with a {@link
   * TimeoutException}. A name of any other character is refused, so none reaches the query's path.
   */
  public Optional<Instance> one(String name, Duration timeout)
      throws IOException, InterruptedException, TimeoutException {
    if (!INSTANCE_NAME.matcher(name).matches()) {
      throw new IOException("'" + name + "' is no instance name Incus could hold.");
    }
    if (name.length() > INSTANCE_NAME_LENGTH) {
      return Optional.empty();
    }
    var result = shell.exec(List.of("incus", "query", "/1.0/instances/" + name), null, timeout);
    if (!result.ok()) {
      if (result.stderr().toLowerCase(Locale.ROOT).contains("not found")) {
        return Optional.empty();
      }
      throw new IOException("incus query failed: " + result.stderr());
    }
    return Optional.of(instance(YamlUtil.parseMap(result.stdout())))
        .filter(instance -> instance.name().equals(name));
  }

  /** The characters of an instance name as Incus allows one: letters, digits and dashes. */
  private static final Pattern INSTANCE_NAME = Pattern.compile("[A-Za-z0-9][A-Za-z0-9-]*");

  /** The longest instance name Incus allows. */
  private static final int INSTANCE_NAME_LENGTH = 63;

  /**
   * The instance named {@code name}, asked of Incus by that name alone, which it filters itself,
   * and answered within {@code timeout} or refused with a {@link TimeoutException}.
   */
  public Optional<Instance> lookup(String name, Duration timeout)
      throws IOException, InterruptedException, TimeoutException {
    var result =
        shell.exec(List.of("incus", "list", "^" + name + "$", "--format", "json"), null, timeout);
    if (!result.ok()) {
      throw new IOException("incus list failed: " + result.stderr());
    }
    return YamlUtil.parseList(result.stdout()).stream()
        .map(BoxInstances::instance)
        .filter(instance -> instance.name().equals(name))
        .findFirst();
  }

  /**
   * The instance named {@code name} ({@link #lookup}, within {@value #LOOKUP_SECONDS} s), and none
   * where Incus does not answer in time or at all, as on a box that runs no containers: what
   * decides whether a new project's name is free here (W10).
   */
  public Optional<Instance> namedIfReadable(String name) {
    try {
      return lookup(name, LOOKUP_TIMEOUT);
    } catch (IOException | TimeoutException unreachable) {
      return Optional.empty();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return Optional.empty();
    }
  }

  /**
   * Refuses to act on {@code instance}, the instance named {@code project}, as that project's own
   * container when it is a workspace, a template or a stray, naming what it is: a project is never
   * given another's instance (W10).
   */
  public static void requireNotTakenFor(String project, Optional<Instance> instance) {
    var taken = taken(project, instance);
    if (taken.isPresent()) {
      throw taken.get();
    }
  }

  /**
   * Why project {@code project} may not take {@code instance}, the instance of its name, as its own
   * container: empty when it is plain or absent.
   */
  public static Optional<Taken> taken(String project, Optional<Instance> instance) {
    var kind = instance.map(Instance::kind).orElse(new Plain());
    var what =
        switch (kind) {
          case Plain ignored -> null;
          case Workspace workspace ->
              "workspace " + workspace.workspace() + " of project " + workspace.project();
          case Template template -> "the template of project " + template.project();
          case Stray stray -> "a copy carrying the keys of project " + stray.project();
        };
    if (what == null) {
      return Optional.empty();
    }
    return Optional.of(
        new Taken(
            project,
            "Project " + project + " cannot take instance " + project + ": it is " + what + ".",
            switch (kind) {
              case Workspace workspace ->
                  Remedy.of(
                      "Delete the workspace (",
                      Remedy.sail(
                          "project workspace delete", workspace.project(), workspace.workspace()),
                      ") or give the project another name; the workspace itself is reached with ",
                      Remedy.sail(
                          "project workspace shell", workspace.project(), workspace.workspace()),
                      ".");
              case Template template ->
                  Remedy.of(
                      "Give the project another name; only ",
                      Remedy.sail("project template build", template.project()),
                      " changes the template.");
              default ->
                  Remedy.of(
                      "Delete the copy, or its keys, if it is not wanted, or give the project another"
                          + " name.");
            }));
  }

  /**
   * A project met an instance of its own name that is a workspace, a template or a copy, not its
   * container: the reason names both, the remedy what frees the name or where the instance is
   * reached. Typed, so a door that walks many projects passes over this one and says why.
   */
  public static final class Taken extends IllegalStateException implements Remedied {
    private final String project;
    private final String reason;
    private final transient Remedy remedy;

    private Taken(String project, String reason, Remedy remedy) {
      super(Remedied.message(reason, remedy));
      this.project = project;
      this.reason = reason;
      this.remedy = remedy;
    }

    /** The project that may not take the instance of its name. */
    public String project() {
      return project;
    }

    @Override
    public String reason() {
      return reason;
    }

    @Override
    public Remedy remedy() {
      return remedy;
    }
  }

  static Instance instance(Map<String, Object> entry) {
    var config = new LinkedHashMap<String, String>();
    if (entry.get("config") instanceof Map<?, ?> keys) {
      keys.forEach((key, value) -> config.put(String.valueOf(key), String.valueOf(value)));
    }
    var pool =
        entry.get("expanded_devices") instanceof Map<?, ?> devices
                && devices.get("root") instanceof Map<?, ?> root
                && root.get("pool") instanceof String named
            ? named
            : null;
    return new Instance(
        ContainerManager.info(entry),
        Objects.toString(entry.get("type"), null),
        pool,
        Map.copyOf(config),
        Objects.toString(entry.get("created_at"), null),
        Objects.toString(entry.get("last_used_at"), null));
  }
}
