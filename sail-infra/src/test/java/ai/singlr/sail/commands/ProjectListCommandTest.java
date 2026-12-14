/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.api.SessionYield;
import ai.singlr.sail.api.SyncScheduler;
import ai.singlr.sail.api.TestWorkspaces;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.IOException;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;

/**
 * {@code sail project list} (S20): each catalogued project with its channel, its template's current
 * version and its workspaces, never a container's state; none of what Incus holds when it does not
 * answer.
 */
class ProjectListCommandTest {

  private static final ProjectListCommand.Box BOX =
      new ProjectListCommand.Box(
          Map.of("acme", "v4"), Map.of("acme", new ProjectListCommand.Workspaces(2, 1)));

  /**
   * Every catalogued project is listed by name with its channel, its template's version and its
   * workspaces; one with none of them says so.
   */
  @Test
  void eachProjectIsListedWithItsChannelTemplateAndWorkspaces() {
    var listed =
        ProjectListCommand.listed(
            new ProjectListCommand.Catalog(List.of("zeta", "acme"), Map.of("acme", "acme")),
            Optional.of(BOX));

    assertEquals(
        List.of(
            new ProjectListCommand.Listed(
                "acme", "acme", "v4", new ProjectListCommand.Workspaces(2, 1)),
            new ProjectListCommand.Listed(
                "zeta", null, null, new ProjectListCommand.Workspaces(0, 0))),
        listed);
    assertEquals(
        "[{\"name\": \"acme\", \"channel\": \"acme\", \"template\": \"v4\", \"workspaces\": 2,"
            + " \"running\": 1}, {\"name\": \"zeta\", \"channel\": null, \"template\": null,"
            + " \"workspaces\": 0, \"running\": 0}]",
        ProjectListCommand.renderJson(listed));
    assertEquals("2 (1 running)", ProjectListCommand.shown(listed.getFirst().workspaces()));
    assertEquals("0", ProjectListCommand.shown(listed.getLast().workspaces()));
  }

  /** When Incus does not answer, a project is listed with its channel alone. */
  @Test
  void whatIncusHoldsIsLeftOutWhenItDoesNotAnswer() {
    var listed =
        ProjectListCommand.listed(
            new ProjectListCommand.Catalog(List.of("acme"), Map.of("acme", "acme")),
            Optional.empty());

    assertEquals(List.of(new ProjectListCommand.Listed("acme", "acme", null, null)), listed);
    assertEquals(
        "[{\"name\": \"acme\", \"channel\": \"acme\"}]", ProjectListCommand.renderJson(listed));
    assertEquals("[]", ProjectListCommand.renderJson(List.of()));
  }

  /** A scoped reader lists only the projects their scope admits. */
  @Test
  void aScopedOperatorListsOnlyItsProjects() {
    var scoped =
        new Actor("mady", Role.MEMBER, Actor.Lane.CLI).withScope(ProjectScope.of(List.of("acme")));

    var listed =
        Actor.call(
            scoped,
            () ->
                ProjectListCommand.listed(
                    new ProjectListCommand.Catalog(List.of("acme", "beta"), Map.of()),
                    Optional.of(BOX)));

    assertEquals(List.of("acme"), listed.stream().map(ProjectListCommand.Listed::name).toList());
  }

  /**
   * The catalog is the box's projects and each one's channel; a box whose catalog cannot be read
   * lists none.
   */
  @Test
  void theCatalogIsTheProjectsAndTheirChannels() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");
      HeldProjects.hold(db, "beta");
      var ada = new FdeStore(db).add("ada", "Ada", "ada@example.dev", "admin");
      var log = new StreamLog(db, StreamLog.Listener.NONE);
      var channel = new ChannelStore(db, log).createChannel(ada.id(), "ch-1", "acme").value();
      new EnvironmentStore(db, log, InstantSource.system()).link(channel.id(), "acme");

      var catalog =
          ProjectListCommand.catalog(
              () ->
                  OperationsFactory.create(
                      db,
                      new ScriptedShellExecutor(),
                      null,
                      SyncScheduler.disabled(),
                      SessionYield.NONE));

      assertEquals(List.of("acme", "beta"), catalog.projects());
      assertEquals(Map.of("acme", "acme"), catalog.channels());
    }
    assertEquals(
        ProjectListCommand.Catalog.NONE,
        ProjectListCommand.catalog(
            () -> {
              throw new IllegalStateException("no catalog yet");
            }));
  }

  /**
   * What Incus holds is read once: each template's current version, and each project's workspaces
   * counted, the running ones apart; an Incus that does not answer holds nothing to show.
   */
  @Test
  void theBoxIsEachTemplatesVersionAndEachProjectsWorkspaces() {
    var shell =
        new ScriptedShellExecutor()
            .onOk("incus storage list --format json", TestWorkspaces.POOL)
            .onOk("incus snapshot list acme--tmpl --format json", TestWorkspaces.V1)
            .onOk(
                "incus list --format json",
                "["
                    + TestWorkspaces.template("acme", "inputs")
                    + ", "
                    + workspace("acme", "one", "Running")
                    + ", "
                    + workspace("acme", "two", "Stopped")
                    + ", "
                    + workspace("beta", "three", "Stopped")
                    + ", {\"name\": \"acme\", \"status\": \"Running\", \"config\": {}}]");

    assertEquals(
        Optional.of(
            new ProjectListCommand.Box(
                Map.of("acme", "v1"),
                Map.of(
                    "acme",
                    new ProjectListCommand.Workspaces(2, 1),
                    "beta",
                    new ProjectListCommand.Workspaces(1, 0)))),
        ProjectListCommand.box(shell));
    assertEquals(
        Optional.empty(),
        ProjectListCommand.box(
            new ScriptedShellExecutor().onThrow("incus", new IOException("no incus here"))));
  }

  private static String workspace(String project, String name, String status) {
    return """
        {"name": "%s-%s", "status": "%s", "type": "container",
         "config": {"user.sail.project": "%s", "user.sail.workspace": "%s",
                    "user.sail.ready": "1"}}"""
        .formatted(project, name, status, project, name);
  }
}
