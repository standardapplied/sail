/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.Workspaces;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Mixin;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.Spec;

/**
 * A project's workspaces on this box: clones of its template, each its own container with its own
 * tree, services and ports.
 */
@Command(
    name = "workspace",
    description = "Manage workspaces of a project on this box.",
    mixinStandardHelpOptions = true,
    subcommands = {
      ProjectWorkspaceCommand.ListWorkspaces.class,
      ProjectWorkspaceCommand.Shell.class,
      ProjectWorkspaceCommand.Start.class,
      ProjectWorkspaceCommand.Stop.class,
      ProjectWorkspaceCommand.Delete.class,
    })
public final class ProjectWorkspaceCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }

  private static OperatorCommand operator() {
    return OperatorCommand.here();
  }

  /** {@code sail project workspace list <project>}. */
  @Command(
      name = "list",
      description = "List the project's workspaces on this box, its own container first.",
      mixinStandardHelpOptions = true)
  public static final class ListWorkspaces implements Runnable {

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Option(names = "--json", description = "Output in JSON format.")
    private boolean json;

    @Override
    public void run() {
      CliCommand.run(this::execute);
    }

    private void execute() throws Exception {
      WorkspaceVerbs.readable(project, operator());
      Workspaces.Listing listing;
      try (var operations = OperationsFactory.open()) {
        listing =
            WorkspaceVerbs.workspaces(false)
                .list(project, id -> operations.identity().activePerson(id));
      }
      if (json) {
        System.out.println(CliJson.stringify(listing));
        return;
      }
      Banner.printBranding(System.out, Ansi.AUTO);
      System.out.println();
      lines(listing).forEach(System.out::println);
    }
  }

  /** {@code sail project workspace shell <project> <name>}. */
  @Command(
      name = "shell",
      description = "Open an interactive shell inside a workspace.",
      mixinStandardHelpOptions = true)
  public static final class Shell implements Runnable {

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    private String project;

    @Parameters(index = "1", description = "Workspace name.")
    private String name;

    @Override
    public void run() {
      CliCommand.run(this::execute);
    }

    private void execute() throws Exception {
      var config = WorkspaceVerbs.readable(project, operator());
      open(WorkspaceVerbs.entering(false, doors -> doors.startExisting(config, name)));
    }

    /** Opens a login shell as the dev user in {@code instance}, and exits with its status. */
    static void open(String instance) throws Exception {
      System.exit(runShell(instance));
    }

    /** Opens a login shell as the dev user in {@code instance} and returns its exit status. */
    static int runShell(String instance) throws Exception {
      var pb = new ProcessBuilder(command(instance));
      pb.inheritIO();
      var process = pb.start();
      return process.waitFor();
    }

    /** The {@code incus exec} that opens a login shell as the dev user in {@code instance}. */
    static List<String> command(String instance) {
      return List.of(
          "incus",
          "exec",
          instance,
          "-t",
          "--user",
          "1000",
          "--group",
          "1000",
          "--cwd",
          "/home/dev/workspace",
          "--env",
          "HOME=/home/dev",
          "--",
          "bash",
          "-il");
    }
  }

  /** {@code sail project workspace start <project> <name>}. */
  @Command(
      name = "start",
      description = "Start a stopped or frozen workspace, and say how long it took to be ready.",
      mixinStandardHelpOptions = true)
  public static final class Start implements Runnable {

    @Mixin private Target target;

    @Override
    public void run() {
      target.change(
          null,
          (workspaces, named) -> {
            var config = WorkspaceVerbs.readable(named.project, operator());
            return WorkspaceVerbs.entering(named.dryRun, doors -> doors.start(config, named.name));
          });
    }
  }

  /** {@code sail project workspace stop <project> <name>}. */
  @Command(name = "stop", description = "Stop a workspace.", mixinStandardHelpOptions = true)
  public static final class Stop implements Runnable {

    @Mixin private Target target;

    @Override
    public void run() {
      target.change(
          null,
          (workspaces, named) ->
              WorkspaceVerbs.entering(
                  named.dryRun, doors -> doors.stop(named.project, named.name, spec -> false)));
    }
  }

  /** {@code sail project workspace delete <project> <name>}. */
  @Command(
      name = "delete",
      description =
          "Delete a workspace and everything in it, its uncommitted work included; the default"
              + " workspace is refused.",
      mixinStandardHelpOptions = true)
  public static final class Delete implements Runnable {

    @Spec private CommandSpec spec;

    @Mixin private Target target;

    @Option(names = "--yes", description = "Skip the confirmation prompt.")
    private boolean yes;

    @Option(
        names = "--force",
        description =
            "Delete it even when it holds work, or cannot be read: uncommitted changes, untracked"
                + " files, a stash or commits origin lacks.")
    private boolean force;

    @Override
    public void run() {
      target.change(
          spec,
          (workspaces, named) -> {
            var config = WorkspaceVerbs.readable(named.project, operator());
            return WorkspaceVerbs.entering(
                named.dryRun,
                doors ->
                    doors.delete(
                        config,
                        named.name,
                        spec -> false,
                        force || named.dryRun,
                        forcedDelete(named.project, named.name),
                        instance -> confirm(yes, named)));
          });
    }
  }

  /**
   * Returns when a delete of a workspace that exists may go on: asked, defaulting to no, where
   * nobody can answer and under {@code --json} refused; {@code --yes} or a dry run asks nothing.
   */
  static void confirm(boolean yes, Target named) {
    if (yes || named.dryRun) {
      return;
    }
    if (named.json) {
      throw new CliCommand.Refused("--json requires --yes (nobody answers a prompt through JSON).");
    }
    ConsoleHelper.confirmDestructive(
        deletePrompt(named.project, named.name), "Not deleted", "--yes");
  }

  /** The command a delete refused for what the workspace holds names: the same one, forced. */
  static Remedy forcedDelete(String project, String name) {
    return Remedy.of(Remedy.sail("project workspace delete", project, name, "--force"));
  }

  /** What a delete asks. */
  static String deletePrompt(String project, String name) {
    return "Delete workspace "
        + name
        + " of "
        + project
        + " (instance "
        + project
        + "-"
        + name
        + ") and everything in it, its uncommitted work included? This cannot be undone.";
  }

  /** What a lifecycle verb does to the workspace it names. */
  @FunctionalInterface
  interface Verb {
    Workspaces.Changed apply(Workspaces workspaces, Target named) throws Exception;
  }

  /** The workspace a lifecycle verb names, and how it says what it did. */
  public static final class Target {

    @Parameters(index = "0", description = "Project name, as the catalog holds it.")
    String project;

    @Parameters(index = "1", description = "Workspace name.")
    String name;

    @Option(names = "--json", description = "Output in JSON format.")
    boolean json;

    @Option(names = "--dry-run", description = "Print commands instead of executing them.")
    boolean dryRun;

    /**
     * Runs {@code verb}, refusing a caller who is not root first when {@code rootOnly} is given.
     */
    void change(CommandSpec rootOnly, Verb verb) {
      CliCommand.run(
          () -> {
            if (rootOnly != null) {
              WorkspaceVerbs.requireRoot(dryRun, rootOnly);
            }
            CliCommand.requireJsonOrDryRun(json, dryRun);
          });
      CliCommand.run(
          json,
          () -> {
            WorkspaceVerbs.readable(project, operator());
            var changed = verb.apply(WorkspaceVerbs.workspaces(dryRun), this);
            if (json) {
              System.out.println(CliJson.stringify(changed));
              return;
            }
            System.out.println(
                dryRun
                    ? "  Dry run: nothing was changed."
                    : Ansi.AUTO.string("  @|bold,green ✓|@ " + changedLine(changed)));
          });
    }
  }

  /**
   * What a create says: {@code Created fix-login from v1 in 1.4 s (clone 0.2 s, start 0.9 s, ready
   * 0.3 s)}.
   */
  static String createdLine(Workspaces.Created created) {
    return "Created "
        + created.workspace()
        + " from "
        + created.template().version()
        + " in "
        + seconds(created.timings().totalMs())
        + " (clone "
        + seconds(created.timings().cloneMs())
        + ", start "
        + seconds(created.timings().startMs())
        + ", ready "
        + seconds(created.timings().readyMs())
        + ")";
  }

  /** What a start, stop or delete says it did. */
  static String changedLine(Workspaces.Changed changed) {
    return switch (changed.change()) {
      case STARTED ->
          "Started "
              + changed.workspace()
              + " in "
              + seconds(changed.timings().totalMs())
              + " (start "
              + seconds(changed.timings().startMs())
              + ", ready "
              + seconds(changed.timings().readyMs())
              + ")";
      case ALREADY_RUNNING -> changed.workspace() + " is already running; nothing was done.";
      case STOPPED -> "Stopped " + changed.workspace() + ".";
      case ALREADY_STOPPED -> changed.workspace() + " is already stopped; nothing was done.";
      case DELETED -> "Deleted " + changed.workspace() + " (" + changed.instance() + ").";
    };
  }

  /** A listing as the table {@code workspace list} prints. */
  static List<String> lines(Workspaces.Listing listing) {
    var format = "  %-24s %-11s %-9s %-24s %-16s %-24s %s";
    var lines = new ArrayList<String>();
    lines.add(
        String.format(
            Locale.ROOT, format, "NAME", "STATE", "TEMPLATE", "CREATED", "IPV4", "SPEC", "OWNER"));
    for (var row : listing.workspaces()) {
      lines.add(
          String.format(
              Locale.ROOT,
              format,
              row.name(),
              row.state(),
              Objects.requireNonNullElse(row.template(), "-"),
              Objects.requireNonNullElse(row.createdAt(), "-"),
              Objects.requireNonNullElse(row.ipv4(), "-"),
              Objects.requireNonNullElse(row.spec(), "-"),
              Objects.requireNonNullElse(row.owner(), "-")));
    }
    return lines;
  }

  private static String seconds(long millis) {
    return String.format(Locale.ROOT, "%.1f s", millis / 1000.0);
  }
}
