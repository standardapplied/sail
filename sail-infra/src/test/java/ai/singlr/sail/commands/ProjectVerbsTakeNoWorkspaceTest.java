/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Sail;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;
import picocli.CommandLine;

/**
 * Every verb that addresses a container by a project's name passes through the one guard, {@code
 * ContainerManager.queryState} or {@code queryInfo} or {@code BoxInstances.requireNotTakenFor} (or
 * {@code ProjectResourceReconciler.onThisBox}).
 */
class ProjectVerbsTakeNoWorkspaceTest {

  /** Each verb, by its class, and the guard it passes through. */
  private static final Map<Class<?>, String> VERBS =
      Map.ofEntries(
          Map.entry(ProjectRenameCommand.class, "queryState("),
          Map.entry(ProjectResourcesSetCommand.class, "ProjectResourceReconciler.onThisBox("),
          Map.entry(ProjectConfigShowCommand.class, "queryInfo("),
          Map.entry(ProjectDestroyCommand.class, "requireNotTakenFor("),
          Map.entry(ProjectCreateCommand.class, "requireNotTakenFor("));

  private static final String WORKSPACE =
      "{\"name\": \"acme-fix\", \"status\": \"Running\", \"type\": \"container\", \"config\":"
          + " {\"user.sail.project\": \"acme\", \"user.sail.workspace\": \"fix\","
          + " \"user.sail.ready\": \"1\"}}";
  private static final String INCOMPLETE =
      "{\"name\": \"acme-half\", \"status\": \"Running\", \"type\": \"container\", \"config\":"
          + " {\"user.sail.project\": \"acme\", \"user.sail.workspace\": \"half\"}}";
  private static final String TEMPLATE =
      "{\"name\": \"acme--tmpl\", \"status\": \"Stopped\", \"type\": \"container\","
          + " \"config\": {\"user.sail.template.of\": \"acme\"}}";
  private static final String PROJECT =
      "{\"name\": \"acme\", \"status\": \"Running\", \"type\": \"container\", \"config\": {}}";

  /** This box's Incus as a verb reads it: acme's container, two workspaces and its template. */
  private static ScriptedShellExecutor incus() {
    return new ScriptedShellExecutor()
        .onOk("incus list ^acme-fix$", "[" + WORKSPACE + "]")
        .onOk("incus list ^acme-half$", "[" + INCOMPLETE + "]")
        .onOk("incus list ^acme--tmpl$", "[" + TEMPLATE + "]")
        .onOk("incus list ^acme$", "[" + PROJECT + "]")
        .onOk(
            "incus list --format json",
            "[" + String.join(",", PROJECT, WORKSPACE, INCOMPLETE, TEMPLATE) + "]");
  }

  static Stream<Arguments> verbsOnAnInstanceThatIsNoProjectsContainer() {
    var workspace = "it is workspace fix of project acme.";
    var template = "it is the template of project acme.";
    return Stream.of(
        Arguments.of(
            (Verb) shells -> new ProjectDestroyCommand(shells, () -> false),
            List.of("acme-fix", "--dry-run"),
            workspace),
        Arguments.of(
            (Verb) shells -> new ProjectDestroyCommand(shells, () -> false),
            List.of("acme--tmpl", "--dry-run"),
            template));
  }

  /** A verb made over the box's host shells. */
  interface Verb extends Function<Function<Boolean, ShellExec>, Object> {}

  @ParameterizedTest
  @MethodSource("verbsOnAnInstanceThatIsNoProjectsContainer")
  void aVerbAddressingAWorkspaceOrTheTemplateByAProjectsNameIsRefusedHavingOnlyReadIncus(
      Verb verb, List<String> args, String what) {
    var incus = incus();

    var ran = CommandRun.of(verb.apply(dryRun -> incus), args.toArray(String[]::new));

    var name = args.getFirst();
    assertEquals(1, ran.exit(), ran.err());
    assertTrue(
        ran.err().contains("Project " + name + " cannot take instance " + name + ": " + what),
        ran.err());
    assertTrue(
        incus.invocations().stream().allMatch(command -> command.startsWith("incus list ")),
        String.valueOf(incus.invocations()));
  }

  @Test
  void aDryRunReadsIncusForRealSoItNamesWhatTheRealRunWouldChange() {
    var observed = incus();
    var destroying = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));

    var destroy =
        CommandRun.of(
            new ProjectDestroyCommand(dryRun -> dryRun ? destroying : observed, () -> false),
            "acme",
            "--dry-run");

    assertEquals(0, destroy.exit(), destroy.err());
    assertEquals(
        List.of(
            "incus delete acme-fix --force",
            "incus delete acme-half --force",
            "incus delete acme--tmpl --force",
            "incus delete acme --force"),
        destroying.invocations().stream()
            .filter(command -> command.startsWith("incus delete"))
            .toList());
    assertTrue(
        observed.invocations().stream().allMatch(command -> command.startsWith("incus list ")),
        String.valueOf(observed.invocations()));
  }

  @Test
  void everyVerbThatAddressesAContainerByAProjectsNamePassesThroughTheGuard() throws IOException {
    var unguarded = new ArrayList<String>();
    for (var verb : VERBS.entrySet()) {
      var source =
          Files.readString(
              Path.of("src", "main", "java", "ai", "singlr", "sail", "commands")
                  .resolve(verb.getKey().getSimpleName() + ".java"));
      if (!source.contains(verb.getValue())) {
        unguarded.add(verb.getKey().getSimpleName());
      }
    }

    assertEquals(List.of(), unguarded);
  }

  @Test
  void everyVerbOfTheTableIsOneSailHas() {
    var reached = new ArrayList<Class<?>>();
    collect(new CommandLine(new Sail()), reached);

    for (var verb : VERBS.keySet()) {
      assertTrue(reached.contains(verb), verb.getSimpleName() + " is no verb of sail's");
    }
  }

  @Test
  void theFilesVerbAndTheApiDoorsPassThroughTheGuardToo() throws IOException {
    var root = Path.of("src", "main", "java", "ai", "singlr", "sail");
    assertTrue(
        Files.readString(root.resolve("commands").resolve("ContainerWorkspace.java"))
            .contains("queryState("));
    assertTrue(
        Files.readString(root.resolve("api").resolve("ProjectLoader.java"))
            .contains("queryState("));
  }

  private static void collect(CommandLine command, List<Class<?>> reached) {
    reached.add(command.getCommandSpec().userObject().getClass());
    for (var sub : command.getSubcommands().values()) {
      collect(sub, reached);
    }
  }
}
