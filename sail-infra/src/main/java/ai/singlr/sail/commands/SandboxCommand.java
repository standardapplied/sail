/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.engine.Banner;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;

/** Parent command for managing local thread sandboxes. */
@Command(
    name = "sandbox",
    description = "Manage thread sandboxes.",
    mixinStandardHelpOptions = true,
    subcommands = {SandboxAdoptCommand.class})
public final class SandboxCommand implements Runnable {

  @Override
  public void run() {
    Banner.printBranding(System.out, Ansi.AUTO);
    System.out.println();
    CommandLine.usage(this, System.out);
  }
}
