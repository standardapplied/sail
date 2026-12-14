/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import picocli.CommandLine;
import picocli.CommandLine.Command;

@Command(
    name = "agent",
    description = "Manage AI coding agent logins.",
    mixinStandardHelpOptions = true,
    subcommands = {
      AgentLoginCommand.class,
    })
public final class AgentCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }
}
