/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.Banner;
import ai.singlr.sail.engine.ContainerManager;
import ai.singlr.sail.engine.ContainerManager.ContainerInfo;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ShellExecutor;
import java.util.LinkedHashMap;
import picocli.CommandLine.Command;
import picocli.CommandLine.Help.Ansi;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;

@Command(
    name = "show",
    description = "Show a project's definition and its container's live status.",
    mixinStandardHelpOptions = true)
public final class ProjectConfigShowCommand implements Runnable {

  @Parameters(index = "0", description = "Project name.")
  private String name;

  @Option(names = "--json", description = "Output in JSON format.")
  private boolean json;

  @Override
  public void run() {
    CliCommand.run(this::execute);
  }

  private void execute() throws Exception {
    NameValidator.requireValidProjectName(name);
    var config = ProjectMutations.here().readable(name);

    var shell = new ShellExecutor(false);
    var mgr = new ContainerManager(shell);
    var info = mgr.queryInfo(name);

    if (json) {
      printJson(config, info);
      return;
    }

    Banner.printBranding(System.out, Ansi.AUTO);
    Banner.printProjectConfig(config, info.state(), System.out, Ansi.AUTO);
  }

  private static void printJson(ProjectDefinition config, ContainerInfo info) {
    var map = new LinkedHashMap<String, Object>();
    map.put("name", config.name());
    map.put("definition", YamlUtil.parseMap(ProjectDefinitionJson.write(config)));
    var statusStr =
        switch (info.state()) {
          case ContainerState.Running ignored -> "running";
          case ContainerState.Stopped ignored -> "stopped";
          case ContainerState.Frozen ignored -> "frozen";
          case ContainerState.NotCreated ignored -> "not_created";
          case ContainerState.Error ignored -> "error";
        };
    map.put("container_status", statusStr);
    if (info.state() instanceof ContainerState.Running r && r.ipv4() != null) {
      map.put("container_ip", r.ipv4());
    }
    if (info.limits() != null) {
      var limits = new LinkedHashMap<String, Object>();
      if (info.limits().cpu() != null) {
        limits.put("cpu", info.limits().cpu());
      }
      if (info.limits().memory() != null) {
        limits.put("memory", info.limits().memory());
      }
      if (!limits.isEmpty()) {
        map.put("container_limits", limits);
      }
    }
    System.out.println(YamlUtil.dumpJson(map));
  }
}
