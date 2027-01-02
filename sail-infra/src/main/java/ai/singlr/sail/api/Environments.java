/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.EnvironmentTemplate;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TemplateEdits;
import ai.singlr.sail.store.TemplateStore;
import ai.singlr.sail.store.TemplateViews;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Executor;
import java.util.function.Consumer;
import java.util.function.Function;

/**
 * Channels' Environments (V5a1) and named sandbox templates facade: delegates box-side locking,
 * polling, resizing, and multi-channel fan-out to {@link EnvironmentEngine}.
 */
public final class Environments {

  private final EnvironmentStore store;
  private final EnvironmentTemplate verbs;
  private final EnvironmentEngine engine;
  private final NamedTemplateOps namedOps;

  Environments(
      MessagingRouter.Stores stores,
      EnvironmentTemplates templates,
      EnvironmentSizes sizes,
      TemplateBox box,
      Executor executor,
      Consumer<String> wake) {
    this.store = stores.environments();
    this.verbs = new EnvironmentTemplate(store, stores.clock());
    var templateStore = new TemplateStore(stores.db(), stores.streamLog(), stores.clock());
    this.engine =
        new EnvironmentEngine(stores.db(), store, templateStore, templates, sizes, executor, wake);
    this.engine.attach(
        new TemplateJobs(
            this,
            verbs.edits(),
            box,
            engine.notes(),
            new TemplateTending(this, verbs.edits(), verbs.typists(), box, stores.clock()),
            executor,
            stores.clock()));
    this.namedOps = new NamedTemplateOps(this, store, engine, verbs);
  }

  static Environments withoutEngine(MessagingRouter.Stores stores) {
    return new Environments(
        stores,
        EnvironmentTemplates.unavailable(),
        new EnvironmentSizes(definition -> List.of()),
        TemplateBox.NONE,
        Runnable::run,
        null);
  }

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

  NamedTemplateOps named() {
    return namedOps;
  }

  Positioned<Map<String, Object>> assignTemplate(String personId, String channelId, String slug) {
    return engine.withFacts(
        facts ->
            TemplateViews.assignChannelTemplate(
                engine.templateStore(), store, personId, channelId, slug, facts));
  }

  Positioned<Map<String, Object>> read(String personId, String channelId) {
    return engine.withFacts(told -> store.read(personId, channelId, told));
  }

  <T> T withFacts(Function<EnvironmentStore.Facts, T> reader) {
    return engine.withFacts(reader);
  }

  EnvironmentStore.Changed change(
      String personId, String channelId, EnvironmentStore.Change change) {
    var project = store.projectFor(personId, channelId);
    return engine.applyResize(
        project,
        told -> store.change(personId, channelId, change, told),
        EnvironmentStore.Changed::resized);
  }

  EnvironmentStore.Asked build(String personId, String channelId) {
    var builder = Actor.current().handle();
    var asked = engine.asked(told -> verbs.build(personId, channelId, told));
    if (asked.began()) {
      engine
          .jobs()
          .build(
              asked.project(),
              builder,
              engine.notes().building(asked.project()).orElseThrow().startedAt());
    }
    return asked;
  }

  EnvironmentStore.Asked edit(String personId, String channelId, TemplateEdits.Ask ask) {
    var project = store.projectFor(personId, channelId);
    return engine
        .jobs()
        .asking(project, () -> engine.asked(told -> verbs.edit(personId, channelId, ask, told)));
  }

  Positioned<String> typed(String personId, String channelId) {
    return verbs.typed(personId, channelId);
  }

  void resumed(String personId, String project) {
    if (!running(project)) {
      engine.jobs().resume(project, personId);
    }
  }

  void membersChanged() {
    engine.runOffRequest(() -> Actor.run(Actor.system(), () -> engine.jobs().tending().unseat()));
  }

  boolean running(String project) {
    return engine.running(project);
  }

  void settled(String project, Runnable work) {
    engine.settled(project, work);
  }

  boolean settledIfFree(String project, Runnable work) {
    return engine.settledIfFree(project, work);
  }

  void built(String project, Runnable ended) {
    engine.built(project, ended);
  }

  void moved(String project) {
    engine.moved(project);
  }

  void pass() {
    engine.pass();
  }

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
    engine.jobs().recover();
    var passes = new PeriodicPass("environments", this::pass);
    passes.runIfIdle();
    passes.start(EnvironmentTemplates.EVERY);
    return passes;
  }
}
