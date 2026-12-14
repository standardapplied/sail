/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.FieldsRefused;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

class ProjectDefinitionTest {

  private static final String EXAMPLE_YAML =
      """
        name: acme-health
        description: "Acme Health Platform"

        resources:
          cpu: 4
          memory: 12GB
          disk: 150GB

        image: ubuntu/24.04

        packages:
          - postgresql-client-16

        runtimes:
          jdk: 25
          node: 22
          maven: "3.9.9"

        repos:
          - url: "https://github.com/acme/backend.git"
            path: "acme-backend"
            branch: "main"
          - url: "https://github.com/acme/webapp.git"
            path: "acme-webapp"

        services:
          postgres:
            image: postgres:16
            ports: [5432]
            environment:
              POSTGRES_DB: acme
              POSTGRES_USER: dev
              POSTGRES_PASSWORD: dev
            volumes:
              - pgdata:/var/lib/postgresql/data

          meilisearch:
            image: getmeili/meilisearch:latest
            ports: [7700]

        processes:
          app:
            command: "java -jar build/app.jar"
            workdir: "."
          web:
            command: "npm run dev"
            workdir: "./webapp"

        agent:
          type: claude-code
          auto_branch: true
          branch_prefix: "sail/"
          config:
            permissions: full
        """;

  @Test
  void parsesCompleteYaml() throws Exception {
    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(EXAMPLE_YAML));

    assertEquals("acme-health", config.name());
    assertEquals("Acme Health Platform", config.description());
    assertEquals("ubuntu/24.04", config.image());

    assertEquals(4, config.resources().cpu());
    assertEquals("12GB", config.resources().memory());
    assertEquals("150GB", config.resources().disk());

    assertEquals(1, config.packages().size());
    assertEquals("postgresql-client-16", config.packages().getFirst());

    assertEquals(3, config.runtimes().entries().size());
    assertEquals("25", config.runtimes().entries().get("jdk").version());
    assertEquals("22", config.runtimes().entries().get("node").version());
    assertEquals("3.9.9", config.runtimes().entries().get("maven").version());

    assertEquals(2, config.repos().size());
    assertEquals("acme-backend", config.repos().getFirst().path());
    assertEquals("main", config.repos().getFirst().branch());
    assertEquals("acme-webapp", config.repos().get(1).path());
    assertNull(config.repos().get(1).branch());

    assertEquals(2, config.services().size());
    var pg = config.services().get("postgres");
    assertEquals("postgres:16", pg.image());
    assertEquals(5432, pg.ports().getFirst());
    assertEquals("acme", pg.environment().get("POSTGRES_DB"));

    assertEquals(2, config.processes().size());
    assertEquals("java -jar build/app.jar", config.processes().get("app").command());
    assertEquals("./webapp", config.processes().get("web").workdir());

    assertEquals("claude-code", config.agent().type());
    assertTrue(config.agent().autoBranch());
    assertEquals("sail/", config.agent().branchPrefix());
    assertEquals("full", config.agent().config().get("permissions"));
  }

  @Test
  void repoFromMapRejectsUrlThatLooksLikeAGitOption() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Repo.fromMap(
                    java.util.Map.of("url", "--upload-pack=touch /tmp/pwned", "path", "evil")));
    assertTrue(ex.getMessage().contains("repos[].url"));
  }

  @Test
  void repoFromMapRejectsUrlWithoutKnownScheme() {
    assertThrows(
        IllegalArgumentException.class,
        () -> ProjectDefinition.Repo.fromMap(java.util.Map.of("url", "not-a-url", "path", "x")));
  }

  @Test
  void aRepoIsClonedOverHttpsAndAnSshUrlIsRefusedNamingItsHttpsForm() {
    var https =
        ProjectDefinition.Repo.fromMap(
            Map.of("url", "https://github.com/acme/backend.git", "path", "backend"));
    assertEquals("https://github.com/acme/backend.git", https.url());

    assertEquals(
        "repos[].url 'git@github.com:acme/backend.git' is not an https URL: sail clones over https"
            + " with the box's forge token. Use https://github.com/acme/backend.git.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    ProjectDefinition.Repo.fromMap(
                        Map.of("url", "git@github.com:acme/backend.git", "path", "backend")))
            .getMessage());
    assertEquals(
        "repos[].url 'ssh://git@git.acme.dev:2222/org/api.git' is not an https URL: sail clones"
            + " over https with the box's forge token. Use https://git.acme.dev/org/api.git.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    ProjectDefinition.Repo.fromMap(
                        Map.of("url", "ssh://git@git.acme.dev:2222/org/api.git", "path", "api")))
            .getMessage());
    assertEquals(
        "repos[].url 'git://example.com/x.git' is not an https URL: sail clones over https with"
            + " the box's forge token. Use the repository's https URL.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    ProjectDefinition.Repo.fromMap(
                        Map.of("url", "git://example.com/x.git", "path", "x")))
            .getMessage());
  }

  @Test
  void resourcesFromMapThrowsOnMissingCpu() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Resources.fromMap(
                    java.util.Map.of("memory", "8GB", "disk", "50GB")));
    assertTrue(ex.getMessage().contains("resources.cpu"));
  }

  @Test
  void resourcesFromMapThrowsOnMissingMemory() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () -> ProjectDefinition.Resources.fromMap(java.util.Map.of("cpu", 4, "disk", "50GB")));
    assertTrue(ex.getMessage().contains("resources.memory"));
  }

  @Test
  void runtimesDefaultsToEmptyWhenMissing() {
    var runtimes = ProjectDefinition.Runtimes.fromMap(java.util.Map.of());
    assertTrue(runtimes.isEmpty());
    assertEquals(Map.of(), runtimes.entries());
  }

  @Test
  void runtimesFromMapExpandsLegacyScalarEntries() {
    var runtimes = ProjectDefinition.Runtimes.fromMap(java.util.Map.of("jdk", 25));
    assertEquals(List.of("jdk"), List.copyOf(runtimes.entries().keySet()));
    assertEquals(RuntimeCatalog.recipe("jdk", "25"), runtimes.entries().get("jdk"));
  }

  @Test
  void runtimesFromMapExpandsLegacyMaven() {
    var runtimes =
        ProjectDefinition.Runtimes.fromMap(java.util.Map.of("jdk", 25, "maven", "3.9.9"));
    assertEquals(RuntimeCatalog.recipe("maven", "3.9.9"), runtimes.entries().get("maven"));
  }

  @Test
  void repoFromMapThrowsOnMissingUrl() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () -> ProjectDefinition.Repo.fromMap(java.util.Map.of("path", "my-repo")));
    assertTrue(ex.getMessage().contains("repos[].url"));
  }

  @Test
  void repoFromMapThrowsOnMissingPath() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Repo.fromMap(
                    java.util.Map.of("url", "https://github.com/foo/bar")));
    assertTrue(ex.getMessage().contains("repos[].path"));
  }

  @Test
  void repoFromMapRejectsPathTraversal() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Repo.fromMap(
                    java.util.Map.of(
                        "url", "https://github.com/foo/bar", "path", "../../etc/passwd")));
    assertTrue(ex.getMessage().contains("repos[].path"));
  }

  @Test
  void repoFromMapRejectsInvalidBranch() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Repo.fromMap(
                    java.util.Map.of(
                        "url",
                        "https://github.com/foo/bar",
                        "path",
                        "app",
                        "branch",
                        "../escape")));
    assertTrue(ex.getMessage().contains("repos[].branch"));
  }

  @Test
  void runtimesFromMapRejectsInvalidMavenVersion() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Runtimes.fromMap(
                    java.util.Map.of("jdk", 25, "maven", "3.9.9$(evil)")));
    assertTrue(ex.getMessage().contains("runtimes.maven"));
  }

  @Test
  void aJdkVersionBelowOneIsRefusedRatherThanDroppedOnTheNextWrite() {
    for (var jdk : List.of(0, -3)) {
      assertEquals(
          "runtimes.jdk must be a JDK major version such as 25, got: " + jdk,
          assertThrows(
                  IllegalArgumentException.class,
                  () -> ProjectDefinition.Runtimes.fromMap(Map.of("jdk", jdk)))
              .getMessage());
    }
  }

  @Test
  void runtimesFromMapRejectsInvalidNodeVersion() {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                ProjectDefinition.Runtimes.fromMap(
                    java.util.Map.of("jdk", 25, "node", "22; rm -rf /")));
    assertTrue(ex.getMessage().contains("runtimes.node"));
  }

  @Test
  void serviceEnvironmentConvertsBooleanAndNumberValues() {
    var envMap = new LinkedHashMap<String, Object>();
    envMap.put("MEILI_ENV", "development");
    envMap.put("MEILI_NO_ANALYTICS", true);
    envMap.put("POOL_SIZE", 10);
    var serviceMap =
        java.util.Map.<String, Object>of("image", "meilisearch:latest", "environment", envMap);

    var service = ProjectDefinition.Service.fromMap("meilisearch", serviceMap);

    assertEquals("development", service.environment().get("MEILI_ENV"));
    assertEquals("true", service.environment().get("MEILI_NO_ANALYTICS"));
    assertEquals("10", service.environment().get("POOL_SIZE"));
  }

  @Test
  void runtimesNodePreservesDoubleVersion() {
    var runtimes = ProjectDefinition.Runtimes.fromMap(java.util.Map.of("jdk", 25, "node", 22.4));
    assertEquals("22.4", runtimes.entries().get("node").version());
  }

  @Test
  void runtimesNodeWholeDoubleBecomesInteger() {
    var runtimes = ProjectDefinition.Runtimes.fromMap(java.util.Map.of("jdk", 25, "node", 22.0));
    assertEquals("22", runtimes.entries().get("node").version());
  }

  @Test
  void runtimesNodeStringVersionWithMultipleDots() {
    var runtimes =
        ProjectDefinition.Runtimes.fromMap(java.util.Map.of("jdk", 25, "node", "24.13.1"));
    assertEquals("24.13.1", runtimes.entries().get("node").version());
  }

  @Test
  void repoPathsReturnsAbsolutePathsForEachRepo() throws Exception {
    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(EXAMPLE_YAML));

    var paths = config.repoPaths();

    assertEquals(2, paths.size());
    assertEquals("/home/dev/workspace/acme-backend", paths.get(0));
    assertEquals("/home/dev/workspace/acme-webapp", paths.get(1));
  }

  @Test
  void repoPathsReturnsWorkspaceRootWhenNoRepos() throws Exception {
    var config = ProjectDefinition.fromMap(YamlUtil.parseMap("name: test"));

    var paths = config.repoPaths();

    assertEquals(1, paths.size());
    assertEquals("/home/dev/workspace", paths.getFirst());
  }

  @Test
  void retiredKeysAreAcceptedAndIgnoredWithOneStderrLine() {
    var yaml =
        """
        name: legacy-app
        agent:
          type: claude-code
          guardrails:
            max_duration: 4h
          notifications:
            url: https://ntfy.sh/test
          member:
            agent: codex
          budget:
            tokens: 1000
        pipeline:
          max_iterations: 3
        """;
    var captured = new java.io.ByteArrayOutputStream();
    var saved = System.err;
    ProjectDefinition parsed;
    try {
      System.setErr(
          new java.io.PrintStream(captured, true, java.nio.charset.StandardCharsets.UTF_8));
      parsed = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));
    } finally {
      System.setErr(saved);
    }

    assertEquals("legacy-app", parsed.name());
    assertEquals("claude-code", parsed.agent().type());
    assertFalse(parsed.toMap().containsKey("pipeline"));
    var err = captured.toString(java.nio.charset.StandardCharsets.UTF_8).strip();
    assertEquals(1, err.lines().count(), err);
    assertTrue(err.contains("legacy-app"), err);
    assertTrue(err.contains("pipeline"), err);
    assertTrue(err.contains("agent.guardrails"), err);
    assertTrue(err.contains("agent.notifications"), err);
    assertTrue(err.contains("agent.member"), err);
    assertTrue(err.contains("agent.budget"), err);
  }

  @Test
  void handlesMinimalYaml() throws Exception {
    var minimal =
        """
            name: simple-project
            description: "Just a name and description"
            """;

    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(minimal));

    assertEquals("simple-project", config.name());
    assertNull(config.resources());
    assertNull(config.repos());
    assertNull(config.services());
    assertNull(config.agent());
  }

  @Test
  void toMapRoundTripsCompleteConfig() throws Exception {
    var original = ProjectDefinition.fromMap(YamlUtil.parseMap(EXAMPLE_YAML));
    var map = original.toMap();
    var roundTripped = ProjectDefinition.fromMap(map);

    assertEquals(original.name(), roundTripped.name());
    assertEquals(original.description(), roundTripped.description());
    assertEquals(original.resources().cpu(), roundTripped.resources().cpu());
    assertEquals(original.resources().memory(), roundTripped.resources().memory());
    assertEquals(original.resources().disk(), roundTripped.resources().disk());
    assertEquals(original.image(), roundTripped.image());
    assertEquals(original.packages(), roundTripped.packages());
    assertEquals(original.runtimes(), roundTripped.runtimes());
    assertEquals(original.repos().size(), roundTripped.repos().size());
    assertEquals(original.repos().getFirst().url(), roundTripped.repos().getFirst().url());
    assertEquals(original.repos().getFirst().branch(), roundTripped.repos().getFirst().branch());
    assertEquals(original.services().size(), roundTripped.services().size());
    assertEquals(
        original.services().get("postgres").image(),
        roundTripped.services().get("postgres").image());
    assertEquals(original.processes().size(), roundTripped.processes().size());
    assertEquals(original.agent().type(), roundTripped.agent().type());
    assertEquals(original.agent().autoBranch(), roundTripped.agent().autoBranch());
    assertEquals(original, roundTripped, "every section round-trips");
  }

  @Test
  void toMapOmitsNullFields() throws Exception {
    var minimal = ProjectDefinition.fromMap(YamlUtil.parseMap("name: test"));
    var map = minimal.toMap();

    assertEquals("test", map.get("name"));
    assertFalse(map.containsKey("resources"));
    assertFalse(map.containsKey("runtimes"));
    assertFalse(map.containsKey("repos"));
    assertFalse(map.containsKey("services"));
    assertFalse(map.containsKey("agent"));
    assertFalse(map.containsKey("pipeline"));
  }

  @Test
  void toMapPreservesServiceEnvironment() throws Exception {
    var original = ProjectDefinition.fromMap(YamlUtil.parseMap(EXAMPLE_YAML));
    var map = original.toMap();
    @SuppressWarnings("unchecked")
    var services = (java.util.Map<String, Object>) map.get("services");
    @SuppressWarnings("unchecked")
    var pg = (java.util.Map<String, Object>) services.get("postgres");
    @SuppressWarnings("unchecked")
    var env = (java.util.Map<String, String>) pg.get("environment");

    assertEquals("acme", env.get("POSTGRES_DB"));
    assertEquals("dev", env.get("POSTGRES_USER"));
  }

  private static String refusal(String yaml) {
    return assertThrows(
            IllegalArgumentException.class,
            () -> ProjectDefinition.fromMap(YamlUtil.parseMap(yaml)))
        .getMessage();
  }

  @Test
  void aNameRefusedIsSaidUnderTheName() {
    var invalid =
        assertThrows(
            FieldsRefused.class,
            () -> ProjectDefinition.fromMap(YamlUtil.parseMap("name: Bad_Name\n")));
    var missing =
        assertThrows(
            FieldsRefused.class,
            () -> ProjectDefinition.fromMap(YamlUtil.parseMap("description: Shop\n")));

    assertEquals(
        "Invalid project name: 'Bad_Name'. Must match [a-z0-9][a-z0-9-]*, max 63 characters.",
        invalid.getMessage());
    assertEquals(Map.of("name", invalid.getMessage()), invalid.fields());
    assertEquals(Map.of("name", "name is required: the project's name."), missing.fields());
  }

  @Test
  void twoRepositoriesClonedToOnePathAreReadButRefusedWhereTheyAreWrittenNamingEachRow() {
    var yaml =
        "name: acme\nrepos:\n"
            + "  - url: https://github.com/acme/app.git\n    path: app\n"
            + "  - url: https://github.com/acme/docs.git\n    path: docs\n"
            + "  - url: https://github.com/acme/web.git\n    path: app/\n"
            + "  - url: https://github.com/acme/notes.git\n    path: docs\n";
    var read = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));

    var refused = assertThrows(FieldsRefused.class, () -> ProjectDefinitionJson.validated(read));
    var section =
        assertThrows(
            FieldsRefused.class,
            () ->
                ProjectDefinitionJson.withSection(
                    TestDefinitions.yaml("name: acme\n"),
                    ProjectDefinition.Section.REPOS,
                    ProjectDefinitionJson.section(read, ProjectDefinition.Section.REPOS)));

    assertEquals(4, read.repos().size());
    assertEquals(refused.fields(), section.fields());

    var app = "More than one repository is cloned to app: give each its own path.";
    var docs = "More than one repository is cloned to docs: give each its own path.";
    assertEquals(app + " " + docs, refused.getMessage());
    assertEquals(
        List.of(
            Map.entry("repos[0].path", app),
            Map.entry("repos[2].path", app),
            Map.entry("repos[1].path", docs),
            Map.entry("repos[3].path", docs)),
        List.copyOf(refused.fields().entrySet()));
  }

  @Test
  void aRepositoryListedBeforeTheOneHoldingItIsRefusedNamingBothRowsAndANestInOrderIsKept() {
    var inner = "  - url: https://github.com/acme/web.git\n    path: app/web\n";
    var outer = "  - url: https://github.com/acme/app.git\n    path: app\n";
    var apart = "  - url: https://github.com/acme/application.git\n    path: application\n";
    var sentence = "app/web is listed before app, which holds it: list app first.";

    var refused =
        assertThrows(
            FieldsRefused.class,
            () ->
                ProjectDefinitionJson.validated(
                    TestDefinitions.yaml("name: acme\nrepos:\n" + apart + inner + outer)));
    var nest =
        ProjectDefinitionJson.validated(
            TestDefinitions.yaml("name: acme\nrepos:\n" + apart + outer + inner));

    assertEquals(sentence, refused.getMessage());
    assertEquals(Map.of("repos[1].path", sentence, "repos[2].path", sentence), refused.fields());
    assertEquals(
        List.of("application", "app", "app/web"),
        nest.repos().stream().map(ProjectDefinition.Repo::path).toList());
  }

  @Test
  void aRepoMayBeMarkedAsAGitHubHostAndNothingElse() {
    var yaml =
        "name: acme\nrepos:\n  - url: https://git.example.com/org/api.git\n    path: api\n"
            + "    forge: github\n  - url: https://gitlab.com/org/web.git\n    path: web\n";

    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));

    assertEquals("github", config.repos().getFirst().forge());
    assertNull(config.repos().getLast().forge());
    assertEquals(config, ProjectDefinition.fromMap(config.toMap()), "forge round-trips");
    assertEquals(
        "repos[].forge must be 'github' when set, got: gitlab",
        refusal(yaml.replace("forge: github", "forge: gitlab")));
    assertEquals(
        "repos[].forge must be text.", refusal(yaml.replace("forge: github", "forge: [a]")));
  }

  @Test
  void anAgentSectionLeavingOutItsFlagsMeansWhatProjectCreateWrites() {
    var agent =
        ProjectDefinition.fromMap(YamlUtil.parseMap("name: acme\nagent:\n  type: claude-code\n"))
            .agent();

    assertEquals(ProjectDefinition.Agent.created("claude-code", null), agent);
    assertTrue(agent.autoBranch());
    assertEquals("agent/", agent.branchPrefix());
  }

  @Test
  void anAgentSectionsExplicitFlagsAreKept() {
    var agent =
        ProjectDefinition.fromMap(
                YamlUtil.parseMap(
                    """
                    name: acme
                    agent:
                      type: claude-code
                      auto_branch: false
                      branch_prefix: "feat/"
                    """))
            .agent();

    assertFalse(agent.autoBranch());
    assertEquals("feat/", agent.branchPrefix());
  }

  @Test
  void aDefinitionNamingAutoSnapshotIsRefusedLikeAnyKeyAgentDoesNotHave() {
    assertEquals(
        "agent.auto_snapshot is not a key of agent. Its keys are: type, auto_branch,"
            + " branch_prefix, install, config.",
        refusal("name: acme\nagent:\n  type: claude-code\n  auto_snapshot: true\n"));
  }

  @Test
  void installsFallBackToTheAgentType() {
    var none = new ProjectDefinition.Agent(null, false, null, null, null);
    var empty = new ProjectDefinition.Agent("codex", false, null, List.of(), null);

    assertEquals(List.of(), none.installs());
    assertEquals(List.of("codex"), empty.installs());
  }

  private static ProjectDefinition withProcesses(String processes) {
    return ProjectDefinition.fromMap(
        YamlUtil.parseMap(
            "name: acme\nservices:\n  postgres:\n    image: postgres:16\n    ports: [5432]\nprocesses:\n"
                + processes));
  }

  private static String processRefusal(String processes) {
    return assertThrows(IllegalArgumentException.class, () -> withProcesses(processes))
        .getMessage();
  }

  @Test
  void aProcessDeclaresTheCommandItsWorkdirThePortItListensOnAndItsEnvironment() {
    var config =
        withProcesses(
            """
              web:
                command: npm run dev
                workdir: app/web
                port: 3000
                env:
                  NODE_ENV: development
                  WORKERS: 2
              worker:
                command: node worker.js
            """);

    var web = config.processes().get("web");
    assertEquals(
        new ProjectDefinition.Process(
            "npm run dev", "app/web", 3000, Map.of("NODE_ENV", "development", "WORKERS", "2")),
        web);
    assertEquals(
        new ProjectDefinition.Process("node worker.js", null, null, Map.of()),
        config.processes().get("worker"));
    assertEquals(config, ProjectDefinition.fromMap(config.toMap()), "it survives a round trip");
    assertEquals(Map.of("command", "node worker.js"), config.processes().get("worker").toMap());
  }

  @Test
  void aWorkdirIsAPathUnderTheWorkspaceWithOrWithoutDotSlash() {
    assertEquals("", ProjectDefinition.Process.inWorkspace("."));
    assertEquals("", ProjectDefinition.Process.inWorkspace("./"));
    assertEquals("webapp", ProjectDefinition.Process.inWorkspace("./webapp"));
    assertEquals("a/b", ProjectDefinition.Process.inWorkspace("././a/b"));
    assertEquals("a/b", ProjectDefinition.Process.inWorkspace("a/b"));
  }

  @Test
  void aPortIsClaimedByOneProcessOrServiceOnlyWhereADefinitionIsWrittenNotWhereItIsRead() {
    var clash = withProcesses("  web:\n    command: x\n    port: 5432\n");
    var twice =
        withProcesses(
            "  web:\n    command: x\n    port: 3000\n  admin:\n    command: y\n    port: 3000\n");
    var sound = withProcesses("  web:\n    command: x\n    port: 3000\n");

    assertEquals(
        "Port 5432 is claimed by both service 'postgres' and process 'web'. Give one of them another"
            + " port.",
        assertThrows(IllegalArgumentException.class, () -> ProjectDefinitionJson.validated(clash))
            .getMessage());
    assertEquals(
        "Port 3000 is claimed by both process 'web' and process 'admin'. Give one of them another"
            + " port.",
        assertThrows(IllegalArgumentException.class, twice::requirePortsClaimedOnce).getMessage());
    assertSame(sound, sound.requirePortsClaimedOnce());
  }

  @Test
  void aProcessThatCannotRunAsDeclaredIsRefusedNamingItsField() {
    assertEquals(
        "processes.web.command is required: the command that starts it.",
        processRefusal("  web:\n    port: 3000\n"));
    assertEquals(
        "processes.web.command is required: the command that starts it.",
        processRefusal("  web:\n    command: \"  \"\n"));
    assertEquals(
        "processes.web.port must be a whole number from 1024 to 65535, got: 80",
        processRefusal("  web:\n    command: x\n    port: 80\n"));
    assertEquals(
        "processes.web.port must be a whole number from 1024 to 65535, got: 70000",
        processRefusal("  web:\n    command: x\n    port: 70000\n"));
    assertEquals(
        "processes.web.port must be a whole number from 1024 to 65535, got: 3000a",
        processRefusal("  web:\n    command: x\n    port: 3000a\n"));
    assertEquals(
        "Invalid processes.web.workdir: '../etc'. Must match [a-zA-Z0-9][a-zA-Z0-9._/-]* with no"
            + " '..' segments.",
        processRefusal("  web:\n    command: x\n    workdir: ../etc\n"));
    assertEquals(
        "processes.web.workdir must be text when set.",
        processRefusal("  web:\n    command: x\n    workdir: 3\n"));
    assertEquals(
        "processes.web.env has the name '1X'; a name is letters, digits and _, not starting with a"
            + " digit.",
        processRefusal("  web:\n    command: x\n    env:\n      1X: a\n"));
    assertEquals(
        "processes.web.env.LIST must be a single value.",
        processRefusal("  web:\n    command: x\n    env:\n      LIST: [a, b]\n"));
    assertEquals(
        "processes.web.env must be a map of names to values.",
        processRefusal("  web:\n    command: x\n    env: [a]\n"));
    assertEquals(
        "Invalid process name: 'my app'. Must match [a-zA-Z0-9][a-zA-Z0-9._-]*, max 63 characters.",
        processRefusal("  my app:\n    command: x\n"));
  }

  @Test
  void aDefinitionHoldsItsNameAndItsSectionsAndNothingElse() {
    assertEquals(
        "git is not a key of a project definition. Its keys are: name, description, image,"
            + " resources, runtimes, repos, services, processes, packages, agent.",
        refusal("name: acme\ngit:\n  name: Ada\n"));
    assertEquals(
        "ssh is not a key of a project definition. Its keys are: name, description, image,"
            + " resources, runtimes, repos, services, processes, packages, agent.",
        refusal("name: acme\nssh:\n  user: dev\n"));
    assertEquals(
        "agent.review_pipeline is not a key of agent. Its keys are: type, auto_branch,"
            + " branch_prefix, install, config.",
        refusal("name: acme\nagent:\n  type: claude-code\n  review_pipeline: {}\n"));
    assertEquals(
        "resources.cpus is not a key of resources. Its keys are: cpu, memory, disk.",
        refusal("name: acme\nresources:\n  cpus: 4\n"));
    assertEquals("name is required: the project's name.", refusal("description: x\n"));
  }

  @Test
  void aValueOfTheWrongTypeIsRefusedNamingItsField() {
    assertEquals("resources.cpu must be a whole number.", refusal(resources("'4'", "8GB")));
    assertEquals(
        "resources.cpu is required: a whole number of cores, 1 or more.",
        refusal("name: acme\nresources:\n  memory: 8GB\n  disk: 50GB\n"));
    assertEquals(
        "resources.memory is required: a size such as \"8GB\".", refusal(resources("4", "[a]")));
    assertEquals("description must be text.", refusal("name: acme\ndescription: [a]\n"));
    assertEquals("packages[1] must be text.", refusal("name: acme\npackages: [git, 3]\n"));
    assertEquals(
        "agent.auto_branch must be true or false.",
        refusal("name: acme\nagent:\n  auto_branch: yes please\n"));
    assertEquals("services must be a block of keys.", refusal("name: acme\nservices: [a]\n"));
    assertEquals("repos[0] must be a block of keys.", refusal("name: acme\nrepos: [a]\n"));
    assertEquals(
        "services.db.ports[0] must be a whole number.",
        refusal("name: acme\nservices:\n  db:\n    image: postgres:16\n    ports: [x]\n"));
    assertEquals(
        "services.db.image is required: the image it runs.",
        refusal("name: acme\nservices:\n  db:\n    ports: [5432]\n"));
    assertEquals(
        "runtimes.node must be a version such as 24.",
        refusal("name: acme\nruntimes:\n  node: [24]\n"));
  }

  @Test
  void aSizeIncusWouldRefuseIsRefusedSayingWhatOneLooksLike() {
    for (var cpu : List.of("0", "-2", "1025", "2147483647")) {
      assertEquals(
          "resources.cpu must be a whole number of cores from 1 to 1024, such as 4; got "
              + cpu
              + ".",
          refusal(resources(cpu, "8GB")));
    }
    for (var size : List.of("banana", "0GB", "-8GB", "1.5GB", "8G", "8gb", "08GB", "8GB;x", "GB")) {
      assertEquals(
          "resources.memory must be a size such as 8GB: a whole number, 1 or more, and a unit"
              + " (MB, GB, TB, MiB, GiB, TiB); got '"
              + size
              + "'.",
          refusal(resources("4", "'" + size + "'")));
      assertEquals(
          "resources.disk must be a size such as 50GB: a whole number, 1 or more, and a unit"
              + " (MB, GB, TB, MiB, GiB, TiB); got '"
              + size
              + "'.",
          refusal("name: acme\nresources:\n  cpu: 4\n  memory: 8GB\n  disk: '" + size + "'\n"));
    }
    assertEquals(
        "resources.memory must be a size such as 8GB: a whole number, 1 or more, and a unit (MB,"
            + " GB, TB, MiB, GiB, TiB); got 'null'.",
        assertThrows(
                IllegalArgumentException.class,
                () -> new ProjectDefinition.Resources(4, null, "50GB"))
            .getMessage());
  }

  @Test
  void everySizeADefinitionHoldsTodayStillLoads() {
    var held =
        Map.of(
            "8GB", "8GB", "'16 GB'", "16GB", "32", "32GB", "512MB", "512MB", "12GiB", "12GiB",
            "2048MiB", "2048MiB", "1TB", "1TB");
    held.forEach(
        (written, read) -> {
          var resources =
              ProjectDefinition.fromMap(
                      YamlUtil.parseMap(
                          "name: acme\nresources:\n  cpu: 1024\n  memory: "
                              + written
                              + "\n  disk: "
                              + written
                              + "\n"))
                  .resources();
          assertEquals(new ProjectDefinition.Resources(1024, read, read), resources);
        });
  }

  private static String resources(String cpu, String memory) {
    return "name: acme\nresources:\n  cpu: " + cpu + "\n  memory: " + memory + "\n  disk: 50GB\n";
  }

  @Test
  void aSectionIsNamedByItsKeyAndAnyOtherNameIsRefusedListingThem() {
    for (var section : ProjectDefinition.Section.values()) {
      assertEquals(section, ProjectDefinition.Section.of(section.key()));
    }
    assertEquals(
        "'git' is not a section of a project definition. The sections are: description, image,"
            + " resources, runtimes, repos, services, processes, packages, agent.",
        assertThrows(IllegalArgumentException.class, () -> ProjectDefinition.Section.of("git"))
            .getMessage());
  }

  @Test
  void everyAgentShellAndHookRunsAsDev() {
    assertEquals("dev", ProjectDefinition.USER);
    assertEquals(
        List.of("/home/dev/workspace/acme-backend", "/home/dev/workspace/acme-webapp"),
        ProjectDefinition.fromMap(YamlUtil.parseMap(EXAMPLE_YAML)).repoPaths());
  }

  @Test
  void openRuntimesPreserveOrderKeyOrderAndRoundTrip() {
    var yaml =
        """
        name: acme
        runtimes:
          bun:
            check: bun --version
            install: |
              echo install bun
            version: 1.3.3
          ripgrep:
            apt: ripgrep
          jdk:
            apt: openjdk-21-jdk
          plain:
            install: echo hi
        """;

    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));
    var entries = config.runtimes().entries();

    assertEquals(List.of("bun", "ripgrep", "jdk", "plain"), List.copyOf(entries.keySet()));
    assertEquals(
        ProjectDefinition.Runtime.script("1.3.3", "echo install bun\n", "bun --version"),
        entries.get("bun"));
    assertEquals(ProjectDefinition.Runtime.apt("ripgrep"), entries.get("ripgrep"));
    assertEquals(ProjectDefinition.Runtime.apt("openjdk-21-jdk"), entries.get("jdk"));
    assertEquals(ProjectDefinition.Runtime.script(null, "echo hi", null), entries.get("plain"));
    assertThrows(
        UnsupportedOperationException.class,
        () -> entries.put("extra", ProjectDefinition.Runtime.apt("jq")));

    @SuppressWarnings("unchecked")
    var runtimesMap = (Map<String, Object>) config.toMap().get("runtimes");
    assertEquals(List.of("bun", "ripgrep", "jdk", "plain"), List.copyOf(runtimesMap.keySet()));
    @SuppressWarnings("unchecked")
    var bunMap = (Map<String, Object>) runtimesMap.get("bun");
    assertEquals(List.of("version", "install", "check"), List.copyOf(bunMap.keySet()));
    @SuppressWarnings("unchecked")
    var rgMap = (Map<String, Object>) runtimesMap.get("ripgrep");
    assertEquals(List.of("apt"), List.copyOf(rgMap.keySet()));
    @SuppressWarnings("unchecked")
    var plainMap = (Map<String, Object>) runtimesMap.get("plain");
    assertEquals(List.of("install"), List.copyOf(plainMap.keySet()));
    assertEquals(config, ProjectDefinition.fromMap(config.toMap()));
  }

  @Test
  void openRuntimesAcceptExactBoundsForCountScriptBytesAndCheckLength() {
    var runtimes = new LinkedHashMap<String, Object>();
    for (var i = 0; i < ProjectDefinition.Runtimes.MAX_RUNTIMES; i++) {
      runtimes.put("tool-" + i, Map.of("apt", "pkg-" + i));
    }
    var thirtyTwo = ProjectDefinition.Runtimes.fromMap(runtimes);
    assertEquals(32, thirtyTwo.entries().size());

    var exactScript = "a".repeat(ProjectDefinition.Runtimes.MAX_INSTALL_SCRIPT_BYTES);
    var exactCheck = "c".repeat(ProjectDefinition.Runtimes.MAX_CHECK_LENGTH);
    var bounded =
        ProjectDefinition.Runtimes.fromMap(
            Map.of("bun", Map.of("install", exactScript, "check", exactCheck)));
    assertEquals(exactScript, bounded.entries().get("bun").install());
    assertEquals(exactCheck, bounded.entries().get("bun").check());
  }

  @Test
  void openRuntimesRefusesEveryInvalidShapeWithExactMessages() {
    assertEquals(
        "Invalid runtime name: 'BadName'. Must match [a-z0-9][a-z0-9-]*, max 40 characters.",
        refusal("name: acme\nruntimes:\n  BadName:\n    apt: ripgrep\n"));
    assertEquals(
        "Invalid runtime name: '"
            + "a".repeat(41)
            + "'. Must match [a-z0-9][a-z0-9-]*, max 40 characters.",
        refusal("name: acme\nruntimes:\n  " + "a".repeat(41) + ":\n    apt: ripgrep\n"));
    assertEquals(
        "runtimes.bun takes apt or install.", refusal("name: acme\nruntimes:\n  bun: 1.3.3\n"));
    assertEquals(
        "runtimes.bun takes apt or install.", refusal("name: acme\nruntimes:\n  bun: null\n"));
    assertEquals(
        "runtimes.bun.extra is not a key of runtimes.bun. Its keys are: apt, install, version,"
            + " check.",
        refusal("name: acme\nruntimes:\n  bun:\n    apt: ripgrep\n    extra: 1\n"));
    assertEquals(
        "runtimes.bun cannot set both apt and install: choose one.",
        refusal("name: acme\nruntimes:\n  bun:\n    apt: ripgrep\n    install: echo hi\n"));
    assertEquals(
        "runtimes.bun must set apt or install.", refusal("name: acme\nruntimes:\n  bun: {}\n"));
    assertEquals(
        "runtimes.bun must set apt or install.",
        refusal("name: acme\nruntimes:\n  bun:\n    version: 1.3.3\n"));
    assertEquals(
        "Invalid runtimes.rg.apt: '-bad'. Must match [a-z0-9][a-z0-9+.-]+, max 128 characters.",
        refusal("name: acme\nruntimes:\n  rg:\n    apt: -bad\n"));
    assertEquals(
        "runtimes.rg.version cannot be set with apt: Ubuntu's repository supplies the package"
            + " version.",
        refusal("name: acme\nruntimes:\n  rg:\n    apt: ripgrep\n    version: 14.1.0\n"));
    assertEquals(
        "runtimes.rg.check cannot be set with apt: dpkg checks whether the package is installed.",
        refusal("name: acme\nruntimes:\n  rg:\n    apt: ripgrep\n    check: rg --version\n"));
    assertEquals(
        "runtimes.bun.install must not be blank.",
        refusal("name: acme\nruntimes:\n  bun:\n    install: \"  \\n  \"\n"));
    assertEquals(
        "runtimes.bun.install must be text.",
        refusal("name: acme\nruntimes:\n  bun:\n    install: [echo]\n"));
    assertEquals(
        "runtimes.bun.apt must be text.", refusal("name: acme\nruntimes:\n  bun:\n    apt: 42\n"));
    var overUtf8 = "é".repeat(8193);
    assertEquals(
        "runtimes.bun.install is 16386 bytes; the limit is 16384 bytes.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    ProjectDefinition.Runtimes.fromMap(Map.of("bun", Map.of("install", overUtf8))))
            .getMessage());
    assertEquals(
        "Invalid runtimes.bun.version: '1.3.3-beta'. Must be a dotted numeric version (e.g."
            + " 3.9.9).",
        refusal("name: acme\nruntimes:\n  bun:\n    install: echo hi\n    version: 1.3.3-beta\n"));
    assertEquals(
        "runtimes.bun.version must be a version such as 24.",
        refusal("name: acme\nruntimes:\n  bun:\n    install: echo hi\n    version: ''\n"));
    assertEquals(
        "runtimes.bun.check must not be blank.",
        refusal("name: acme\nruntimes:\n  bun:\n    install: echo hi\n    check: '   '\n"));
    assertEquals(
        "runtimes.bun.check must be text.",
        refusal("name: acme\nruntimes:\n  bun:\n    install: echo hi\n    check: 123\n"));
    assertEquals(
        "runtimes.bun.check is 1025 characters; the limit is 1024.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    ProjectDefinition.Runtimes.fromMap(
                        Map.of("bun", Map.of("install", "echo hi", "check", "x".repeat(1025)))))
            .getMessage());
    for (var badCheck : List.of("bun --version\nid", "bun\r--version", "bun\u0007", "bun\t-v")) {
      assertEquals(
          "runtimes.bun.check must be one command line with no line breaks or control characters.",
          assertThrows(
                  IllegalArgumentException.class,
                  () ->
                      ProjectDefinition.Runtimes.fromMap(
                          Map.of("bun", Map.of("install", "echo hi", "check", badCheck))))
              .getMessage());
    }
    var thirtyThree = new LinkedHashMap<String, Object>();
    for (var i = 0; i < 33; i++) {
      thirtyThree.put("tool-" + i, Map.of("apt", "pkg-" + i));
    }
    assertEquals(
        "runtimes has 33 runtimes; the limit is 32.",
        assertThrows(
                IllegalArgumentException.class,
                () -> ProjectDefinition.Runtimes.fromMap(thirtyThree))
            .getMessage());
  }
}
