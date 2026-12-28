/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import ai.singlr.sail.commands.AgentCommand;
import ai.singlr.sail.commands.ClientInitCommand;
import ai.singlr.sail.commands.CompanyCommand;
import ai.singlr.sail.commands.DialCommand;
import ai.singlr.sail.commands.EnrollCommand;
import ai.singlr.sail.commands.FdeCommand;
import ai.singlr.sail.commands.GatewayCommand;
import ai.singlr.sail.commands.GitCommand;
import ai.singlr.sail.commands.HeliosSelfTestCommand;
import ai.singlr.sail.commands.HostCommand;
import ai.singlr.sail.commands.InitCommand;
import ai.singlr.sail.commands.LoginCommand;
import ai.singlr.sail.commands.MigrateCommand;
import ai.singlr.sail.commands.ProjectCommand;
import ai.singlr.sail.commands.PtyChildCommand;
import ai.singlr.sail.commands.PtyHostCommand;
import ai.singlr.sail.commands.PtySelfTestCommand;
import ai.singlr.sail.commands.RunnerCommand;
import ai.singlr.sail.commands.SandboxCommand;
import ai.singlr.sail.commands.ServerCommand;
import ai.singlr.sail.commands.SessionCommand;
import ai.singlr.sail.commands.TracesCommand;
import ai.singlr.sail.commands.UpgradeCommand;
import ai.singlr.sail.engine.Banner;
import picocli.CommandLine;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;

@Command(
    name = "sail",
    description = "Isolated dev environments for AI agents.",
    versionProvider = SailVersion.class,
    mixinStandardHelpOptions = true,
    subcommands = {
      InitCommand.class,
      ClientInitCommand.class,
      HostCommand.class,
      ProjectCommand.class,
      ServerCommand.class,
      RunnerCommand.class,
      SandboxCommand.class,
      FdeCommand.class,
      LoginCommand.class,
      EnrollCommand.class,
      AgentCommand.class,
      GitCommand.class,
      MigrateCommand.class,
      UpgradeCommand.class,
      GatewayCommand.class,
      SessionCommand.class,
      TracesCommand.class,
      PtyHostCommand.class,
      PtyChildCommand.class,
      PtySelfTestCommand.class,
      HeliosSelfTestCommand.class,
      DialCommand.class,
      CompanyCommand.class,
    })
public final class Sail implements Runnable {

  @Override
  public void run() {
    Banner.printBranding(System.out, Ansi.AUTO);
    System.out.println();
    CommandLine.usage(this, System.out);
  }
}
