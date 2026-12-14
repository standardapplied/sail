/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.HostOperations;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceTemplate;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.function.Function;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.Spec;

/**
 * A project's template: the stopped instance {@code <project>--tmpl} its own provisioner builds on
 * the box's ZFS pool, one snapshot per version, which every workspace of the project is cloned
 * from.
 */
@Command(
    name = "template",
    description = "Build or edit a project's template, the image its workspaces are cloned from.",
    mixinStandardHelpOptions = true,
    subcommands = {
      ProjectTemplateCommand.Build.class,
      ProjectTemplateCommand.Edit.class,
      ProjectTemplateCommand.Save.class,
      ProjectTemplateCommand.Discard.class,
      ProjectTemplateCommand.Status.class
    })
public final class ProjectTemplateCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  /** The two next commands printed when an edit shell exits, rendered for {@code operator}. */
  static List<String> nextLines(String project, OperatorCommand operator) {
    return List.of(
        "  Save your changes:    "
            + operator.sail("project template save " + project + " --note \"<what changed>\""),
        "  Discard your changes: " + operator.sail("project template discard " + project));
  }

  /**
   * The line printed before an edit shell opens, for {@code who}: an edit just opened, or the one
   * already open they are put back in, naming whose it is and since when.
   */
  static String enteredLine(String project, String who, TemplateEdit.Opened opened) {
    var where =
        " edit session on " + project + "'s template (" + WorkspaceTemplate.nameOf(project) + ")";
    if (!opened.alreadyOpen()) {
      return "Opened" + where + ".";
    }
    var editing = opened.editing();
    var whose = editing.by().equals(who) ? "your" : editing.by() + "'s";
    return "Back in " + whose + where + ", open since " + editing.since() + ".";
  }

  /** Human-readable lines for {@code status}: version, saved facts, and any open edit session. */
  static List<String> statusLines(TemplateBuildService.Status status) {
    var lines = new ArrayList<String>();
    var version = status.current().map(WorkspaceTemplate.Template::version).orElse("none");
    var state = status.state().wire() + (status.stale() ? " (stale)" : "");
    lines.add("  Project:  " + status.project());
    lines.add("  State:    " + state);
    lines.add("  Version:  " + version);
    status
        .saved()
        .ifPresent(
            saved -> {
              lines.add("  Saved:    by " + saved.by() + " at " + saved.at());
              lines.add("  Note:     " + saved.note());
            });
    status
        .editing()
        .ifPresent(edit -> lines.add("  Editing:  by " + edit.by() + " since " + edit.since()));
    return lines;
  }

  /**
   * Whose tokens a save on the box by {@code saver} searches the template for, each of everyone who
   * typed in the edit, as the server's saves do: fail-closed, refused for an editor the roster no
   * longer holds ({@link ai.singlr.sail.api.HostIdentity#templateTokens}). The saver is the one
   * exception: they have root on the template already, and on a box whose roster names no box
   * person they sign by their account ({@code SUDO_USER}), so for them the roster's tokens are
   * searched when it holds them and none when it does not.
   */
  static Function<String, Collection<String>> searched(HostOperations operations, String saver) {
    var identity = operations.identity();
    return handle ->
        handle.equals(saver) && identity.fde(handle).isEmpty()
            ? List.of()
            : identity.templateTokens(handle);
  }

  private static OperatorCommand operator() {
    return OperatorCommand.here();
  }

  private static TemplateEdit edits(boolean dryRun) {
    return new TemplateEdit(
        new ShellExecutor(false),
        new ShellExecutor(dryRun),
        SailPaths.locksDir(),
        SailPaths.projectsDir(),
        DateTimeUtils::now,
        System::nanoTime);
  }

  private static TemplateBuildService.Status readStatus(ProjectDefinition config) throws Exception {
    var shell = new ShellExecutor(false);
    return new TemplateBuildService(
            new TemplateBuild(SailPaths.locksDir(), SailPaths.projectsDir(), DateTimeUtils::now),
            new WorkspaceTemplate(shell, shell, SailPaths.locksDir()),
            shell,
            handle -> List.of(),
            ignored -> {},
            project -> {})
        .status(config);
  }

  /** {@code sail project template build <project>}. */
  @Command(
      name = "build",
      description =
          "Build the project's template on the box's ZFS pool, unless its current version was"
              + " built from the definition as it is.",
      mixinStandardHelpOptions = true)
  public static final class Build implements Runnable {

    @Spec private CommandSpec spec;

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Option(names = "--dry-run", description = "Print commands instead of executing them.")
    private boolean dryRun;

    @Override
    public void run() {
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      var operator = operator();
      WorkspaceVerbs.requireRoot(dryRun, spec);
      CliCommand.requireJsonOrDryRun(json, dryRun);
      var config = WorkspaceVerbs.buildable(project, operator);
      var keeper = WorkspaceVerbs.Keeper.here();
      var tokens = keeper.check(config);
      if (!json) {
        Banner.printBranding(System.out, Ansi.AUTO);
        System.out.println();
      }
      var template =
          WorkspaceVerbs.templates(dryRun)
              .ensure(
                  config,
                  WorkspaceVerbs.source(config, tokens, keeper.who(), dryRun, json, operator));
      if (json) {
        System.out.println(CliJson.stringify(template));
        return;
      }
      System.out.println(
          Ansi.AUTO.string("  @|bold,green ✓|@ " + WorkspaceVerbs.templateLine(template)));
    }
  }

  /** {@code sail project template edit <project>}. */
  @Command(
      name = "edit",
      description =
          "Open an edit session on the project's template, or go back into the one already open,"
              + " and start a shell inside it without credentials.",
      mixinStandardHelpOptions = true)
  public static final class Edit implements Runnable {

    @Spec private CommandSpec spec;

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Option(names = "--dry-run", description = "Print commands instead of executing them.")
    private boolean dryRun;

    @Override
    public void run() {
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      var operator = operator();
      WorkspaceVerbs.requireRoot(dryRun, spec);
      CliCommand.requireJsonOrDryRun(json, dryRun);
      var config = WorkspaceVerbs.readable(project, operator);
      var who = WorkspaceVerbs.Keeper.here().who();
      if (!json) {
        Banner.printBranding(System.out, Ansi.AUTO);
        System.out.println();
      }
      var opened = edits(dryRun).open(project, who);
      if (json) {
        var answer = new LinkedHashMap<>(readStatus(config).toMap());
        answer.put("already_open", opened.alreadyOpen());
        System.out.println(CliJson.stringify(answer));
        return;
      }
      System.out.println(
          Ansi.AUTO.string("  @|bold,green ✓|@ ") + enteredLine(project, who, opened));
      if (!dryRun) {
        ProjectWorkspaceCommand.Shell.runShell(WorkspaceTemplate.nameOf(project));
        System.out.println();
      }
      nextLines(project, operator).forEach(System.out::println);
    }
  }

  /** {@code sail project template save <project> --note "<what changed>"}. */
  @Command(
      name = "save",
      description = "Clean, stop and snapshot the project's edited template as the next version.",
      mixinStandardHelpOptions = true)
  public static final class Save implements Runnable {

    @Spec private CommandSpec spec;

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Option(
        names = "--note",
        required = true,
        description = "Short description of what changed in the template (1 to 200 characters).")
    private String note;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Option(names = "--dry-run", description = "Print commands instead of executing them.")
    private boolean dryRun;

    @Override
    public void run() {
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      var operator = operator();
      WorkspaceVerbs.requireRoot(dryRun, spec);
      CliCommand.requireJsonOrDryRun(json, dryRun);
      var config = WorkspaceVerbs.readable(project, operator);
      var keeper = WorkspaceVerbs.Keeper.here();
      if (!json) {
        Banner.printBranding(System.out, Ansi.AUTO);
        System.out.println();
      }
      TemplateEdit.SavedVersion saved;
      try (var operations = OperationsFactory.open()) {
        var who = keeper.who();
        saved = edits(dryRun).save(project, who, note, searched(operations, who));
      }
      if (json) {
        System.out.println(CliJson.stringify(readStatus(config).toMap()));
        return;
      }
      System.out.println(
          Ansi.AUTO.string("  @|bold,green ✓|@ ")
              + "Saved "
              + project
              + "'s template "
              + saved.version()
              + " ("
              + saved.instance()
              + "): "
              + saved.saved().note());
    }
  }

  /** {@code sail project template discard <project>}. */
  @Command(
      name = "discard",
      description =
          "Stop the project's template, restore its newest version snapshot and close the edit"
              + " session.",
      mixinStandardHelpOptions = true)
  public static final class Discard implements Runnable {

    @Spec private CommandSpec spec;

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Option(names = "--dry-run", description = "Print commands instead of executing them.")
    private boolean dryRun;

    @Override
    public void run() {
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      var operator = operator();
      WorkspaceVerbs.requireRoot(dryRun, spec);
      CliCommand.requireJsonOrDryRun(json, dryRun);
      var config = WorkspaceVerbs.readable(project, operator);
      if (!json) {
        Banner.printBranding(System.out, Ansi.AUTO);
        System.out.println();
      }
      var restored = edits(dryRun).discard(project);
      if (json) {
        System.out.println(CliJson.stringify(readStatus(config).toMap()));
        return;
      }
      System.out.println(
          Ansi.AUTO.string(
              "  @|bold,green ✓|@ Discarded edit on "
                  + project
                  + "'s template; restored "
                  + restored
                  + "."));
    }
  }

  /** {@code sail project template status <project>}. */
  @Command(
      name = "status",
      description =
          "Show the project's template version, hand-saved note and any open edit session.",
      mixinStandardHelpOptions = true)
  public static final class Status implements Runnable {

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Override
    public void run() {
      CliCommand.run(json, this::execute);
    }

    private void execute() throws Exception {
      var config = WorkspaceVerbs.readable(project, operator());
      var status = readStatus(config);
      if (json) {
        System.out.println(CliJson.stringify(status.toMap()));
        return;
      }
      Banner.printBranding(System.out, Ansi.AUTO);
      System.out.println();
      statusLines(status).forEach(System.out::println);
    }
  }
}
