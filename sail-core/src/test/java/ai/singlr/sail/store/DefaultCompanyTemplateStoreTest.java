/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Unit tests in {@code sail-core} for {@link DefaultCompanyTemplate}, {@link ChannelAgents} default
 * agent normalization, and {@link ChannelStore#updateChannel}.
 */
class DefaultCompanyTemplateStoreTest {

  private static final Instant AT = Instant.parse("2026-12-14T10:00:00Z");

  private Clock savedClock;
  private Sqlite db;
  private StreamLog streamLog;
  private ProjectStore projects;
  private ChannelStore channels;
  private ThreadStore threads;
  private ComputerStore computers;
  private EnvironmentStore environments;
  private String ada;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    projects = new ProjectStore(db);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    computers = new ComputerStore(db, streamLog, InstantSource.fixed(AT));
    environments = new EnvironmentStore(db, streamLog, InstantSource.fixed(AT));
    ada = new FdeStore(db).add("ada", "Ada", "ada@example.com", "admin").id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void registerUpdateCurrentWaitingThreadsAndFallbackRender() {
    assertEquals(Optional.empty(), DefaultCompanyTemplate.find(db));

    var def = DefaultCompanyTemplate.definition();
    assertThrows(
        IllegalArgumentException.class, () -> Acting.as("ada", () -> projects.upsert(def)));
    Actor.run(Actor.system(), () -> projects.upsert(def));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            Acting.as(
                "ada",
                () ->
                    projects.writeSection(
                        "sail-default", ProjectDefinition.Section.PACKAGES, "[]", null)));
    assertThrows(
        IllegalArgumentException.class,
        () -> Acting.as("ada", () -> projects.delete("sail-default")));
    assertThrows(
        IllegalArgumentException.class,
        () -> Acting.as("ada", () -> projects.rename("sail-default", "other", def)));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, null);
    assertEquals(
        Optional.of(new DefaultCompanyTemplate.State("sail-default", null)),
        DefaultCompanyTemplate.find(db));

    channels.createChannel(ada, "ch-namesake", "sail-default");
    assertEquals(
        List.of(),
        environments.unlinkedNamesakes(),
        "sail-default must be excluded from unlinkedNamesakes");

    var channel = channels.createChannel(ada, "ch-1", "general", "claude-code").value();
    assertEquals("claude-code", channel.defaultAgent());
    assertEquals(
        "codex", channels.updateChannel(ada, channel.id(), "codex").value().defaultAgent());
    assertEquals(
        "codex", channels.updateChannel(ada, channel.id(), "codex").value().defaultAgent());

    var openThread =
        threads
            .createThread(
                ada,
                channel.id(),
                "th-open",
                "Open",
                "hi",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    var restrictedThread =
        threads
            .createThread(
                ada,
                channel.id(),
                "th-res",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of("claude-code"))
            .value();

    assertEquals(
        List.of(openThread.id(), restrictedThread.id()).stream().sorted().toList(),
        DefaultCompanyTemplate.waitingThreads(db).stream().sorted().toList());

    var openAttempt =
        computers.begin(ada, openThread.id(), List.of("w-open"), 4, true).value().attempt();
    assertTrue(computers.ran(openThread.id(), openAttempt, "v0"));
    var resAttempt =
        computers.begin(ada, restrictedThread.id(), List.of("w-res"), 4, true).value().attempt();
    assertTrue(computers.ran(restrictedThread.id(), resAttempt, "v0"));

    assertTrue(DefaultCompanyTemplate.updateCurrent(db, streamLog, "v1", AT));
    assertFalse(DefaultCompanyTemplate.updateCurrent(db, streamLog, "v1", AT));
    assertEquals(
        Optional.of(new DefaultCompanyTemplate.State("sail-default", "v1")),
        DefaultCompanyTemplate.find(db));

    var map = new LinkedHashMap<String, Object>();
    var fallback = DefaultCompanyTemplate.fallback(db, projects);
    DefaultCompanyTemplate.applyFallback(map, fallback, liveFacts("v1"));
    assertEquals(
        Map.of("project", "sail-default", "state", "ready", "version", "v1"),
        map.get("default_template"));

    var buildingMap = new LinkedHashMap<String, Object>();
    DefaultCompanyTemplate.applyFallback(
        buildingMap,
        Optional.of(new DefaultCompanyTemplate.Fallback("sail-default", def, null)),
        emptyFacts());
    assertEquals(
        Map.of("project", "sail-default", "state", "building"),
        buildingMap.get("default_template"));

    var readyMap = new LinkedHashMap<String, Object>();
    DefaultCompanyTemplate.applyFallback(readyMap, fallback, emptyFacts());
    assertEquals(
        Map.of("project", "sail-default", "state", "ready", "version", "v1"),
        readyMap.get("default_template"));

    var emptyMap = new LinkedHashMap<String, Object>();
    DefaultCompanyTemplate.applyFallback(emptyMap, Optional.empty(), emptyFacts());
    assertEquals(List.of(), emptyMap.get("agents_found"));
    assertFalse(emptyMap.containsKey("default_template"));

    Acting.as(
        "ada",
        () ->
            projects.upsert(
                TestDefinitions.yaml(
                    """
                    name: custom
                    agent:
                      type: claude-code
                      install: [claude-code]
                    """)));
    environments.link(channel.id(), "custom");
    assertEquals(
        null,
        threads.thread(ada, openThread.id()).value().computer().templateCurrent(),
        "once a channel links its own custom Environment, a sail-default computer must not leak dt.template_current");
    assertTrue(
        new ChannelComputers(db)
            .owns(
                "ada",
                "sail-default",
                threads.thread(ada, openThread.id()).value().computer().workspace(),
                openThread.id()),
        "existing sail-default computer still grants throughChannel after channel links custom Environment");
    assertThrows(
        IllegalArgumentException.class, () -> channels.updateChannel(ada, channel.id(), "codex"));
    assertEquals(
        "claude-code",
        channels.updateChannel(ada, channel.id(), "claude-code").value().defaultAgent());
  }

  private static EnvironmentStore.Facts liveFacts(String version) {
    return new EnvironmentStore.Facts() {
      @Override
      public Optional<EnvironmentStore.Template> template(
          String project, ProjectDefinition definition) {
        return Optional.of(
            new EnvironmentStore.Template(
                EnvironmentStore.State.READY, version, false, null, null, null, false, null));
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

  private static EnvironmentStore.Facts emptyFacts() {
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
}
