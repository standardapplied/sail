/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.DefinitionEdits;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.ProjectResourceReconciler;
import ai.singlr.sail.engine.ProjectResourceReconciler.Change;
import ai.singlr.sail.engine.ProjectResourceReconciler.Sized;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import java.io.PrintStream;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.function.BooleanSupplier;
import java.util.function.Function;
import java.util.stream.Collectors;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Model.CommandSpec;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;
import picocli.CommandLine.Spec;

@Command(
    name = "set",
    description =
        "Set the CPU, memory or disk of a project: of its template, every workspace and its own"
            + " container, with no restart.",
    mixinStandardHelpOptions = true)
public final class ProjectResourcesSetCommand implements Runnable {

  @Spec private CommandSpec spec;

  @Parameters(index = "0", description = "Project name.")
  private String name;

  @Option(names = "--cpu", description = "CPU core limit.")
  private Integer cpu;

  @Option(names = "--memory", description = "Memory limit (for example 16GB).")
  private String memory;

  @Option(names = "--disk", description = "Disk quota (for example 100GB).")
  private String disk;

  @Option(names = "--dry-run", description = "Print commands instead of executing them.")
  private boolean dryRun;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  private static final String APPLIED_LIVE = "applied live";
  private static final String APPLIED_AT_NEXT_START = "applied, takes effect at next start";

  private final Function<Boolean, ShellExec> shells;
  private final BooleanSupplier rootChecker;
  private final ProjectMutations mutations;
  private final PrintStream out;
  private final PrintStream err;

  public ProjectResourcesSetCommand() {
    this(
        ShellExecutor::new, ConsoleHelper::isRoot, System.out, System.err, ProjectMutations.here());
  }

  /**
   * @param shells the host shell, by whether this is a dry run
   */
  ProjectResourcesSetCommand(
      Function<Boolean, ShellExec> shells,
      BooleanSupplier rootChecker,
      PrintStream out,
      PrintStream err,
      ProjectMutations mutations) {
    this.shells = shells;
    this.rootChecker = rootChecker;
    this.out = out;
    this.err = err;
    this.mutations = mutations;
  }

  @Override
  public void run() {
    CliCommand.run(err, this::execute);
  }

  private void execute() throws Exception {
    var operator = OperatorCommand.here();
    NameValidator.requireValidProjectName(name);
    requireRequestedChange();
    CliCommand.requireJsonOrDryRun(json, dryRun);

    if (!dryRun && !rootChecker.getAsBoolean()) {
      throw RootRequired.refusal(spec);
    }

    var actor = mutations.writer(name);
    var config = ProjectMutations.requireResources(mutations.current(name, operator), operator);
    var edited =
        ProjectMutations.checked(DefinitionEdits.updateResources(config, cpu, memory, disk));
    var definitionChanged = !config.resources().equals(edited.resources());

    if (!json) {
      Banner.printBranding(out, Ansi.AUTO);
      out.println();
      out.println(Ansi.AUTO.string("  @|bold Updating resources for|@ " + name + "..."));
      out.println();
    }

    if (definitionChanged) {
      mutations.write(
          Section.RESOURCES,
          config,
          edited,
          dryRun,
          out,
          "record resources for '" + name + "' in the catalog",
          actor);
    }

    var sized =
        ProjectResourceReconciler.onThisBox(shells.apply(false), shells.apply(dryRun))
            .reconcile(edited);
    if (json) {
      out.println(YamlUtil.dumpJson(document(config, edited, definitionChanged, sized)));
    } else {
      print(edited.resources(), definitionChanged, sized, operator);
    }

    var refused = sized.stream().filter(each -> !each.refused().isEmpty()).count();
    if (refused > 0) {
      throw Remedied.state(
          refused + " of " + sized.size() + " containers of " + name + " were not resized.",
          Remedy.of("Run it again: ", RootRequired.typed(spec), "."));
    }
  }

  private void requireRequestedChange() {
    if (cpu == null && memory == null && disk == null) {
      throw new IllegalArgumentException("Specify at least one of --cpu, --memory, or --disk.");
    }
  }

  private void print(
      ProjectDefinition.Resources desired,
      boolean definitionChanged,
      List<Sized> sized,
      OperatorCommand operator) {
    if (definitionChanged && !dryRun) {
      out.println(Ansi.AUTO.string("  @|green \u2713|@ Updated the project's definition"));
    }
    if (sized.isEmpty()) {
      out.println(
          "  " + name + " has no container on this box yet; each starts at " + at(desired) + ".");
      return;
    }
    for (var each : sized) {
      var line = each.container() + ": " + said(each, desired, operator);
      out.println(
          each.refused().isEmpty()
              ? Ansi.AUTO.string("  @|green \u2713|@ " + line)
              : Banner.errorLine(line, Ansi.AUTO));
    }
  }

  /** One container's line: what changed and how it took, or that nothing had to, then refusals. */
  private String said(Sized each, ProjectDefinition.Resources desired, OperatorCommand operator) {
    var parts = new ArrayList<String>();
    if (!each.applied().isEmpty()) {
      parts.add(
          each.applied().stream().map(Change::toString).collect(Collectors.joining(", "))
              + ": "
              + (dryRun ? "would be " : "")
              + (each.live() ? APPLIED_LIVE : APPLIED_AT_NEXT_START));
    } else if (each.refused().isEmpty()) {
      parts.add("already at " + at(desired));
    }
    each.refused().forEach(reason -> parts.add("refused: " + reason));
    if (each.staleTemplate()) {
      parts.add(
          "stale for the definition's other changes, build it: "
              + operator.render(Remedy.of(Remedy.sail("project template build", name))));
    }
    return String.join("; ", parts);
  }

  private static String at(ProjectDefinition.Resources resources) {
    return resources.cpu()
        + " CPU, "
        + resources.memory()
        + " memory, "
        + resources.disk()
        + " disk";
  }

  private LinkedHashMap<String, Object> document(
      ProjectDefinition config,
      ProjectDefinition edited,
      boolean definitionChanged,
      List<Sized> sized) {
    var map = new LinkedHashMap<String, Object>();
    map.put("name", name);
    map.put("updated_definition", definitionChanged);
    map.put("previous_resources", config.resources().toMap());
    map.put("resources", edited.resources().toMap());
    map.put("containers", sized.stream().map(ProjectResourcesSetCommand::container).toList());
    return map;
  }

  private static LinkedHashMap<String, Object> container(Sized each) {
    var map = new LinkedHashMap<String, Object>();
    map.put("name", each.container());
    map.put("running", each.live());
    map.put("applied", each.applied().stream().map(ProjectResourcesSetCommand::change).toList());
    map.put("refused", each.refused());
    map.put("stale_template", each.staleTemplate());
    return map;
  }

  private static LinkedHashMap<String, Object> change(Change change) {
    var map = new LinkedHashMap<String, Object>();
    map.put("resource", change.resource());
    map.put("from", change.from());
    map.put("to", change.to());
    return map;
  }
}
