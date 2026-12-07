/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.Sail;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ProjectCatalog;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SizedInstances;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Function;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

class ProjectResourcesSetCommandTest {

  private static final ProjectDefinition WAS =
      TestDefinitions.yaml("name: acme\nresources:\n  cpu: 2\n  memory: 8GB\n  disk: 50GB\n");

  @TempDir Path tempDir;
  private ProjectMutations catalog;

  @BeforeEach
  void aCatalogHoldingTheProject() {
    var database = tempDir.resolve("sail.db");
    try (var db = Sqlite.open(database)) {
      new SchemaManager(db).migrate();
      Acting.system(() -> new ProjectStore(db).upsert(WAS));
    }
    catalog =
        new ProjectMutations(
            new ProjectCatalog(database), () -> new Actor("uday", Role.ADMIN, Actor.Lane.CLI));
  }

  @Test
  void theTemplateEveryWorkspaceAndTheProjectsOwnContainerTakeTheMemoryWithNoRestart() {
    var box =
        new SizedInstances()
            .template("acme", WAS, "2", "8GB", "50GB")
            .workspace("acme", "fix", "Running", "2", "8GB", "50GB")
            .workspace("acme", "uday", "Stopped", "2", "8GB", "50GB")
            .own("acme", "Running", "2", "8GB", "50GB");

    var ran = run(dryRun -> box.incus(), "acme", "--memory", "16GB");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "  ✓ Updated the project's definition",
            "  ✓ acme--tmpl: memory 8GB -> 16GB: applied, takes effect at next start",
            "  ✓ acme-fix: memory 8GB -> 16GB: applied live",
            "  ✓ acme-uday: memory 8GB -> 16GB: applied, takes effect at next start",
            "  ✓ acme: memory 8GB -> 16GB: applied live"),
        ran.said());
    assertEquals("16GB", held().resources().memory());
    assertEquals(
        List.of(
            "incus config set acme--tmpl limits.cpu=2 limits.memory=16GB",
            "incus config set acme--tmpl user.sail.template.inputs="
                + ProjectProvisioner.inputs(held(), Optional.empty()),
            "incus config set acme-fix limits.cpu=2 limits.memory=16GB",
            "incus config set acme-uday limits.cpu=2 limits.memory=16GB",
            "incus config set acme limits.cpu=2 limits.memory=16GB"),
        box.writes());
  }

  @Test
  void aProjectThatRunsOnlyInWorkspacesIsNoLongerRefused() {
    var box = new SizedInstances().workspace("acme", "uday", "Running", "2", "8GB", "50GB");

    var ran = run(dryRun -> box.incus(), "acme", "--cpu", "4", "--memory", "32GB");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "  ✓ Updated the project's definition",
            "  ✓ acme-uday: cpu 2 -> 4, memory 8GB -> 32GB: applied live"),
        ran.said());
  }

  @Test
  void aProjectWithNoContainerHereIsRecordedAndSaysWhatEachStartsAt() {
    var box = new SizedInstances();

    var ran = run(dryRun -> box.incus(), "acme", "--disk", "100GB");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "  ✓ Updated the project's definition",
            "  acme has no container on this box yet; each starts at 2 CPU, 8GB memory, 100GB"
                + " disk."),
        ran.said());
    assertEquals("100GB", held().resources().disk());
  }

  @Test
  void aDiskGrowsOnARunningWorkspaceInPlace() {
    var box = new SizedInstances().workspace("acme", "uday", "Running", "2", "8GB", "50GB");

    var ran = run(dryRun -> box.incus(), "acme", "--disk", "100GB");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "  ✓ Updated the project's definition",
            "  ✓ acme-uday: disk 50GB -> 100GB: applied live"),
        ran.said());
    assertEquals(List.of("incus config device override acme-uday root size=100GB"), box.writes());
  }

  @Test
  void aContainerThatRefusesIsSaidTheRestAreSizedAndTheCommandFailsNamingItsRerun() {
    var box =
        new SizedInstances()
            .workspace("acme", "fix", "Running", "2", "8GB", "50GB")
            .workspace("acme", "uday", "Running", "2", "8GB", "50GB");
    box.incus().onFail("incus config set acme-fix", "Error: cgroup write failed");

    var ran = run(dryRun -> box.incus(), "acme", "--memory", "16GB");

    assertEquals(1, ran.exit());
    assertEquals(
        List.of(
            "  ✓ Updated the project's definition",
            "  ✗ acme-fix: refused: Failed to set resource limits for container 'acme-fix': Error:"
                + " cgroup write failed",
            "  ✓ acme-uday: memory 8GB -> 16GB: applied live"),
        ran.said());
    assertEquals(
        "  ✗ 1 of 2 containers of acme were not resized. Run it again: sudo sail project resources"
            + " set acme --memory 16GB.\n",
        ran.err());
    assertEquals("16GB", held().resources().memory());
  }

  @Test
  void aSecondRunFindsEveryContainerAlreadyAtTheSizeAndWritesNothing() {
    var box =
        new SizedInstances()
            .template("acme", WAS.withResources(sized(2, "16GB", "50GB")), "2", "16GB", "50GB")
            .workspace("acme", "uday", "Running", "2", "16GB", "50GB");
    assertEquals(0, run(dryRun -> new SizedInstances().incus(), "acme", "--memory", "16GB").exit());

    var ran = run(dryRun -> box.incus(), "acme", "--memory", "16GB");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "  ✓ acme--tmpl: already at 2 CPU, 16GB memory, 50GB disk",
            "  ✓ acme-uday: already at 2 CPU, 16GB memory, 50GB disk"),
        ran.said());
    assertEquals(List.of(), box.writes());
  }

  @Test
  void aRerunAfterAPartialFailureSizesTheContainerThatRefused() {
    var box =
        new SizedInstances()
            .workspace("acme", "fix", "Running", "2", "8GB", "50GB")
            .workspace("acme", "uday", "Running", "2", "16GB", "50GB");
    assertEquals(0, run(dryRun -> new SizedInstances().incus(), "acme", "--memory", "16GB").exit());

    var ran = run(dryRun -> box.incus(), "acme", "--memory", "16GB");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "  ✓ acme-fix: memory 8GB -> 16GB: applied live",
            "  ✓ acme-uday: already at 2 CPU, 16GB memory, 50GB disk"),
        ran.said());
  }

  @Test
  void aTemplateStaleForMoreThanItsSizeIsSizedAndSaidToNeedItsBuild() {
    var box =
        new SizedInstances()
            .template(
                "acme",
                TestDefinitions.yaml(
                    "name: acme\ndescription: before\nresources:\n  cpu: 2\n  memory: 8GB\n"
                        + "  disk: 50GB\n"),
                "2",
                "8GB",
                "50GB");

    var ran = run(dryRun -> box.incus(), "acme", "--memory", "16GB");

    assertEquals(0, ran.exit(), ran.err());
    var build = "sudo sail project template build acme";
    assertEquals(
        "  ✓ acme--tmpl: memory 8GB -> 16GB: applied, takes effect at next start; stale for the"
            + " definition's other changes, build it: "
            + build,
        ran.said().getLast());
    assertEquals(
        List.of("incus config set acme--tmpl limits.cpu=2 limits.memory=16GB"), box.writes());
    new CommandLine(new Sail()).parseArgs(build.substring("sudo sail ".length()).split(" "));
  }

  @Test
  void aDryRunReadsIncusForRealAndPrintsWhatItWouldChange() {
    var box = new SizedInstances().workspace("acme", "uday", "Running", "2", "8GB", "50GB");
    var writing = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));

    var ran =
        run(dryRun -> dryRun ? writing : box.incus(), "acme", "--memory", "16GB", "--dry-run");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            "[dry-run] record resources for 'acme' in the catalog",
            "  ✓ acme-uday: memory 8GB -> 16GB: would be applied live"),
        ran.said());
    assertEquals(List.of(), box.writes());
    assertEquals(
        List.of("incus config set acme-uday limits.cpu=2 limits.memory=16GB"),
        writing.invocations());
    assertEquals("8GB", held().resources().memory());
  }

  @Test
  void jsonCarriesTheSameListContainerByContainer() {
    var box =
        new SizedInstances()
            .workspace("acme", "fix", "Running", "2", "8GB", "50GB")
            .workspace("acme", "uday", "Stopped", "2", "16GB", "50GB");
    box.incus().onFail("incus config set acme-fix", "Error: cgroup write failed");

    var ran = run(dryRun -> box.incus(), "acme", "--memory", "16GB", "--json");

    assertEquals(1, ran.exit());
    assertEquals(
        Map.of(
            "name",
            "acme",
            "updated_definition",
            true,
            "previous_resources",
            Map.of("cpu", 2, "memory", "8GB", "disk", "50GB"),
            "resources",
            Map.of("cpu", 2, "memory", "16GB", "disk", "50GB"),
            "containers",
            List.of(
                Map.of(
                    "name",
                    "acme-fix",
                    "running",
                    true,
                    "applied",
                    List.of(),
                    "refused",
                    List.of(
                        "Failed to set resource limits for container 'acme-fix': Error: cgroup"
                            + " write failed"),
                    "stale_template",
                    false),
                Map.of(
                    "name",
                    "acme-uday",
                    "running",
                    false,
                    "applied",
                    List.of(),
                    "refused",
                    List.of(),
                    "stale_template",
                    false))),
        YamlUtil.parseMap(ran.out()));
  }

  @Test
  void jsonNamesEachChangeThatTook() {
    var box = new SizedInstances().workspace("acme", "uday", "Running", "2", "8GB", "50GB");

    var ran = run(dryRun -> box.incus(), "acme", "--cpu", "4", "--json");

    assertEquals(0, ran.exit(), ran.err());
    assertEquals(
        List.of(
            Map.of(
                "name",
                "acme-uday",
                "running",
                true,
                "applied",
                List.of(Map.of("resource", "cpu", "from", "2", "to", "4")),
                "refused",
                List.of(),
                "stale_template",
                false)),
        YamlUtil.parseMap(ran.out()).get("containers"));
  }

  @Test
  void jsonAndADryRunAreRefusedTogetherBeforeAnythingIsRead() {
    var incus = new ScriptedShellExecutor();

    var ran = run(dryRun -> incus, "acme", "--memory", "16GB", "--json", "--dry-run");

    assertEquals(1, ran.exit());
    assertTrue(ran.err().contains("--json and --dry-run cannot be combined"), ran.err());
    assertEquals(List.of(), incus.invocations());
  }

  @Test
  void aBoxWhoseIncusCannotBeReadFailsHavingRecordedTheDefinition() {
    var incus = new ScriptedShellExecutor().onFail("incus list", "daemon is not running");

    var ran = run(dryRun -> incus, "acme", "--memory", "16GB");

    assertEquals(1, ran.exit());
    assertTrue(ran.err().contains("incus list failed: daemon is not running"), ran.err());
    assertEquals("16GB", held().resources().memory());
  }

  @Test
  void aValueIncusWouldRefuseIsRefusedBeforeTheDefinitionIsWrittenOrIncusIsAsked() {
    var size = ": a whole number, 1 or more, and a unit (MB, GB, TB, MiB, GiB, TiB); got '";
    var refused =
        Map.of(
            List.of("--memory", "lots"),
                "resources.memory must be a size such as 8GB" + size + "lots'.",
            List.of("--memory", "0GB"),
                "resources.memory must be a size such as 8GB" + size + "0GB'.",
            List.of("--memory", "16GB;reboot"),
                "resources.memory must be a size such as 8GB" + size + "16GB;reboot'.",
            List.of("--disk", "1.5TB"),
                "resources.disk must be a size such as 50GB" + size + "1.5TB'.",
            List.of("--disk", "100gb"),
                "resources.disk must be a size such as 50GB" + size + "100gb'.",
            List.of("--cpu", "0"),
                "resources.cpu must be a whole number of cores from 1 to 1024, such as 4; got 0.",
            List.of("--cpu=-4"),
                "resources.cpu must be a whole number of cores from 1 to 1024, such as 4; got -4.",
            List.of("--cpu", "100000"),
                "resources.cpu must be a whole number of cores from 1 to 1024, such as 4; got"
                    + " 100000.");
    refused.forEach(
        (flags, said) -> {
          var incus = new ScriptedShellExecutor();
          var args = new ArrayList<>(List.of("acme"));
          args.addAll(flags);

          var ran = run(dryRun -> incus, args.toArray(String[]::new));

          assertEquals(1, ran.exit(), String.valueOf(flags));
          assertEquals("  ✗ " + said + "\n", ran.err());
          assertEquals("", ran.out());
          assertEquals(List.of(), incus.invocations());
          assertEquals(WAS, held());
        });
  }

  @Test
  void aChangeIsRequired() {
    var incus = new ScriptedShellExecutor();

    var ran = run(dryRun -> incus, "acme");

    assertEquals(1, ran.exit());
    assertTrue(ran.err().contains("Specify at least one of --cpu, --memory, or --disk."));
    assertEquals(List.of(), incus.invocations());
  }

  private static ProjectDefinition.Resources sized(int cpu, String memory, String disk) {
    return new ProjectDefinition.Resources(cpu, memory, disk);
  }

  private ProjectDefinition held() {
    return catalog.catalog().read("acme").orElseThrow();
  }

  /** One run: its exit code, stdout and stderr. */
  private record Ran(int exit, String out, String err) {

    /** What it said once it began: every line after its heading that is not blank. */
    List<String> said() {
      var lines = out.lines().toList();
      var heading = lines.indexOf("  Updating resources for acme...");
      return lines.subList(heading + 1, lines.size()).stream()
          .filter(line -> !line.isBlank())
          .toList();
    }
  }

  private Ran run(Function<Boolean, ShellExec> shells, String... args) {
    var out = new ByteArrayOutputStream();
    var err = new ByteArrayOutputStream();
    var cli =
        new CommandLine(
            new ProjectResourcesSetCommand(
                shells,
                () -> true,
                new PrintStream(out, true, StandardCharsets.UTF_8),
                new PrintStream(err, true, StandardCharsets.UTF_8),
                catalog));
    cli.setExecutionExceptionHandler((e, line, parsed) -> 1);
    return new Ran(
        cli.execute(args),
        out.toString(StandardCharsets.UTF_8),
        err.toString(StandardCharsets.UTF_8));
  }
}
