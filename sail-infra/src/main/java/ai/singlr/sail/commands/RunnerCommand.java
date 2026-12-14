/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import picocli.CommandLine;
import picocli.CommandLine.Command;

@Command(
    name = "runner",
    description = "Connect and manage remote Sail runners.",
    mixinStandardHelpOptions = true,
    subcommands = {
      RunnerConnectCommand.class,
    })
public final class RunnerCommand implements Runnable {

  @Override
  public void run() {
    CommandLine.usage(this, System.out);
  }
}
