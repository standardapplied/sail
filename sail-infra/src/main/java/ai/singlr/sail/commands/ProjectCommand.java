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
      ProjectApplyCommand.class,
      ProjectEditCommand.class,
      ProjectRenameCommand.class,
      UpCommand.class,
      DownCommand.class,
      SwitchCommand.class,
      ProjectListCommand.class,
      PsCommand.class,
      ProjectConfigCommand.class,
      LogsCommand.class,
      ExecCommand.class,
      ShellCommand.class,
      ConnectCommand.class,
      ProjectSnapshotCommand.class,
      ProjectServiceCommand.class,
      ProjectRuntimeCommand.class,
      ProjectRepoCommand.class,
      ProjectResourcesCommand.class,
      ProjectDestroyCommand.class,
      ProjectInstallAgentCommand.class,
      ProjectFilesCommand.class,
      ProjectSkillsCommand.class,
      ProjectServeCommand.class,
      ProjectTemplateCommand.class,
      ProjectWorkspaceCommand.class,
    })
public final class ProjectCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }
}
