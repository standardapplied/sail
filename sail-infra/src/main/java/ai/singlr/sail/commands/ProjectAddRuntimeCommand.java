/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.DefinitionEdits;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.RuntimeCatalog;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.OperatorCommand;
import java.util.LinkedHashMap;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;

/**
 * Copies a starter runtime recipe from {@link RuntimeCatalog} into a project's definition in the
 * catalog. Touches no container; the template is rebuilt at the next build.
 */
@Command(
    name = "add",
    description = "Add a starter runtime (<name>=<version>) to a project's definition.",
    mixinStandardHelpOptions = true)
public final class ProjectAddRuntimeCommand implements Runnable {

  @Parameters(index = "0", description = "Project name.")
  private String name;

  @Parameters(index = "1", description = "Starter runtime as <name>=<version>.")
  private String spec;

  @Option(names = "--dry-run", description = "Check the change without writing it.")
  private boolean dryRun;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  private final ProjectMutations mutations;

  public ProjectAddRuntimeCommand() {
    this(ProjectMutations.here());
  }

  ProjectAddRuntimeCommand(ProjectMutations mutations) {
    this.mutations = mutations;
  }

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() {
    var operator = OperatorCommand.here();
    NameValidator.requireValidProjectName(name);
    var chosen = RuntimeCatalog.parse(spec);
    var actor = mutations.writer(name);
    var read = mutations.current(name, operator);
    var edited =
        ProjectMutations.checked(DefinitionEdits.addRuntime(read, chosen.name(), chosen.runtime()));
    mutations.write(
        Section.RUNTIMES,
        read,
        edited,
        dryRun,
        System.out,
        "add runtime '" + chosen.name() + "' to '" + name + "'",
        actor);
    if (dryRun) {
      return;
    }
    if (json) {
      var map = new LinkedHashMap<String, Object>();
      map.put("name", name);
      map.put("action", "add-runtime");
      map.put("runtime", chosen.name());
      map.put("version", chosen.runtime().version());
      System.out.println(YamlUtil.dumpJson(map));
      return;
    }
    System.out.println(
        Ansi.AUTO.string(
            "  @|bold,green \u2713|@ Added runtime '"
                + chosen.name()
                + "' ("
                + chosen.runtime().version()
                + ") to "
                + name
                + ". The template is rebuilt at the next build, or bring its container to it with: "
                + operator.sail("project apply " + name)));
  }
}
