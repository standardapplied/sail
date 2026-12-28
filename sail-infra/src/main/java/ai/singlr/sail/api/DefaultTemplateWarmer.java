/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Duration;
import java.time.InstantSource;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.Executor;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/**
 * Ensures the pre-warmed default company template ({@value DefaultCompanyTemplate#PROJECT}) is
 * catalogued, registered in {@code default_template}, and built asynchronously on boxes with a
 * working container engine with bounded retry on transient failure, waking waiting threads and
 * refreshing default-backed computers once ready.
 */
public final class DefaultTemplateWarmer implements AutoCloseable {

  /** Maximum number of attempts before giving up on warming the default template. */
  static final int MAX_ATTEMPTS = 3;

  /** Base backoff delay between retry attempts on production boxes. */
  static final Duration RETRY_DELAY = Duration.ofSeconds(30);

  private final Sqlite db;
  private final StreamLog streamLog;
  private final ProjectStore projects;
  private final EnvironmentTemplates.Reader templates;
  private final TemplateBox box;
  private final Executor executor;
  private final BiConsumer<Runnable, Duration> scheduler;
  private final Runnable onClose;
  private final Consumer<String> wake;
  private final InstantSource clock;
  private final Duration retryDelay;
  private final AtomicBoolean warming = new AtomicBoolean();
  private final AtomicBoolean closed = new AtomicBoolean();

  DefaultTemplateWarmer(
      Sqlite db,
      StreamLog streamLog,
      ProjectStore projects,
      EnvironmentTemplates.Reader templates,
      TemplateBox box,
      Executor executor,
      BiConsumer<Runnable, Duration> scheduler,
      Runnable onClose,
      Consumer<String> wake,
      InstantSource clock,
      Duration retryDelay) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.projects = Objects.requireNonNull(projects, "projects");
    this.templates = Objects.requireNonNull(templates, "templates");
    this.box = Objects.requireNonNull(box, "box");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.scheduler = Objects.requireNonNull(scheduler, "scheduler");
    this.onClose = Objects.requireNonNull(onClose, "onClose");
    this.wake = Objects.requireNonNull(wake, "wake");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.retryDelay = Objects.requireNonNull(retryDelay, "retryDelay");
  }

  /** Builds the production warmer using virtual threads and a daemon retry scheduler. */
  public static DefaultTemplateWarmer onTheBox(
      Sqlite db,
      MessagingRouter.Stores stores,
      ProjectStore projects,
      EnvironmentBox box,
      Consumer<String> wake) {
    return onTheBox(db, stores, projects, box, wake, RETRY_DELAY);
  }

  static DefaultTemplateWarmer onTheBox(
      Sqlite db,
      MessagingRouter.Stores stores,
      ProjectStore projects,
      EnvironmentBox box,
      Consumer<String> wake,
      Duration retryDelay) {
    Objects.requireNonNull(stores, "stores");
    Objects.requireNonNull(box, "box");
    var retryScheduler =
        Executors.newSingleThreadScheduledExecutor(
            Thread.ofVirtual().name("sail-default-template-retry").factory());
    Executor runner = task -> Thread.ofVirtual().name("sail-default-template").start(task);
    return new DefaultTemplateWarmer(
        db,
        stores.streamLog(),
        projects,
        box.templates(),
        box.verbs(),
        runner,
        (task, delay) ->
            retryScheduler.schedule(
                () -> runner.execute(task), delay.toMillis(), TimeUnit.MILLISECONDS),
        retryScheduler::shutdownNow,
        wake,
        stores.clock(),
        retryDelay);
  }

  /** Whether warming or a bounded retry is currently active or pending. */
  public boolean isWarming() {
    return warming.get() && !closed.get();
  }

  /** Launches asynchronous warming on the configured executor. */
  public void start() {
    if (closed.get()) {
      return;
    }
    warming.set(true);
    executor.execute(() -> warm(1));
  }

  @Override
  public void close() {
    if (closed.compareAndSet(false, true)) {
      warming.set(false);
      onClose.run();
    }
  }

  private void warm(int attempt) {
    if (closed.get()) {
      warming.set(false);
      return;
    }
    var definition = DefaultCompanyTemplate.definition();
    var status = probeStatus(definition);
    if (status == null) {
      warming.set(false);
      return;
    }
    Actor.run(Actor.system(), () -> reconcile(definition, status, attempt));
  }

  private void reconcile(
      ProjectDefinition definition, TemplateBuildService.Status status, int attempt) {
    if (customDefaultConfigured()) {
      warming.set(false);
      return;
    }
    ensureCatalogued(definition);
    var currentVersion = status.current().map(WorkspaceTemplate.Template::version).orElse(null);
    DefaultCompanyTemplate.registerIfProject(db, DefaultCompanyTemplate.PROJECT, currentVersion);
    if (status.state() == TemplateBuildService.State.BUILDING) {
      retryOrStop(attempt);
      return;
    }
    if (!needsBuild(definition, status)) {
      warming.set(false);
      if (currentVersion != null) {
        publishBuilt(currentVersion);
      }
      return;
    }
    try {
      box.build(DefaultCompanyTemplate.PROJECT);
      var after = probeStatus(definition);
      var builtVersion =
          after == null
              ? null
              : after.current().map(WorkspaceTemplate.Template::version).orElse(null);
      if (builtVersion != null) {
        warming.set(false);
        publishBuilt(builtVersion);
      } else {
        retryOrStop(attempt);
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      warming.set(false);
    } catch (Exception failed) {
      ApiLog.unexpected("warming the default company template", failed);
      retryOrStop(attempt);
    }
  }

  private boolean customDefaultConfigured() {
    return DefaultCompanyTemplate.find(db)
        .map(state -> !DefaultCompanyTemplate.PROJECT.equals(state.project()))
        .orElse(false);
  }

  private void publishBuilt(String version) {
    if (customDefaultConfigured()) {
      return;
    }
    DefaultCompanyTemplate.updateCurrentForProject(
        db, streamLog, DefaultCompanyTemplate.PROJECT, version, clock.instant());
    DefaultCompanyTemplate.waitingThreads(db).forEach(wake);
  }

  private void retryOrStop(int attempt) {
    if (attempt < MAX_ATTEMPTS && !closed.get()) {
      scheduler.accept(() -> warm(attempt + 1), retryDelay.multipliedBy(attempt));
    } else {
      warming.set(false);
    }
  }

  private void ensureCatalogued(ProjectDefinition definition) {
    var existing = projects.findByName(definition.name());
    if (existing.isEmpty() || !definition.equals(existing.get().definition())) {
      projects.upsert(definition);
    }
  }

  private static boolean needsBuild(
      ProjectDefinition definition, TemplateBuildService.Status status) {
    if (status.state() == TemplateBuildService.State.MISSING
        || status.state() == TemplateBuildService.State.FAILED) {
      return true;
    }
    return status
        .current()
        .map(
            current ->
                !current.inputs().equals(ProjectProvisioner.inputs(definition, Optional.empty())))
        .orElse(true);
  }

  private TemplateBuildService.Status probeStatus(ProjectDefinition definition) {
    try {
      return templates.statuses(List.of(definition)).get(definition.name());
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return null;
    } catch (Exception unavailable) {
      return null;
    }
  }
}
