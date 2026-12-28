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
import java.util.Objects;
import java.util.function.Function;

/**
 * Coordinates first-class named sandbox template operations ({@code /v1/templates*} and {@code PUT
 * /v1/channels/{channel}/template}) with {@link EnvironmentEngine}.
 */
final class NamedTemplateOps {

  private final Environments environments;
  private final EnvironmentStore environmentStore;
  private final EnvironmentEngine engine;
  private final TemplateStore store;
  private final TemplateViews views;
  private final EnvironmentTemplate verbs;

  NamedTemplateOps(
      Environments environments,
      EnvironmentStore environmentStore,
      EnvironmentEngine engine,
      EnvironmentTemplate verbs) {
    this.environments = Objects.requireNonNull(environments, "environments");
    this.environmentStore = Objects.requireNonNull(environmentStore, "environmentStore");
    this.engine = Objects.requireNonNull(engine, "engine");
    this.store = engine.templateStore();
    this.views = new TemplateViews(store);
    this.verbs = Objects.requireNonNull(verbs, "verbs");
  }

  TemplateStore store() {
    return store;
  }

  TemplateViews views() {
    return views;
  }

  <T> T withFacts(Function<EnvironmentStore.Facts, T> reader) {
    return engine.withFacts(reader);
  }

  TemplateStore.Updated update(
      String slug,
      String name,
      String description,
      EnvironmentStore.Change change,
      Boolean makeDefault,
      String ifMatch) {
    var updated =
        engine.applyResize(
            slug,
            facts -> store.update(slug, name, description, change, makeDefault, ifMatch, facts),
            TemplateStore.Updated::resized);
    if (change != null) {
      for (var channelId : environmentStore.channelsOf(slug)) {
        engine.retellChannelIfMoved(channelId);
      }
      return new TemplateStore.Updated(updated.template(), updated.resized(), store.position());
    }
    return updated;
  }

  void channelAssigned(String channelId) {
    engine.retellChannel(channelId, true);
  }

  EnvironmentStore.Asked build(String slug) {
    var builder = Actor.current().handle();
    var asked = engine.asked(facts -> verbs.buildProject(slug, facts));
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

  EnvironmentStore.Asked edit(String personId, String slug, TemplateEdits.Ask ask) {
    return engine
        .jobs()
        .asking(slug, () -> engine.asked(facts -> verbs.editProject(personId, slug, ask, facts)));
  }

  Positioned<String> typed(String personId, String slug) {
    return verbs.typedProject(personId, slug);
  }

  void resumed(String personId, String slug) {
    environments.resumed(personId, slug);
  }
}
