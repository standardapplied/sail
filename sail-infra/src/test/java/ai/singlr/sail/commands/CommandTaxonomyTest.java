/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Sail;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.Test;
import picocli.CommandLine;

class CommandTaxonomyTest {

  @Test
  void noFlagThatIsOnByDefaultLacksTheSpellingThatTurnsItOff() {
    var unspellable = new ArrayList<String>();
    collectUnspellableFlags(new CommandLine(new Sail()), unspellable);

    assertEquals(List.of(), unspellable);
  }

  /**
   * A boolean option true by default that is not negatable is toggled off by naming it, so the flag
   * does the opposite of what it says.
   */
  private static void collectUnspellableFlags(CommandLine command, List<String> found) {
    for (var option : command.getCommandSpec().options()) {
      var type = option.type();
      if ((type == boolean.class || type == Boolean.class)
          && "true".equals(option.defaultValue())
          && !option.negatable()) {
        found.add(command.getCommandSpec().qualifiedName() + " " + option.longestName());
      }
    }
    command.getSubcommands().values().stream()
        .distinct()
        .forEach(sub -> collectUnspellableFlags(sub, found));
  }

  @Test
  void rootCommandsAreWorkflowGroups() {
    var command = new CommandLine(new Sail());

    var userFacing =
        command.getSubcommands().keySet().stream()
            .filter(name -> !name.startsWith("_"))
            .collect(java.util.stream.Collectors.toSet());
    assertEquals(
        Set.of(
            "init", "client", "host", "git", "project", "server", "runner", "fde", "login",
            "enroll", "session", "sandbox", "agent", "company", "traces", "migrate", "upgrade"),
        userFacing);
  }

  @Test
  void projectCommandsOwnCatalogTemplatesWorkspacesAndFiles() {
    var project = new CommandLine(new ProjectCommand());

    assertTrue(
        project
            .getSubcommands()
            .keySet()
            .containsAll(
                Set.of(
                    "create",
                    "list",
                    "config",
                    "resources",
                    "rename",
                    "destroy",
                    "files",
                    "skills",
                    "template",
                    "workspace")));
  }

  @Test
  void agentCommandsExposeLogin() {
    var agent = new CommandLine(new AgentCommand());

    assertTrue(agent.getSubcommands().keySet().contains("login"));
  }

  @Test
  void companyCommandsExposeScopedActions() {
    var company = new CommandLine(new CompanyCommand());

    assertEquals(
        Set.of(
            "channels",
            "threads",
            "thread",
            "tasks",
            "inbox",
            "connectors",
            "connector",
            "artifact",
            "widget",
            "knowledge",
            "spawn",
            "post",
            "task",
            "ask"),
        company.getSubcommands().keySet());
  }

  @Test
  void oldProjectRootVerbsAreNotRootCommands() {
    var command = new CommandLine(new Sail());

    for (var oldRoot :
        Set.of(
            "up",
            "down",
            "switch",
            "ps",
            "logs",
            "snap",
            "snaps",
            "snaps-prune",
            "restore",
            "exec",
            "shell",
            "connect",
            "dispatch",
            "run",
            "spec",
            "events",
            "sync",
            "conflicts",
            "join")) {
      assertFalse(command.getSubcommands().containsKey(oldRoot), oldRoot);
    }
  }
}
