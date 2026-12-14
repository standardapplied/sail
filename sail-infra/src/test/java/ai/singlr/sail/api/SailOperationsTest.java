/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.Databases;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Consumer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

@ActingAs
class SailOperationsTest {

  private static final Actor ADMIN = new Actor("ada", Role.ADMIN, Actor.Lane.API);

  private final Databases databases = new Databases();

  @AfterEach
  void closeDatabases() {
    databases.close();
  }

  private static final String RUNNING_JSON =
      """
      [
        {
          "name": "acme",
          "status": "Running",
          "state": {
            "network": {
              "eth0": {
                "addresses": [
                  {"family": "inet", "address": "10.0.0.42", "scope": "global"}
                ]
              }
            }
          }
        }
      ]
      """;

  private static final String STOPPED_JSON =
      """
      [{"name": "acme", "status": "Stopped", "state": {}}]
      """;

  private static final String LIST_ALL_JSON =
      """
      [
        {
          "name": "acme",
          "status": "Running",
          "state": {
            "network": {
              "eth0": {
                "addresses": [
                  {"family": "inet", "address": "10.0.0.42", "scope": "global"}
                ]
              }
            }
          }
        },
        {"name": "zeta", "status": "Stopped", "state": {}}
      ]
      """;

  private static final String EMPTY_JSON = "[]";

  @TempDir Path tempDir;

  @Test
  void healthReturnsOk() {
    var operations = new SailOperations(new FakeShell(), ProjectReader.ofCatalog(null));

    assertEquals("ok", get(operations.health(), "status"));
  }

  @Test
  void defaultConstructorSupportsHealthChecks() {
    assertEquals("ok", get(new SailOperations().health(), "status"));
  }

  @Test
  void projectReturnsContainerAndAgentStatus() throws Exception {
    var operations = operations(shell().on("incus list ^acme$", RUNNING_JSON));

    var result = operations.project("acme");

    assertEquals("acme", get(result, "name"));
    assertEquals("running", get(result, "container_status"));
    assertTrue(get(result, "agent").toString().contains("claude-code"));
  }

  @Test
  void projectMapsStoppedMissingAndErrorStates() throws Exception {
    assertEquals(
        "stopped",
        get(
            operations(shell().on("incus list ^acme$", STOPPED_JSON)).project("acme"),
            "container_status"));
    assertEquals(
        "not_created",
        get(
            operations(shell().on("incus list ^acme$", EMPTY_JSON)).project("acme"),
            "container_status"));
    assertEquals(
        "frozen",
        get(
            operations(shell().on("incus list ^acme$", STOPPED_JSON.replace("Stopped", "Frozen")))
                .project("acme"),
            "container_status"));
    assertEquals(
        "error",
        get(
            operations(shell().on("incus list ^acme$", new ShellExec.Result(1, "", "boom")))
                .project("acme"),
            "container_status"));
  }

  @Test
  void projectOmitsAgentWhenUnconfigured() throws Exception {
    var operations = operations(noAgentYaml(), shell().on("incus list ^acme$", RUNNING_JSON));

    var result = operations.project("acme");

    assertFalse(containsKey(result, "agent"));
  }

  @Test
  void projectsListsContainersWhenNoCatalogIsWired() throws Exception {
    var operations = operations(shell().on("incus list --format json", LIST_ALL_JSON));

    var result = operations.projects();

    assertEquals(2, get(result, "total"));
    var encoded = ApiJson.withSchema(result.orThrow()).toString();
    assertTrue(encoded.contains("name=acme, container_status=running"));
    assertTrue(encoded.contains("name=zeta, container_status=stopped"));
  }

  @Test
  void projectsNeverListAWorkspaceOrATemplateAsAProject() throws Exception {
    var operations =
        operations(
            shell()
                .on(
                    "incus list --format json",
                    """
                    [{"name": "acme", "status": "Running"},
                     {"name": "acme-fix", "status": "Running",
                      "config": {"user.sail.project": "acme", "user.sail.workspace": "fix"}},
                     {"name": "acme--tmpl", "status": "Stopped",
                      "config": {"user.sail.template.of": "acme"}}]
                    """));

    var result = operations.projects();

    assertEquals(1, get(result, "total"));
    assertTrue(
        ApiJson.withSchema(result.orThrow()).toString().contains("name=acme, container_status"));
  }

  @Test
  void projectsMergesCatalogAndContainersSorted() throws Exception {
    var operations =
        operationsWith(
            shell().on("incus list --format json", LIST_ALL_JSON),
            store -> {
              store.upsert(TestDefinitions.yaml("name: beta"));
              store.upsert(TestDefinitions.yaml("name: acme"));
            });

    var result = operations.projects();

    assertEquals(3, get(result, "total"));
    var encoded = ApiJson.withSchema(result.orThrow()).toString();
    assertTrue(encoded.contains("name=beta, container_status=not_created"));
    assertTrue(
        encoded.indexOf("name=acme") < encoded.indexOf("name=beta")
            && encoded.indexOf("name=beta") < encoded.indexOf("name=zeta"));
    assertTrue(encoded.contains("name=acme, container_status=running"), "live state wins");
  }

  @Test
  void aDefinitionIsCreatedReadAndWrittenASectionAtATimeThroughTheCatalog() throws Exception {
    var operations = operationsWith(shell(), store -> {});

    var created =
        Acting.by(
                ADMIN, () -> operations.createProject(Map.of("name", "storefront", "image", "x/1")))
            .orThrow();
    var written =
        Acting.by(
                ADMIN,
                () ->
                    operations.writeProjectSection(
                        "storefront", "image", "x/2", created.tags().get("image")))
            .orThrow();

    assertEquals("x/2", ProjectDefinitionJson.read(written.document()).image());
    assertEquals(
        written, Acting.by(ADMIN, () -> operations.projectDefinition("storefront")).orThrow());
    assertError(
        ErrorCode.PRECONDITION_FAILED,
        Acting.by(
            ADMIN,
            () ->
                operations.writeProjectSection(
                    "storefront", "image", "x/3", created.tags().get("image"))));
  }

  @Test
  void definitionsWithoutACatalogAreUnavailable() throws Exception {
    var yaml = tempDir.resolve("sail-uncataloged.yaml");
    Files.writeString(yaml, baseYaml());
    var operations = new SailOperations(shell(), TestProjects.reading(yaml));

    assertError(ErrorCode.INTERNAL, Acting.by(ADMIN, () -> operations.projectDefinition("acme")));
    assertError(
        ErrorCode.INTERNAL,
        Acting.by(ADMIN, () -> operations.createProject(Map.of("name", "acme"))));
    assertError(
        ErrorCode.INTERNAL,
        Acting.by(ADMIN, () -> operations.writeProjectSection("acme", "image", "x/1", "*")));
  }

  @Test
  void safeWrapsUnexpectedRuntimeExceptionsAndRemediedFailuresAsInternalErrors() {
    var ops =
        new SailOperations(
            new FakeShell(),
            name -> {
              throw new RuntimeException("unexpected boom");
            });
    assertError(ErrorCode.INTERNAL, ops.project("acme"));

    var remediedOps =
        new SailOperations(
            new FakeShell(),
            name -> {
              throw Remedied.state("needs fix", Remedy.of("run sail migrate"));
            });
    assertError(ErrorCode.INTERNAL, remediedOps.project("acme"));
  }

  @Test
  void projectsFailsWhenTemplateStatesCannotBeRead() throws Exception {
    var db = databases.open(tempDir.resolve("tmpl-fail-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    var projectStore = new ProjectStore(db);
    projectStore.upsert(TestDefinitions.yaml("name: acme\nimage: ubuntu/24.04\n"));
    var ops =
        new SailOperations(
                new ShellExec() {
                  private int calls;

                  @Override
                  public Result exec(List<String> command) throws IOException {
                    if (++calls == 1) {
                      return new Result(0, EMPTY_JSON, "");
                    }
                    throw new IOException("incus template read failed");
                  }

                  @Override
                  public Result exec(List<String> command, Path workDir, Duration timeout)
                      throws IOException {
                    return exec(command);
                  }

                  @Override
                  public boolean isDryRun() {
                    return false;
                  }
                },
                ProjectReader.ofCatalog(projectStore),
                projectStore,
                new FdeStore(db),
                SessionYield.NONE)
            .useControlPlane(db, tempDir.resolve("projects"), () -> "ada");

    assertError(ErrorCode.COMMAND_FAILED, Acting.by(ADMIN, ops::projects));
  }

  @Test
  void projectsFailsLegiblyWhenContainerListingFails() throws Exception {
    var result =
        operations(shell().on("incus list --format json", new ShellExec.Result(1, "", "boom")))
            .projects();

    assertError(ErrorCode.COMMAND_FAILED, result);
  }

  @Test
  void catalogConstructorServesTheProjectList() throws Exception {
    var yaml = baseYamlPath(tempDir);
    var db = databases.open(tempDir.resolve("catalog-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    var projectStore = new ProjectStore(db);
    projectStore.upsert(TestDefinitions.yaml("name: beta"));
    var operations =
        new SailOperations(
            shell().on("incus list --format json", EMPTY_JSON),
            TestProjects.reading(yaml),
            projectStore,
            null,
            SessionYield.NONE);

    var result = operations.projects();

    assertEquals(1, get(result, "total"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void fdesReturnsTheRosterSortedByHandle() throws Exception {
    var db = databases.open(tempDir.resolve("roster-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var fdeStore = new FdeStore(db);
    fdeStore.add("bob", "Bob", "bob@x.dev", "member");
    fdeStore.add("ada", "Ada Lovelace", "ada@x.dev", "admin");
    var operations =
        new SailOperations(
            new FakeShell(),
            ProjectReader.ofCatalog(new ProjectStore(db)),
            new ProjectStore(db),
            fdeStore,
            SessionYield.NONE);

    var roster = (List<Map<String, Object>>) get(operations.fdes(), "fdes");

    assertEquals(
        List.of("ada", "bob"),
        roster.stream().map(row -> row.get("handle")).toList(),
        "the roster is sorted by handle");
    assertEquals("Ada Lovelace", roster.get(0).get("display_name"));
    assertEquals("ada@x.dev", roster.get(0).get("email"));
    assertEquals("admin", roster.get(0).get("role"));
  }

  @Test
  void fdesFailsWhenTheRosterIsNotWired() {
    assertError(
        ErrorCode.INTERNAL,
        new SailOperations(new FakeShell(), ProjectReader.ofCatalog(null)).fdes());
  }

  @Test
  void theWorkspacesOfAProjectAreReadFromIncusAndABoxWithoutZfsListsItsDefaultOne()
      throws Exception {
    var yaml = tempDir.resolve("sail-workspaces.yaml");
    Files.writeString(yaml, baseYaml());
    var zfs =
        shell()
            .on("incus storage list", "[{\"name\": \"tank\", \"driver\": \"zfs\", \"config\": {}}]")
            .on(
                "incus list --format json",
                """
                [{"name": "acme-w", "status": "Stopped",
                  "config": {"user.sail.project": "acme", "user.sail.workspace": "w",
                             "user.sail.template": "v1", "user.sail.ready": "1"}},
                 {"name": "acme-x", "status": "Stopped",
                  "config": {"user.sail.project": "acme", "user.sail.workspace": "x",
                             "user.sail.template": "v1", "user.sail.ready": "1",
                             "user.sail.owner": "tmp", "user.sail.owner_id": "fde_gone"}}]
                """);
    var dir =
        shell()
            .on("incus storage list", "[{\"name\": \"devpool\", \"driver\": \"dir\"}]")
            .on("incus list --format json", "[]");
    var down = shell().on("incus list --format json", new ShellExec.Result(1, "", "incus is down"));
    var acme = HeldProjects.catalog("acme");

    var listed = cataloged(zfs, TestProjects.reading(yaml), acme).workspaces("acme").orThrow();
    var noZfs = cataloged(dir, TestProjects.reading(yaml), acme).workspaces("acme");
    var unread = cataloged(down, TestProjects.reading(yaml), acme).workspaces("acme");

    assertEquals(
        List.of(
            new Workspaces.Row("main", "acme", "not_created", null, null, null, null, null, null),
            new Workspaces.Row("w", "acme-w", "stopped", "v1", null, null, null, null, null),
            new Workspaces.Row(
                "x", "acme-x", "stopped", "v1", null, null, null, Workspaces.REMOVED_OWNER, null)),
        listed.workspaces(),
        "a workspace whose stored owner id no active person holds is shown as removed");
    assertEquals(
        List.of(
            new Workspaces.Row("main", "acme", "not_created", null, null, null, null, null, null)),
        noZfs.orThrow().workspaces());
    assertError(ErrorCode.CONTAINER_ERROR, unread);
    assertError(
        ErrorCode.PROJECT_NOT_IN_CATALOG,
        cataloged(zfs, TestProjects.reading(yaml), acme).workspaces("beta"));
  }

  @Test
  void aProjectNotInTheCatalogMapsToNotFound() throws Exception {
    var operations =
        cataloged(
            shell(), TestProjects.reading(tempDir.resolve("missail.yaml")), HeldProjects.catalog());

    var error = operations.project("acme");

    assertError(ErrorCode.PROJECT_NOT_IN_CATALOG, error);
  }

  @Test
  void anUnreadableDefinitionMapsToProjectLoadFailure() throws Exception {
    var operations = operations("name: [", shell().on("incus list ^acme$", RUNNING_JSON));

    var error = operations.project("acme");

    assertError(ErrorCode.PROJECT_LOAD_FAILED, error);
  }

  private SailOperations operations(FakeShell shell) throws IOException {
    return operations(baseYaml(), shell);
  }

  private SailOperations operations(String yaml, FakeShell shell) throws IOException {
    var path = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(path, yaml);
    return new SailOperations(shell, TestProjects.reading(path));
  }

  private SailOperations cataloged(FakeShell shell, ProjectReader reader, ProjectStore catalog) {
    return new SailOperations(shell, reader, catalog, null, SessionYield.NONE);
  }

  private SailOperations operationsWith(FakeShell shell, Consumer<ProjectStore> seed)
      throws IOException {
    var db = databases.open(tempDir.resolve("ops-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    var store = new ProjectStore(db);
    seed.accept(store);
    return new SailOperations(
        shell, ProjectReader.ofCatalog(store), store, null, SessionYield.NONE);
  }

  private static Path baseYamlPath(Path dir) throws IOException {
    var path = dir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(path, baseYaml());
    return path;
  }

  private static String baseYaml() {
    return """
        name: acme
        agent:
          type: claude-code
        """;
  }

  private static String noAgentYaml() {
    return "name: acme\n";
  }

  private static Object get(Result<?> result, String key) {
    return ApiJson.withSchema(result.orThrow()).get(key);
  }

  private static boolean containsKey(Result<?> result, String key) {
    return ApiJson.withSchema(result.orThrow()).containsKey(key);
  }

  private static void assertError(ErrorCode errorCode, Result<?> result) {
    var failure = assertInstanceOf(Result.Failure.class, result);
    assertEquals(errorCode, failure.errorCode());
  }

  private static FakeShell shell() {
    return new FakeShell();
  }

  private static final class FakeShell implements ShellExec {
    private final Map<String, Result> scripts = new LinkedHashMap<>();

    FakeShell() {
      scripts.putAll(TestWorkspaces.answers("acme"));
    }

    FakeShell on(String pattern, String stdout) {
      return on(pattern, new Result(0, stdout, ""));
    }

    FakeShell on(String pattern, Result result) {
      scripts.put(pattern, result);
      return this;
    }

    @Override
    public Result exec(List<String> command) throws IOException {
      var joined = String.join(" ", command);
      for (var entry : scripts.entrySet()) {
        if (joined.contains(entry.getKey())) {
          return entry.getValue();
        }
      }
      return ScriptedShellExecutor.reachableContainer(joined)
          .orElseGet(() -> new Result(1, "", "no script for " + joined));
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout) throws IOException {
      return exec(command);
    }

    @Override
    public boolean isDryRun() {
      return false;
    }
  }
}
