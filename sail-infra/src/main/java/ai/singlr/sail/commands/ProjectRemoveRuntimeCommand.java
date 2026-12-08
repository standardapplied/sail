/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.DefinitionEdits;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.OperatorCommand;
import java.util.LinkedHashMap;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;

/**
 * Removes a runtime from a project's definition in the catalog. Touches no container and uninstalls
 * nothing; the template is rebuilt at the next build.
 */
@Command(
    name = "remove",
    description = "Remove a runtime from a project's definition.",
    mixinStandardHelpOptions = true)
public final class ProjectRemoveRuntimeCommand implements Runnable {

  @Parameters(index = "0", description = "Project name.")
  private String name;

  @Parameters(index = "1", description = "Runtime name to remove.")
  private String runtimeName;

  @Option(names = "--dry-run", description = "Check the change without writing it.")
  private boolean dryRun;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  private final ProjectMutations mutations;

  public ProjectRemoveRuntimeCommand() {
    this(ProjectMutations.here());
  }

  ProjectRemoveRuntimeCommand(ProjectMutations mutations) {
    this.mutations = mutations;
  }

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() {
    var operator = OperatorCommand.here();
    NameValidator.requireValidProjectName(name);
    var actor = mutations.writer(name);
    var read = mutations.current(name, operator);
    var edited = ProjectMutations.checked(DefinitionEdits.removeRuntime(read, runtimeName));
    mutations.write(
        Section.RUNTIMES,
        read,
        edited,
        dryRun,
        System.out,
        "remove runtime '" + runtimeName + "' from '" + name + "'",
        actor);
    if (dryRun) {
      return;
    }
    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("name", name);
      map.put("action", "remove-runtime");
      map.put("runtime", runtimeName);
      System.out.println(YamlUtil.dumpJson(map));
      return;
    }
    System.out.println(
        Ansi.AUTO.string(
            "  @|bold,green \u2713|@ Removed runtime '"
                + runtimeName
                + "' from "
                + name
                + ". The template is rebuilt at the next build, or bring its container to it with: "
                + operator.sail("project apply " + name)));
  }
}
