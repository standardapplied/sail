/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.EnvironmentTemplate;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TemplateEdits;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.Consumer;
import java.util.function.Function;

/**
 * Channels' Environments (V5a1): read and changed through {@link EnvironmentStore}, with what the
 * box knows beside each definition, its template as last read ({@link EnvironmentTemplates}) and a
 * size on its way to the workspaces ({@link EnvironmentSizes}). The bridge between the template,
 * whose facts live in Incus and the builds' records rather than the database, and the stream: a
 * channel is told its Environment again ({@link EnvironmentStore#retell}) whenever it moves, after
 * each change, each build step and each template verb this server runs ({@link #moved}), and by a
 * pass every {@link #EVERY} that finds what the command line or a sync changed out of band. The
 * fingerprint of what each channel was last told is stored, so each real change is told once, and a
 * restart tells only what moved while it was down. Reads of Incus run off the request, one at a
 * time for a project, so what is kept only moves forward.
 */
public final class Environments {

  private final EnvironmentStore store;
  private final EnvironmentTemplate verbs;
  private final EnvironmentTemplates templates;
  private final EnvironmentSizes sizes;
  private final Executor executor;
  private final Consumer<String> wake;
  private final TemplateNotes notes = new TemplateNotes();
  private final TemplateJobs jobs;
  private final Set<String> asked = ConcurrentHashMap.newKeySet();
  private final ProjectLocks locks = new ProjectLocks();

  /**
   * @param box runs a channel's template verbs
   * @param executor where a template moved is read again and told, and a template verb run, off the
   *     caller's thread
   * @param wake wakes threads waiting on the default company template when its version advances
   */
  Environments(
      MessagingRouter.Stores stores,
      EnvironmentTemplates templates,
      EnvironmentSizes sizes,
      TemplateBox box,
      Executor executor,
      Consumer<String> wake) {
    this.store = stores.environments();
    this.verbs = new EnvironmentTemplate(store, stores.clock());
    this.templates = Objects.requireNonNull(templates, "templates");
    this.sizes = Objects.requireNonNull(sizes, "sizes");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.wake = wake;
    this.jobs =
        new TemplateJobs(
            this,
            verbs.edits(),
            box,
            notes,
            new TemplateTending(this, verbs.edits(), verbs.typists(), box, stores.clock()),
            executor,
            stores.clock());
  }

  /**
   * The Environments of a server that keeps no templates and sizes no workspaces: every template
   * unavailable, a size change applied to nothing.
   */
  static Environments withoutEngine(MessagingRouter.Stores stores) {
    return new Environments(
        stores,
        EnvironmentTemplates.unavailable(),
        new EnvironmentSizes(definition -> List.of()),
        TemplateBox.NONE,
        Runnable::run,
        null);
  }

  /**
   * The Environments of this box: its templates read as its builds keep them, a size applied to its
   * project's containers, each on a virtual thread, and each move of a template its builds and
   * doors make told ({@code box}'s moves).
   */
  public static Environments onTheBox(
      MessagingRouter.Stores stores, EnvironmentBox box, Consumer<String> wake) {
    Executor offRequest = task -> Thread.ofVirtual().name("sail-environment").start(task);
    var environments =
        new Environments(
            stores,
            new EnvironmentTemplates(box.templates()),
            new EnvironmentSizes(box.resizer()),
            box.verbs(),
            offRequest,
            wake);
    box.moves().listen(environments::moved);
    return environments;
  }

  /**
   * {@code GET /v1/channels/{c}/environment} by member {@code personId}, from what this server
   * knows: a template it has not read since it started (a channel set up a moment ago) is answered
   * absent and read off the request, its channel told it then.
   */
  Positioned<Map<String, Object>> read(String personId, String channelId) {
    var told = new Told();
    var read = store.read(personId, channelId, told);
    told.unread.forEach(this::moved);
    return read;
  }

  /**
   * {@code PUT /v1/channels/{c}/environment} by member {@code personId}: the change, and a new size
   * sent on its way to the project's workspaces once it committed, the request answered at once.
   */
  EnvironmentStore.Changed change(
      String personId, String channelId, EnvironmentStore.Change change) {
    var project = store.projectFor(personId, channelId);
    var told = new Told();
    EnvironmentStore.Changed changed;
    try {
      changed = store.change(personId, channelId, change, told);
    } catch (RuntimeException refused) {
      if (told.resized) {
        sizes.abandon(project);
      }
      throw refused;
    }
    told.unread.forEach(this::moved);
    if (changed.resized()) {
      executor.execute(() -> resize(changed.project()));
    }
    return changed;
  }

  /**
   * {@code POST …/environment/template:build} by member {@code personId}: decided and told at once,
   * built off the request as them.
   */
  EnvironmentStore.Asked build(String personId, String channelId) {
    var builder = Actor.current().handle();
    var asked = asked(told -> verbs.build(personId, channelId, told));
    if (asked.began()) {
      jobs.build(
          asked.project(), builder, notes.building(asked.project()).orElseThrow().startedAt());
    }
    return asked;
  }

  /**
   * A verb of the edit of channel {@code channelId}'s template by member {@code personId} ({@code
   * template:edit}, {@code :save}, {@code :discard}, {@code :take-over}): decided and told at once,
   * run off the request.
   */
  EnvironmentStore.Asked edit(String personId, String channelId, TemplateEdits.Ask ask) {
    return jobs.asking(channelId, () -> asked(told -> verbs.edit(personId, channelId, ask, told)));
  }

  /**
   * The project whose template's terminal member {@code personId}, its editor, opens in channel
   * {@code channelId}, at the cursor that is true at.
   */
  Positioned<String> typed(String personId, String channelId) {
    return verbs.typed(personId, channelId);
  }

  /**
   * {@code project}'s edited template is started off the request for the terminal of {@code
   * personId}, its editor in channel {@code channelId}, when it is not known to run.
   */
  void resumed(String personId, String channelId, String project) {
    if (!running(project)) {
      jobs.resume(channelId, project, personId);
    }
  }

  /**
   * Someone left a channel or was removed from one: the template of each open edit whose editor no
   * longer types in it is stopped off the request, now, as a thread's computer whose owner is gone
   * is (V5b rule 11).
   */
  void membersChanged() {
    executor.execute(() -> Actor.run(Actor.system(), () -> jobs.tending().unseat(store.linked())));
  }

  private EnvironmentStore.Asked asked(Function<Told, EnvironmentStore.Asked> verb) {
    var told = new Told();
    EnvironmentStore.Asked asked;
    try {
      asked = verb.apply(told);
    } catch (RuntimeException refused) {
      if (told.building != null) {
        notes.began(told.building);
      }
      throw refused;
    }
    told.asking.forEach(notes::asks);
    told.unread.forEach(this::moved);
    return asked;
  }

  /** Whether {@code project}'s template ran when it was last read. */
  boolean running(String project) {
    return templates.running(project);
  }

  /**
   * Runs {@code work} on {@code project}'s template alone (no read of it, and no other verb,
   * meanwhile), then reads it again, holds its edit to what the box says and tells its channel.
   */
  void settled(String project, Runnable work) {
    locks.locked(
        project,
        () -> {
          work.run();
          store.channelOf(project).ifPresent(channel -> readAndTell(project, channel));
        });
  }

  /**
   * As {@link #settled}, when no other work of {@code project} runs now; else nothing, and false:
   * what a pass asks, which has another turn coming and must not wait behind a long verb.
   */
  boolean settledIfFree(String project, Runnable work) {
    return locks.lockedIfFree(
        project,
        () -> {
          work.run();
          store.channelOf(project).ifPresent(channel -> readAndTell(project, channel));
        });
  }

  /**
   * A build of {@code project} ended, or never began: its template read again under its lock, and
   * only then {@code ended} run, which stops laying the build asked over what was read, so no
   * reader meanwhile reads the template as it was before the build; then its channel told.
   */
  void built(String project, Runnable ended) {
    locks.locked(
        project,
        () -> {
          try {
            read(project);
          } finally {
            ended.run();
          }
          store.channelOf(project).ifPresent(channel -> tell(project, channel));
        });
  }

  /**
   * {@code project}'s template may have moved (a build's step, its end, an edit, a save, a
   * discard): read again and told off the caller's thread. A move asked while one waits to run is
   * folded into it.
   */
  void moved(String project) {
    if (asked.add(project)) {
      executor.execute(() -> refresh(project, () -> asked.remove(project)));
    }
  }

  /**
   * Reads every channel's template and definition again, Incus listed once, and tells each what
   * moved: a channel that did not move is read, and written nothing.
   */
  void pass() {
    var linked = store.linked();
    var definitions =
        new ArrayList<>(
            linked.stream().flatMap(each -> store.definition(each.project()).stream()).toList());
    store.definition(DefaultCompanyTemplate.PROJECT).ifPresent(definitions::add);
    templates.read(definitions);
    syncDefaultTemplate();
    for (var each : linked) {
      try {
        reconciled(each.project(), each.channelId());
        store.retell(each.channelId(), new Told(), templates.answeredUnread(each.project()));
      } catch (RuntimeException failed) {
        ApiLog.unexpected("telling the Environment of " + each.project(), failed);
      }
    }
    jobs.recover(linked);
    jobs.tending().tend(linked);
  }

  /**
   * Holds channel {@code channel}'s edit to what {@code project}'s template said when last read,
   * under the project's lock, so no word older than a verb that ended is acted on. A project whose
   * lock another thread holds (a verb runs on it) is left: its verb reads and tells when it ends,
   * and no pass waits behind it.
   */
  private void reconciled(String project, String channel) {
    locks.lockedIfFree(
        project,
        () ->
            templates
                .status(project)
                .ifPresent(status -> jobs.reconcile(channel, project, status)));
  }

  /**
   * Runs the first pass now, so no request waits on Incus for a template, then one every {@link
   * #EVERY}; answers how to stop them.
   */
  public AutoCloseable start() {
    store
        .unlinkedNamesakes()
        .forEach(
            name ->
                System.err.println(
                    "  [environment] Channel "
                        + name
                        + " is named like project "
                        + name
                        + " but is not linked to it: someone who may configure "
                        + name
                        + " sets the channel up to link it."));
    jobs.recover(store.linked());
    var passes = new PeriodicPass("environments", this::pass);
    passes.runIfIdle();
    passes.start(EnvironmentTemplates.EVERY);
    return passes;
  }

  /**
   * Applies {@code project}'s size as its definition says it now to its workspaces, one resize of a
   * project at a time under its lock, then reads its template again, which a size alone leaves
   * current, before the size stops being pending, and tells it.
   */
  private void resize(String project) {
    locks.locked(
        project,
        () -> {
          var definition = store.definition(project);
          var failed = definition.map(sizes::apply).orElse(List.of());
          definition.ifPresent(read -> templates.read(List.of(read)));
          sizes.done(project, failed);
          store.channelOf(project).ifPresent(channel -> store.retell(channel, new Told()));
        });
  }

  /**
   * Reads {@code project}'s template again and tells its channel; nothing for a project no
   * channel's.
   */
  private void refresh(String project, Runnable reading) {
    var channel = store.channelOf(project);
    if (channel.isEmpty()) {
      if (DefaultCompanyTemplate.PROJECT.equals(project)) {
        locks.locked(
            project,
            () -> {
              reading.run();
              read(project);
              syncDefaultTemplate();
            });
      } else {
        reading.run();
      }
      return;
    }
    locks.locked(
        project,
        () -> {
          reading.run();
          readAndTell(project, channel.get());
        });
  }

  /**
   * Under {@code project}'s lock: its template read again, its edit held to it, its channel told.
   */
  private void readAndTell(String project, String channel) {
    read(project);
    tell(project, channel);
  }

  /** Under {@code project}'s lock: its template read again. */
  private void read(String project) {
    store.definition(project).ifPresent(read -> templates.read(List.of(read)));
  }

  private void syncDefaultTemplate() {
    templates
        .currentVersion(DefaultCompanyTemplate.PROJECT)
        .ifPresent(
            version -> {
              var waiting = DefaultCompanyTemplate.syncCurrent(store, version);
              if (wake != null) {
                waiting.forEach(wake);
              }
            });
  }

  /** Under {@code project}'s lock: its edit held to its template as read, its channel told. */
  private void tell(String project, String channel) {
    reconciled(project, channel);
    store.retell(channel, new Told(), templates.answeredUnread(project));
  }

  /** What one render knows beside the definition, and whether its change moved the size. */
  private final class Told implements EnvironmentStore.Facts {
    private boolean resized;
    private String building;
    private final Set<String> unread = new LinkedHashSet<>();
    private final Set<String> asking = new LinkedHashSet<>();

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

    /**
     * The last verb of {@code project} that failed, none once this render's verb asks another: the
     * note itself is forgotten only when the verb's transaction returned, so a verb that could not
     * be written forgets nothing.
     */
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
}
