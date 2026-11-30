/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;
import org.junit.jupiter.api.Test;

/** The box's instances as one {@code incus list} reads them, and what each is from its keys. */
class BoxInstancesTest {

  private static final String EMPTY_JSON = "[]";

  private static final String MULTI_JSON =
      """
      [
        {
          "name": "acme-health",
          "status": "Running",
          "state": {
            "network": {
              "eth0": {
                "addresses": [
                  {"family": "inet", "address": "10.0.0.42", "netmask": "24", "scope": "global"}
                ]
              }
            }
          }
        },
        {
          "name": "fintech-api",
          "status": "Stopped",
          "state": {}
        },
        {
          "name": "ml-pipeline",
          "status": "Running",
          "state": {
            "network": {
              "eth0": {
                "addresses": [
                  {"family": "inet", "address": "10.0.0.99", "netmask": "24", "scope": "global"}
                ]
              }
            }
          }
        }
      ]
      """;

  private static final String MULTI_WITH_CONFIG_JSON =
      """
      [
        {
          "name": "acme-health",
          "status": "Running",
          "config": {
            "limits.cpu": "4",
            "limits.memory": "12GB"
          },
          "state": {
            "network": {
              "eth0": {
                "addresses": [
                  {"family": "inet", "address": "10.0.0.42", "netmask": "24", "scope": "global"}
                ]
              }
            }
          }
        },
        {
          "name": "fintech-api",
          "status": "Stopped",
          "config": {
            "limits.cpu": "2",
            "limits.memory": "8GB"
          },
          "state": {}
        },
        {
          "name": "personal-site",
          "status": "Running",
          "config": {},
          "state": {
            "network": {
              "eth0": {
                "addresses": [
                  {"family": "inet", "address": "10.0.0.99", "netmask": "24", "scope": "global"}
                ]
              }
            }
          }
        }
      ]
      """;

  private static List<ContainerManager.ContainerInfo> listed(ShellExec shell) throws Exception {
    return new BoxInstances(shell).all().stream().map(BoxInstances.Instance::info).toList();
  }

  @Test
  void everyInstanceIsListedWithItsState() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", MULTI_JSON);
    var containers = listed(shell);

    assertEquals(3, containers.size());
    assertEquals("acme-health", containers.get(0).name());
    assertInstanceOf(ContainerState.Running.class, containers.get(0).state());
    assertEquals("fintech-api", containers.get(1).name());
    assertInstanceOf(ContainerState.Stopped.class, containers.get(1).state());
    assertEquals("ml-pipeline", containers.get(2).name());
    assertInstanceOf(ContainerState.Running.class, containers.get(2).state());
  }

  @Test
  void theContainersLeaveOutVirtualMachines() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "incus list --format json",
                """
                [{"name": "acme", "status": "Running", "type": "container", "state": {}},
                 {"name": "win", "status": "Stopped", "type": "virtual-machine", "state": {}},
                 {"name": "docs", "status": "Stopped", "type": "container", "state": {}}]
                """);

    var containers = new BoxInstances(shell).containers();

    assertEquals(
        List.of("acme", "docs"), containers.stream().map(BoxInstances.Instance::name).toList());
  }

  @Test
  void instancesCarryTheirPoolKeysAndBirthAsIncusListsThem() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "incus list --format json",
                """
                [{"name": "acme-w", "status": "Frozen", "created_at": "2026-11-12T09:00:00Z",
                  "config": {"user.sail.project": "acme", "user.sail.workspace": "w", "user.blank": ""},
                  "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}},
                 {"name": "bare", "status": "Stopped"}]
                """);

    var instances = new BoxInstances(shell).all();

    var workspace = instances.getFirst();
    assertEquals("acme-w", workspace.name());
    assertEquals(new ContainerState.Frozen(), workspace.state());
    assertEquals("tank", workspace.pool());
    assertEquals("2026-11-12T09:00:00Z", workspace.createdAt());
    assertEquals(Optional.of("acme"), workspace.key("user.sail.project"));
    assertEquals(Optional.empty(), workspace.key("user.blank"));
    assertEquals(Optional.empty(), workspace.key("user.sail.template"));
    var bare = instances.getLast();
    assertEquals(
        new BoxInstances.Instance(
            new ContainerManager.ContainerInfo("bare", new ContainerState.Stopped(), null),
            null,
            null,
            Map.of(),
            null,
            null),
        bare);
    assertEquals(Instant.EPOCH, bare.lastStarted());
    var info = new ContainerManager.ContainerInfo("w", new ContainerState.Stopped(), null);
    assertEquals(
        Instant.parse("2026-11-15T10:00:00.123456789Z"),
        new BoxInstances.Instance(
                info, null, null, Map.of(), null, "2026-11-15T10:00:00.123456789Z")
            .lastStarted());
    assertEquals(
        Instant.EPOCH,
        new BoxInstances.Instance(info, null, null, Map.of(), null, "never").lastStarted());
  }

  /**
   * An instance a running operation names is in use, whatever made it and in whichever project's
   * form Incus names it; a finished operation, or one naming no instance, is not.
   */
  @Test
  void anInstanceARunningOperationNamesIsInUse() throws Exception {
    var shell =
        new ScriptedShellExecutor()
            .onOk(
                "incus operation list --format json",
                """
                [{"id": "1", "class": "websocket", "description": "Executing command",
                  "status": "Running", "resources": {"instances": ["/1.0/instances/acme-a"]}},
                 {"id": "2", "class": "websocket", "description": "Executing command",
                  "status": "Running", "resources": {"instances": ["/1.0/instances/acme-b?project=default"]}},
                 {"id": "3", "class": "task", "description": "Stopping instance",
                  "status": "Success", "resources": {"instances": ["/1.0/instances/acme-c"]}},
                 {"id": "4", "class": "task", "description": "Pruning images",
                  "status": "Running", "resources": null}]
                """);

    assertEquals(Set.of("acme-a", "acme-b"), new BoxInstances(shell).inUse());
    assertThrows(
        IOException.class,
        () ->
            new BoxInstances(
                    new ScriptedShellExecutor().onFail("incus operation list", "daemon down"))
                .inUse());
  }

  @Test
  void instancesFailLoudWhenIncusCannotList() {
    var shell = new ScriptedShellExecutor().onFail("incus list --format json", "daemon down");

    var failure = assertThrows(IOException.class, () -> new BoxInstances(shell).all());

    assertEquals("incus list failed: daemon down", failure.getMessage());
  }

  @Test
  void aBoxWithNoInstanceListsNone() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", EMPTY_JSON);
    var containers = listed(shell);

    assertTrue(containers.isEmpty());
  }

  @Test
  void aListIncusRefusesFailsNamingWhy() {
    var shell =
        new ScriptedShellExecutor().onFail("incus list --format json", "daemon not running");
    var ex = assertThrows(IOException.class, () -> listed(shell));
    assertTrue(ex.getMessage().contains("daemon not running"));
  }

  @Test
  void eachInstanceCarriesItsResourceLimits() throws Exception {
    var shell =
        new ScriptedShellExecutor().onOk("incus list --format json", MULTI_WITH_CONFIG_JSON);
    var containers = listed(shell);

    assertEquals(3, containers.size());
    var acme = containers.get(0);
    assertNotNull(acme.limits());
    assertEquals("4", acme.limits().cpu());
    assertEquals("12GB", acme.limits().memory());

    var fintech = containers.get(1);
    assertNotNull(fintech.limits());
    assertEquals("2", fintech.limits().cpu());
    assertEquals("8GB", fintech.limits().memory());
  }

  @Test
  void anInstanceWithNoConfigHasNoLimits() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", MULTI_JSON);
    var containers = listed(shell);

    for (var c : containers) {
      assertNull(c.limits());
    }
  }

  @Test
  void anInstanceWithEmptyConfigHasNoLimits() throws Exception {
    var shell =
        new ScriptedShellExecutor().onOk("incus list --format json", MULTI_WITH_CONFIG_JSON);
    var containers = listed(shell);

    var personalSite = containers.get(2);
    assertNull(personalSite.limits());
  }

  private static final String EVERY_KIND =
      """
      [{"name": "acme", "status": "Running", "config": {}},
       {"name": "acme-fix", "status": "Running",
        "config": {"user.sail.project": "acme", "user.sail.workspace": "fix", "user.sail.ready": "1",
                   "user.sail.template.of": "acme"}},
       {"name": "acme-half", "status": "Running",
        "config": {"user.sail.project": "acme", "user.sail.workspace": "half"}},
       {"name": "acme--tmpl", "status": "Stopped", "config": {"user.sail.template.of": "acme"}},
       {"name": "acme-backup", "status": "Stopped",
        "config": {"user.sail.project": "acme", "user.sail.workspace": "fix"}},
       {"name": "tmpl-copy", "status": "Stopped", "config": {"user.sail.template.of": "acme"}},
       {"name": "scratch", "status": "Stopped"}]
      """;

  @Test
  void eachInstanceIsOneKindToldFromItsKeysAndItsName() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", EVERY_KIND);

    var kinds = new BoxInstances(shell).all().stream().map(BoxInstances.Instance::kind).toList();

    assertEquals(
        List.of(
            new BoxInstances.Plain(),
            new BoxInstances.Workspace("acme", "fix", true),
            new BoxInstances.Workspace("acme", "half", false),
            new BoxInstances.Template("acme"),
            new BoxInstances.Stray("acme", "fix"),
            new BoxInstances.Stray("acme", null),
            new BoxInstances.Plain()),
        kinds);
    assertEquals(
        List.of("acme", "scratch"),
        new BoxInstances(shell).plain().stream().map(BoxInstances.Instance::name).toList());
  }

  @Test
  void aProjectsInstancesAreItsContainerItsWorkspacesAndItsTemplateAndNoCopy() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", EVERY_KIND);

    var acme =
        new BoxInstances(shell)
            .all().stream()
                .filter(instance -> instance.belongsTo("acme"))
                .map(BoxInstances.Instance::name)
                .toList();

    assertEquals(List.of("acme", "acme-fix", "acme-half", "acme--tmpl"), acme);
  }

  @Test
  void noProjectIsGivenAnInstanceThatIsAWorkspaceATemplateOrACopy() throws Exception {
    var shell = new ScriptedShellExecutor().onOk("incus list --format json", EVERY_KIND);
    var box = new BoxInstances(shell);

    assertEquals(
        List.of(
            "Project acme-fix cannot take instance acme-fix: it is workspace fix of project acme. Delete"
                + " the workspace (sail project workspace delete acme fix) or give the project another"
                + " name; the workspace itself is reached with sail project workspace shell acme fix.",
            "Project acme--tmpl cannot take instance acme--tmpl: it is the template of project"
                + " acme. Give the project another name; only sail project template build acme"
                + " changes the template.",
            "Project acme-backup cannot take instance acme-backup: it is a copy carrying the keys"
                + " of project acme. Delete the copy, or its keys, if it is not wanted, or give the"
                + " project another name."),
        List.of("acme-fix", "acme--tmpl", "acme-backup").stream()
            .map(
                name ->
                    assertThrows(
                            IllegalStateException.class,
                            () -> BoxInstances.requireNotTakenFor(name, box.named(name)))
                        .getMessage())
            .toList());
    BoxInstances.requireNotTakenFor("acme", box.named("acme"));
    BoxInstances.requireNotTakenFor("ghost", box.named("ghost"));
  }

  @Test
  void aNewNamesInstanceIsAskedByThatNameAloneWithinThreeSecondsAndNoAnswerHoldsNone() {
    var asked = new ArrayList<String>();
    ShellExec incus =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            throw new AssertionError("asked without a bound: " + command);
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout)
              throws TimeoutException {
            asked.add(String.join(" ", command) + " within " + timeout);
            return switch (command.get(2)) {
              case "^acme-fix$" ->
                  new Result(
                      0,
                      "[{\"name\": \"acme-fix\", \"config\": {\"user.sail.project\": \"acme\","
                          + " \"user.sail.workspace\": \"fix\"}}]",
                      "");
              case "^slow$" -> throw new TimeoutException("timed out");
              default -> new Result(1, "", "Error: not authorized");
            };
          }

          @Override
          public boolean isDryRun() {
            return false;
          }
        };
    var box = new BoxInstances(incus);

    assertEquals(
        new BoxInstances.Workspace("acme", "fix", false),
        box.namedIfReadable("acme-fix").orElseThrow().kind());
    assertEquals(Optional.empty(), box.namedIfReadable("slow"));
    assertEquals(Optional.empty(), box.namedIfReadable("down"));
    assertEquals(
        List.of(
            "incus list ^acme-fix$ --format json within PT3S",
            "incus list ^slow$ --format json within PT3S",
            "incus list ^down$ --format json within PT3S"),
        asked);
  }

  /**
   * One instance is asked of Incus as that instance alone: its status, labels and root pool read as
   * a listing reads them; none when Incus has no such instance; any other failure an error, never
   * an absence; a name of characters Incus could not hold is never put in the query, and one longer
   * than it lets a name be is none, unasked.
   */
  @Test
  void oneInstanceIsAskedByItsNameAloneAndOnlyItsAbsenceIsNone() throws Exception {
    var one =
        """
        {"name": "acme-dock", "status": "Running", "type": "container",
         "config": {"user.sail.project": "acme", "user.sail.workspace": "dock",
                    "user.sail.ready": "1762941601000", "user.sail.owner": "ada"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}""";
    var shell =
        new ScriptedShellExecutor()
            .onOk("incus query /1.0/instances/acme-dock", one)
            .onFail("incus query /1.0/instances/acme-gone", "Error: Instance not found")
            .onFail(
                "incus query /1.0/instances/acme-down", "Error: Get \"http://unix.socket\": EOF");
    var box = new BoxInstances(shell);

    var dock = box.one("acme-dock", Duration.ofSeconds(3)).orElseThrow();
    assertEquals(
        BoxInstances.instance(ai.singlr.sail.config.YamlUtil.parseMap(one)),
        dock,
        "read as a listing reads it");
    assertEquals("tank", dock.pool());
    assertInstanceOf(ContainerState.Running.class, dock.state());
    assertEquals(Optional.empty(), box.one("acme-gone", Duration.ofSeconds(3)));
    var down = assertThrows(IOException.class, () -> box.one("acme-down", Duration.ofSeconds(3)));
    assertTrue(down.getMessage().contains("EOF"), down.getMessage());
    assertThrows(IOException.class, () -> box.one("acme/../x", Duration.ofSeconds(3)));
    assertEquals(
        Optional.empty(),
        box.one("acme-" + "d".repeat(59), Duration.ofSeconds(3)),
        "no instance has a name longer than Incus allows");
    assertEquals(
        List.of(
            "incus query /1.0/instances/acme-dock",
            "incus query /1.0/instances/acme-gone",
            "incus query /1.0/instances/acme-down"),
        shell.invocations());
  }
}
