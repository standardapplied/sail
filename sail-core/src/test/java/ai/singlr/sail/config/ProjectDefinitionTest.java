/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.engine.KnownHosts;
import java.time.Duration;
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
  void agentGuardrailsNullWhenNotConfigured() throws Exception {
    var yaml =
        """
        name: test
        agent:
          type: claude-code
        """;
    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));

    assertNull(config.agent().guardrails());
  }

  /**
   * A definition whose webhook is not public, by its address, its scheme or where its name
   * resolves, is refused as it is read: the rule runs on the path every stored definition takes.
   */
  @Test
  void aWebhookThatIsNotPublicIsRefusedWhereADefinitionIsRead() {
    for (var url :
        List.of(
            "http://169.254.169.254/latest/meta-data/",
            "http://10.0.0.1/hook",
            "file:///etc/passwd",
            "https://" + KnownHosts.REBOUND + "/hook")) {
      var yaml =
          """
          name: test
          agent:
            type: claude-code
            notifications:
              url: "%s"
          """
              .formatted(url);

      assertThrows(
          IllegalArgumentException.class,
          () -> ProjectDefinition.fromMap(YamlUtil.parseMap(yaml)),
          url);
    }
  }

  @Test
  void notificationsParsedFromYaml() throws Exception {
    var yaml =
        """
        name: test
        agent:
          type: claude-code
          notifications:
            url: "https://ntfy.sh/singlr-test"
            events:
              - guardrail_triggered
              - agent_session_stopped
        """;
    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));

    assertNotNull(config.agent().notifications());
    assertEquals("https://ntfy.sh/singlr-test", config.agent().notifications().url());
    assertEquals(2, config.agent().notifications().events().size());
  }

  @Test
  void notificationsNullWhenNotConfigured() throws Exception {
    var yaml =
        """
        name: test
        agent:
          type: claude-code
        """;
    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));

    assertNull(config.agent().notifications());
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

  /** Scenario 14's budget: both limits optional, a bad value refused naming its key. */
  @Test
  void anAgentBudgetSetsTokensAndDollarsEachOptionallyAndRefusesABadValueNamingItsKey() {
    var both =
        ProjectDefinition.fromMap(
            YamlUtil.parseMap(
                "name: test\nagent:\n  type: claude-code\n  budget:\n    tokens: 2000000\n"
                    + "    usd: 12.5\n"));
    var dollars =
        ProjectDefinition.fromMap(
            YamlUtil.parseMap("name: test\nagent:\n  type: codex\n  budget:\n    usd: 5\n"));

    assertEquals(new ProjectDefinition.Budget(2_000_000L, 12.5), both.agent().budget());
    assertEquals(new ProjectDefinition.Budget(null, 5.0), dollars.agent().budget());
    assertEquals(both.agent().budget(), ProjectDefinition.fromMap(both.toMap()).agent().budget());
    assertNull(
        ProjectDefinition.fromMap(YamlUtil.parseMap("name: t\nagent:\n  type: codex\n"))
            .agent()
            .budget());
    for (var bad :
        Map.of(
                "tokens: -1",
                "agent.budget.tokens must be a whole number of tokens above 0, such as 2000000.",
                "tokens: 1.5",
                "agent.budget.tokens must be a whole number of tokens above 0, such as 2000000.",
                "usd: 0",
                "agent.budget.usd must be a number of dollars above 0, such as 5 or 12.50.",
                "usd: five",
                "agent.budget.usd must be a number of dollars above 0, such as 5 or 12.50.",
                "minutes: 3",
                "agent.budget.minutes is not a key of agent.budget. Its keys are: tokens, usd.")
            .entrySet()) {
      var yaml = "name: t\nagent:\n  type: codex\n  budget:\n    " + bad.getKey() + "\n";
      assertEquals(
          bad.getValue(),
          assertThrows(
                  IllegalArgumentException.class,
                  () -> ProjectDefinition.fromMap(YamlUtil.parseMap(yaml)))
              .getMessage(),
          bad.getKey());
    }
  }

  @Test
  void toMapPreservesGuardrails() throws Exception {
    var yaml =
        """
        name: test
        agent:
          type: claude-code
          guardrails:
            max_duration: 4h
            action: snapshot-and-stop
        """;
    var original = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));
    var map = original.toMap();
    var roundTripped = ProjectDefinition.fromMap(map);

    assertEquals("4h", roundTripped.agent().guardrails().maxDuration());
    assertEquals("snapshot-and-stop", roundTripped.agent().guardrails().action());
  }

  @Test
  void eachLaneReadsItsOwnGuardrailsAndItsOwnDefaults() {
    var bare = definition(Map.of("type", "claude-code"), null);
    var configured =
        definition(
            Map.of("type", "claude-code", "guardrails", Map.of("max_duration", "6h")),
            Map.of("guardrails", Map.of("max_duration", "90m", "max_idle", "30m")));

    for (var lane : Lane.values()) {
      var review = lane == Lane.REVIEW;
      assertEquals(
          review ? Guardrails.reviewDefaults() : Guardrails.defaults(),
          bare.guardrailsFor(lane),
          lane + " with no block");
      assertEquals(
          review ? new Guardrails("90m", "30m", "stop") : new Guardrails("6h", null, "stop"),
          configured.guardrailsFor(lane),
          lane + " with both blocks");
    }
    assertEquals(Guardrails.defaults(), bare.guardrailsFor(null), "an unknown lane is a build's");
  }

  /** A definition named acme with {@code agent} and {@code pipeline} as its sections. */
  private static ProjectDefinition definition(
      Map<String, Object> agent, Map<String, Object> pipeline) {
    var map = new LinkedHashMap<String, Object>();
    map.put("name", "acme");
    map.put("agent", agent);
    if (pipeline != null) {
      map.put("pipeline", pipeline);
    }
    return ProjectDefinition.fromMap(map);
  }

  @Test
  void aRunsLifetimeIsItsLanesLimitAndABuildNothingBoundsHasNone() {
    var bare = definition(Map.of("type", "claude-code"), null);
    var configured =
        definition(
            Map.of("type", "claude-code", "guardrails", Map.of("max_duration", "6h")),
            Map.of("guardrails", Map.of("max_duration", "90m")));
    var unlimited =
        definition(
            Map.of("type", "claude-code", "guardrails", Map.of("max_idle", "30m")),
            Map.of("guardrails", Map.of("max_idle", "30m")));

    for (var lane : Lane.values()) {
      var review = lane == Lane.REVIEW;
      assertEquals(
          review ? Duration.ofMinutes(45) : null, bare.lifetimeFor(lane), lane + " with no block");
      assertEquals(
          review ? Duration.ofMinutes(90) : Duration.ofHours(6),
          configured.lifetimeFor(lane),
          lane + " with both blocks");
      assertNull(unlimited.lifetimeFor(lane), lane + " under a block that names no time limit");
    }
    assertNull(bare.lifetimeFor(null), "an unknown lane is a build's");
  }

  @Test
  void anInvalidReviewLaneGuardrailIsRefusedNamingTheField() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                definition(
                    Map.of("type", "claude-code"),
                    Map.of("guardrails", Map.of("max_duration", "1 hour"))));

    assertTrue(
        refused.getMessage().startsWith("Invalid `pipeline.guardrails.max_duration`: "),
        refused.getMessage());
    assertTrue(refused.getMessage().contains("4h, 90m, 30s"), refused.getMessage());
    assertEquals(
        "Invalid `agent.guardrails.max_duration`: write it as text such as 45m, 4h or 90s.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    definition(
                        Map.of("type", "claude-code", "guardrails", Map.of("max_duration", 90)),
                        null))
            .getMessage());
  }

  @Test
  void aReviewLaneGuardrailsValueThatIsNoBlockIsRefusedRatherThanReadAsTheDefaults() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () -> definition(Map.of("type", "claude-code"), Map.of("guardrails", "90m")));

    assertTrue(
        refused.getMessage().startsWith("Invalid `pipeline.guardrails`: "), refused.getMessage());
    assertTrue(refused.getMessage().contains("\"max_duration\": \"45m\""), refused.getMessage());
  }

  @Test
  void aBuildLaneGuardrailsValueThatIsNoBlockIsRefusedNamingTheBlock() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () -> definition(Map.of("type", "claude-code", "guardrails", "4h"), null));

    assertTrue(
        refused.getMessage().startsWith("Invalid `agent.guardrails`: "), refused.getMessage());
  }

  @Test
  void anActionSailDoesNotKnowIsRefusedNamingItsBlockAndTheOnesItDoes() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                definition(
                    Map.of("type", "claude-code"), Map.of("guardrails", Map.of("action", "halt"))));

    assertTrue(
        refused.getMessage().startsWith("Invalid `pipeline.guardrails.action`: "),
        refused.getMessage());
    assertTrue(
        refused.getMessage().contains("stop, snapshot-and-stop, notify"), refused.getMessage());
  }

  @Test
  void theReviewPipelineIsASectionOfItsOwnThatSurvivesARoundTripAndAnInstallListChange() {
    var config =
        definition(
            Map.of("type", "claude-code"),
            Map.of(
                "guardrails",
                Map.of("max_duration", "90m"),
                "stages",
                List.of(
                    Map.of(
                        "name",
                        "security",
                        "agent",
                        "codex",
                        "brief",
                        "Judge the security surface.",
                        "gate",
                        "no_critical_or_high"),
                    Map.of("name", "sign-off", "type", "human"))));

    @SuppressWarnings("unchecked")
    var pipeline = (Map<String, Object>) config.toMap().get("pipeline");
    var reparsed = ProjectDefinition.fromMap(config.toMap());

    assertEquals(Map.of("max_duration", "90m", "action", "stop"), pipeline.get("guardrails"));
    assertFalse(config.agent().toMap().containsKey("review_pipeline"));
    assertEquals(
        config.pipeline(),
        reparsed.pipeline(),
        "the section a pipeline writes parses back to the same pipeline, stages included");
  }

  @Test
  void aBriefIsTextOnAnAgentStageWithinThePromptBudget() {
    var agent = "name: acme\nagent:\n  type: claude-code\npipeline:\n  stages:\n";

    assertEquals(
        "pipeline.stages[sign-off].brief is set on a human stage; a person follows no"
            + " brief, so remove it.",
        refusal(agent + "    - name: sign-off\n      type: human\n      brief: Look.\n"));
    assertEquals(
        "pipeline.stages[review].brief is 32001 code points; the limit is 32000.",
        refusal(agent + "    - name: review\n      brief: " + "x".repeat(32_001) + "\n"));
    assertEquals(
        "pipeline.stages[review].brief is blank; write it or remove it.",
        refusal(agent + "    - name: review\n      brief: '  '\n"));
    assertEquals(
        "pipeline.stages[review].brief must be text.",
        refusal(agent + "    - name: review\n      brief: [a]\n"));
    assertEquals(
        "pipeline.stages[review].gate is 'never'; it is one of no_critical, no_critical_or_high,"
            + " all_clear.",
        refusal(agent + "    - name: review\n      gate: never\n"));
    assertEquals(
        "pipeline.stages[].skill is not a key of pipeline.stages[]. Its keys are: name, type,"
            + " agent, gate, brief.",
        refusal(agent + "    - name: review\n      skill: x\n"));
    var stage =
        ProjectDefinition.fromMap(
                YamlUtil.parseMap(agent + "    - name: review\n      brief: Judge.\n"))
            .pipeline()
            .stages()
            .getFirst();
    assertEquals("Judge.", stage.brief());
    assertEquals(
        stage,
        ReviewPipelineConfig.StageConfig.fromMap(stage.toMap()),
        "a stage with a brief writes it and reads it back");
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
  void theProjectsMemberDefaultsToItsAgentWithFullAccess() {
    var config =
        ProjectDefinition.fromMap(YamlUtil.parseMap("name: acme\nagent:\n  type: claude-code\n"));

    assertNull(config.agent().member());
    assertEquals(
        new ProjectDefinition.Member("claude-code", null, "full"), config.agent().projectMember());
    assertFalse(config.agent().toMap().containsKey("member"), "init writes no member key");
  }

  @Test
  void aDeclaredMemberIsReadAndRoundTrips() {
    var yaml =
        "name: acme\nagent:\n  type: claude-code\n  install: [claude-code, codex]\n"
            + "  member:\n    agent: codex\n    model: gpt-5-codex\n    mode: read_only\n";

    var config = ProjectDefinition.fromMap(YamlUtil.parseMap(yaml));

    assertEquals(
        new ProjectDefinition.Member("codex", "gpt-5-codex", "read_only"),
        config.agent().projectMember());
    assertEquals(List.of("claude-code", "codex"), config.agent().installs());
    assertEquals(config, ProjectDefinition.fromMap(config.toMap()), "member round-trips");
  }

  @Test
  void aMemberTheProjectDoesNotInstallIsRefusedNamingTheField() {
    var yaml = "name: acme\nagent:\n  type: claude-code\n  member:\n    agent: codex\n";

    assertEquals(
        "agent.member.agent 'codex' is not a harness the project installs (claude-code). Add"
            + " it to agent.install, or name one of those.",
        refusal(yaml));
  }

  @Test
  void anImplicitMemberTheProjectDoesNotInstallIsRefusedNamingTheField() {
    var yaml = "name: acme\nagent:\n  type: claude-code\n  install: [codex]\n";

    assertEquals(
        "agent.member.agent 'claude-code' is not a harness the project installs (codex). Add"
            + " it to agent.install, or name one of those.",
        refusal(yaml));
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
            + " branch_prefix, install, config, guardrails, notifications, member, budget.",
        refusal("name: acme\nagent:\n  type: claude-code\n  auto_snapshot: true\n"));
  }

  @Test
  void aDefinitionNamingNoAgentHasNoMember() {
    var config =
        ProjectDefinition.fromMap(YamlUtil.parseMap("name: acme\nagent:\n  auto_branch: true\n"));

    assertNull(config.agent().projectMember());
  }

  @Test
  void aMemberBlockWithNoAgentToFallBackOnIsRefused() {
    var yaml = "name: acme\nagent:\n  member:\n    model: gpt-5-codex\n";

    assertEquals(
        "agent.member.agent is unset and agent.type names no agent. Set one of them.",
        refusal(yaml));
  }

  @Test
  void aMemberWithAnUnknownModeOrAnUnsafeModelIsRefused() {
    var base = "name: acme\nagent:\n  type: claude-code\n  member:\n";

    assertEquals(
        "agent.member.mode: Engagement mode must be 'full' or 'read_only', got 'admin'.",
        refusal(base + "    mode: admin\n"));
    assertEquals(
        "agent.member.model 'opus; rm -rf /' is not a model id. Use one without spaces or shell"
            + " syntax.",
        refusal(base + "    model: 'opus; rm -rf /'\n"));
  }

  @Test
  void aBlankMemberFallsBackToEveryDefault() {
    var config =
        ProjectDefinition.fromMap(
            YamlUtil.parseMap(
                "name: acme\nagent:\n  type: codex\n  member:\n    agent: ''\n    model: ''\n"));

    assertEquals(
        new ProjectDefinition.Member("codex", null, "full"), config.agent().projectMember());
  }

  @Test
  void installsFallBackToTheAgentType() {
    var none = new ProjectDefinition.Agent(null, false, null, null, null, null, null);
    var empty = new ProjectDefinition.Agent("codex", false, null, List.of(), null, null, null);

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
            + " resources, runtimes, repos, services, processes, packages, agent, pipeline.",
        refusal("name: acme\ngit:\n  name: Ada\n"));
    assertEquals(
        "ssh is not a key of a project definition. Its keys are: name, description, image,"
            + " resources, runtimes, repos, services, processes, packages, agent, pipeline.",
        refusal("name: acme\nssh:\n  user: dev\n"));
    assertEquals(
        "agent.review_pipeline is not a key of agent. Its keys are: type, auto_branch,"
            + " branch_prefix, install, config, guardrails, notifications, member, budget.",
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
    assertEquals(
        "pipeline.max_iterations must be 1 or more.",
        refusal("name: acme\npipeline:\n  max_iterations: 0\n"));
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
            + " resources, runtimes, repos, services, processes, packages, agent, pipeline.",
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
