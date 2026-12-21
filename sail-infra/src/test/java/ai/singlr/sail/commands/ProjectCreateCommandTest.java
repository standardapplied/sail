/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.RuntimeCatalog;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.ProjectCatalog;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.gen.ServicePresets;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;
import picocli.CommandLine.Help.Ansi;

class ProjectCreateCommandTest {

  @TempDir Path dir;
  private PrintStream originalOut;
  private final ByteArrayOutputStream asked = new ByteArrayOutputStream();

  @BeforeEach
  void captureTheConsole() {
    originalOut = System.out;
    System.setOut(new PrintStream(asked, true, StandardCharsets.UTF_8));
  }

  @AfterEach
  void restoreTheConsole() {
    ConsoleStub.restore();
    System.setOut(originalOut);
  }

  private ProjectDefinition.Agent answering(String answers) {
    ConsoleStub.answering(answers, true);
    return ProjectCreateCommand.promptAgent(
        new PrintStream(asked, true, StandardCharsets.UTF_8), Ansi.OFF);
  }

  @Test
  void thePromptsNameExactlyTheHarnessesSailKnows() {
    assertEquals(
        "Agent type (claude-code/codex/antigravity/none)", ProjectCreateCommand.agentTypePrompt());
    assertEquals(
        "Agent CLI name (claude-code/codex/antigravity)", ProjectCreateCommand.agentCliPrompt());
  }

  @Test
  void anEmptyAnswerTakesTheDefaultHarnessWhichThePromptOffers() {
    var agent = answering("\nn\n");

    assertEquals(Harnesses.DEFAULT.yamlName(), agent.type());
    assertNull(agent.install(), "no additional harness was asked for");
    assertTrue(
        asked
            .toString(StandardCharsets.UTF_8)
            .startsWith("  Agent type (claude-code/codex/antigravity/none) [claude-code]: "),
        asked.toString(StandardCharsets.UTF_8));
  }

  @Test
  void aProjectThatWantsNoAgentGetsNoAgentBlock() {
    assertNull(answering("none\n"));
    assertNull(answering("NONE\n"));
  }

  @Test
  void theHarnessesToInstallBesideTheFirstAreAskedForByName() {
    var agent = answering("codex\ny\n\nclaude-code\ny\ncodex\nn\n");

    assertEquals("codex", agent.type());
    assertEquals(
        List.of("codex", "claude-code"),
        agent.install(),
        "the project's own harness leads, and naming it again adds nothing");
    assertTrue(
        asked
            .toString(StandardCharsets.UTF_8)
            .contains("  Agent CLI name (claude-code/codex/antigravity): "));
  }

  private Map<String, ProjectDefinition.Process> app(
      String answers, List<ProjectDefinition.Repo> repos) {
    ConsoleStub.answering(answers, true);
    return ProjectCreateCommand.promptApp(
        new PrintStream(asked, true, StandardCharsets.UTF_8), Ansi.OFF, repos);
  }

  @Test
  void anAppIsAskedForAndRunsFromTheFirstRepo() {
    var repo = List.of(new ProjectDefinition.Repo("https://github.com/acme/web.git", "web", null));

    assertEquals(
        Map.of("app", new ProjectDefinition.Process("npm run dev", "web", 8080, Map.of())),
        app("npm run dev\n\n", repo));
    assertTrue(
        asked
            .toString(StandardCharsets.UTF_8)
            .contains("  Command that starts it (blank to skip): "),
        asked.toString(StandardCharsets.UTF_8));
    assertEquals(
        Map.of("app", new ProjectDefinition.Process("mvn spring-boot:run", null, 9090, Map.of())),
        app("mvn spring-boot:run\n9090\n", null));
    assertNull(app("\n", repo), "a blank command skips the app");
  }

  private ProjectDefinition created(String stdin, String... args) throws Exception {
    var command =
        new ProjectCreateCommand(
            () -> new ByteArrayInputStream(stdin.getBytes(StandardCharsets.UTF_8)),
            () -> false,
            mutations(),
            new ScriptedShellExecutor().onOk("incus list --format json", "[]"));
    new CommandLine(command).parseArgs(args);
    return command.definition(new PrintStream(asked, true, StandardCharsets.UTF_8), Ansi.OFF);
  }

  @Test
  void flagsMakeTheDefinitionAndEverySectionTheyLeaveTakesItsDefault() throws Exception {
    assertEquals(
        TestDefinitions.yaml(
            """
            name: acme
            resources: {cpu: 2, memory: 8GB, disk: 50GB}
            image: ubuntu/24.04
            agent: {type: claude-code, auto_branch: true, branch_prefix: agent/}
            """),
        created("", "acme"));
    assertEquals(
        TestDefinitions.yaml(
            """
            name: acme
            description: Storefront
            resources: {cpu: 4, memory: 16GB, disk: 100GB}
            image: debian/12
            runtimes: {jdk: 26, node: "24", maven: 3.9.14}
            repos:
              - {url: "https://github.com/acme/web.git", path: web}
            services:
              postgres:
                image: postgres:17
                ports: [5432]
                environment: {POSTGRES_DB: app, POSTGRES_USER: dev, POSTGRES_PASSWORD: dev}
                volumes: ["pgdata:/var/lib/postgresql/data"]
              redis: {image: "redis:7", ports: [6379]}
            """),
        created(
            "",
            "acme",
            "--description",
            "Storefront",
            "--cpu",
            "4",
            "--memory",
            "16",
            "--disk",
            "100GB",
            "--image",
            "debian/12",
            "--runtime",
            "jdk=26",
            "--runtime",
            "node=24",
            "--runtime",
            "maven=3.9.14",
            "--repo",
            "https://github.com/acme/web.git",
            "--service",
            "postgres:17",
            "--service",
            "redis",
            "--agent",
            "none"));
  }

  @Test
  void runtimeFlagsKeepOrderAndRefuseUnknownMissingVersionOrDuplicate() throws Exception {
    var withRuntimes = created("", "acme", "--runtime", "bun=1.3.3", "--runtime", "jdk=26");

    assertEquals(List.of("bun", "jdk"), List.copyOf(withRuntimes.runtimes().entries().keySet()));
    assertEquals(
        RuntimeCatalog.recipe("bun", "1.3.3"), withRuntimes.runtimes().entries().get("bun"));
    assertEquals(RuntimeCatalog.recipe("jdk", "26"), withRuntimes.runtimes().entries().get("jdk"));
    assertNull(created("", "acme").runtimes(), "no --runtime means no runtimes section");

    assertEquals(
        "'rust' is not in the runtime catalog. Available: jdk, maven, node, bun, sail-office.",
        assertThrows(
                IllegalArgumentException.class, () -> created("", "acme", "--runtime", "rust=1.80"))
            .getMessage());
    assertEquals(
        "jdk needs a version: pass jdk=<version>.",
        assertThrows(IllegalArgumentException.class, () -> created("", "acme", "--runtime", "jdk"))
            .getMessage());
    assertEquals(
        "Runtime 'jdk' was given more than once.",
        assertThrows(
                IllegalArgumentException.class,
                () -> created("", "acme", "--runtime", "jdk=25", "--runtime", "jdk=26"))
            .getMessage());
  }

  @Test
  void flagsWithNoNameAndAPresetSailDoesNotKnowAreRefused() {
    assertEquals(
        "Name the project to create, or pass its definition with --definition -.",
        assertThrows(IllegalArgumentException.class, () -> created("")).getMessage());
    assertEquals(
        "'mysql' is not a service preset. The presets are: "
            + String.join(
                ", ", ServicePresets.all().stream().map(ServicePresets.Preset::key).toList())
            + ".",
        assertThrows(
                IllegalArgumentException.class, () -> created("", "acme", "--service", "mysql"))
            .getMessage());
  }

  @Test
  void aDefinitionFromStdinIsTheWholeDefinitionAndNamesTheProject() throws Exception {
    var document = "{\"name\": \"acme\", \"description\": \"Storefront\"}";

    assertEquals(
        TestDefinitions.described("acme", "Storefront"), created(document, "--definition", "-"));
    assertEquals(
        TestDefinitions.described("acme", "Storefront"),
        created(document, "acme", "--definition", "-"));
    assertEquals(
        "The definition names project 'acme', not 'beta'. Name the one it names, or none.",
        assertThrows(
                IllegalArgumentException.class,
                () -> created(document, "beta", "--definition", "-"))
            .getMessage());
    assertEquals(
        "--definition carries the whole definition: drop the section flags, or the definition.",
        assertThrows(
                IllegalArgumentException.class,
                () -> created(document, "--definition", "-", "--cpu", "4"))
            .getMessage());
    assertEquals(
        "--definition reads the definition from stdin: pass --definition -.",
        assertThrows(
                IllegalArgumentException.class, () -> created(document, "--definition", "x.json"))
            .getMessage());
  }

  @Test
  void aCreatedProjectIsInTheCatalogAndASecondOfItsNameIsRefused() {
    var mutations = mutations();

    var first = create(mutations, "acme", "--image", "x/1", "--json");
    var second = create(mutations, "acme", "--image", "x/2");

    assertEquals(0, first.exit(), first.err());
    assertEquals(
        ProjectDefinitionJson.write(mutations.catalog().read("acme").orElseThrow()) + "\n",
        first.out());
    assertEquals("x/1", mutations.catalog().read("acme").orElseThrow().image());
    assertEquals(new CommandRun(1, "", "  ✗ A project named acme already exists.\n"), second);
    assertEquals("x/1", mutations.catalog().read("acme").orElseThrow().image());
  }

  @Test
  void aDryRunPrintsTheDefinitionAndCreatesNothing() {
    var mutations = mutations();

    var run = create(mutations, "acme", "--cpu", "4", "--dry-run");

    assertEquals(0, run.exit(), run.err());
    assertEquals(
        4, ProjectDefinitionJson.read(run.out().strip()).resources().cpu(), "what it would write");
    assertTrue(mutations.catalog().read("acme").isEmpty());
  }

  private static CommandRun create(ProjectMutations mutations, String... args) {
    return createBeside(mutations, "[]", args);
  }

  private static CommandRun createBeside(
      ProjectMutations mutations, String instances, String... args) {
    return CommandRun.of(
        new ProjectCreateCommand(
            () -> new ByteArrayInputStream(new byte[0]),
            () -> false,
            mutations,
            new ScriptedShellExecutor().onOk("incus list ^", instances)),
        args);
  }

  @Test
  void aProjectTakesNeitherATemplatesNameNorTheInstanceOfAWorkspace() {
    var mutations = mutations();
    var workspace =
        """
        [{"name": "acme-fix", "status": "Running",
          "config": {"user.sail.project": "acme", "user.sail.workspace": "fix"}}]
        """;

    var template = create(mutations, "acme--tmpl", "--image", "x/1");
    var taken = createBeside(mutations, workspace, "acme-fix", "--image", "x/1");

    assertEquals(
        new CommandRun(
            1,
            "",
            "  ✗ Invalid project name: 'acme--tmpl'. A name ending '--tmpl' is kept for a project's"
                + " template; give the project another name.\n"),
        template);
    assertEquals(
        new CommandRun(
            1,
            "",
            "  ✗ Project acme-fix cannot take instance acme-fix: it is workspace fix of project"
                + " acme. Delete the workspace (sudo sail project workspace delete acme fix) or give"
                + " the project another name; the workspace itself is reached with sail project"
                + " workspace shell acme fix.\n"),
        taken);
    assertTrue(mutations.catalog().read("acme-fix").isEmpty());
    assertTrue(mutations.catalog().read("acme--tmpl").isEmpty());
  }

  private ProjectMutations mutations() {
    return new ProjectMutations(
        new ProjectCatalog(dir.resolve("sail.db")),
        () -> new Actor("uday", Role.ADMIN, Actor.Lane.CLI));
  }
}
