/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import picocli.CommandLine;
import picocli.CommandLine.Command;

@Command(
    name = "runtime",
    description = "Manage runtimes in a project's definition.",
    mixinStandardHelpOptions = true,
    subcommands = {
      ProjectAddRuntimeCommand.class,
      ProjectRemoveRuntimeCommand.class,
    })
public final class ProjectRuntimeCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }
}
