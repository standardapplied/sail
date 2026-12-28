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
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Verifies the pre-warmed default company template ({@value DefaultCompanyTemplate#PROJECT}):
 * definition, reserved name enforcement, {@link DefaultTemplateWarmer} bounded retry and shutdown
 * lifecycle, {@link Environments} default template sync, fallback SQL across
 * agents/environments/computers/ownership, and {@link ComputerRefusal.DefaultTemplateWarming}.
 */
class DefaultCompanyTemplateTest {

  private static final Instant AT = Instant.parse("2026-12-14T10:00:00Z");

  private Clock savedClock;
  private Sqlite db;
  private MessagingRouter.Stores stores;
  private ProjectStore projects;
  private FdeStore fdes;
  private String ada;
  private String channelId;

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
    fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    channelId = stores.channels().createChannel(ada, "ch-1", "general").value().id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void definitionIsReservedAndRefusedForNewUserProjects() {
    var def = DefaultCompanyTemplate.definition();
    assertEquals("sail-default", def.name());
    assertEquals(List.of(), def.repos());
    assertEquals(DefaultCompanyTemplate.PACKAGES, def.packages());
    assertEquals(DefaultCompanyTemplate.RESOURCES, def.resources());
    assertTrue(def.runtimes().entries().containsKey("node"));
    assertTrue(def.agent().installs().contains("claude-code"));
    assertTrue(def.agent().installs().contains("codex"));

    assertFalse(NameValidator.isNewProjectName("sail-default"));
    assertThrows(
        IllegalArgumentException.class, () -> NameValidator.requireNewProjectName("sail-default"));
    assertThrows(
        IllegalArgumentException.class, () -> Acting.as("ada", () -> projects.create(def)));

    Actor.run(Actor.system(), () -> projects.upsert(def));
    assertTrue(projects.findByName("sail-default").isPresent());
  }

  @Test
  void warmerUpsertsBuildsUpdatesCurrentAndWakesWaitingThreads() {
    var def = DefaultCompanyTemplate.definition();
    var inputs = ProjectProvisioner.inputs(def, Optional.empty());
    var status = new AtomicReference<>(missingStatus());
    var builds = new AtomicInteger();
    var woken = new ArrayList<String>();

    var templateBox =
        new FakeTemplateBox() {
          @Override
          public void build(String project) {
            assertEquals("sail-default", project);
            assertTrue(Actor.current().isSail());
            builds.incrementAndGet();
            status.set(readyStatus("v1", inputs));
          }
        };

    try (var warmer =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, status.get()),
            templateBox,
            Runnable::run,
            (task, delay) -> task.run(),
            () -> {},
            woken::add,
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      warmer.start();
      assertFalse(warmer.isWarming());
      assertEquals(1, builds.get());
      assertTrue(projects.findByName("sail-default").isPresent());
      assertEquals(
          Optional.of(new DefaultCompanyTemplate.State("sail-default", "v1")),
          DefaultCompanyTemplate.find(db));

      var thread =
          stores
              .threads()
              .createThread(
                  ada,
                  channelId,
                  "th-w",
                  "Wait",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of("claude-code"))
              .value();
      var attempt =
          stores.computers().begin(ada, thread.id(), List.of("t-w"), 4, true).value().attempt();
      assertTrue(stores.computers().ran(thread.id(), attempt, "v1"));

      warmer.start();
      assertEquals(1, builds.get(), "ready and up-to-date template does not rebuild");
      assertEquals(List.of(thread.id()), woken);

      status.set(readyStatus("v1", "stale-inputs"));
      var rebuiltBox =
          new FakeTemplateBox() {
            @Override
            public void build(String project) {
              builds.incrementAndGet();
              status.set(readyStatus("v2", inputs));
            }
          };
      try (var staleWarmer =
          new DefaultTemplateWarmer(
              db,
              stores.streamLog(),
              projects,
              defs -> Map.of(DefaultCompanyTemplate.PROJECT, status.get()),
              rebuiltBox,
              Runnable::run,
              (task, delay) -> task.run(),
              () -> {},
              woken::add,
              InstantSource.fixed(AT),
              Duration.ZERO)) {
        staleWarmer.start();
        assertFalse(staleWarmer.isWarming());
        assertEquals(2, builds.get());
        assertEquals(
            Optional.of(new DefaultCompanyTemplate.State("sail-default", "v2")),
            DefaultCompanyTemplate.find(db));
        assertEquals(
            "v2", stores.threads().thread(ada, thread.id()).value().computer().templateCurrent());
      }
    }
  }

  @Test
  void warmerRetriesTransientFailuresStopsAfterMaxAttemptsAndClosesCleanly()
      throws InterruptedException {
    var def = DefaultCompanyTemplate.definition();
    var inputs = ProjectProvisioner.inputs(def, Optional.empty());
    var pendingRetries = new ArrayList<Runnable>();
    var woken = new ArrayList<String>();

    var transientStatus = new AtomicReference<>(failedStatus());
    var transientAttempts = new AtomicInteger();
    try (var recovering =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, transientStatus.get()),
            new FakeTemplateBox() {
              @Override
              public void build(String project) {
                if (transientAttempts.incrementAndGet() == 1) {
                  throw new IllegalStateException("transient failure");
                }
                transientStatus.set(readyStatus("v1", inputs));
              }
            },
            Runnable::run,
            (task, delay) -> pendingRetries.add(task),
            () -> {},
            woken::add,
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      recovering.start();
      assertTrue(recovering.isWarming(), "warmer remains active while a bounded retry is pending");
      assertEquals(1, transientAttempts.get());
      assertEquals(1, pendingRetries.size());
      assertEquals(
          Optional.of(new DefaultCompanyTemplate.State("sail-default", null)),
          DefaultCompanyTemplate.find(db));

      var waitingThread =
          stores
              .threads()
              .createThread(
                  ada,
                  channelId,
                  "th-retry",
                  "Retry",
                  "waiting on default",
                  ThreadStore.Visibility.CHANNEL,
                  List.of("claude-code"))
              .value();

      pendingRetries.removeFirst().run();
      assertFalse(recovering.isWarming(), "warmer clears warming state once recovered");
      assertEquals(2, transientAttempts.get());
      assertEquals(
          Optional.of(new DefaultCompanyTemplate.State("sail-default", "v1")),
          DefaultCompanyTemplate.find(db));
      assertEquals(List.of(waitingThread.id()), woken);
    }

    var terminalAttempts = new AtomicInteger();
    try (var terminal =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, failedStatus()),
            new FakeTemplateBox() {
              @Override
              public void build(String project) {
                terminalAttempts.incrementAndGet();
                throw new IllegalStateException("persistent failure");
              }
            },
            Runnable::run,
            (task, delay) -> task.run(),
            () -> {},
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      terminal.start();
      assertEquals(DefaultTemplateWarmer.MAX_ATTEMPTS, terminalAttempts.get());
      assertFalse(
          terminal.isWarming(),
          "warmer clears warming state after exhausting MAX_ATTEMPTS so ComputerStarts does not"
              + " return DefaultTemplateWarming permanently");
    }

    var buildingProbes = new AtomicInteger();
    try (var building =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs ->
                Map.of(
                    DefaultCompanyTemplate.PROJECT,
                    buildingProbes.incrementAndGet() < 2
                        ? buildingStatus()
                        : readyStatus("v2", inputs)),
            TemplateBox.NONE,
            Runnable::run,
            (task, delay) -> pendingRetries.add(task),
            () -> {},
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      building.start();
      assertTrue(building.isWarming(), "building at startup stays warming until follow-up");
      assertEquals(1, pendingRetries.size());
      pendingRetries.removeFirst().run();
      assertFalse(building.isWarming());
      assertEquals(
          Optional.of(new DefaultCompanyTemplate.State("sail-default", "v2")),
          DefaultCompanyTemplate.find(db));
    }

    try (var unavailable =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> {
              throw new IOException("no incus");
            },
            TemplateBox.NONE,
            Runnable::run,
            (task, delay) -> task.run(),
            () -> {},
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      unavailable.start();
      assertFalse(unavailable.isWarming());
    }

    try (var interruptedProbe =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> {
              throw new InterruptedException("stop");
            },
            TemplateBox.NONE,
            Runnable::run,
            (task, delay) -> task.run(),
            () -> {},
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      interruptedProbe.start();
      assertTrue(Thread.interrupted());
      assertFalse(interruptedProbe.isWarming());
    }

    try (var interruptedBuild =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, missingStatus()),
            new FakeTemplateBox() {
              @Override
              public void build(String project) throws InterruptedException {
                throw new InterruptedException("cut");
              }
            },
            Runnable::run,
            (task, delay) -> task.run(),
            () -> {},
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      interruptedBuild.start();
      assertTrue(Thread.interrupted());
      assertFalse(interruptedBuild.isWarming());
    }

    var postProbeCalls = new AtomicInteger();
    try (var nullAfterBuild =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs ->
                postProbeCalls.getAndIncrement() % 2 == 0
                    ? Map.of(DefaultCompanyTemplate.PROJECT, missingStatus())
                    : Map.of(),
            new FakeTemplateBox() {
              @Override
              public void build(String project) {}
            },
            Runnable::run,
            (task, delay) -> task.run(),
            () -> {},
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO)) {
      nullAfterBuild.start();
      assertEquals(DefaultTemplateWarmer.MAX_ATTEMPTS * 2, postProbeCalls.get());
      assertFalse(nullAfterBuild.isWarming());
    }

    var queued = new ArrayList<Runnable>();
    var closedCount = new AtomicInteger();
    var closable =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, buildingStatus()),
            TemplateBox.NONE,
            queued::add,
            (task, delay) -> {},
            closedCount::incrementAndGet,
            id -> {},
            InstantSource.fixed(AT),
            Duration.ZERO);
    closable.start();
    assertTrue(closable.isWarming());
    closable.close();
    closable.close();
    assertEquals(1, closedCount.get());
    assertFalse(closable.isWarming());
    closable.start();
    assertEquals(1, queued.size());
    queued.removeFirst().run();
    assertFalse(closable.isWarming());

    var boxStarted = new CountDownLatch(1);
    var plainBox =
        new EnvironmentBox(
            defs -> {
              boxStarted.countDown();
              return Map.of();
            },
            d -> List.of(),
            new TemplateMoves(),
            TemplateBox.NONE);
    try (var boxWarmer = DefaultTemplateWarmer.onTheBox(db, stores, projects, plainBox, id -> {})) {
      boxWarmer.start();
      assertTrue(boxStarted.await(5, TimeUnit.SECONDS));
    }

    var retried = new CountDownLatch(2);
    var boxAttempts = new AtomicInteger();
    var retryBox =
        new EnvironmentBox(
            defs -> {
              var call = boxAttempts.incrementAndGet();
              retried.countDown();
              return call == 1
                  ? Map.of(DefaultCompanyTemplate.PROJECT, buildingStatus())
                  : Map.of();
            },
            d -> List.of(),
            new TemplateMoves(),
            TemplateBox.NONE);
    try (var retryWarmer =
        DefaultTemplateWarmer.onTheBox(
            db, stores, projects, retryBox, id -> {}, Duration.ofMillis(1))) {
      retryWarmer.start();
      assertTrue(retried.await(5, TimeUnit.SECONDS));
    }
  }

  @Test
  void fallbackCoversMembersEnvironmentSyncComputersOwnershipAndWarmingRefusal() {
    var beforeEnv =
        Actor.call(
            new Actor("ada", Role.ADMIN, Actor.Lane.API),
            () -> stores.environments().read(ada, channelId, noFacts()).value());
    assertEquals(false, beforeEnv.get("set_up"));
    assertEquals(List.of(), beforeEnv.get("agents_found"));
    assertFalse(beforeEnv.containsKey("default_template"));

    var def = DefaultCompanyTemplate.definition();
    Actor.run(Actor.system(), () -> projects.upsert(def));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, null);

    var memberIds =
        stores.channels().members(ada, channelId).value().stream()
            .filter(m -> m.kind() == ChannelStore.MemberKind.AGENT)
            .map(ChannelStore.Member::id)
            .toList();
    assertTrue(memberIds.contains("claude-code"));
    assertTrue(memberIds.contains("codex"));

    var warmingEnv =
        Actor.call(
            new Actor("ada", Role.ADMIN, Actor.Lane.API),
            () -> stores.environments().read(ada, channelId, noFacts()).value());
    assertEquals(false, warmingEnv.get("set_up"));
    assertEquals(memberIds, warmingEnv.get("agents_found"));
    assertEquals(
        Map.of("project", "sail-default", "state", "building"), warmingEnv.get("default_template"));

    var thread =
        stores
            .threads()
            .createThread(
                ada,
                channelId,
                "th-fb",
                "Fallback",
                "go",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    var fakeMaker = new FakeComputers();
    fakeMaker.projects.add(DefaultCompanyTemplate.PROJECT);
    fakeMaker.readiness = new ComputerMaker.NoTemplate();
    var isWarming = new AtomicBoolean(true);
    var starts =
        new ComputerStarts(
            stores.computers(),
            fakeMaker,
            id -> Optional.of(new Actor("ada", Role.ADMIN, Actor.Lane.API)),
            4,
            Runnable::run,
            id -> {},
            isWarming::get);
    var warmingRefusal = starts.forTurn(thread.id(), ada).orElseThrow();
    assertTrue(warmingRefusal instanceof ComputerRefusal.DefaultTemplateWarming);
    assertEquals(
        "The default environment template is still warming up: try again in a moment.",
        warmingRefusal.toOwner().getMessage());
    assertTrue(warmingRefusal.inThread("Claude Code", "Ada").contains("warming up"));

    isWarming.set(false);
    assertTrue(
        starts.forTurn(thread.id(), ada).orElseThrow() instanceof ComputerRefusal.NoTemplate,
        "once warming stops terminally, ComputerStarts returns NoTemplate instead of"
            + " DefaultTemplateWarming");

    var envWoken = new ArrayList<String>();
    var liveStatus =
        new AtomicReference<>(readyStatus("v1", ProjectProvisioner.inputs(def, Optional.empty())));
    var envs =
        new Environments(
            stores,
            new EnvironmentTemplates(defs -> Map.of("sail-default", liveStatus.get())),
            new EnvironmentSizes(d -> List.of()),
            TemplateBox.NONE,
            Runnable::run,
            envWoken::add);
    envs.pass();
    assertEquals(
        Optional.of(new DefaultCompanyTemplate.State("sail-default", "v1")),
        DefaultCompanyTemplate.find(db),
        "Environments.pass() syncs default_template.template_current");
    assertEquals(
        List.of(thread.id()),
        envWoken,
        "Environments.pass() wakes waiting default-backed threads when version moves");

    liveStatus.set(readyStatus("v2", ProjectProvisioner.inputs(def, Optional.empty())));
    envs.moved("sail-default");
    assertEquals(
        Optional.of(new DefaultCompanyTemplate.State("sail-default", "v2")),
        DefaultCompanyTemplate.find(db),
        "Environments.moved(sail-default) syncs default_template.template_current");
    assertEquals(List.of(thread.id(), thread.id()), envWoken);

    var liveEnv =
        Actor.call(
            new Actor("ada", Role.ADMIN, Actor.Lane.API), () -> envs.read(ada, channelId).value());
    assertEquals(
        Map.of("project", "sail-default", "state", "ready", "version", "v2"),
        liveEnv.get("default_template"));

    fakeMaker.readiness = new ComputerMaker.Ready("v2");
    assertEquals(Optional.empty(), starts.forTurn(thread.id(), ada));
    var startedComputer = stores.threads().thread(ada, thread.id()).value().computer();
    assertEquals("sail-default", startedComputer.project());
    assertEquals("v2", startedComputer.templateCurrent());

    var channelComputers = new ChannelComputers(db);
    assertTrue(
        channelComputers.owns("ada", "sail-default", startedComputer.workspace(), thread.id()));

    Acting.as(
        "ada",
        () ->
            projects.upsert(
                TestDefinitions.yaml(
                    """
                    name: general
                    agent:
                      type: claude-code
                      install: [claude-code]
                    """)));
    stores.environments().link(channelId, "general");
    var ownEnv =
        Actor.call(
            new Actor("ada", Role.ADMIN, Actor.Lane.API),
            () -> stores.environments().read(ada, channelId, noFacts()).value());
    assertEquals(true, ownEnv.get("set_up"));
    assertFalse(ownEnv.containsKey("default_template"));
  }

  private static EnvironmentStore.Facts noFacts() {
    return new EnvironmentStore.Facts() {
      @Override
      public Optional<EnvironmentStore.Template> template(
          String project, ProjectDefinition definition) {
        return Optional.empty();
      }

      @Override
      public Optional<EnvironmentStore.Sizing> sizing(String project) {
        return Optional.empty();
      }

      @Override
      public void resizes(String project, ProjectDefinition.Resources from) {}

      @Override
      public Optional<EnvironmentStore.Failure> failure(String project) {
        return Optional.empty();
      }

      @Override
      public void asks(String project, String builder, Instant at) {}
    };
  }

  private static TemplateBuildService.Status missingStatus() {
    return new TemplateBuildService.Status(
        DefaultCompanyTemplate.PROJECT,
        TemplateBuildService.State.MISSING,
        Optional.empty(),
        false,
        Optional.empty(),
        Optional.empty(),
        Optional.empty(),
        false,
        false,
        false,
        false);
  }

  private static TemplateBuildService.Status buildingStatus() {
    return TemplateStatuses.building(DefaultCompanyTemplate.PROJECT, "sail", 1, AT);
  }

  private static TemplateBuildService.Status failedStatus() {
    return new TemplateBuildService.Status(
        DefaultCompanyTemplate.PROJECT,
        TemplateBuildService.State.FAILED,
        Optional.empty(),
        false,
        Optional.empty(),
        Optional.empty(),
        Optional.empty(),
        false,
        false,
        false,
        false);
  }

  @Test
  void warmerSkipsWhenCustomDefaultIsConfiguredOnRestartAndDuringBuild() {
    var def = DefaultCompanyTemplate.definition();
    var inputs = ProjectProvisioner.inputs(def, Optional.empty());
    var builds = new AtomicInteger();
    var woken = new ArrayList<String>();

    // 1. Custom default already configured before restart: warmer must not build or overwrite it.
    Actor.run(Actor.system(), () -> projects.upsert(def.withName("custom-def")));
    DefaultCompanyTemplate.register(db, "custom-def", "v-custom");
    assertFalse(
        DefaultCompanyTemplate.registerIfProject(db, DefaultCompanyTemplate.PROJECT, "v-sys"));

    var boxRestart =
        new FakeTemplateBox() {
          @Override
          public void build(String project) {
            builds.incrementAndGet();
          }
        };
    try (var warmer =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, missingStatus()),
            boxRestart,
            Runnable::run,
            (task, delay) -> {},
            () -> {},
            woken::add,
            InstantSource.fixed(AT),
            Duration.ofMillis(10))) {
      warmer.start();
      assertFalse(warmer.isWarming());
    }
    assertEquals(0, builds.get());
    assertEquals(
        Optional.of(new DefaultCompanyTemplate.State("custom-def", "v-custom")),
        DefaultCompanyTemplate.find(db));

    // 2. Concurrent promotion during box.build: warmer must not overwrite custom default on finish.
    db.transaction(() -> db.execute("DELETE FROM default_template"));
    var status = new AtomicReference<>(missingStatus());
    var boxConcurrent =
        new FakeTemplateBox() {
          @Override
          public void build(String project) {
            builds.incrementAndGet();
            status.set(readyStatus("v-sys-2", inputs));
            DefaultCompanyTemplate.register(db, "custom-def", "v-custom-2");
          }
        };
    try (var warmer =
        new DefaultTemplateWarmer(
            db,
            stores.streamLog(),
            projects,
            defs -> Map.of(DefaultCompanyTemplate.PROJECT, status.get()),
            boxConcurrent,
            Runnable::run,
            (task, delay) -> {},
            () -> {},
            woken::add,
            InstantSource.fixed(AT),
            Duration.ofMillis(10))) {
      warmer.start();
      assertFalse(warmer.isWarming());
    }
    assertEquals(1, builds.get());
    assertEquals(
        Optional.of(new DefaultCompanyTemplate.State("custom-def", "v-custom-2")),
        DefaultCompanyTemplate.find(db));
    assertTrue(woken.isEmpty());
  }

  private static TemplateBuildService.Status readyStatus(String version, String inputs) {
    return new TemplateBuildService.Status(
        DefaultCompanyTemplate.PROJECT,
        TemplateBuildService.State.READY,
        Optional.of(
            new WorkspaceTemplate.Template(
                DefaultCompanyTemplate.PROJECT,
                WorkspaceTemplate.nameOf(DefaultCompanyTemplate.PROJECT),
                version,
                inputs,
                "default",
                false)),
        false,
        Optional.empty(),
        Optional.empty(),
        Optional.empty(),
        false,
        false,
        false,
        true);
  }

  private abstract static class FakeTemplateBox implements TemplateBox {
    @Override
    public void neverBegan(String project, String by, Instant at, Exception failure) {}

    @Override
    public TemplateEdit.Opened open(String project, String by) {
      throw new UnsupportedOperationException();
    }

    @Override
    public void save(String project, String by, String note, TemplateEdit.Editing mark) {
      throw new UnsupportedOperationException();
    }

    @Override
    public void discard(String project, TemplateEdit.Editing mark) {
      throw new UnsupportedOperationException();
    }

    @Override
    public void takeOver(String project, String by, Instant since, TemplateEdit.Editing mark) {
      throw new UnsupportedOperationException();
    }

    @Override
    public void resume(String project, TemplateEdit.Editing mark) {
      throw new UnsupportedOperationException();
    }

    @Override
    public boolean rest(String project, TemplateEdit.Editing mark, boolean whileAlone) {
      throw new UnsupportedOperationException();
    }

    @Override
    public boolean attended(String project) {
      return false;
    }

    @Override
    public TemplateEdit.Held held(String project, TemplateEdit.Editing mark) {
      throw new UnsupportedOperationException();
    }

    @Override
    public Optional<Actor> acting(String handle) {
      return Optional.empty();
    }
  }
}
