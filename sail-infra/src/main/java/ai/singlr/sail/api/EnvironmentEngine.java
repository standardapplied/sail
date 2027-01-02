/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TemplateStore;
import java.util.List;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Predicate;

/**
 * Box-side engine backing {@link Environments}: per-project locking, Incus template polling and
 * reconciliation, background resizing, and multi-channel {@code environment.changed} fan-out.
 */
final class EnvironmentEngine {

  private final EnvironmentStore store;
  private final TemplateStore templateStore;
  private final StandaloneTemplateProgress standalone;
  private final EnvironmentTemplates templates;
  private final EnvironmentSizes sizes;
  private final Executor executor;
  private final Consumer<String> wake;
  private final TemplateNotes notes = new TemplateNotes();
  private final Set<String> asked = ConcurrentHashMap.newKeySet();
  private final ProjectLocks locks = new ProjectLocks();
  private TemplateJobs jobs;

  EnvironmentEngine(
      Sqlite db,
      EnvironmentStore store,
      TemplateStore templateStore,
      EnvironmentTemplates templates,
      EnvironmentSizes sizes,
      Executor executor,
      Consumer<String> wake) {
    this.store = Objects.requireNonNull(store, "store");
    this.templateStore = Objects.requireNonNull(templateStore, "templateStore");
    this.standalone = new StandaloneTemplateProgress(db, templateStore);
    this.templates = Objects.requireNonNull(templates, "templates");
    this.sizes = Objects.requireNonNull(sizes, "sizes");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.wake = wake;
  }

  void attach(TemplateJobs attached) {
    this.jobs = Objects.requireNonNull(attached, "jobs");
  }

  TemplateNotes notes() {
    return notes;
  }

  TemplateJobs jobs() {
    return jobs;
  }

  TemplateStore templateStore() {
    return templateStore;
  }

  EnvironmentFacts facts() {
    return new EnvironmentFacts(templates, sizes, notes);
  }

  <T> T withFacts(Function<EnvironmentStore.Facts, T> reader) {
    var told = facts();
    var result = reader.apply(told);
    told.unread.forEach(this::moved);
    return result;
  }

  <T> T applyResize(
      String project, Function<EnvironmentStore.Facts, T> writer, Predicate<T> resized) {
    var told = facts();
    T result;
    try {
      result = writer.apply(told);
    } catch (RuntimeException refused) {
      if (told.resized) {
        sizes.abandon(project);
      }
      throw refused;
    }
    told.unread.forEach(this::moved);
    if (resized.test(result)) {
      executor.execute(() -> resize(project));
    }
    return result;
  }

  EnvironmentStore.Asked asked(Function<EnvironmentStore.Facts, EnvironmentStore.Asked> verb) {
    var told = facts();
    EnvironmentStore.Asked result;
    try {
      result = verb.apply(told);
    } catch (RuntimeException refused) {
      if (told.building != null) {
        notes.began(told.building);
      }
      throw refused;
    }
    told.asking.forEach(notes::asks);
    told.unread.forEach(this::moved);
    return result;
  }

  void retellChannel(String channelId, boolean force) {
    if (!store.retell(channelId, facts(), force, true)) {
      store.tellUnlinked(channelId, facts());
    }
  }

  void retellChannelIfMoved(String channelId) {
    store.retell(channelId, facts(), false, false);
  }

  boolean running(String project) {
    return templates.running(project);
  }

  void settled(String project, Runnable work) {
    locks.locked(
        project,
        () -> {
          work.run();
          readAndTell(project);
        });
  }

  boolean settledIfFree(String project, Runnable work) {
    return locks.lockedIfFree(
        project,
        () -> {
          work.run();
          readAndTell(project);
        });
  }

  void built(String project, Runnable ended) {
    locks.locked(
        project,
        () -> {
          try {
            readProject(project);
          } finally {
            ended.run();
          }
          tellProject(project);
        });
  }

  void moved(String project) {
    if (asked.add(project)) {
      executor.execute(() -> refresh(project, () -> asked.remove(project)));
    }
  }

  void pass() {
    var defaultSlug =
        DefaultCompanyTemplate.currentProject(store).orElse(DefaultCompanyTemplate.PROJECT);
    var definitions =
        templateStore.list().value().stream()
            .filter(
                rec ->
                    !rec.channelIds().isEmpty()
                        || rec.slug().equals(defaultSlug)
                        || templates.isKnown(rec.slug()))
            .map(TemplateStore.Record::definition)
            .toList();
    templates.read(definitions);
    for (var definition : definitions) {
      var slug = definition.name();
      try {
        reconciled(slug);
        tellChannelsOrStandalone(slug, templates.answeredUnread(slug));
        syncTemplateCurrent(slug, defaultSlug);
      } catch (RuntimeException failed) {
        ApiLog.unexpected("telling the Environment of " + slug, failed);
      }
    }
    jobs.recover();
    jobs.tending().tend();
  }

  void runOffRequest(Runnable task) {
    executor.execute(task);
  }

  private void resize(String project) {
    locks.locked(
        project,
        () -> {
          var definition = store.definition(project);
          var failed = definition.map(sizes::apply).orElse(List.of());
          definition.ifPresent(read -> templates.read(List.of(read)));
          sizes.done(project, failed);
          tellChannelsOrStandalone(project, false);
          syncTemplateCurrent(
              project,
              DefaultCompanyTemplate.currentProject(store).orElse(DefaultCompanyTemplate.PROJECT));
        });
  }

  private void refresh(String project, Runnable reading) {
    if (store.definition(project).isEmpty()) {
      reading.run();
      return;
    }
    locks.locked(
        project,
        () -> {
          reading.run();
          readAndTell(project);
        });
  }

  private void readAndTell(String project) {
    readProject(project);
    tellProject(project);
  }

  private void readProject(String project) {
    store.definition(project).ifPresent(read -> templates.read(List.of(read)));
  }

  private void reconciled(String project) {
    locks.lockedIfFree(
        project,
        () -> templates.status(project).ifPresent(status -> jobs.reconcile(project, status)));
  }

  private void syncTemplateCurrent(String project, String defaultSlug) {
    if (templates.status(project).isEmpty()) {
      return;
    }
    var version = templates.currentVersion(project).orElse(null);
    var moved = templateStore.syncCurrent(project, version);
    if (moved && version != null && project.equals(defaultSlug) && wake != null) {
      DefaultCompanyTemplate.waitingThreads(store).forEach(wake);
    }
  }

  private void tellProject(String project) {
    reconciled(project);
    tellChannelsOrStandalone(project, templates.answeredUnread(project));
    var defaultSlug =
        DefaultCompanyTemplate.currentProject(store).orElse(DefaultCompanyTemplate.PROJECT);
    syncTemplateCurrent(project, defaultSlug);
  }

  private void tellChannelsOrStandalone(String project, boolean unread) {
    var channels = store.channelsOf(project);
    if (channels.isEmpty()) {
      standalone.tell(project, facts(), unread);
    } else {
      standalone.clear(project);
      for (var channelId : channels) {
        store.retell(channelId, facts(), unread, false);
      }
    }
  }
}
