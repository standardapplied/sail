/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TemplateEdits;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.Executor;

/**
 * The world a template's verbs are tested in: admins Ada and Erin and member Bob in channel {@code
 * app}, whose Environment is project {@code app}, its template held by a box that records what it
 * is asked ({@link FakeTemplates}) and on which each acts as the roster says; a clock the test
 * moves; and an executor the test holds, so what a request answers is seen before the box does
 * anything.
 */
final class TemplateBench implements AutoCloseable {

  static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");

  final ManualClock clock = new ManualClock(AT, Duration.ofDays(3));
  final TurnTestExecutor executor = new TurnTestExecutor();
  final FakeTemplates box = new FakeTemplates(clock);
  final Sqlite db = Sqlite.openMemory();
  final MessagingRouter.Stores stores;
  final Environments environments;
  final String ada;
  final String erin;
  final String bob;
  final String channel;
  private final Clock savedClock = DateTimeUtils.clock;
  private volatile boolean cutting;

  /** A bench whose template of {@code app} is at {@code version}, null for one never built. */
  TemplateBench(String version) {
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    new SchemaManager(db).migrate();
    stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
    ada = stores.fdes().add("ada", "Ada", "ada@example.com", "admin").id();
    erin = stores.fdes().add("erin", "Erin", "erin@example.com", "admin").id();
    bob = stores.fdes().add("bob", "Bob", "bob@example.com", "member").id();
    channel = channelOf("app");
    var roles = new RoleRule(SyncConfig::unset, stores.fdes());
    box.acting = handle -> roles.principal(RoleRule.Credential.person(handle, Actor.Lane.API));
    box.hold(definition("app"), version);
    environments = restarted();
  }

  /**
   * Makes project {@code project}, with a size, and the channel of its name whose Environment it
   * is, Ada, Erin and Bob its members: answers the channel.
   */
  String channelOf(String project) {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: "
                            + project
                            + "\nresources:\n  cpu: 4\n  memory: 8GB\n  disk: 50GB\n")));
    var made = stores.channels().createChannel(ada, "c-" + project, project).value().id();
    stores.environments().link(made, project);
    stores.channels().addMember(ada, made, erin);
    stores.channels().addMember(ada, made, bob);
    return made;
  }

  ProjectDefinition definition(String project) {
    return stores.environments().definition(project).orElseThrow();
  }

  /** The Environments of a server started over this database and box: nothing read yet. */
  Environments restarted() {
    return new Environments(
        stores,
        new EnvironmentTemplates(box.reader()),
        new EnvironmentSizes(definition -> List.of()),
        box,
        offRequest(),
        id -> {});
  }

  /** Where work off the request runs: the held executor, or nowhere while a restart cuts it. */
  Executor offRequest() {
    return task -> {
      if (!cutting) {
        executor.execute(task);
      }
    };
  }

  /**
   * Runs {@code asking} with what it sends off the request never run, as a server stopped in the
   * moment after it answered leaves it.
   */
  void cut(Runnable asking) {
    cutting = true;
    try {
      asking.run();
    } finally {
      cutting = false;
    }
  }

  /** {@code handle} asks {@code ask} of {@code app}'s edit as an admin. */
  EnvironmentStore.Asked edit(String handle, TemplateEdits.Ask ask) {
    var id = stores.fdes().byHandle(handle).orElseThrow().id();
    return Actor.call(admin(handle), () -> environments.edit(id, channel, ask));
  }

  /** {@code handle} opens an edit of {@code app} and the box opens it. */
  void opened(String handle) {
    edit(handle, new TemplateEdits.Ask.Open());
    executor.quiesce();
  }

  /**
   * {@code handle}, an admin, asks the terminal of {@code app}'s template as the route does:
   * decided as its editor, then the template started off the request when it is not known to run.
   */
  Positioned<String> ticketed(String handle) {
    var id = stores.fdes().byHandle(handle).orElseThrow().id();
    return Actor.call(
        admin(handle),
        () -> {
          var typed = environments.typed(id, channel);
          environments.resumed(id, channel, typed.value());
          return typed;
        });
  }

  /** The edit of {@code app}'s template as stored. */
  Optional<TemplateEdits.Edit> held() {
    return new TemplateEdits(db).find(channel);
  }

  /** The template of each {@code environment.changed} told to {@code app}'s channel, in order. */
  @SuppressWarnings("unchecked")
  List<Map<String, Object>> told() {
    return db
        .query(
            "SELECT payload FROM stream_events WHERE type = 'environment.changed'"
                + " AND channel_id = ?1 ORDER BY seq",
            row -> YamlUtil.parseMap(row.text(0)),
            channel)
        .stream()
        .map(event -> (Map<String, Object>) event.get("object"))
        .map(object -> (Map<String, Object>) object.get("template"))
        .toList();
  }

  /** The template {@code handle}, an admin, reads now. */
  @SuppressWarnings("unchecked")
  Map<String, Object> read(String handle) {
    var id = stores.fdes().byHandle(handle).orElseThrow().id();
    return (Map<String, Object>)
        Actor.call(admin(handle), () -> environments.read(id, channel)).value().get("template");
  }

  /**
   * What member {@code handle} may do of the channel's Environment, read acting as {@code actor}.
   */
  @SuppressWarnings("unchecked")
  Map<String, Object> may(String handle, Actor actor) {
    var id = stores.fdes().byHandle(handle).orElseThrow().id();
    return (Map<String, Object>)
        Actor.call(actor, () -> environments.read(id, channel)).value().get("may");
  }

  static Actor admin(String handle) {
    return new Actor(handle, Role.ADMIN, Actor.Lane.API);
  }

  @Override
  public void close() {
    executor.close();
    DateTimeUtils.clock = savedClock;
    db.close();
  }
}
