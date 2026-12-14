/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.api.HostOperations;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ProjectStore;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Supplier;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;

@Command(
    name = "list",
    description =
        "List the projects in the catalog: each one's channel, its template's version and its"
            + " workspaces.",
    mixinStandardHelpOptions = true)
public final class ProjectListCommand implements Runnable {

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  /** The catalog's projects and the name of each one's channel, by project. */
  record Catalog(List<String> projects, Map<String, String> channels) {
    static final Catalog NONE = new Catalog(List.of(), Map.of());
  }

  /** A project's workspaces on this box: how many, and how many of them run. */
  record Workspaces(int all, int running) {}

  /**
   * What Incus holds of the projects: each one's current template version and its workspaces, by
   * project.
   */
  record Box(Map<String, String> templates, Map<String, Workspaces> workspaces) {}

  /**
   * A project as listed: its channel (null for none), its template's current version (null for
   * none) and its workspaces, null when Incus did not answer.
   */
  record Listed(String name, String channel, String template, Workspaces workspaces) {}

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() {
    var operator = OperatorCommand.here();
    var box = box(new ShellExecutor(false));
    var projects = listed(catalog(() -> OperationsFactory.open(operator::warn)), box);
    if (box.isEmpty()) {
      System.err.println(
          "  Incus did not answer, so no template or workspace is shown: "
              + operator.sail("host status")
              + " says why.");
    }
    if (json) {
      System.out.println(renderJson(projects));
      return;
    }
    Banner.printBranding(System.out, Ansi.AUTO);
    if (projects.isEmpty()) {
      System.out.println();
      System.out.println(
          Ansi.AUTO.string(
              "  @|faint No projects found.|@ New Channel in the app creates one, as does: @|bold "
                  + operator.sail("project create")
                  + " <project>|@"));
      System.out.println();
      return;
    }
    Banner.printProjectTable(
        projects.stream()
            .map(
                project ->
                    new Banner.ProjectLine(
                        project.name(),
                        orDash(project.channel()),
                        orDash(project.template()),
                        project.workspaces() == null ? "-" : shown(project.workspaces())))
            .toList(),
        System.out,
        Ansi.AUTO);
  }

  /**
   * The catalog's projects whoever reads sees, by name, each with its channel and, when Incus
   * answered ({@code box}), its template's version and its workspaces.
   */
  static List<Listed> listed(Catalog catalog, Optional<Box> box) {
    var all = new ArrayList<Listed>();
    for (var name : catalog.projects().stream().sorted().toList()) {
      all.add(
          new Listed(
              name,
              catalog.channels().get(name),
              box.map(found -> found.templates().get(name)).orElse(null),
              box.map(found -> found.workspaces().getOrDefault(name, new Workspaces(0, 0)))
                  .orElse(null)));
    }
    return ReadFilter.readable(Actor.reader(), all, Listed::name);
  }

  /**
   * The projects the catalog {@code open} opens holds and their channels, or none when it cannot be
   * read: a box before {@code sail init} has no catalog yet.
   */
  static Catalog catalog(Supplier<HostOperations> open) {
    try (var operations = open.get()) {
      return new Catalog(
          operations.catalog().projects().stream().map(ProjectStore.ProjectRow::name).toList(),
          operations.catalog().channels());
    } catch (RuntimeException unreadable) {
      return Catalog.NONE;
    }
  }

  /**
   * What {@code shell}'s Incus holds of the projects: their templates' current versions and their
   * workspaces, each counted once from one list; empty when Incus does not answer.
   */
  static Optional<Box> box(ShellExec shell) {
    try {
      var templates = new HashMap<String, String>();
      new WorkspaceTemplate(shell, shell, SailPaths.locksDir())
          .peekAll()
          .forEach((project, template) -> templates.put(project, template.version()));
      var workspaces = new HashMap<String, Workspaces>();
      for (var instance : new BoxInstances(shell).all()) {
        if (instance.kind() instanceof BoxInstances.Workspace workspace) {
          var running = instance.state() instanceof ContainerState.Running ? 1 : 0;
          workspaces.merge(
              workspace.project(),
              new Workspaces(1, running),
              (held, one) -> new Workspaces(held.all() + 1, held.running() + one.running()));
        }
      }
      return Optional.of(new Box(Map.copyOf(templates), Map.copyOf(workspaces)));
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return Optional.empty();
    } catch (Exception unread) {
      return Optional.empty();
    }
  }

  /** The projects as JSON: pure, so its shape is unit-tested. */
  static String renderJson(List<Listed> projects) {
    var list = new ArrayList<Map<String, Object>>();
    for (var project : projects) {
      var map = new LinkedHashMap<String, Object>();
      map.put("name", project.name());
      map.put("channel", project.channel());
      if (project.workspaces() != null) {
        map.put("template", project.template());
        map.put("workspaces", project.workspaces().all());
        map.put("running", project.workspaces().running());
      }
      list.add(map);
    }
    return YamlUtil.dumpJson(list);
  }

  /** "2 (1 running)", or "0". */
  static String shown(Workspaces workspaces) {
    return workspaces.all() == 0
        ? "0"
        : workspaces.all() + " (" + workspaces.running() + " running)";
  }

  private static String orDash(String value) {
    return value == null ? "-" : value;
  }
}
