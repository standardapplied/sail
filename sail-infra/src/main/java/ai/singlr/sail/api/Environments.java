/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.Positioned;
import java.time.Duration;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.concurrent.locks.ReentrantLock;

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

  /** How often every channel's Environment is read again for what changed out of band. */
  static final Duration EVERY = Duration.ofSeconds(30);

  private final EnvironmentStore store;
  private final EnvironmentTemplates templates;
  private final EnvironmentSizes sizes;
  private final Executor executor;
  private final Set<String> asked = ConcurrentHashMap.newKeySet();
  private final Map<String, ReentrantLock> locks = new ConcurrentHashMap<>();

  /**
   * @param executor where a template moved is read again and told, off the caller's thread
   */
  Environments(
      EnvironmentStore store,
      EnvironmentTemplates templates,
      EnvironmentSizes sizes,
      Executor executor) {
    this.store = Objects.requireNonNull(store, "store");
    this.templates = Objects.requireNonNull(templates, "templates");
    this.sizes = Objects.requireNonNull(sizes, "sizes");
    this.executor = Objects.requireNonNull(executor, "executor");
  }

  /**
   * The Environments of a server that keeps no templates and sizes no workspaces: every template
   * unavailable, a size change applied to nothing.
   */
  static Environments withoutEngine(EnvironmentStore store) {
    return new Environments(
        store,
        EnvironmentTemplates.unavailable(),
        new EnvironmentSizes(definition -> List.of()),
        Runnable::run);
  }

  /**
   * The Environments of this box: its templates read as its builds keep them, a size applied to its
   * project's containers, each on a virtual thread, and each move of a template its builds and
   * doors make told ({@code box}'s moves).
   */
  public static Environments onTheBox(EnvironmentStore store, EnvironmentBox box) {
    Executor offRequest = task -> Thread.ofVirtual().name("sail-environment").start(task);
    var environments =
        new Environments(
            store,
            new EnvironmentTemplates(box.templates()),
            new EnvironmentSizes(box.resizer()),
            offRequest);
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
    templates.read(
        linked.stream().flatMap(each -> store.definition(each.project()).stream()).toList());
    for (var each : linked) {
      try {
        store.retell(each.channelId(), new Told(), templates.answeredUnread(each.project()));
      } catch (RuntimeException failed) {
        ApiLog.unexpected("telling the Environment of " + each.project(), failed);
      }
    }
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
    var passes = new PeriodicPass("environments", this::pass);
    passes.runIfIdle();
    passes.start(EVERY);
    return passes;
  }

  /**
   * Applies {@code project}'s size as its definition says it now to its workspaces, one resize of a
   * project at a time under its lock, then reads its template again, which a size alone leaves
   * current, before the size stops being pending, and tells it.
   */
  private void resize(String project) {
    var lock = lockOf(project);
    lock.lock();
    try {
      var definition = store.definition(project);
      var failed = definition.map(sizes::apply).orElse(List.of());
      definition.ifPresent(read -> templates.read(List.of(read)));
      sizes.done(project, failed);
      store.channelOf(project).ifPresent(channel -> store.retell(channel, new Told()));
    } finally {
      lock.unlock();
    }
  }

  /**
   * Reads {@code project}'s template again and tells its channel; nothing for a project no
   * channel's.
   */
  private void refresh(String project, Runnable reading) {
    var channel = store.channelOf(project);
    if (channel.isEmpty()) {
      reading.run();
      return;
    }
    var lock = lockOf(project);
    lock.lock();
    try {
      reading.run();
      store.definition(project).ifPresent(read -> templates.read(List.of(read)));
      store.retell(channel.get(), new Told(), templates.answeredUnread(project));
    } finally {
      lock.unlock();
    }
  }

  /** {@code project}'s lock: one read of its template, or one resize of it, at a time. */
  private ReentrantLock lockOf(String project) {
    return locks.computeIfAbsent(project, held -> new ReentrantLock());
  }

  /** What one render knows beside the definition, and whether its change moved the size. */
  private final class Told implements EnvironmentStore.Facts {
    private boolean resized;
    private final Set<String> unread = new LinkedHashSet<>();

    @Override
    public Optional<EnvironmentStore.Template> template(
        String project, ProjectDefinition definition) {
      var template = templates.template(project, definition, sizes.from(project));
      if (template.isEmpty()) {
        unread.add(project);
      }
      return template;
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
