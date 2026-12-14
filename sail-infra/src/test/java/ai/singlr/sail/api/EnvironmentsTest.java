/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ProjectResourceReconciler;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.EnvironmentObjects;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The bridge between a channel's template, whose facts live in Incus and the builds' records, and
 * the stream: each real change told once (a build's steps, its end, an edit), what the command line
 * changed found by the pass, nothing told again after a restart, the reads of Incus off the
 * request, and a new size applied to the workspaces after the request answered.
 */
class EnvironmentsTest {

  private static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");

  private Clock savedClock;
  private Sqlite db;
  private MessagingRouter.Stores stores;
  private ProjectStore projects;
  private TurnTestExecutor executor;
  private final AtomicReference<TemplateBuildService.Status> template = new AtomicReference<>();
  private final List<String> reads = new ArrayList<>();
  private final List<ProjectResourceReconciler.Sized> sized = new ArrayList<>();
  private final List<String> resized = new ArrayList<>();
  private Environments environments;
  private String ada;
  private String channel;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    stores =
        MessagingRouter.Stores.open(
            db, new StreamHub(StreamHub.Limits.DEFAULT), InstantSource.fixed(AT));
    projects = new ProjectStore(db);
    executor = new TurnTestExecutor();
    ada = new FdeStore(db).add("ada", "Ada", "ada@example.com", "member").id();
    Acting.as(
        "ada",
        () ->
            projects.upsert(
                TestDefinitions.yaml(
                    """
                    name: app
                    resources:
                      cpu: 4
                      memory: 8GB
                      disk: 50GB
                    """)));
    channel = stores.channels().createChannel(ada, "c-app", "app").value().id();
    stores.environments().link(channel, "app");
    template.set(ready(definition()));
    environments = environments();
  }

  @AfterEach
  void tearDown() {
    executor.close();
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void aPassTellsEachChannelWhatMovedOnceAndARestartTellsNothingThatDidNot() {
    environments.pass();
    var told = events();

    environments.pass();
    environments().pass();

    assertEquals(1, told.size(), "the first pass tells the channel, never told before");
    assertEquals(told, events(), "nothing moved since, a restart included");
    Acting.as(
        "ada",
        () ->
            projects.writeSection(
                "app",
                ProjectDefinition.Section.REPOS,
                "[{\"url\":\"https://github.com/acme/app.git\",\"path\":\"app\"}]",
                null));
    environments.pass();
    assertEquals(2, events().size(), "a change made out of band is found and told once");
    assertEquals(List.of("app", "app", "app", "app"), reads);
  }

  @Test
  void eachStepOfABuildIsToldOnceOffTheCallersThreadAndARepeatedMoveTellsNothing() {
    environments.pass();
    executor.hold();
    for (var step = 1; step <= 3; step++) {
      template.set(building(step));
      environments.moved("app");
      assertEquals(1, executor.pendingCount(), "the read waits for the executor");
      executor.release();
      executor.hold();
    }
    environments.moved("app");
    executor.release();
    template.set(built());
    environments.moved("app");
    executor.quiesce();

    var steps =
        events().stream()
            .skip(1)
            .map(event -> templateOf(event).get("build"))
            .map(build -> ((Map<?, ?>) build).get("step"))
            .toList();
    assertEquals(List.of(1, 2, 3, 3), steps, "three steps, then the end, each told once");
    assertEquals("ready", templateOf(events().getLast()).get("state"));
    assertEquals(ada, ((Map<?, ?>) templateOf(events().getLast()).get("build")).get("by"));
  }

  @Test
  void aMoveAskedWhileOneWaitsIsFoldedIntoIt() {
    executor.hold();

    environments.moved("app");
    environments.moved("app");

    assertEquals(1, executor.pendingCount());
    environments.moved("web");
    executor.release();
    assertEquals(List.of("app"), reads, "a project no channel's is not read");
  }

  @Test
  void aReadNeverAsksIncusAndATemplateItAnsweredUnreadIsReadAfterAndToldEvenAsBefore() {
    environments.pass();
    var restarted = environments();
    executor.hold();

    var first = Acting.by(member(), () -> restarted.read(ada, channel));

    assertFalse(first.value().containsKey("template"), "not read since it started: absent");
    assertEquals(List.of("app"), reads, "the request read nothing; the pass before did");
    executor.release();
    assertEquals(List.of("app", "app"), reads, "read once, off the request");
    assertEquals(2, events().size(), "told again, though it is what was told before the restart");
    var second = Acting.by(member(), () -> restarted.read(ada, channel));
    assertEquals("ready", ((Map<?, ?>) second.value().get("template")).get("state"));
  }

  @Test
  void aNewSizeIsAnsweredPendingAtOnceThenAppliedOffTheRequestAndItsRefusalsSaid() {
    environments.pass();
    executor.hold();
    sized.add(
        new ProjectResourceReconciler.Sized(
            "app-t-1a2b3c4d", true, List.of(), List.of("The pool is full."), false));
    sized.add(new ProjectResourceReconciler.Sized("app--tmpl", false, List.of(), List.of(), false));
    sized.add(new ProjectResourceReconciler.Sized("app", true, List.of(), List.of("Kept."), false));

    var changed =
        Acting.by(
            member(),
            () ->
                environments.change(
                    ada,
                    channel,
                    new EnvironmentStore.Change(
                        null, new ProjectDefinition.Resources(8, "16GB", "100GB"), tag())));

    var computer = (Map<?, ?>) changed.environment().get("computer");
    assertEquals(true, computer.get("pending"));
    assertEquals(false, ((Map<?, ?>) changed.environment().get("template")).get("stale"));
    assertEquals(List.of(), resized, "the request does not wait for the workspaces");
    template.set(ready(definition()));
    executor.release();

    assertEquals(List.of("app"), resized);
    var told = (Map<?, ?>) YamlUtil.parseMap((String) lastPayload()).get("object");
    var applied = (Map<?, ?>) told.get("computer");
    assertFalse(applied.containsKey("pending"));
    assertEquals(1, applied.get("kept_old_size"), "how many, never whose, to every member");
    assertFalse(applied.containsKey("failed"));
    assertEquals(false, ((Map<?, ?>) told.get("template")).get("stale"));
    assertEquals(3, events().size(), "the pass, the change, the size applied");
  }

  /**
   * An Environment with no size given its first is a change of size like any other (rule 23): on
   * its way from none, answered pending, applied off the request, and its end told.
   */
  @Test
  void aFirstSizeIsAnsweredPendingThenAppliedAndItsEndTold() {
    Acting.as("ada", () -> projects.upsert(TestDefinitions.named("solo")));
    var solo = stores.channels().createChannel(ada, "c-solo", "solo").value().id();
    stores.environments().link(solo, "solo");
    executor.hold();
    var tag = (String) Acting.by(member(), () -> environments.read(ada, solo)).value().get("tag");

    var changed =
        Acting.by(
            member(),
            () ->
                environments.change(
                    ada,
                    solo,
                    new EnvironmentStore.Change(
                        null, new ProjectDefinition.Resources(2, "4GB", "30GB"), tag)));

    assertEquals(
        Map.of("cpu", 2, "memory", "4GB", "disk", "30GB", "pending", true),
        changed.environment().get("computer"));
    executor.release();
    assertEquals(List.of("solo"), resized);
    var told = (Map<?, ?>) YamlUtil.parseMap((String) lastPayload()).get("object");
    assertEquals(Map.of("cpu", 2, "memory", "4GB", "disk", "30GB"), told.get("computer"));
  }

  /**
   * A size the workspaces could not take, the template left as built at the size before, still
   * needs no build: the template is not said stale, so no "Repositories changed" follows a change
   * of size alone. A change of repositories after it is.
   */
  @Test
  void aSizeTheTemplateCouldNotBeRecordedAtNeverMakesItStaleButARepositoryDoes() {
    var builtAt = definition();
    environments.pass();
    sized.add(
        new ProjectResourceReconciler.Sized(
            "app--tmpl", false, List.of(), List.of("The template is busy."), true));

    var tag = tag();
    Acting.by(
        member(),
        () ->
            environments.change(
                ada,
                channel,
                new EnvironmentStore.Change(
                    null, new ProjectDefinition.Resources(8, "16GB", "100GB"), tag)));
    executor.quiesce();

    assertEquals(ready(builtAt), template.get(), "the template stays as built at the old size");
    assertEquals(false, templateOf(events().getLast()).get("stale"), "a size alone needs no build");
    Acting.by(
        member(),
        () ->
            environments.change(
                ada,
                channel,
                new EnvironmentStore.Change(
                    List.of(
                        new ProjectDefinition.Repo("https://github.com/acme/app.git", "app", null)),
                    null,
                    tag())));
    assertEquals(true, templateOf(events().getLast()).get("stale"), "new repositories need one");
  }

  /** A channel whose re-tell fails is said to the log, and every other channel is still told. */
  @Test
  void onePassFailingForOneChannelStillTellsTheOthers() {
    Acting.as("ada", () -> projects.upsert(TestDefinitions.named("web")));
    var web = stores.channels().createChannel(ada, "c-web", "web").value().id();
    stores.environments().link(web, "web");
    db.execute(
        "CREATE TRIGGER no_app BEFORE INSERT ON stream_events WHEN NEW.channel_id = '"
            + channel
            + "' BEGIN SELECT RAISE(ABORT, 'the log is full'); END");

    environments.pass();

    assertEquals(1, events().size(), "the other channel is told");
    assertEquals(web, events().getFirst().get("channel_id"));
  }

  /** A change whose event cannot be written after it moved the size leaves nothing pending. */
  @Test
  void aChangeThatFailsAfterItMovedTheSizeLeavesNothingPending() {
    environments.pass();
    var tag = tag();
    db.execute(
        "CREATE TRIGGER no_events BEFORE INSERT ON stream_events"
            + " BEGIN SELECT RAISE(ABORT, 'the log is full'); END");

    assertThrows(
        RuntimeException.class,
        () ->
            Acting.by(
                member(),
                () ->
                    environments.change(
                        ada,
                        channel,
                        new EnvironmentStore.Change(
                            null, new ProjectDefinition.Resources(2, "4GB", "30GB"), tag))));

    db.execute("DROP TRIGGER no_events");
    executor.quiesce();
    assertEquals(List.of(), resized, "no size was sent on its way");
    var computer =
        (Map<?, ?>)
            Acting.by(member(), () -> environments.read(ada, channel)).value().get("computer");
    assertFalse(computer.containsKey("pending"), "nothing is left pending");
  }

  @Test
  void aBoxThatCannotReadItsTemplatesSaysThemUnavailableAndAChannelSetUpReadsItsOwnOnce() {
    var unreadable =
        new Environments(
            stores,
            new EnvironmentTemplates(
                definitions -> {
                  definitions.forEach(definition -> reads.add(definition.name()));
                  throw new IOException("incus: command not found");
                }),
            new EnvironmentSizes(definition -> List.of()),
            TemplateBox.NONE,
            executor,
            id -> {});
    var bare = stores.channels().createChannel(ada, "c-bare", "bare").value().id();

    var setUp =
        Acting.by(
            member(),
            () ->
                unreadable.change(
                    ada,
                    bare,
                    new EnvironmentStore.Change(null, null, EnvironmentObjects.tagOf(null))));

    assertTrue(setUp.setUp());
    assertFalse(setUp.environment().containsKey("template"), "not read yet: absent");
    executor.quiesce();
    assertEquals(List.of("bare"), reads, "read off the request");
    assertEquals(Map.of("state", "unavailable", "stale", false), templateOf(events().getLast()));
    var withoutEngine = Environments.withoutEngine(stores);
    assertEquals(
        "unavailable",
        ((Map<?, ?>)
                Acting.by(member(), () -> withoutEngine.read(ada, channel)).value().get("template"))
            .get("state"));
  }

  @Test
  void theBoxsEnvironmentsHearItsMovesAndTheirPassRunsFirstThenOnItsTimer() throws Exception {
    var moves = new TemplateMoves();
    var told = new CountDownLatch(2);
    var box =
        new EnvironmentBox(
            definitions -> {
              told.countDown();
              return Map.of("app", template.get());
            },
            definition -> List.of(),
            moves,
            TemplateBox.NONE);
    var onTheBox = Environments.onTheBox(stores, box, id -> {});
    Acting.as("ada", () -> projects.upsert(TestDefinitions.named("web")));
    stores.channels().createChannel(ada, "c-web", "web");

    try (var passes = onTheBox.start()) {
      assertEquals(1, events().size(), "the first pass ran before start answered");
      template.set(building(1));
      moves.moved("app");
      assertTrue(told.await(10, TimeUnit.SECONDS));
      onTheBox.pass();
      assertEquals(2, events().size(), "the move read off the caller's thread, then told once");
    }
  }

  private Environments environments() {
    return new Environments(
        stores,
        new EnvironmentTemplates(
            definitions -> {
              definitions.forEach(definition -> reads.add(definition.name()));
              return Map.of("app", template.get());
            }),
        new EnvironmentSizes(
            definition -> {
              resized.add(definition.name());
              return List.copyOf(sized);
            }),
        TemplateBox.NONE,
        executor,
        id -> {});
  }

  private ProjectDefinition definition() {
    return projects.findByName("app").orElseThrow().definition();
  }

  private String tag() {
    return (String) Acting.by(member(), () -> environments.read(ada, channel)).value().get("tag");
  }

  private static TemplateBuildService.Status ready(ProjectDefinition definition) {
    return TemplateStatuses.ready(definition, "v1", "ada", AT);
  }

  private static TemplateBuildService.Status building(int step) {
    return TemplateStatuses.building("app", "ada", step, AT);
  }

  private TemplateBuildService.Status built() {
    return TemplateStatuses.built(definition(), "v1", "ada", 3, AT);
  }

  private List<Map<String, Object>> events() {
    return db.query(
        "SELECT payload FROM stream_events WHERE type = 'environment.changed' ORDER BY seq",
        row -> YamlUtil.parseMap(row.text(0)));
  }

  private Object lastPayload() {
    return db.queryOne(
            "SELECT payload FROM stream_events WHERE type = 'environment.changed'"
                + " ORDER BY seq DESC LIMIT 1",
            row -> row.text(0))
        .orElseThrow();
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> templateOf(Map<String, Object> event) {
    var object = (Map<String, Object>) event.get("object");
    return (Map<String, Object>) object.get("template");
  }

  private static Actor member() {
    return new Actor("ada", Role.MEMBER, Actor.Lane.API);
  }
}
