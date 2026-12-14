/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import picocli.CommandLine;
import picocli.CommandLine.Command;

@Command(
    name = "project",
    description = "Manage project environments.",
    mixinStandardHelpOptions = true,
    subcommands = {
      ProjectCreateCommand.class,
      ProjectEditCommand.class,
      ProjectRenameCommand.class,
      ProjectListCommand.class,
      ProjectConfigCommand.class,
      ProjectRuntimeCommand.class,
      ProjectRepoCommand.class,
      ProjectResourcesCommand.class,
      ProjectDestroyCommand.class,
      ProjectFilesCommand.class,
      ProjectSkillsCommand.class,
      ProjectTemplateCommand.class,
      ProjectWorkspaceCommand.class,
    })
public final class ProjectCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }
}
