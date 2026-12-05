/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.Lane;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.SpecStatus;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.ConnectEnvironment;
import ai.singlr.sail.engine.ContainerSailSetup;
import ai.singlr.sail.engine.Databases;
import ai.singlr.sail.engine.ProjectSkillInstaller;
import ai.singlr.sail.engine.RunPlace;
import ai.singlr.sail.engine.SailSkills;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.engine.WatcherSpawner;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.engine.WorkstationIdentity;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.ssh.SshPublicKey;
import ai.singlr.sail.store.BoxCredentialStore;
import ai.singlr.sail.store.EventStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.Finding;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ReviewRuns;
import ai.singlr.sail.store.ReviewStore;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TestLogins;
import ai.singlr.sail.store.TestRuns;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;
import java.util.function.Predicate;
import java.util.function.Supplier;
import java.util.stream.Collectors;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

@ActingAs
class SailOperationsTest {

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

  private static final String RUNNING_NO_IP_JSON =
      """
      [{"name": "acme", "status": "Running", "state": {}}]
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
    assertEquals(Map.of("agent", "claude-code", "mode", "full"), get(result, "member"));
    var asAda =
        Actor.call(new Actor("ada", Role.MEMBER, Actor.Lane.CLI), () -> operations.project("acme"));
    assertEquals("acme--ada", get(asAda, "home_room"), "the reader's own home room");
  }

  @Test
  void aViewerReadsTheProjectWithoutAHomeRoom() throws Exception {
    var operations = operations(shell().on("incus list ^acme$", RUNNING_JSON));

    var result =
        Actor.call(new Actor("obs", Role.VIEWER, Actor.Lane.CLI), () -> operations.project("acme"));

    assertTrue(result.isSuccess(), result.toString());
    assertEquals(Map.of("agent", "claude-code", "mode", "full"), get(result, "member"));
    assertFalse(containsKey(result, "home_room"));
  }

  @Test
  void aMachineTokenReadsTheProjectWithoutAHomeRoom() throws Exception {
    var operations = operations(shell().on("incus list ^acme$", RUNNING_JSON));

    var result =
        Actor.call(new Actor(null, Role.MEMBER, Actor.Lane.API), () -> operations.project("acme"));

    assertTrue(result.isSuccess(), result.toString());
    assertEquals(Map.of("agent", "claude-code", "mode", "full"), get(result, "member"));
    assertFalse(containsKey(result, "home_room"));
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
    assertFalse(containsKey(result, "member"));
    assertFalse(containsKey(result, "home_room"));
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
            },
            environment());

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
    var operations = operationsWith(shell(), store -> {}, environment());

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
            null,
            new SpecStore(db),
            new ReviewStore(db),
            projectStore);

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
            null,
            new SpecStore(db),
            new ReviewStore(db),
            new RunStore(db),
            new ProjectStore(db),
            null,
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
  void connectReturnsTheTwoHopSshTarget() throws Exception {
    var operations =
        operationsWith(shell().on("incus list ^acme$", RUNNING_JSON), store -> {}, environment());

    var result = operations.connect("acme");

    assertEquals("acme", get(result, "project"));
    assertEquals("203.0.113.7", get(result, "server_ip"));
    assertEquals("uday", get(result, "server_user"));
    assertEquals("10.0.0.42", get(result, "container_ip"));
    assertEquals("dev", get(result, "container_user"));
    assertEquals(true, get(result, "workstation_key_set"));
  }

  @Test
  void connectRejectsAProjectThatIsNotRunning() throws Exception {
    assertError(
        ErrorCode.PROJECT_STOPPED,
        operationsWith(shell().on("incus list ^acme$", STOPPED_JSON), store -> {}, environment())
            .connect("acme"));
    var uncreated =
        operationsWith(shell().on("incus list ^acme$", EMPTY_JSON), store -> {}, environment())
            .connect("acme");
    assertError(ErrorCode.PROJECT_NOT_CREATED, uncreated);
    assertEquals("Project 'acme' has no container on this box.", uncreated.errorMessage());
    assertEquals(
        Remedy.of("Create it: ", Remedy.sail("project apply", "acme")), uncreated.remedy());
    assertError(
        ErrorCode.CONTAINER_ERROR,
        operationsWith(
                shell().on("incus list ^acme$", new ShellExec.Result(1, "", "boom")),
                store -> {},
                environment())
            .connect("acme"));
  }

  @Test
  void connectReportsAPendingContainerIp() throws Exception {
    var operations =
        operationsWith(
            shell().on("incus list ^acme$", RUNNING_NO_IP_JSON), store -> {}, environment());

    assertError(ErrorCode.CONTAINER_IP_UNAVAILABLE, operations.connect("acme"));
  }

  @Test
  void connectRefusesADamagedWorkstationKeyFileWithItsRemedyAsData() throws Exception {
    var key = Files.writeString(tempDir.resolve("workstation_key.pub"), "not a key\n");
    var operations =
        operationsWith(
            shell().on("incus list ^acme$", RUNNING_JSON),
            store -> {},
            () ->
                new ConnectEnvironment(
                    "203.0.113.7", "uday", WorkstationIdentity.registeredAt(key).isPresent()));

    var result = operations.connect("acme");

    assertError(ErrorCode.PRECONDITION_FAILED, result);
    var error = ApiError.from((Result.Failure<?>) result).toMap();
    assertEquals(
        "This box's workstation key ("
            + key
            + ") is not an SSH public key: "
            + assertThrows(IllegalArgumentException.class, () -> SshPublicKey.parse("not a key"))
                .getMessage(),
        error.get("message"));
    assertEquals(
        List.of(
            Map.of("text", "Register the key you connect with: "),
            Map.of("run", "sail", "verb", "host config set ssh-public-key", "args", List.of())),
        error.get("remedy"));
  }

  @Test
  void connectReportsAnUnconfiguredServerIp() throws Exception {
    var operations =
        operationsWith(
            shell().on("incus list ^acme$", RUNNING_JSON),
            store -> {},
            new ConnectEnvironment(null, "uday", false));

    assertError(ErrorCode.SERVER_IP_NOT_CONFIGURED, operations.connect("acme"));
  }

  @Test
  void specsReturnsBoardSummary() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            SailOperationsTest::seedAuthBillingSetup);

    var result = operations.specs("acme");

    assertEquals("acme", get(result, "name"));
    assertTrue(get(result, "specs") instanceof List<?>);
    assertTrue(ApiJson.withSchema(result.orThrow()).toString().contains("next_ready_id=auth"));
  }

  @Test
  void specsWorkEvenWhenTheContainerIsStopped() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", STOPPED_JSON),
            SailOperationsTest::seedAuthBillingSetup);

    var result = operations.specs("acme");

    assertEquals("acme", get(result, "name"));
    assertTrue(get(result, "specs") instanceof List<?>);
  }

  @Test
  void specReturnsContentWhenPresent() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            store -> seedSpec(store, "auth", "Add auth", "pending", List.of(), "# Auth"));

    var result = operations.spec("acme", "auth");

    assertEquals(true, get(result, "content_available"));
    assertEquals("# Auth", get(result, "content"));
  }

  @Test
  void specReturnsNotFoundForUnknownSpec() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            SailOperationsTest::seedAuthBillingSetup);

    var error = operations.spec("acme", "missing");

    assertError(ErrorCode.SPEC_NOT_FOUND, error);
  }

  @Test
  void specAllowsMissingContent() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            store -> seedSpec(store, "auth", "Add auth", "pending", List.of(), ""));

    var result = operations.spec("acme", "auth");

    assertEquals(false, get(result, "content_available"));
    assertFalse(containsKey(result, "content"));
  }

  @Test
  void dispatchReturnsNoPendingSpecs() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            store -> seedSpec(store, "done", "Done", "done", List.of(), ""));

    var result = dispatch(operations, "acme", request());

    assertEquals(false, get(result, "dispatched"));
    assertEquals("no_pending_specs", get(result, "reason"));
  }

  @Test
  void dispatchDryRunUpdatesSpecAndReturnsStructuredResult() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")),
            SailOperationsTest::seedAuthBillingSetup);

    var result = dispatch(operations, "acme", request("auth", "background", true));

    assertEquals(true, get(result, "dispatched"));
    assertTrue(get(result, "spec").toString().contains("status=in_progress"));
    assertTrue(get(result, "agent").toString().contains("running=false"));
  }

  @Test
  void aDryRunIsRefusedAsTheDispatchWouldBeWhenThePersonStoredNoLogin() throws Exception {
    var db = dryRunDatabase();
    var store = new SpecStore(db);
    new FdeStore(db).add(LOCAL_HANDLE, null, LOCAL_HANDLE + "@sail.invalid", "admin");
    var observer = shell().on("incus list ^acme$", RUNNING_JSON);

    var error =
        dispatch(dryRunOperations(db, observer), "acme", request("auth", "background", true));

    assertError(ErrorCode.LOGIN_NOT_STORED, error);
    assertEquals(SpecStatus.PENDING, store.findById("auth").orElseThrow().status());
    assertTrue(
        observer.invocations().stream().anyMatch(call -> call.startsWith("incus list")),
        "the dry run read the container's state from a shell that runs it");
  }

  /**
   * A dry run on the CLI's shell (one that executes nothing, its probes on a real observer) with
   * the person's login stored says the dispatch would go ahead, and writes nothing: the spec, its
   * branch, its reviews, its runs, its room and the journal are as they were, a restart's included.
   */
  @ParameterizedTest
  @ValueSource(booleans = {false, true})
  void aDryRunThatWouldDispatchWritesNothing(boolean restart) throws Exception {
    var db = dryRunDatabase();
    var store = new SpecStore(db);
    TestLogins.store(db, LOCAL_HANDLE);
    new FdeStore(db).update(LOCAL_HANDLE, null, null, "admin");
    if (restart) {
      Acting.system(() -> store.updateStatus("auth", SpecStatus.REVIEW));
      var reviews = new ReviewStore(db);
      reviews.startStage(
          reviews.createStage(reviews.createReview("auth", 1), "codex", "agent"), "codex");
    }
    Acting.system(() -> new MessageStore(db).append("auth", LOCAL_HANDLE, "go", null));
    var before = stateOf(db, "auth");

    var result =
        dispatch(
            dryRunOperations(db, shell().on("incus list ^acme$", RUNNING_JSON)),
            "acme",
            new DispatchRequest("auth", "background", true, null, restart));

    assertEquals(true, get(result, "dispatched"), result.toString());
    assertEquals(before, stateOf(db, "auth"), "a dry run changes nothing");
  }

  private Sqlite dryRunDatabase() throws Exception {
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    seedAuthBillingSetup(new SpecStore(db));
    return db;
  }

  /**
   * Operations over a shell that, as the CLI's dry run, executes nothing but probes on {@code
   * observer}.
   */
  private SailOperations dryRunOperations(Sqlite db, FakeShell observer) throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, baseYaml());
    var dryRun =
        new ShellExec() {
          @Override
          public Result exec(List<String> command) {
            return new Result(0, "", "");
          }

          @Override
          public Result exec(List<String> command, Path workDir, Duration timeout) {
            return exec(command);
          }

          @Override
          public boolean isDryRun() {
            return true;
          }

          @Override
          public ShellExec observer() {
            return observer;
          }
        };
    return new SailOperations(
        dryRun,
        TestProjects.reading(yaml),
        null,
        new SpecStore(db),
        new ReviewStore(db),
        new RunStore(db),
        new ProjectStore(db),
        SyncScheduler.disabled(),
        new FdeStore(db),
        SessionYield.NONE);
  }

  /**
   * What a dispatch of {@code specId} may write, read back: the spec, reviews, runs, room, journal.
   */
  private static List<Object> stateOf(Sqlite db, String specId) {
    return List.of(
        new SpecStore(db).findById(specId).orElseThrow().toString(),
        new ReviewStore(db).reviewsForSpec(specId).toString(),
        new RunStore(db).listForSpec(specId).toString(),
        new MessageStore(db).list(specId, null, 100).toString(),
        db.queryOne("SELECT count(*) FROM change_log", row -> row.text(0)).orElse(""));
  }

  @Test
  void dispatchPersistsResolvedRepoOverridesOnTheSpec() throws Exception {
    var stores = new SpecStore[1];
    var operations =
        operationsWithStore(
            multiRepoYaml(),
            launching(shell())
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")),
            store -> {
              stores[0] = store;
              seedAuthBillingSetup(store);
            });

    var result =
        dispatch(
            operations, "acme", new DispatchRequest("auth", "background", false, List.of("web")));

    assertEquals(true, get(result, "dispatched"));
    var persisted = stores[0].findById("auth").orElseThrow();
    assertEquals(SpecStatus.IN_PROGRESS, persisted.status());
    assertEquals(List.of("web"), persisted.repos());
  }

  @Test
  void dispatchRejectsBlockedSpec() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")),
            SailOperationsTest::seedAuthBillingSetup);

    var error = dispatch(operations, "acme", request("billing"));

    assertError(ErrorCode.SPEC_NOT_READY, error);
  }

  @Test
  void dispatchRejectsInvalidMode() throws Exception {
    var operations = operations(shell().on("incus list ^acme$", RUNNING_JSON));

    var error = dispatch(operations, "acme", request(null, "sideways", false));

    assertError(ErrorCode.INVALID_MODE, error);
  }

  @Test
  void dispatchRejectsUnknownSpec() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")),
            SailOperationsTest::seedAuthBillingSetup);

    var error = dispatch(operations, "acme", request("missing"));

    assertError(ErrorCode.SPEC_NOT_FOUND, error);
  }

  @Test
  void dispatchRejectsRunningAgent() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            store -> {
              seedSpec(store, "busy", "Busy spec", "in_progress", List.of(), "Do busy");
              seedSpec(store, "auth", "Add auth", "pending", List.of(), "Do auth");
            },
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    LOCAL_HANDLE,
                    "build",
                    "claude-code",
                    "feat/busy",
                    "task",
                    123,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R1));

    var error = dispatch(operations, "acme", request("auth"));

    assertError(ErrorCode.AGENT_ALREADY_RUNNING, error);
    assertTrue(fullError(error).contains(R1), fullError(error));
    assertTrue(fullError(error).contains("spec 'auth'"), fullError(error));
  }

  @Test
  void aDeadAdHocPidFileNeverBlocksDispatch() throws Exception {
    var stores = new SpecStore[1];
    var operations =
        operationsWithStore(
            multiRepoYaml(),
            launching(shell())
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", "123")
                .on("kill -0 123", new ShellExec.Result(1, "", "no such process")),
            store -> {
              stores[0] = store;
              seedAuthBillingSetup(store);
              seedSpec(store, "web-work", "Web work", "pending", List.of(), "Do web");
            });

    var result =
        dispatch(
            operations,
            "acme",
            new DispatchRequest("web-work", "background", false, List.of("web")));

    assertEquals(true, get(result, "dispatched"));
    assertEquals(List.of("web"), stores[0].findById("web-work").orElseThrow().repos());
  }

  @Test
  void aRecordedRunningRunOnADisjointRepoDoesNotBlockDispatch() throws Exception {
    var stores = new SpecStore[1];
    var operations =
        operationsWithStores(
            multiRepoYaml(),
            launching(shell()).on("incus list ^acme$", RUNNING_JSON),
            null,
            store -> {
              stores[0] = store;
              seedAuthBillingSetup(store);
              store.updateReposAndStatus("auth", List.of("app"), SpecStatus.IN_PROGRESS, "b1");
              seedSpec(store, "web-work", "Web work", "pending", List.of(), "Do web");
            },
            runs ->
                runs.reserveDispatch(
                    R1,
                    "acme",
                    "auth",
                    LOCAL_HANDLE,
                    "build",
                    List.of("app"),
                    "claude-code",
                    "b1",
                    "task",
                    RUN_LOG,
                    "sail-agent-" + R1));

    var result =
        dispatch(
            operations,
            "acme",
            new DispatchRequest("web-work", "background", false, List.of("web")));

    assertEquals(true, get(result, "dispatched"));
    assertEquals(List.of("web"), stores[0].findById("web-work").orElseThrow().repos());
  }

  @Test
  void aRecordedRunningRunOnAnOverlappingRepoRefusesNamingSpecRunAndRepos() throws Exception {
    var operations =
        operationsWithStores(
            multiRepoYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            store -> {
              seedAuthBillingSetup(store);
              store.updateReposAndStatus(
                  "auth", List.of("app", "web"), SpecStatus.IN_PROGRESS, "b1");
              seedSpec(store, "web-work", "Web work", "pending", List.of(), "Do web");
            },
            runs ->
                runs.reserveDispatch(
                    R1,
                    "acme",
                    "web-work",
                    LOCAL_HANDLE,
                    "build",
                    List.of("app", "web"),
                    "claude-code",
                    "b1",
                    "task",
                    RUN_LOG,
                    "sail-agent-" + R1));

    var error =
        dispatch(
            operations,
            "acme",
            new DispatchRequest("web-work", "background", true, List.of("web")));

    assertError(ErrorCode.AGENT_ALREADY_RUNNING, error);
    assertEquals(
        "Agent run " + R1 + " is already working spec 'web-work' in this container.",
        error.errorMessage());
  }

  @Test
  void aLiveDispatchRefusesAnOverlapAtomicallyBeforeClaimingTheSpec() throws Exception {
    var stores = new SpecStore[1];
    var runs = new AtomicReference<RunStore>();
    var operations =
        operationsWithStores(
            multiRepoYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            store -> {
              stores[0] = store;
              seedAuthBillingSetup(store);
              store.updateReposAndStatus(
                  "auth", List.of("app", "web"), SpecStatus.IN_PROGRESS, "b1");
              seedSpec(store, "web-work", "Web work", "pending", List.of(), "Do web");
            },
            runStore -> {
              runs.set(runStore);
              runStore.reserveDispatch(
                  R1,
                  "acme",
                  "web-work",
                  LOCAL_HANDLE,
                  "build",
                  List.of("app", "web"),
                  "claude-code",
                  "b1",
                  "task",
                  RUN_LOG,
                  "sail-agent-" + R1);
            });

    var error =
        dispatch(
            operations,
            "acme",
            new DispatchRequest("web-work", "background", false, List.of("web")));

    assertError(ErrorCode.AGENT_ALREADY_RUNNING, error);
    assertEquals(
        SpecStatus.PENDING,
        stores[0].findById("web-work").orElseThrow().status(),
        "a refused reservation fires before any spec mutation");
    assertEquals(
        1,
        runs.get().listForProject("acme").size(),
        "the refused dispatch must not leave a run row behind");
  }

  @Test
  void snapshotRoutesDelegateToTheSnapshotLane() throws Exception {
    var yaml = tempDir.resolve("sail-snapshots.yaml");
    Files.writeString(yaml, baseYaml());
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on(
                "incus snapshot list acme",
                "[{\"name\": \"snap-1\", \"created_at\": \"2026-08-17T08:00:00Z\"}]");
    var acme = HeldProjects.catalog("acme");
    var operations = cataloged(shell, TestProjects.reading(yaml), acme);

    var list = operations.snapshots("acme");
    assertEquals("dispatch", list.orThrow().snapshots().getFirst().source());

    assertError(ErrorCode.NOT_FOUND, operations.deleteSnapshot("acme", "missing"));
    assertError(ErrorCode.INVALID_REQUEST, operations.restoreSnapshot("acme", "-bad", "uday"));

    assertEquals(
        "accepted", operations.restoreSnapshot("acme", "snap-1", "uday").orThrow().status());
    var deleter = cataloged(shell, TestProjects.reading(yaml), acme);
    assertEquals("accepted", deleter.deleteSnapshot("acme", "snap-1").orThrow().status());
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
            new Workspaces.Row("main", "acme", "not_created", null, null, null, null, null),
            new Workspaces.Row("w", "acme-w", "stopped", "v1", null, null, null, null),
            new Workspaces.Row(
                "x", "acme-x", "stopped", "v1", null, null, null, Workspaces.REMOVED_OWNER)),
        listed.workspaces(),
        "a workspace whose stored owner id no active person holds is shown as removed");
    assertEquals(
        List.of(new Workspaces.Row("main", "acme", "not_created", null, null, null, null, null)),
        noZfs.orThrow().workspaces());
    assertError(ErrorCode.CONTAINER_ERROR, unread);
    assertError(
        ErrorCode.PROJECT_NOT_IN_CATALOG,
        cataloged(zfs, TestProjects.reading(yaml), acme).workspaces("beta"));
  }

  @Test
  void aFailedRunReservationAbortsDispatchBeforeAnyMutation() throws Exception {
    var yaml = tempDir.resolve("sail-broken-runs.yaml");
    Files.writeString(yaml, baseYaml());
    try (var db = Sqlite.open(tempDir.resolve("specs-broken-runs.db"))) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");
      var specStore = new SpecStore(db);
      seedAuthBillingSetup(specStore);
      var brokenDb = databases.open(tempDir.resolve("runs-broken.db"));
      new SchemaManager(brokenDb).migrate();
      HeldProjects.hold(brokenDb, "acme");
      var brokenRuns = new RunStore(brokenDb);
      brokenDb.close();
      var shell = shell().on("incus list ^acme$", RUNNING_JSON);
      TestLogins.store(db, LOCAL_HANDLE);
      var operations =
          new SailOperations(
              shell,
              TestProjects.reading(yaml),
              (command, logPath) -> 4242L,
              null,
              specStore,
              new ReviewStore(db),
              brokenRuns,
              new ProjectStore(db),
              ConnectEnvironment.detector(),
              SyncScheduler.disabled(),
              new FdeStore(db),
              SessionYield.NONE);

      var error = dispatch(operations, "acme", request("auth"));

      assertError(ErrorCode.COMMAND_FAILED, error);
      assertEquals(
          SpecStatus.PENDING,
          specStore.findById("auth").orElseThrow().status(),
          "a dispatch that cannot reserve its run must abort before claiming the spec");
      assertTrue(
          shell.invocations().stream().noneMatch(command -> command.contains("claude")),
          "and must never reach the agent launch");
    }
  }

  @Test
  void aForeignNodesRunningRunNeverBlocksDispatchHere() throws Exception {
    var operations =
        operationsWithStores(
            multiRepoYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            store -> {
              seedAuthBillingSetup(store);
              store.updateReposAndStatus("auth", List.of("web"), SpecStatus.IN_PROGRESS, "b1");
              seedSpec(store, "web-work", "Web work", "pending", List.of(), "Do web");
            },
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "raj",
                    "build",
                    "claude-code",
                    "b1",
                    "task",
                    123,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R1));

    var result =
        dispatch(
            operations,
            "acme",
            new DispatchRequest("web-work", "background", true, List.of("web")));

    assertEquals(true, get(result, "dispatched"));
  }

  @Test
  void aFinishedRunNeverBlocksDispatch() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            SailOperationsTest::seedAuthBillingSetup,
            runs -> {
              runs.create(
                  R1,
                  "acme",
                  "setup",
                  LOCAL_HANDLE,
                  "build",
                  "claude-code",
                  "b0",
                  "task",
                  123,
                  null,
                  RUN_LOG,
                  "sail-agent-" + R1);
              TestRuns.complete(runs, R1, "stopped", 0);
            });

    var result = dispatch(operations, "acme", request("auth", "background", true));

    assertEquals(true, get(result, "dispatched"));
  }

  @Test
  void memberDispatchesOwnSpecSucceeds() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", LOCAL_HANDLE));

    var member = new Actor(LOCAL_HANDLE, Role.MEMBER, Actor.Lane.API);
    var result =
        Actor.call(
            member,
            () -> operations.dispatch("acme", request("auth", "background", true), LOCAL_HANDLE));

    assertEquals(true, get(result, "dispatched"));
  }

  @Test
  void anotherFdesSpecIsRefusedAsNotTheirs() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", LOCAL_HANDLE));

    var otherFde = new Actor("raj", Role.MEMBER, Actor.Lane.API);
    var error =
        Actor.call(otherFde, () -> operations.dispatch("acme", request("auth"), LOCAL_HANDLE));

    assertError(ErrorCode.FORBIDDEN_NOT_ASSIGNEE, error);
    assertEquals(
        "Spec 'auth' is assigned to '" + LOCAL_HANDLE + "', not you.", error.errorMessage());
  }

  @Test
  void anUnassignedSpecIsRefusedUntilClaimedAndTheRefusalNamesTheClaim() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "draft", "pending", null));

    var refused =
        Actor.call(ADMIN, () -> operations.dispatch("acme", request("draft"), LOCAL_HANDLE));

    assertError(ErrorCode.RUNS_ON_OTHER_NODE, refused);
    assertEquals(
        "Claim it first: sail spec update draft --assignee " + LOCAL_HANDLE,
        refused.remedy().plain());
  }

  @Test
  void specAssignedToAnotherNodeIsRefusedRunsOnOtherNode() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", "raj"));

    var error = Actor.call(ADMIN, () -> operations.dispatch("acme", request("auth"), LOCAL_HANDLE));

    assertError(ErrorCode.RUNS_ON_OTHER_NODE, error);
    assertTrue(fullError(error).contains("raj"), fullError(error));
  }

  /**
   * Who may dispatch a spec, and on which box it runs, is decided before the container is asked
   * whether it runs, so the answer does not depend on the container's state: another box's spec is
   * placement and another FDE's spec is theirs, a stopped container or not.
   */
  @Test
  void aDispatchIsDecidedBeforeIncusIsAskedAboutTheSpecsWorkspace() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus storage list --format json", "[]"),
            store -> seedAssigned(store, "auth", "pending", "raj"),
            null,
            LOCAL_HANDLE,
            "raj");

    var placement =
        Actor.call(ADMIN, () -> operations.dispatch("acme", request("auth"), LOCAL_HANDLE));
    var theirs =
        Actor.call(
            new Actor(LOCAL_HANDLE, Role.MEMBER, Actor.Lane.API),
            () -> operations.dispatch("acme", request("auth"), LOCAL_HANDLE));
    var stopped =
        Actor.call(
            new Actor("raj", Role.MEMBER, Actor.Lane.API),
            () -> operations.dispatch("acme", request("auth"), "raj"));

    assertError(ErrorCode.RUNS_ON_OTHER_NODE, placement);
    assertEquals(
        "Spec 'auth' is assigned to 'raj', which runs on that FDE's devbox, not this node ('"
            + LOCAL_HANDLE
            + "').",
        placement.errorMessage());
    assertEquals(
        "Reassign it to dispatch here: sail spec update auth --assignee " + LOCAL_HANDLE,
        placement.remedy().plain());
    assertError(ErrorCode.FORBIDDEN_NOT_ASSIGNEE, theirs);
    assertEquals("Spec 'auth' is assigned to 'raj', not you.", theirs.errorMessage());
    assertError(ErrorCode.CONFLICT, stopped);
    assertTrue(
        stopped.errorMessage().startsWith("This box has no ZFS pool"), stopped.errorMessage());
  }

  @Test
  void viewerCredentialIsRefusedReadOnly() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", LOCAL_HANDLE));

    var viewer = new Actor(LOCAL_HANDLE, Role.VIEWER, Actor.Lane.API);
    var error =
        Actor.call(viewer, () -> operations.dispatch("acme", request("auth"), LOCAL_HANDLE));

    assertError(ErrorCode.READ_ONLY_CREDENTIAL, error);
  }

  @Test
  void blankLocalHandleIsRefusedNodeHandleUnset() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", LOCAL_HANDLE));

    var error = Actor.call(ADMIN, () -> operations.dispatch("acme", request("auth"), ""));

    assertError(ErrorCode.NODE_HANDLE_UNSET, error);
  }

  @Test
  void autoSelectSkipsSpecsAssignedToOtherNodesForAdmin() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", "raj"));

    var result = Actor.call(ADMIN, () -> operations.dispatch("acme", request(), LOCAL_HANDLE));

    assertEquals(false, get(result, "dispatched"));
    assertEquals("no_pending_specs", get(result, "reason"));
  }

  @Test
  void autoSelectSkipsSpecsAssignedToOtherNodesForMember() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(), idleShell(), store -> seedAssigned(store, "auth", "pending", "raj"));

    var member = new Actor(LOCAL_HANDLE, Role.MEMBER, Actor.Lane.API);
    var result = Actor.call(member, () -> operations.dispatch("acme", request(), LOCAL_HANDLE));

    assertEquals(false, get(result, "dispatched"));
    assertEquals("no_pending_specs", get(result, "reason"));
  }

  @Test
  void projectMissingMapsToNotFound() throws Exception {
    var operations = operations(shell().on("incus list ^acme$", EMPTY_JSON));

    var error = operations.specs("acme");

    assertError(ErrorCode.PROJECT_NOT_CREATED, error);
  }

  @Test
  void projectErrorMapsToContainerError() throws Exception {
    var operations =
        operations(shell().on("incus list ^acme$", new ShellExec.Result(1, "", "incus down")));

    var error = operations.specs("acme");

    assertError(ErrorCode.CONTAINER_ERROR, error);
  }

  @Test
  void agentEndpointRejectsMissingProject() throws Exception {
    var operations = operations(shell().on("incus list ^acme$", EMPTY_JSON));

    var error = operations.agentStatus("acme", LOCAL_HANDLE);

    assertError(ErrorCode.PROJECT_NOT_CREATED, error);
  }

  @Test
  void agentEndpointRejectsContainerErrors() throws Exception {
    var operations =
        operations(shell().on("incus list ^acme$", new ShellExec.Result(1, "", "incus down")));

    var error = operations.agentStatus("acme", LOCAL_HANDLE);

    assertError(ErrorCode.CONTAINER_ERROR, error);
  }

  @Test
  void agentStatusReturnsNotRunning() throws Exception {
    var operations =
        operations(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")));

    var result = operations.agentStatus("acme", LOCAL_HANDLE);

    assertEquals(false, get(result, "agent_running"));
  }

  @Test
  void agentStatusReturnsRunningSessionDetails() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", "123")
            .on("kill -0 123", "")
            .on(
                "cat /home/dev/.sail/runs/" + R1 + "/agent-session.json",
                "{\"task\": \"work\", \"started_at\": \"2026-01-01T00:00:00Z\", \"branch\": \"sail/auth\"}");
    var operations = opsWithRun(shell);

    var result = operations.agentStatus("acme", "node-a");

    assertEquals(true, get(result, "agent_running"));
    assertEquals(123, get(result, "pid"));
    assertEquals("work", get(result, "task"));
    assertEquals(
        List.of(),
        shell.invocations().stream()
            .filter(command -> command.startsWith("incus exec "))
            .filter(command -> !command.startsWith("incus exec acme-auth "))
            .toList(),
        "spec auth's run is asked about in its own workspace");
  }

  @Test
  void agentStatusMapsQueryFailures() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .throwOn(
                    "cat /home/dev/.sail/runs/" + R1 + "/agent.pid", new IOException("denied")));

    var error = operations.agentStatus("acme", "node-a");

    assertError(ErrorCode.AGENT_STATUS_FAILED, error);
  }

  private static final String R1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  private static final String R2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
  private static final String R3 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
  private static final String RUN_LOG = "/home/dev/.sail/runs/" + R1 + "/agent.log";
  private static final String R2_LOG = "/home/dev/.sail/runs/" + R2 + "/agent.log";

  private SailOperations opsWithRun(FakeShell shell) throws Exception {
    return operationsWithStores(
        baseYaml(),
        shell,
        null,
        s -> {},
        runs ->
            runs.create(
                R1,
                "acme",
                "auth",
                "node-a",
                "build",
                "claude-code",
                "feat/auth",
                "do it",
                123,
                null,
                RUN_LOG,
                "sail-agent-" + R1));
  }

  private SailOperations opsWithLocalRunAndSpec(FakeShell shell) throws Exception {
    return operationsWithStores(
        baseYaml(),
        shell,
        null,
        specs -> seedSpec(specs, "auth", "Add auth", "pending", List.of(), "Do auth"),
        runs ->
            runs.create(
                R1,
                "acme",
                "auth",
                "node-a",
                "build",
                "claude-code",
                "feat/auth",
                "do it",
                123,
                null,
                RUN_LOG,
                "sail-agent-" + R1));
  }

  @Test
  void runLogAllowsTheRunSpecAssignee() throws Exception {
    var shell =
        shell().on("incus list ^acme$", RUNNING_JSON).on("tail -n 2 -- " + RUN_LOG, "one\ntwo\n");
    var operations = opsWithLocalRunAndSpec(shell);

    var assignee = new Actor(LOCAL_HANDLE, Role.MEMBER, Actor.Lane.API);
    var result = Acting.by(assignee, () -> operations.runLog(R1, 2, "node-a"));

    assertEquals(List.of("one", "two"), get(result, "lines"));
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                command -> command.startsWith("incus exec acme-auth ") && command.contains("tail")),
        "spec auth's log is read in its own workspace: " + shell.invocations());
  }

  @Test
  void runLogAllowsTheCreatorOfAnUnassignedRunSpecAndRefusesAnotherMember() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("tail -n 2 -- " + RUN_LOG, "one\ntwo\n"),
            null,
            specs ->
                Acting.as(
                    "me",
                    () ->
                        specs.create(
                            new SpecStore.SpecRow(
                                "auth",
                                "acme",
                                "Add auth",
                                SpecStatus.PENDING,
                                null,
                                null,
                                null,
                                null,
                                null,
                                0,
                                "me",
                                null,
                                null,
                                "me",
                                List.of(),
                                List.of()))),
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "build",
                    "claude-code",
                    "feat/auth",
                    "do it",
                    123,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R1));

    var other = new Actor("raj", Role.MEMBER, Actor.Lane.API);
    assertError(
        ErrorCode.FORBIDDEN_NOT_ASSIGNEE,
        Acting.by(other, () -> operations.runLog(R1, 2, "node-a")));

    var creator = new Actor("me", Role.MEMBER, Actor.Lane.API);
    var result = Acting.by(creator, () -> operations.runLog(R1, 2, "node-a"));

    assertEquals(List.of("one", "two"), get(result, "lines"));
  }

  @Test
  void runLogRefusesAMemberWhoIsNotTheRunSpecAssignee() throws Exception {
    var operations = opsWithLocalRunAndSpec(shell().on("incus list ^acme$", RUNNING_JSON));

    var other = new Actor("raj", Role.MEMBER, Actor.Lane.API);
    assertError(
        ErrorCode.FORBIDDEN_NOT_ASSIGNEE,
        Acting.by(other, () -> operations.runLog(R1, 200, "node-a")));
  }

  /**
   * Reading a run's log is operating it, as a stop is: the person the run works for reads it only
   * with a credential that may stop it, so a viewer and the run's own agent are refused as a stop
   * refuses them.
   */
  @Test
  void runLogRefusesTheRunsOwnViewerAndAgentAsAStopDoes() throws Exception {
    var operations =
        opsWithLocalRunAndSpec(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("tail -n 2 -- " + RUN_LOG, "one\ntwo\n"));
    var asked =
        List.of(
            new Actor(LOCAL_HANDLE, Role.VIEWER, Actor.Lane.API),
            Actor.agentPrincipal("claude/" + R1, LOCAL_HANDLE));
    var codes = List.of(ErrorCode.READ_ONLY_CREDENTIAL, ErrorCode.AGENT_LANE_FORBIDDEN);
    var messages =
        List.of(
            "Your credential is read-only and cannot stop or attach to runs or read their logs.",
            "Agent principals cannot stop or attach to runs or read their logs.");
    var fixes =
        List.of(
            "Ask an admin for a member or admin credential.",
            "Only an operator lane (CLI or API token) may do this.");

    for (var i = 0; i < asked.size(); i++) {
      var actor = asked.get(i);
      var refused =
          assertInstanceOf(
              Result.Failure.class, Acting.by(actor, () -> operations.runLog(R1, 2, "node-a")));
      assertEquals(codes.get(i), refused.errorCode(), actor.toString());
      assertEquals(messages.get(i), refused.errorMessage(), actor.toString());
      assertEquals(fixes.get(i), refused.remedy().plain(), actor.toString());
    }
  }

  /**
   * Whether the caller may read a run's log is asked before where the run executed, as a stop asks
   * it: a viewer and a member the run is not for hear why, not that another box holds the log.
   */
  @Test
  void aForeignRunsLogTellsWhoMayNotReadItWhyBeforeWhereItRuns() throws Exception {
    var operations = opsWithLocalRunAndSpec(shell().on("incus list ^acme$", RUNNING_JSON));

    var viewer =
        assertInstanceOf(
            Result.Failure.class,
            Acting.by(
                new Actor(LOCAL_HANDLE, Role.VIEWER, Actor.Lane.API),
                () -> operations.runLog(R1, 2, "sumesh")));
    var other =
        assertInstanceOf(
            Result.Failure.class,
            Acting.by(
                new Actor("raj", Role.MEMBER, Actor.Lane.API),
                () -> operations.runLog(R1, 2, "sumesh")));

    assertEquals(ErrorCode.READ_ONLY_CREDENTIAL, viewer.errorCode());
    assertEquals(ErrorCode.FORBIDDEN_NOT_ASSIGNEE, other.errorCode());
    assertEquals(
        "Run " + R1 + " belongs to spec 'auth', owned by 'node-a' and 'me', not you.",
        other.errorMessage());
    assertEquals("Only node-a or me or an admin may access this run.", other.remedy().plain());
  }

  @Test
  void stopRunRefusesAMemberWhoIsNotTheRunSpecAssignee() throws Exception {
    var operations = opsWithLocalRunAndSpec(shell().on("incus list ^acme$", RUNNING_JSON));

    var other = new Actor("raj", Role.MEMBER, Actor.Lane.API);
    assertError(
        ErrorCode.FORBIDDEN_NOT_ASSIGNEE, Acting.by(other, () -> operations.stopRun(R1, "node-a")));
  }

  @Test
  void runLogTailsTheRunScopedLogForALocalRun() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("tail -n 2 -- " + RUN_LOG, "one\ntwo\n"));

    var result = Acting.by(ADMIN, () -> operations.runLog(R1, 2, "node-a"));

    assertEquals(List.of("one", "two"), get(result, "lines"));
    assertEquals(R1, get(result, "run_id"));
  }

  @Test
  void runLogStillReadsTheReviewLogOfAReviewRunRecordedBeforeTheUpgrade() throws Exception {
    var legacy = "/home/dev/.sail/runs/" + R1 + "/review.log";
    var shell =
        shell().on("incus list ^acme$", RUNNING_JSON).on("tail -n 2 -- " + legacy, "verdict\n");
    var operations =
        operationsWithStores(
            baseYaml(),
            shell,
            null,
            s -> {},
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "review",
                    "codex",
                    "feat/auth",
                    "review it",
                    null,
                    null,
                    legacy,
                    "sail-review-" + R1));

    assertEquals(
        List.of("verdict"),
        get(Acting.by(ADMIN, () -> operations.runLog(R1, 2, "node-a")), "lines"),
        "a review that ran before every lane logged to agent.log keeps its log after the upgrade");
  }

  @Test
  void runLogIgnoresAForgedPersistedLogPath() throws Exception {
    var shell =
        shell().on("incus list ^acme$", RUNNING_JSON).on("tail -n 2 -- " + RUN_LOG, "safe\n");
    var operations =
        operationsWithStores(
            baseYaml(),
            shell,
            null,
            s -> {},
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "build",
                    "claude-code",
                    null,
                    null,
                    null,
                    null,
                    "/home/dev/.ssh/id_ed25519",
                    "sail-agent-" + R1));

    assertEquals(
        List.of("safe"), get(Acting.by(ADMIN, () -> operations.runLog(R1, 2, "node-a")), "lines"));
    assertTrue(shell.invocations().stream().noneMatch(cmd -> cmd.contains("id_ed25519")));
  }

  @Test
  void runLogHandlesAMissingLogFile() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("tail -n 200 -- " + RUN_LOG, new ShellExec.Result(1, "", "No such file")));

    assertEquals(
        "No log found for this run.",
        get(Acting.by(ADMIN, () -> operations.runLog(R1, 200, "node-a")), "error"));
  }

  @Test
  void runLogMapsThrownCommandsToApiError() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .throwOn("tail -n 200 -- " + RUN_LOG, new IOException("no shell")));

    assertError(
        ErrorCode.COMMAND_FAILED, Acting.by(ADMIN, () -> operations.runLog(R1, 200, "node-a")));
  }

  @Test
  void runLogRefusesAForeignRunWithStructuredProvenance() throws Exception {
    var operations = opsWithRun(shell().on("incus list ^acme$", RUNNING_JSON));

    var result = Acting.by(ADMIN, () -> operations.runLog(R1, 200, "sumesh"));

    assertError(ErrorCode.RUN_ON_OTHER_NODE, result);
    var fields =
        result.fieldErrors().stream()
            .collect(Collectors.toMap(FieldError::field, FieldError::message));
    assertEquals("node-a", fields.get("node"));
    assertEquals("auth", fields.get("spec"));
    assertEquals("acme", fields.get("project"));
  }

  @Test
  void aRunWithABlankNodeFailsClosedAsForeign() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell(),
            null,
            s -> {},
            runs ->
                runs.create(
                    R2,
                    "acme",
                    "auth",
                    "",
                    "build",
                    "claude-code",
                    null,
                    null,
                    null,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R2));

    assertError(
        ErrorCode.RUN_ON_OTHER_NODE, Acting.by(ADMIN, () -> operations.runLog(R2, 200, "node-a")));
  }

  @Test
  void aBlankNodeRunIsLocalToABoxThatHasNoHandle() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON).on("tail -n 2 -- " + R2_LOG, "hi\n"),
            null,
            s -> {},
            runs ->
                runs.create(
                    R2,
                    "acme",
                    "auth",
                    "",
                    "build",
                    "claude-code",
                    null,
                    null,
                    null,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R2));

    assertEquals(List.of("hi"), get(Acting.by(ADMIN, () -> operations.runLog(R2, 2, "")), "lines"));
  }

  @Test
  void aStampedRunIsForeignToABoxThatHasNoHandle() throws Exception {
    var operations = opsWithRun(shell().on("incus list ^acme$", RUNNING_JSON));

    assertError(
        ErrorCode.RUN_ON_OTHER_NODE, Acting.by(ADMIN, () -> operations.runLog(R1, 200, "")));
  }

  @Test
  void runLogUnknownRunIsNotFound() throws Exception {
    var operations = opsWithRun(shell());

    assertError(
        ErrorCode.RUN_NOT_FOUND, Acting.by(ADMIN, () -> operations.runLog("nope", 200, "node-a")));
  }

  @Test
  void runsListAndDetailExposeNodeProvenance() throws Exception {
    var operations = opsWithRun(shell());

    assertEquals(1, ((List<?>) get(operations.runs("acme", null), "runs")).size());
    assertEquals("node-a", get(operations.run(R1), "node"));
    assertError(ErrorCode.RUN_NOT_FOUND, operations.run("nope"));
  }

  @Test
  void stopRunRefusesAForeignRun() throws Exception {
    var operations = opsWithRun(shell().on("incus list ^acme$", RUNNING_JSON));

    assertError(
        ErrorCode.RUN_ON_OTHER_NODE, Acting.by(ADMIN, () -> operations.stopRun(R1, "sumesh")));
  }

  @Test
  void stopRunReturnsNoAgentRunningForALocalRunWithNoLiveProcess() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on(
                    "cat /home/dev/.sail/runs/" + R1 + "/agent.pid",
                    new ShellExec.Result(1, "", "missing")));

    assertEquals(false, get(Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a")), "stopped"));
  }

  @Test
  void stopRunOnAnAlreadyFinishedRunKillsNothing() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            s -> {},
            runs -> {
              runs.create(
                  R1,
                  "acme",
                  "auth",
                  "node-a",
                  "build",
                  "claude-code",
                  "feat/auth",
                  "do it",
                  123,
                  null,
                  RUN_LOG,
                  "sail-agent-" + R1);
              TestRuns.complete(runs, R1, "completed", 0);
            });

    var result = Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a"));

    assertEquals(false, get(result, "stopped"));
    assertEquals("run_not_running", get(result, "reason"));
  }

  @Test
  void stopRunRefusesAStalePidFileNamingAPidTheRunDoesNotOwn() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", "999")
            .on("kill -0 999", "")
            .on("cat /home/dev/.sail/runs/" + R1 + "/agent-session.json", "{\"task\": \"other\"}");
    var operations = opsWithRun(shell);

    var error = Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a"));

    assertError(ErrorCode.CONFLICT, error);
  }

  @Test
  void stopRunStopsOnlyItsOwnRunsUnit() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("runs/" + R1 + "/agent.pid", "123")
            .on("--signal=SIGTERM", "")
            .on("systemctl --user show", "ActiveState=inactive\nExecMainStatus=0\n")
            .onSequence(
                "kill -0 123", new ShellExec.Result(0, "", ""), new ShellExec.Result(1, "", ""));
    var operations =
        operationsWithStores(
            baseYaml(),
            shell,
            null,
            s2 -> {},
            runs -> {
              reserveBuild(runs, R1, "auth", "api", 123);
              reserveBuild(runs, R2, "billing", "web", 456);
              ReviewRuns.reserve(
                  runs, R3, R3, "acme", "search", "node-a", Lane.REVIEW, "codex", List.of("docs"));
            });

    var result = Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a"));

    assertEquals(true, get(result, "stopped"));
    assertTrue(
        shell.invocations().stream().anyMatch(cmd -> cmd.contains("runs/" + R1 + "/agent.pid")),
        "the stop reads the run's own pid file");
    assertTrue(
        shell.invocations().stream().noneMatch(cmd -> cmd.contains(R2) || cmd.contains(R3)),
        "the concurrent build's and the concurrent reviewer's units and files are untouched");
    assertTrue(
        shell.invocations().stream().noneMatch(cmd -> cmd.contains("kill 456")),
        "the concurrent run's agent is never signalled");
  }

  @Test
  void agentStatusListsEveryLocalRunningRunWhicheverItsLaneProbedOnItsOwnUnit() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("runs/" + R1 + "/agent.pid", "123")
            .on("kill -0 123", "")
            .on("runs/" + R2 + "/agent.pid", "456")
            .on("kill -0 456", new ShellExec.Result(1, "", "gone"))
            .on("runs/" + R3 + "/agent.pid", "789")
            .on("kill -0 789", "");
    var operations =
        operationsWithStores(
            baseYaml(),
            shell,
            null,
            s2 -> {},
            runs -> {
              reserveBuild(runs, R1, "auth", "api", 123);
              reserveBuild(runs, R2, "billing", "web", 456);
              ReviewRuns.reserve(
                  runs, R3, R3, "acme", "search", "node-a", Lane.REVIEW, "codex", List.of("docs"));
            });

    var result = operations.agentStatus("acme", "node-a");

    assertEquals(true, get(result, "agent_running"));
    var runs = (List<?>) get(result, "runs");
    assertEquals(3, runs.size(), "every local running run is listed");
    var encoded = ApiJson.withSchema(result.orThrow()).toString();
    assertTrue(encoded.contains(R1) && encoded.contains(R2), encoded);
    assertTrue(
        encoded.contains(AgentUnit.forRun(R3).logPath()),
        "a reviewer is a run like a build: listed, under its own run-scoped log");
    assertTrue(
        shell.invocations().stream().anyMatch(cmd -> cmd.contains("runs/" + R3 + "/agent.pid")),
        "and probed on its own unit's files");
  }

  private static void reserveBuild(RunStore runs, String id, String specId, String repo, int pid) {
    runs.reserveDispatch(
        id,
        "acme",
        specId,
        "node-a",
        "build",
        List.of(repo),
        "claude-code",
        "feat/" + specId,
        "do it",
        AgentUnit.forRun(id).logPath(),
        AgentUnit.forRun(id).unitName());
    runs.updateProcess(id, pid, null, null);
  }

  @Test
  void agentStatusReportsNoSessionWhenNoRunIsRunning() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(), shell().on("incus list ^acme$", RUNNING_JSON), null, s2 -> {}, runs -> {});

    var result = operations.agentStatus("acme", "node-a");

    assertEquals(false, get(result, "agent_running"));
    assertEquals(0, ((List<?>) get(result, "runs")).size());
  }

  @Test
  void agentStatusListsAnAdhocRunLikeAnySession() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", "123")
                .on("kill -0 123", "")
                .on(
                    "cat /home/dev/.sail/runs/" + R1 + "/agent-session.json",
                    "{\"task\": \"ad hoc\"}"),
            null,
            s2 -> {},
            runs ->
                runs.reserveDispatch(
                    R1,
                    "acme",
                    "",
                    "node-a",
                    "adhoc",
                    List.of(),
                    "claude-code",
                    null,
                    "ad hoc",
                    RUN_LOG,
                    "sail-agent-" + R1));

    var result = operations.agentStatus("acme", "node-a");

    assertEquals(true, get(result, "agent_running"));
    assertEquals("ad hoc", get(result, "task"));
    assertEquals(1, ((List<?>) get(result, "runs")).size());
  }

  @Test
  void dispatchLaunchesBackgroundAgent() throws Exception {
    var runs = new AtomicReference<RunStore>();
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("agent.pid", "4242")
            .on("kill -0 4242", new ShellExec.Result(1, "", "missing"))
            .on("agent-session.json", "{\"task\": \"work\"}")
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("mkdir -p /home/dev/.sail", "")
            .on("claude", "");
    var operations =
        operationsWithStores(
            baseYaml(), shell, null, SailOperationsTest::seedAuthBillingSetup, runs::set);

    var result = dispatch(operations, "acme", request("auth"));

    assertEquals(true, get(result, "dispatched"));
    assertTrue(get(result, "agent").toString().contains("mode=background"));
    var recorded = runs.get().listForProject("acme");
    assertEquals(1, recorded.size(), "a background dispatch records its run in the aggregate");
    assertEquals("running", recorded.getFirst().status());
    assertEquals(4242, recorded.getFirst().pid(), "the launched agent's pid is stamped on the run");
    var ownFiles = AgentUnit.runDir(recorded.getFirst().id());
    var runFileCommands =
        shell.invocations().stream()
            .map(command -> command.replace(AgentUnit.RUNS_DIR + "/**", "<every run>"))
            .filter(command -> command.contains(AgentUnit.RUNS_DIR + "/"))
            .toList();
    assertFalse(runFileCommands.isEmpty(), "the launch writes its run's files");
    assertTrue(
        runFileCommands.stream().allMatch(command -> command.contains(ownFiles)),
        "a dispatch touches no run's files but its own: a reviewer may be at work beside it");
  }

  @Test
  void aForegroundRunRecordsItsDurableRunScopedIdentity() throws Exception {
    var runs = new AtomicReference<RunStore>();
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
            .on("agent.pid", "123")
            .on("kill -0 123", "")
            .on("agent-session.json", "{\"task\": \"work\"}")
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("mkdir -p /home/dev/.sail", "")
            .on("bash -l -c", "");
    var operations =
        operationsWithStores(
            baseYaml(), shell, null, SailOperationsTest::seedAuthBillingSetup, runs::set);

    dispatch(operations, "acme", request("auth", "foreground", false));

    var recorded = runs.get().listForProject("acme").getFirst();
    assertEquals(
        "sail-agent-" + recorded.id(),
        recorded.unit(),
        "a foreground session records the same durable run-scoped identity as a background one");
    assertEquals(123, recorded.pid(), "the session's pid is stamped from its run-scoped pid file");
  }

  /** A spec's Codex run on its person's stored key, the provider fixing the key's address. */
  private static final String CODEX_ON_ITS_PERSONS_KEY =
      "codex exec --dangerously-bypass-approvals-and-sandbox --dangerously-bypass-hook-trust -c"
          + " model_provider=sail_ID -c 'model_providers.sail_ID={name=\"OpenAI\","
          + " base_url=\"https://api.openai.com/v1\", env_key=\"CODEX_API_KEY\","
          + " wire_api=\"responses\"}' -c 'shell_environment_policy.set.CODEX_API_KEY=\"\"'"
          + " --model gpt-5.5";

  @Test
  void dispatchUsesSpecAgentWhenPresent() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("mkdir -p /home/dev/.sail", "")
            .on("codex exec --dangerously-bypass-approvals-and-sandbox", "");
    var operations =
        operationsWithStore(
            baseYaml(),
            shell,
            store ->
                seedSpec(
                    store,
                    "auth",
                    "Add auth",
                    "pending",
                    List.of(),
                    "Do auth",
                    "codex",
                    "gpt-5.5",
                    "high",
                    null));

    var result = dispatch(operations, "acme", request("auth"));

    assertEquals(true, get(result, "dispatched"));
    assertTrue(get(result, "spec").toString().contains("agent=codex"));
    assertTrue(get(result, "spec").toString().contains("model=gpt-5.5"));
    assertTrue(get(result, "spec").toString().contains("reasoning_effort=high"));
    assertTrue(get(result, "agent").toString().contains("type=codex"));
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                command ->
                    command
                            .replaceAll("sail_[0-9a-f]{12}", "sail_ID")
                            .contains(CODEX_ON_ITS_PERSONS_KEY)
                        && command.contains("model_reasoning_effort='\"high\"'")),
        "the run's key goes to the OpenAI API alone, by the provider on its command line");
    assertFalse(
        shell.invocations().stream().anyMatch(command -> command.contains("claude --print")));
  }

  /**
   * L2 in the foreground shape: a spec's foreground Codex run on its person's key keeps the
   * provider that fixes the key's address, as a background run does.
   */
  @Test
  void aForegroundCodexRunSendsItsPersonsKeyToTheOpenAiApiAlone() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
            .on("agent.pid", "123")
            .on("kill -0 123", "")
            .on("agent-session.json", "{\"task\": \"work\"}")
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("mkdir -p /home/dev/.sail", "")
            .on("bash -l -c", "");
    var operations =
        operationsWithStore(
            baseYaml(),
            shell,
            store ->
                seedSpec(
                    store,
                    "auth",
                    "Add auth",
                    "pending",
                    List.of(),
                    "Do auth",
                    "codex",
                    "gpt-5.5",
                    null,
                    null));

    var result = dispatch(operations, "acme", request("auth", "foreground", false));

    assertTrue(get(result, "agent").toString().contains("mode=foreground"), result.toString());
    assertTrue(
        shell.invocations().stream()
            .anyMatch(
                command ->
                    command.contains("bash -l -c")
                        && command
                            .replaceAll("sail_[0-9a-f]{12}", "sail_ID")
                            .contains(CODEX_ON_ITS_PERSONS_KEY)),
        "the foreground run's key goes to the OpenAI API alone, by its command line's provider");
  }

  @Test
  void dispatchLaunchesForegroundAgentAndReturnsSessionDetails() throws Exception {
    var operations =
        operations(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("agent.pid", "123")
                .on("kill -0 123", "")
                .on("agent-session.json", "{\"task\": \"work\"}")
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("mkdir -p /home/dev/.sail", "")
                .on("bash -l -c", ""));

    var result = dispatch(operations, "acme", request("auth", "foreground", false));

    assertTrue(get(result, "agent").toString().contains("mode=foreground"));
    assertTrue(get(result, "agent").toString().contains("pid=123"));
  }

  @Test
  void dispatchMapsUnexpectedFailures() throws Exception {
    var operations = operations(baseYaml(), shell().on("incus list ^acme$", RUNNING_JSON));

    var error = dispatch(operations, "acme", null);

    assertError(ErrorCode.INTERNAL, error);
  }

  @Test
  void serverStartConstructorWiresTheRunLane() throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, baseYaml());
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var operations =
        new SailOperations(
            shell().on("incus list ^acme$", RUNNING_JSON),
            TestProjects.reading(yaml),
            new EventBus(),
            new SpecStore(db),
            new ReviewStore(db),
            new RunStore(db),
            new ProjectStore(db),
            SyncScheduler.disabled(),
            new FdeStore(db),
            SessionYield.NONE);

    var result = operations.runs("acme", null);

    assertTrue(result.isSuccess());
  }

  @Test
  void serverStartConstructorWiresTheMessageLane() throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, baseYaml());
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var specStore = new SpecStore(db);
    seedSpec(specStore, "auth", "Add auth", "pending", List.of(), "Do auth");
    var operations =
        new SailOperations(
                shell(),
                TestProjects.reading(yaml),
                new EventBus(),
                specStore,
                new ReviewStore(db),
                new RunStore(db),
                new ProjectStore(db),
                SyncScheduler.disabled(),
                new FdeStore(db),
                SessionYield.NONE)
            .useMessages(new MessageStore(db))
            .useRooms(new RoomStore(db));

    var result =
        Actor.call(
            new Actor("sail", Role.ADMIN, Actor.Lane.API),
            () ->
                operations.postRoomMessage(
                    "auth",
                    new SpecMessageRequest("Ready", null, MessageStore.Mark.PLAIN),
                    "sail"));

    assertTrue(result.isSuccess());
  }

  /**
   * Operations on a node whose FDE {@code handle} names when asked, over {@code db}, whose roster
   * holds uday, an admin, and ada, a member granted acme alone.
   */
  private SailOperations nodeOf(Sqlite db, Supplier<String> handle) throws IOException {
    return boxOf(db, () -> new SyncConfig("node", "main", handle.get(), "box"));
  }

  /** As {@link #nodeOf}, on a box whose identity {@code config} gives when asked. */
  private SailOperations boxOf(Sqlite db, Supplier<SyncConfig> config) throws IOException {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, baseYaml());
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var fdeStore = new FdeStore(db);
    Acting.system(
        () -> {
          fdeStore.add("uday", "Uday", "uday@example.dev", "admin");
          fdeStore.add("ada", "Ada", "ada@example.dev", "member");
          fdeStore.restrict("ada");
          fdeStore.grant("ada", "acme");
        });
    return new SailOperations(
            shell(),
            TestProjects.reading(yaml),
            new EventBus(),
            new SpecStore(db),
            new ReviewStore(db),
            new RunStore(db),
            new ProjectStore(db),
            SyncScheduler.disabled(),
            fdeStore,
            SessionYield.NONE)
        .useBoxCredentials(new BoxCredentialStore(db))
        .useControlPlane(
            db,
            tempDir,
            new SyncOperations(
                db,
                "box",
                tempDir,
                config,
                target -> {
                  throw new IOException("main unavailable");
                }));
  }

  @Test
  void boxCredentialResolvesToTheBoxsOwnPersonWhenAskedAndFailsClosed() throws Exception {
    var box = new AtomicReference<>("uday");
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    var operations = nodeOf(db, box::get);
    var boxStore = new BoxCredentialStore(db);

    var udays = boxStore.replace("uday");
    assertEquals(
        Optional.of(new Actor("uday", Role.ADMIN, Actor.Lane.CONTAINER)),
        operations.boxActorForCredential(udays));
    assertTrue(operations.boxActorForCredential("sailbox_wrong").isEmpty());

    box.set("ada");
    assertEquals(
        Optional.empty(),
        operations.boxActorForCredential(udays),
        "a credential minted for an FDE the box no longer is stands for no one");
    assertEquals(
        Optional.of(
            new Actor("ada", Role.MEMBER, Actor.Lane.CONTAINER)
                .withScope(ProjectScope.of(List.of("acme")))),
        operations.boxActorForCredential(boxStore.replace("ada")),
        "the box's person, with their role and scope");

    box.set("departed");
    assertTrue(
        operations.boxActorForCredential(boxStore.replace("departed")).isEmpty(),
        "a handle absent from the roster must refuse");
  }

  @Test
  void boxCredentialStandsForNoOneOnMainOrAStandaloneBox() throws Exception {
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    var box = new AtomicReference<>(new SyncConfig("main", null, "uday", "box"));
    var operations = boxOf(db, box::get);
    var udays = new BoxCredentialStore(db).replace("uday");

    assertEquals(
        Optional.empty(),
        operations.boxActorForCredential(udays),
        "every person's workspace on main reads the mount, so none acts as main's person");

    box.set(new SyncConfig(null, null, "uday", "box"));
    assertEquals(Optional.empty(), operations.boxActorForCredential(udays));

    box.set(new SyncConfig("node", "main", "uday", "box"));
    assertEquals(
        Optional.of(new Actor("uday", Role.ADMIN, Actor.Lane.CONTAINER)),
        operations.boxActorForCredential(udays),
        "a node is its person's own box");
  }

  @Test
  void aRunActingForNoFdeSeesWhatTheBoxsPersonSees() throws Exception {
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    var operations = nodeOf(db, () -> "ada");
    var ownerless =
        new RunStore.RunRow(
            "run-1",
            "acme",
            "auth",
            "ada",
            "build",
            "claude-code",
            "feat/auth",
            "task",
            null,
            null,
            "running",
            null,
            null,
            null,
            Instant.EPOCH,
            null,
            List.of(),
            null,
            "claude/r1",
            null);

    var actor = operations.runActor(ownerless).orElseThrow();

    assertEquals(
        new Actor("claude/r1", Role.MEMBER, Actor.Lane.AGENT, null)
            .withScope(ProjectScope.of(List.of("acme"))),
        actor.withWork(null));
    assertEquals(
        List.of("acme", "auth", "auth"),
        List.of(actor.work().project(), actor.work().spec(), actor.work().room()),
        "it works its spec, conversing in the spec's own id once this box holds the spec no more");
  }

  @Test
  void boxCredentialLaneFailsClosedWhenUnwired() {
    assertTrue(
        new SailOperations(shell(), ProjectReader.ofCatalog(null))
            .boxActorForCredential("sailbox_x")
            .isEmpty());
  }

  @Test
  void dispatchRestartWithoutASpecIdIsACallerError() throws Exception {
    var operations =
        operationsWithStore(baseYaml(), idleShell(), SailOperationsTest::seedAuthBillingSetup);

    var error =
        dispatch(operations, "acme", new DispatchRequest(null, "background", false, null, true));

    assertError(ErrorCode.INVALID_REQUEST, error);
    assertTrue(fullError(error).contains("spec id"), fullError(error));
  }

  @Test
  void dispatchWithoutRestartOnANonPendingSpecKeepsTheStructuredRefusal() throws Exception {
    var stores = new SpecStore[1];
    var operations =
        operationsWithStore(
            baseYaml(),
            idleShell(),
            store -> {
              stores[0] = store;
              seedSpec(store, "auth", "Add auth", "review", List.of(), "Do auth");
            });

    var error = dispatch(operations, "acme", request("auth"));

    assertError(ErrorCode.SPEC_NOT_READY, error);
    assertEquals(
        "To dispatch it again, run spec dispatch -p acme --spec auth --restart (this resets its"
            + " status to pending and records the restart as a lifecycle event).",
        error.remedy().described());
    assertEquals(
        List.of(Remedy.sail("spec dispatch", "-p", "acme", "--spec", "auth", "--restart")),
        error.remedy().commands());
    assertEquals(SpecStatus.REVIEW, stores[0].findById("auth").orElseThrow().status());
  }

  @Test
  void serverStartConstructorRestartsADoneSpecOntoItsPriorBranch() throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, branchYaml());
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var store = new SpecStore(db);
    seedSpec(
        store, "auth", "Add auth", "done", List.of(), "Do auth", null, null, null, "sail/auth");
    var fdeStore = new FdeStore(db);
    fdeStore.add(LOCAL_HANDLE, null, null, "admin");
    TestLogins.store(db, LOCAL_HANDLE);
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("mkdir -p /home/dev/.sail", "")
            .on("git -C /home/dev/workspace/app rev-parse --is-inside-work-tree", "true\n")
            .on("rev-parse --verify --quiet refs/heads/sail/auth", "")
            .on("git -C /home/dev/workspace/app switch --quiet sail/auth", "")
            .on("systemd-run --user", "")
            .on("claude", "");
    var operations =
        new SailOperations(
            shell,
            TestProjects.reading(yaml),
            null,
            store,
            new ReviewStore(db),
            new RunStore(db),
            new ProjectStore(db),
            SyncScheduler.disabled(),
            fdeStore,
            SessionYield.NONE);

    var result =
        dispatch(operations, "acme", new DispatchRequest("auth", "background", false, null, true));

    assertEquals(true, get(result, "dispatched"));
    assertEquals(true, get(result, "restarted"));
    assertTrue(get(result, "spec").toString().contains("sail/auth"));
    assertEquals(SpecStatus.IN_PROGRESS, store.findById("auth").orElseThrow().status());
    assertTrue(
        shell.invocations().stream()
            .anyMatch(command -> command.contains("switch --quiet sail/auth")),
        "a restart force-checks out the prior branch instead of failing on the collision");
    assertFalse(
        shell.invocations().stream().anyMatch(command -> command.contains("checkout -b")),
        "a restart never creates a fresh branch when the prior one exists");
  }

  @Test
  void aDryRunWithRestartSaysTheRestartAndLeavesTheSpecAsItWas() throws Exception {
    var stores = new SpecStore[1];
    var operations =
        operationsWithStore(
            branchYaml(),
            idleShell()
                .on("git -C /home/dev/workspace/app rev-parse --is-inside-work-tree", "true\n")
                .on("rev-parse --verify --quiet refs/heads/sail/auth", "")
                .on("git -C /home/dev/workspace/app switch --quiet sail/auth", ""),
            store -> {
              stores[0] = store;
              seedSpec(
                  store,
                  "auth",
                  "Add auth",
                  "review",
                  List.of(),
                  "Do auth",
                  null,
                  null,
                  null,
                  "sail/auth");
            });

    var result =
        dispatch(operations, "acme", new DispatchRequest("auth", "background", true, null, true));

    assertEquals(true, get(result, "dispatched"));
    assertEquals(true, get(result, "restarted"), "it says the restart a real dispatch would make");
    assertEquals(
        SpecStatus.REVIEW,
        stores[0].findById("auth").orElseThrow().status(),
        "a dry run rehearses the claim and writes nothing, a restart's included");
  }

  @Test
  void dispatchOnAnUnconfiguredRepoIsACallerErrorNamingTheRepo() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            SailOperationsTest::seedAuthBillingSetup);

    var error =
        dispatch(
            operations,
            "acme",
            new DispatchRequest("auth", "background", true, List.of("scim-sql")));

    assertError(ErrorCode.INVALID_REQUEST, error);
    assertTrue(fullError(error).contains("scim-sql"));
  }

  @Test
  void dispatchMapsLaunchFailure() throws Exception {
    var runs = new AtomicReference<RunStore>();
    var operations =
        operationsWithStores(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("-- mkdir -p /home/dev/.sail", "")
                .on("claude", new ShellExec.Result(1, "", "missing cli")),
            null,
            SailOperationsTest::seedAuthBillingSetup,
            runs::set);

    var error = dispatch(operations, "acme", request("auth"));

    assertError(ErrorCode.AGENT_LAUNCH_FAILED, error);
    var recorded = runs.get().listForProject("acme");
    assertEquals(1, recorded.size(), "a failed launch still leaves its run row, marked failed");
    assertEquals("failed", recorded.getFirst().status());
  }

  @Test
  void dispatchLaunchesWatcherWhenGuardrailsAreConfigured() throws Exception {
    var launched = new LinkedHashMap<String, Object>();
    var operations =
        operations(
            guardrailsYaml(),
            shell()
                .on("sail-watch-", new ShellExec.Result(1, "", "no systemd scope here"))
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("-- mkdir -p /home/dev/.sail", "")
                .on("claude", ""),
            (command, logPath) -> {
              launched.put("command", command);
              launched.put("log_path", logPath.toString());
              return 4242L;
            });

    dispatch(operations, "acme", request("auth"));

    assertTrue(launched.get("command").toString().contains("agent, watch, acme"));
    assertTrue(launched.get("log_path").toString().endsWith("watch.log"));
  }

  @Test
  void dispatchMapsWatcherFailureToLaunchFailure() throws Exception {
    var operations =
        operations(
            guardrailsYaml(),
            shell()
                .on("sail-watch-", new ShellExec.Result(1, "", "no systemd scope here"))
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("-- mkdir -p /home/dev/.sail", "")
                .on("claude", ""),
            (command, logPath) -> {
              throw new IOException("watch failed");
            });

    var error = dispatch(operations, "acme", request("auth"));

    assertError(ErrorCode.AGENT_LAUNCH_FAILED, error);
  }

  @Test
  void dispatchRecordsTheWatcherPidOnTheSessionStartedEvent() throws Exception {
    var yaml = tempDir.resolve("sail-watcher-pid.yaml");
    Files.writeString(yaml, guardrailsYaml());
    var db = databases.open(tempDir.resolve("watcher-pid.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var store = new SpecStore(db);
    seedAuthBillingSetup(store);
    var shell =
        shell()
            .on("sail-watch-", new ShellExec.Result(1, "", "no systemd scope here"))
            .on("incus list ^acme$", RUNNING_JSON)
            .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
            .on("agent.pid", "123")
            .on("kill -0 123", "")
            .on("agent-session.json", "{\"task\": \"work\"}")
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("-- mkdir -p /home/dev/.sail", "")
            .on("claude", "");
    try (var bus = new EventBus()) {
      var started = new AtomicReference<Event>();
      var latch = new CountDownLatch(1);
      bus.subscribe(
          BusTesting.latching(
              new EventSubscriber() {
                @Override
                public String name() {
                  return "capture";
                }

                @Override
                public Predicate<Event> filter() {
                  return e -> Event.WellKnownTypes.AGENT_SESSION_STARTED.equals(e.type());
                }

                @Override
                public void onEvent(Event event) {
                  started.set(event);
                }
              },
              latch));
      TestLogins.store(db, LOCAL_HANDLE);
      var operations =
          new SailOperations(
              shell,
              TestProjects.reading(yaml),
              (cmd, log) -> 4242L,
              bus,
              store,
              null,
              null,
              new ProjectStore(db),
              ConnectEnvironment.detector(),
              SyncScheduler.disabled(),
              new FdeStore(db),
              SessionYield.NONE);

      dispatch(operations, "acme", request("auth"));

      BusTesting.awaitDelivery(latch);
      assertEquals(4242L, started.get().data().get(Event.WellKnownData.WATCHER_PID));
    } finally {
      db.close();
    }
  }

  private static RunStore.RunRow runRow(String runId, String unit) {
    return new RunStore.RunRow(
        runId,
        "acme",
        "auth",
        "node-a",
        "build",
        "claude-code",
        "feat/auth",
        "do it",
        123,
        null,
        "running",
        null,
        "/home/dev/.sail/runs/" + runId + "/agent.log",
        unit,
        Instant.EPOCH,
        null,
        List.of(),
        null,
        null,
        null);
  }

  @Test
  void theReviewLanesTheServerHandsThePipelineAreItsDispatchLanes() throws Exception {
    var operations =
        operations(
            guardrailsYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            (command, logPath) -> 4242L);

    assertEquals(
        List.of(),
        operations
            .reviewLanes()
            .ensureCommitted(RunPlace.of("acme", "auth"), List.of(), "feat/auth", "fix"),
        "a spec with no repos has nothing to rescue");
  }

  @Test
  void aReArmedWatcherIsHandedItsRunsLanesLimits() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .on("systemd-run --user", new ShellExec.Result(0, "", ""));
    var operations =
        operations(
            """
            name: acme
            agent:
              type: claude-code
              guardrails:
                max_duration: 6h
            pipeline:
              guardrails:
                max_duration: 90m
            """,
            shell,
            (command, logPath) -> 4242L);
    var reviewer =
        new RunStore.RunRow(
            R1,
            "acme",
            "auth",
            "node-a",
            "review",
            "codex",
            null,
            "t",
            null,
            null,
            "running",
            null,
            null,
            "sail-agent-" + R1,
            Instant.EPOCH,
            null,
            List.of(),
            null,
            null,
            null);

    operations.relaunchWatcher(reviewer).orElseThrow();

    var spawned =
        shell.invocations.stream()
            .filter(invocation -> invocation.contains("systemd-run --user"))
            .findFirst()
            .orElseThrow();
    assertTrue(spawned.endsWith("--action stop --spec auth --max-duration 90m"), spawned);
  }

  @Test
  void relaunchWatcherLaunchesAUnitAndNeverFallsBackToAPlainProcess() throws Exception {
    var operations =
        operations(
            guardrailsYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("systemd-run --user", new ShellExec.Result(0, "", "")),
            (command, logPath) -> {
              throw new IOException("relaunch must never use the process fallback");
            });

    var unit = operations.relaunchWatcher(runRow(R1, "sail-agent-" + R1)).orElseThrow();

    assertEquals(new WatcherSpawner.Unit("sail-watch-" + R1, "user", false), unit);
  }

  @Test
  void relaunchWatcherIsEmptyWhenNoSystemdScopeAccepts() throws Exception {
    var operations =
        operations(
            guardrailsYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            (command, logPath) -> 4242L);

    assertTrue(operations.relaunchWatcher(runRow(R1, "sail-agent-" + R1)).isEmpty());
  }

  @Test
  void relaunchWatcherIsEmptyWhenTheProjectDeclaresNoAgent() throws Exception {
    var operations =
        operations(
            """
            name: acme
            """,
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("systemd-run --user", new ShellExec.Result(0, "", "")),
            (command, logPath) -> 4242L);

    assertTrue(operations.relaunchWatcher(runRow(R1, "sail-agent-" + R1)).isEmpty());
  }

  @Test
  void dispatchStampsTheComputedBranchOnTheSpec() throws Exception {
    var stores = new SpecStore[1];
    var operations =
        operationsWithStore(
            branchYaml(),
            launching(shell())
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")),
            store -> {
              stores[0] = store;
              seedAuthBillingSetup(store);
            });

    dispatch(operations, "acme", request("auth", "background", false));

    assertEquals("sail/auth", stores[0].findById("auth").orElseThrow().branch());
  }

  @Test
  void dispatchCreatesBranchWhenConfigured() throws Exception {
    var operations =
        operations(
            branchYaml(),
            launching(shell())
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("git -C /home/dev/workspace/app rev-parse --is-inside-work-tree", "true\n")
                .on("git -C /home/dev/workspace/app checkout -b sail/auth", ""));

    var result = dispatch(operations, "acme", request("auth", "background", false));

    assertEquals(true, get(result, "branch_created"));
    assertTrue(get(result, "spec").toString().contains("sail/auth"));
  }

  @Test
  void dispatchUsesSpecBranchWhenProvided() throws Exception {
    var operations =
        operationsWithStore(
            branchYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("git -C /home/dev/workspace/app rev-parse --is-inside-work-tree", "true\n")
                .on("git -C /home/dev/workspace/app checkout -b feat/custom", ""),
            store ->
                seedSpec(
                    store,
                    "auth",
                    "Add auth",
                    "pending",
                    List.of(),
                    "Do auth",
                    null,
                    null,
                    null,
                    "feat/custom"));

    var result = dispatch(operations, "acme", request("auth", "background", true));

    assertTrue(get(result, "spec").toString().contains("feat/custom"));
  }

  @Test
  void dispatchSkipsBranchWhenRepoIsMissing() throws Exception {
    var operations =
        operations(
            branchYaml(),
            launching(shell())
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on(
                    "git -C /home/dev/workspace/app rev-parse --is-inside-work-tree",
                    new ShellExec.Result(1, "", "missing")));

    var result = dispatch(operations, "acme", request("auth", "background", false));

    assertEquals(false, get(result, "branch_created"));
  }

  @Test
  void dispatchMapsBranchFailure() throws Exception {
    var operations =
        operations(
            branchYaml(),
            launching(shell())
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
                .on("mkdir -p /home/dev/workspace/specs", "")
                .on("printf '%s'", "")
                .on("git -C /home/dev/workspace/app rev-parse --is-inside-work-tree", "true\n")
                .on(
                    "git -C /home/dev/workspace/app checkout -b sail/auth",
                    new ShellExec.Result(1, "", "exists")));

    var error = dispatch(operations, "acme", request("auth", "background", false));

    assertError(ErrorCode.BRANCH_CREATE_FAILED, error);
  }

  @Test
  void stopRunKillsARunningLocalAgent() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", "123")
                .onSequence(
                    "kill -0 123",
                    new ShellExec.Result(0, "", ""),
                    new ShellExec.Result(0, "", ""),
                    new ShellExec.Result(1, "", ""))
                .on(
                    "cat /home/dev/.sail/runs/" + R1 + "/agent-session.json",
                    "{\"task\": \"work\"}")
                .on("--signal=SIGTERM", "")
                .on("systemctl --user show", "ActiveState=inactive\nExecMainStatus=0\n")
                .on("sleep 3", "")
                .on("rm -f /home/dev/.sail/runs/" + R1 + "/agent.pid", ""));

    var result = Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a"));

    assertEquals(true, get(result, "stopped"));
    assertEquals(123, get(result, "pid"));
  }

  @Test
  void stopRunCancelsTheInProgressSpecBeforeKilling() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", "123")
                .onSequence(
                    "kill -0 123",
                    new ShellExec.Result(0, "", ""),
                    new ShellExec.Result(0, "", ""),
                    new ShellExec.Result(1, "", ""))
                .on(
                    "cat /home/dev/.sail/runs/" + R1 + "/agent-session.json",
                    "{\"task\": \"work\"}")
                .on("--signal=SIGTERM", "")
                .on("systemctl --user show", "ActiveState=inactive\nExecMainStatus=0\n")
                .on("sleep 3", "")
                .on("rm -f /home/dev/.sail/runs/" + R1 + "/agent.pid", ""),
            null,
            s -> seedAssigned(s, "auth", "in_progress", LOCAL_HANDLE),
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "build",
                    "claude-code",
                    "feat/auth",
                    "do it",
                    123,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R1));

    var result = Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a"));

    assertEquals(true, get(result, "stopped"));
    assertEquals(true, get(result, "spec_cancelled"));
  }

  @Test
  void stopRunMapsKillFailure() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", "123")
                .on("kill -0 123", "")
                .on(
                    "cat /home/dev/.sail/runs/" + R1 + "/agent-session.json",
                    "{\"task\": \"work\"}")
                .throwOn("kill 123", new IOException("permission denied")));

    assertError(
        ErrorCode.AGENT_STOP_FAILED, Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a")));
  }

  @Test
  void agentReportReturnsSummary() throws Exception {
    var operations =
        operations(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")));

    var result = operations.agentReport("acme", "node-a");

    assertEquals("acme", get(result, "name"));
    assertEquals("No session", get(result, "session_status"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void agentReportIncludesSpecsFromDatabase() throws Exception {
    var operations =
        operationsWithStore(
            baseYaml(),
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing")),
            store -> seedSpec(store, "search", "Add search", "done", List.of(), "Do search"));

    var result = operations.agentReport("acme", "node-a");

    var specs = (List<Map<String, Object>>) get(result, "specs");
    assertEquals(1, specs.size());
    assertEquals("search", specs.getFirst().get("id"));
  }

  @Test
  void agentReportMapsReporterFailure() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .throwOn("cat /home/dev/.sail/runs/" + R1 + "/agent.pid", new IOException("boom")));

    var error = operations.agentReport("acme", "node-a");

    assertError(ErrorCode.AGENT_REPORT_FAILED, error);
  }

  @Test
  void runLogFailureMapsToApiError() throws Exception {
    var operations =
        opsWithRun(
            shell()
                .on("incus list ^acme$", RUNNING_JSON)
                .on("tail -n 200 -- " + RUN_LOG, new ShellExec.Result(1, "", "permission denied")));

    assertError(
        ErrorCode.AGENT_LOG_FAILED, Acting.by(ADMIN, () -> operations.runLog(R1, 200, "node-a")));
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

  @Test
  void publishEventFailsWhenBusNotWired() throws Exception {
    var operations = operations(baseYaml(), shell());
    var result =
        operations.publishEvent(Event.of("acme", null, "spec_dispatched", "sail", "host-01"));
    assertError(ErrorCode.INTERNAL, result);
  }

  @Test
  void publishEventFailsWithNoControlPlaneToDecideItBy(@TempDir Path tmp) throws Exception {
    try (var bus = new EventBus()) {
      var operations = new SailOperations(shell(), TestProjects.reading(baseYamlPath(tmp)), bus);
      var result =
          Actor.call(
              ADMIN,
              () ->
                  operations.publishEvent(
                      Event.of("acme", null, "spec_dispatched", "sail", "host-01")));
      assertError(ErrorCode.INTERNAL, result);
      assertEquals(0L, bus.stats().published());
    }
  }

  @Test
  void publishEventReturnsStampedIdWhenBusWired(@TempDir Path tmp) throws Exception {
    try (var bus = new EventBus()) {
      var operations = eventOperations(tmp, bus);
      var result =
          Actor.call(
              ADMIN,
              () ->
                  operations.publishEvent(
                      Event.of("acme", null, "spec_dispatched", "sail", "host-01")));
      assertTrue(result.isSuccess());
      assertEquals(1L, get(result, "id"));
      assertNotNull(get(result, "event"));
    }
  }

  @Test
  void specEventsRejectsBadArguments() throws Exception {
    var operations = operations(baseYaml(), shell());
    assertError(ErrorCode.INVALID_REQUEST, operations.specEvents(" ", null, 10));
    assertError(ErrorCode.INVALID_REQUEST, operations.specEvents("auth", -1L, 10));
    assertError(ErrorCode.INVALID_REQUEST, operations.specEvents("auth", null, 0));
    assertError(ErrorCode.INVALID_REQUEST, operations.specEvents("auth", null, 99999));
  }

  @Test
  void specEventsEmptyWhenStoreNotWired() throws Exception {
    var operations = operations(baseYaml(), shell());
    var result = operations.specEvents("auth", null, 10);
    assertTrue(result.isSuccess());
    assertEquals("auth", get(result, "spec"));
    assertEquals(0, get(result, "returned"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void specEventsServesTheScopedRecordOldestFirst() throws Exception {
    var db = databases.open(tempDir.resolve("events-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var events = new EventStore(db);
    events.insert(eventRow("spec_dispatched", "auth", "{\"run_id\": \"r-1\"}"));
    events.insert(eventRow("agent_log_chunk", "auth", "{}"));
    events.insert(eventRow("agent_session_stopped", "payment", "{}"));
    events.insert(eventRow("agent_session_stopped", "auth", "{}"));
    var operations = operations(baseYaml(), shell()).useEvents(events);

    var result = operations.specEvents("auth", null, 10);

    assertTrue(result.isSuccess());
    assertEquals(2, get(result, "returned"));
    var served = (List<Map<String, Object>>) get(result, "events");
    assertEquals(
        List.of("spec_dispatched", "agent_session_stopped"),
        served.stream().map(event -> event.get("type")).toList(),
        "telemetry and other specs never reach the room");
    assertEquals("auth", served.getFirst().get("spec"));
    assertEquals("r-1", ((Map<String, Object>) served.getFirst().get("data")).get("run_id"));
    assertTrue((long) served.getFirst().get("id") < (long) served.getLast().get("id"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void specEventsSinceCursorIsExclusiveAndLimitBounds() throws Exception {
    var db = databases.open(tempDir.resolve("events-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var events = new EventStore(db);
    events.insert(eventRow("spec_dispatched", "auth", "{}"));
    events.insert(eventRow("agent_session_started", "auth", "{}"));
    events.insert(eventRow("agent_session_stopped", "auth", "{}"));
    var operations = operations(baseYaml(), shell()).useEvents(events);

    var all = (List<Map<String, Object>>) get(operations.specEvents("auth", null, 10), "events");
    var cursor = (long) all.getFirst().get("id");
    var after = (List<Map<String, Object>>) get(operations.specEvents("auth", cursor, 1), "events");

    assertEquals(1, after.size());
    assertEquals("agent_session_started", after.getFirst().get("type"));
    assertEquals(
        0, get(operations.specEvents("auth", (long) all.getLast().get("id"), 10), "returned"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void specEventsServesARowWhoseDataNoLongerParses() throws Exception {
    var db = databases.open(tempDir.resolve("events-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var events = new EventStore(db);
    events.insert(eventRow("spec_dispatched", "auth", "{broken"));
    var operations = operations(baseYaml(), shell()).useEvents(events);

    var result = operations.specEvents("auth", null, 10);

    assertTrue(result.isSuccess());
    var served = (List<Map<String, Object>>) get(result, "events");
    assertEquals("spec_dispatched", served.getFirst().get("type"));
  }

  private static EventStore.EventRow eventRow(String type, String specId, String data) {
    return new EventStore.EventRow(
        0, Instant.parse("2026-08-17T00:00:00Z"), type, "acme", specId, "sail", "host-01", data);
  }

  @Test
  void eventBusStatsEmptyWithoutBus() throws Exception {
    var operations = operations(baseYaml(), shell());
    var result = operations.eventBusStats();
    assertTrue(result.isSuccess());
    assertEquals(0L, get(result, "published"));
  }

  @Test
  void eventBusStatsListsSubscribers() throws Exception {
    try (var bus = new EventBus()) {
      bus.subscribe(
          new EventSubscriber() {
            @Override
            public String name() {
              return "test-subscriber";
            }

            @Override
            public Predicate<Event> filter() {
              return EventSubscriber.all();
            }

            @Override
            public void onEvent(Event event) {}
          });
      var operations =
          new SailOperations(shell(), TestProjects.reading(baseYamlPath(tempDir)), bus);

      var result = operations.eventBusStats();

      assertTrue(result.isSuccess());
      @SuppressWarnings("unchecked")
      var subs = (List<Map<String, Object>>) get(result, "subscribers");
      assertEquals(1, subs.size());
    }
  }

  @Test
  void globalSpecHistoryReturnsRevisions() throws Exception {
    var operations = operations(baseYaml(), shell());

    var result = operations.globalSpecHistory("auth");

    assertTrue(result.isSuccess());
    assertEquals("auth", get(result, "spec_id"));
    assertFalse(result.orThrow().revisions().isEmpty());
  }

  @Test
  void restoreGlobalSpecBringsBackARevision() throws Exception {
    var operations = operations(baseYaml(), shell());
    var rev = operations.globalSpecHistory("auth").orThrow().revisions().getLast().rev();

    var result =
        Acting.by(ADMIN, () -> operations.restoreGlobalSpec("auth", new SpecRestoreRequest(rev)));

    assertTrue(result.isSuccess());
    assertEquals(rev, get(result, "from_rev"));
  }

  @Test
  void reviewsForSpecIsEmptyWithoutReviews() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(), shell(), null, SailOperationsTest::seedAuthBillingSetup, s -> {});

    var result = operations.reviewsForSpec("auth");

    assertTrue(result.isSuccess());
    @SuppressWarnings("unchecked")
    var reviews = (List<Map<String, Object>>) get(result, "reviews");
    assertTrue(reviews.isEmpty());
  }

  @Test
  void reviewOperationsRejectUnknownIds() throws Exception {
    var operations = operationsWithStores(baseYaml(), shell(), null, s -> {}, s -> {});

    assertError(ErrorCode.NOT_FOUND, operations.reviewDetail("nope"));
    assertError(ErrorCode.NOT_FOUND, Acting.by(ADMIN, () -> operations.approveReview("nope")));
    assertError(
        ErrorCode.NOT_FOUND, Acting.by(ADMIN, () -> operations.dismissFinding("nope", "f1")));
  }

  @Test
  void reviewDetailDismissAndApproveSucceedForSeededReview() throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, baseYaml());
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var specStore = new SpecStore(db);
    var reviewStore = new ReviewStore(db);
    seedAuthBillingSetup(specStore);
    var reviewId = reviewStore.createReview("auth", 1);
    var stageId = reviewStore.createStage(reviewId, "human", "human");
    reviewStore.startStage(stageId, "uday");
    reviewStore.addFinding(
        stageId,
        Finding.create(
            Finding.Severity.HIGH,
            Finding.Category.SECURITY,
            "Auth.java",
            10,
            12,
            "Issue",
            "Description",
            "Evidence",
            new Finding.Suggestion("bad", "good", "why"),
            0.8));
    var findingId = reviewStore.findingsForReview(reviewId).getFirst().id();
    var operations =
        new SailOperations(
            shell(), TestProjects.reading(yaml), null, null, specStore, reviewStore, null);

    assertTrue(operations.reviewDetail(reviewId).isSuccess());
    assertTrue(Acting.by(ADMIN, () -> operations.dismissFinding(reviewId, findingId)).isSuccess());
    assertTrue(Acting.by(ADMIN, () -> operations.approveReview(reviewId)).isSuccess());
  }

  @Test
  void dispatchWithoutBusStillCompletesWhenAgentRuns() throws Exception {
    var shell =
        shell()
            .on("incus list ^acme$", RUNNING_JSON)
            .onSequence(
                "cat /home/dev/.sail/agent.pid",
                new ShellExec.Result(1, "", "missing"),
                new ShellExec.Result(0, "123", ""))
            .on("kill -0 123", "")
            .on("cat /home/dev/.sail/agent-session.json", "{\"task\": \"work\"}")
            .on("mkdir -p /home/dev/workspace/specs", "")
            .on("printf '%s'", "")
            .on("mkdir -p /home/dev/.sail", "")
            .on("bash -l -c", "");
    var operations =
        operationsWithStores(
            baseYaml(), shell, null, SailOperationsTest::seedAuthBillingSetup, s -> {});

    var result = dispatch(operations, "acme", request("auth", "foreground", false));

    assertTrue(result.isSuccess());
  }

  @Test
  void aSpecsDispatchIsRefusedOnABoxWithNoZfsPoolAndReservesNothing() throws Exception {
    var runs = new AtomicReference<RunStore>();
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus storage list --format json", "[]"),
            null,
            SailOperationsTest::seedAuthBillingSetup,
            runs::set);

    var refused = dispatch(operations, "acme", request("auth", "background", false));

    assertError(ErrorCode.CONFLICT, refused);
    assertEquals(
        "Add one beside the box's pool with: sail host init --storage zfs --pool tank --disk"
            + " <device>, or with --pool-file-size <size> in place of --disk to try ZFS in a file."
            + " Then dispatch again.",
        refused.remedy().plain());
    assertEquals(List.of(), runs.get().listForProject("acme"), "nothing was reserved");
  }

  @Test
  void aSpecsDispatchIsRefusedWhenItsProjectHasNoTemplateAndReservesNothing() throws Exception {
    var runs = new AtomicReference<RunStore>();
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus list --format json", "[]"),
            null,
            SailOperationsTest::seedAuthBillingSetup,
            runs::set);

    var refused = dispatch(operations, "acme", request("auth", "background", false));

    assertError(ErrorCode.CONFLICT, refused);
    assertEquals("acme has no template yet:", refused.errorMessage());
    assertEquals(
        "sail project template build acme. Then dispatch again.", refused.remedy().plain());
    assertEquals(List.of(), runs.get().listForProject("acme"), "nothing was reserved");
  }

  @Test
  void aSpecsDispatchIsRefusedWhenIncusCannotSayWhatTheBoxHolds() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus storage list --format json", new ShellExec.Result(1, "", "boom")),
            null,
            SailOperationsTest::seedAuthBillingSetup,
            s -> {});

    assertError(
        ErrorCode.COMMAND_FAILED,
        dispatch(operations, "acme", request("auth", "background", false)));
  }

  @Test
  void runsFailWithoutARunStore() throws Exception {
    var operations = operations(baseYaml(), shell());

    assertError(ErrorCode.INTERNAL, operations.runs("acme", null));
    assertError(ErrorCode.INTERNAL, operations.run(R1));
    assertError(ErrorCode.INTERNAL, Acting.by(ADMIN, () -> operations.runLog(R1, 200, "node-a")));
    assertError(ErrorCode.INTERNAL, Acting.by(ADMIN, () -> operations.stopRun(R1, "node-a")));
  }

  @Test
  void runLogReportsWhenTheRunHasNoLogFile() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell().on("incus list ^acme$", RUNNING_JSON),
            null,
            s -> {},
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "build",
                    "claude-code",
                    null,
                    null,
                    null,
                    null,
                    null,
                    "sail-agent-" + R1));

    assertEquals(
        "This run has no log file.",
        get(Acting.by(ADMIN, () -> operations.runLog(R1, 200, "node-a")), "error"));
  }

  @Test
  void runsListRunsFromStore() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell(),
            null,
            s -> {},
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "build",
                    "claude-code",
                    "feat/auth",
                    "do it",
                    123,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R1));

    var result = operations.runs("acme", null);

    assertTrue(result.isSuccess());
    @SuppressWarnings("unchecked")
    var runs = (List<Map<String, Object>>) get(result, "runs");
    assertEquals(1, runs.size());
    assertEquals("node-a", runs.getFirst().get("node"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void globalSpecEmbedsTheLatestRunSummaryWithItsNode() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell(),
            null,
            store -> seedSpec(store, "auth", "Add auth", "pending", List.of(), ""),
            runs ->
                runs.create(
                    R1,
                    "acme",
                    "auth",
                    "node-a",
                    "build",
                    "claude-code",
                    null,
                    null,
                    null,
                    null,
                    RUN_LOG,
                    "sail-agent-" + R1));

    var latest = (Map<String, Object>) get(operations.globalSpec("auth"), "latest_run");

    assertEquals(R1, latest.get("id"));
    assertEquals("node-a", latest.get("node"));
    assertEquals("running", latest.get("status"));
  }

  @Test
  @SuppressWarnings("unchecked")
  void runsListingAndLatestRunCarryTheRecordedSessionIdentity() throws Exception {
    var operations =
        operationsWithStores(
            baseYaml(),
            shell(),
            null,
            store -> seedSpec(store, "auth", "Add auth", "pending", List.of(), ""),
            runs -> {
              runs.create(
                  R1,
                  "acme",
                  "auth",
                  "node-a",
                  "build",
                  "claude-code",
                  null,
                  null,
                  null,
                  null,
                  RUN_LOG,
                  "sail-agent-" + R1);
              runs.recordSession(R1, "abc-123", "startup", "/t/abc.jsonl");
            });

    var listed = (List<Map<String, Object>>) get(operations.runs("acme", null), "runs");
    assertEquals("abc-123", listed.getFirst().get("session_id"));
    assertEquals("startup", listed.getFirst().get("session_source"));

    var latest = (Map<String, Object>) get(operations.globalSpec("auth"), "latest_run");
    assertEquals("abc-123", latest.get("session_id"));
    assertEquals("startup", latest.get("session_source"));

    var detail = operations.run(R1).orThrow().toMap();
    assertEquals("abc-123", detail.get("session_id"));
    assertEquals("startup", detail.get("session_source"));
  }

  @Test
  void dispatchPublishesAgentSessionStartedWhenRunning() throws Exception {
    try (var bus = new EventBus()) {
      var shell =
          shell()
              .on("incus list ^acme$", RUNNING_JSON)
              .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"))
              .on("agent.pid", "123")
              .on("kill -0 123", "")
              .on("agent-session.json", "{\"task\": \"work\"}")
              .on("mkdir -p /home/dev/workspace/specs", "")
              .on("printf '%s'", "")
              .on("mkdir -p /home/dev/.sail", "")
              .on("bash -l -c", "");
      var operations =
          operationsWithStores(
              baseYaml(), shell, bus, SailOperationsTest::seedAuthBillingSetup, s -> {});

      var result = dispatch(operations, "acme", request("auth", "foreground", false));

      assertTrue(result.isSuccess());
      assertEquals(2L, bus.stats().published());
    }
  }

  @Test
  void eventBusStatsReflectsBusState(@TempDir Path tmp) throws Exception {
    try (var bus = new EventBus()) {
      var operations = eventOperations(tmp, bus);
      Actor.run(
          ADMIN,
          () -> operations.publishEvent(Event.of("acme", null, "spec_dispatched", "sail", "h")));
      var result = operations.eventBusStats();
      assertTrue(result.isSuccess());
      assertEquals(1L, get(result, "published"));
    }
  }

  private SailOperations eventOperations(Path dir, EventBus bus) throws IOException {
    var db = databases.open(dir.resolve("events.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    return TestControlPlane.standalone(
        new SailOperations(shell(), TestProjects.reading(baseYamlPath(dir)), bus), db, dir);
  }

  private Path baseYamlPath(Path dir) throws IOException {
    var yaml = dir.resolve("sail.yaml");
    Files.writeString(yaml, baseYaml());
    return yaml;
  }

  private static Object get(Result<?> result, String key) {
    return ApiJson.withSchema(result.orThrow()).get(key);
  }

  private static boolean containsKey(Result<?> result, String key) {
    return ApiJson.withSchema(result.orThrow()).containsKey(key);
  }

  private static void assertError(ErrorCode errorCode, Result<?> result) {
    assertTrue(result.isFailure());
    assertEquals(errorCode, result.errorCode());
  }

  private static String fullError(Result<?> result) {
    return String.valueOf(result.fullError());
  }

  private FakeShell idleShell() {
    return shell()
        .on("incus list ^acme$", RUNNING_JSON)
        .on("cat /home/dev/.sail/agent.pid", new ShellExec.Result(1, "", "missing"));
  }

  private static void seedAssigned(SpecStore store, String id, String status, String assignee) {
    Acting.as(
        "me",
        () ->
            store.create(
                new SpecStore.SpecRow(
                    id,
                    "acme",
                    "Title " + id,
                    SpecStatus.fromWire(status),
                    assignee,
                    null,
                    null,
                    null,
                    null,
                    0,
                    "me",
                    null,
                    null,
                    "me",
                    List.of(),
                    List.of())));
    store.setContent(id, "Do " + id, "");
  }

  private static final String LOCAL_HANDLE = "me";
  private static final Actor ADMIN = new Actor(LOCAL_HANDLE, Role.ADMIN, Actor.Lane.API);

  private static Result<DispatchResponse> dispatch(
      SailOperations operations, String project, DispatchRequest request) {
    return Actor.call(ADMIN, () -> operations.dispatch(project, request, LOCAL_HANDLE));
  }

  private static DispatchRequest request() {
    return request(null, "background", false);
  }

  private static DispatchRequest request(String specId) {
    return request(specId, "background", false);
  }

  private static DispatchRequest request(String specId, String mode, boolean dryRun) {
    return new DispatchRequest(specId, mode, dryRun);
  }

  private SailOperations operations(String yamlContent, FakeShell shell) throws Exception {
    return operationsWithStore(yamlContent, shell, SailOperationsTest::seedAuthBillingSetup);
  }

  /** Builds operations backed by a migrated spec database seeded with {@code seed}. */
  private SailOperations operationsWithStore(
      String yamlContent, FakeShell shell, Consumer<SpecStore> seed) throws Exception {
    return operationsWithStore(yamlContent, shell, seed, null);
  }

  /** Builds operations backed by a full set of migrated stores (spec, review, session). */
  private SailOperations operationsWithStores(
      String yamlContent,
      FakeShell shell,
      EventBus bus,
      Consumer<SpecStore> seedSpecs,
      Consumer<RunStore> seedSessions)
      throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, yamlContent);
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var specStore = new SpecStore(db);
    var reviewStore = new ReviewStore(db);
    var sessionStore = new RunStore(db);
    seedSpecs.accept(specStore);
    seedSessions.accept(sessionStore);
    TestLogins.store(db, LOCAL_HANDLE);
    return new SailOperations(
        shell,
        TestProjects.reading(yaml),
        (command, logPath) -> 4242L,
        bus,
        specStore,
        reviewStore,
        sessionStore,
        new ProjectStore(db),
        ConnectEnvironment.detector(),
        SyncScheduler.disabled(),
        new FdeStore(db),
        SessionYield.NONE);
  }

  /** Builds operations with a seeded project catalog and a fixed connect environment. */
  private SailOperations operationsWith(
      FakeShell shell, Consumer<ProjectStore> seedProjects, ConnectEnvironment environment)
      throws Exception {
    return operationsWith(shell, seedProjects, () -> environment);
  }

  private SailOperations operationsWith(
      FakeShell shell,
      Consumer<ProjectStore> seedProjects,
      Supplier<ConnectEnvironment> environment)
      throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, baseYaml());
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var specStore = new SpecStore(db);
    seedAuthBillingSetup(specStore);
    var projectStore = new ProjectStore(db);
    seedProjects.accept(projectStore);
    return new SailOperations(
        shell,
        TestProjects.reading(yaml),
        null,
        null,
        specStore,
        null,
        null,
        projectStore,
        environment);
  }

  private static ConnectEnvironment environment() {
    return new ConnectEnvironment("203.0.113.7", "uday", true);
  }

  private SailOperations operationsWithStore(
      String yamlContent,
      FakeShell shell,
      Consumer<SpecStore> seed,
      WatcherSpawner.ProcessSpawner watcher)
      throws Exception {
    return operationsWithStore(yamlContent, shell, seed, watcher, LOCAL_HANDLE);
  }

  /** As the four-argument form, with each of {@code people} on the roster with a login stored. */
  private SailOperations operationsWithStore(
      String yamlContent,
      FakeShell shell,
      Consumer<SpecStore> seed,
      WatcherSpawner.ProcessSpawner watcher,
      String... people)
      throws Exception {
    var yaml = tempDir.resolve("sail-" + System.nanoTime() + ".yaml");
    Files.writeString(yaml, yamlContent);
    var db = databases.open(tempDir.resolve("specs-" + System.nanoTime() + ".db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var store = new SpecStore(db);
    seed.accept(store);
    WatcherSpawner.ProcessSpawner fallback =
        watcher != null ? watcher : (command, logPath) -> 4242L;
    for (var person : people) {
      TestLogins.store(db, person);
    }
    return new SailOperations(
        shell,
        TestProjects.reading(yaml),
        fallback,
        null,
        store,
        null,
        null,
        new ProjectStore(db),
        ConnectEnvironment.detector(),
        SyncScheduler.disabled(),
        new FdeStore(db),
        SessionYield.NONE);
  }

  /**
   * Seeds setup (done), auth (pending, ready because setup is done, body "Do auth"), and billing
   * (pending but blocked because it depends on the still-pending auth). The DB enforces that a
   * dependency references a real spec, so "blocked" is modelled with a real not-done dependency.
   */
  private static void seedAuthBillingSetup(SpecStore store) {
    seedSpec(store, "setup", "Setup project", "done", List.of(), "");
    seedSpec(store, "auth", "Add auth", "pending", List.of("setup"), "Do auth");
    seedSpec(store, "billing", "Add billing", "pending", List.of("auth"), "");
  }

  private static void seedSpec(
      SpecStore store, String id, String title, String status, List<String> deps, String body) {
    Acting.system(
        () -> {
          seedSpec(store, id, title, status, deps, body, null, null, null, null);
        });
  }

  private static void seedSpec(
      SpecStore store,
      String id,
      String title,
      String status,
      List<String> deps,
      String body,
      String agent,
      String model,
      String effort,
      String branch) {
    Acting.as(
        "me",
        () ->
            store.create(
                new SpecStore.SpecRow(
                    id,
                    "acme",
                    title,
                    SpecStatus.fromWire(status),
                    LOCAL_HANDLE,
                    agent,
                    model,
                    effort,
                    branch,
                    0,
                    "me",
                    null,
                    null,
                    "me",
                    deps,
                    List.of())));
    if (!body.isEmpty()) {
      store.setContent(id, body, "");
    }
  }

  private SailOperations operations(
      String yamlContent, FakeShell shell, WatcherSpawner.ProcessSpawner watcherLauncher)
      throws Exception {
    return operationsWithStore(
        yamlContent, shell, SailOperationsTest::seedAuthBillingSetup, watcherLauncher);
  }

  private static String baseYaml() {
    return """
        name: acme
        agent:
          type: claude-code
        """;
  }

  private static String multiRepoYaml() {
    return """
        name: acme
        repos:
          - url: https://github.com/acme/app.git
            path: app
          - url: https://github.com/acme/web.git
            path: web
        agent:
          type: claude-code
        """;
  }

  private static String noAgentYaml() {
    return """
        name: acme
        """;
  }

  private static String branchYaml() {
    return """
        name: acme
        repos:
          - url: https://github.com/acme/app.git
            path: app
        agent:
          type: claude-code
          auto_branch: true
          branch_prefix: sail/
        """;
  }

  private static String guardrailsYaml() {
    return """
        name: acme
        agent:
          type: claude-code
          guardrails:
            max_duration: 4h
            action: stop
        """;
  }

  /** Operations over {@code definitions} whose project doors read {@code catalog}. */
  private static SailOperations cataloged(
      ShellExec shell, ProjectReader definitions, ProjectStore catalog) {
    return new SailOperations(
        shell,
        definitions,
        (command, logPath) -> 4242L,
        null,
        null,
        null,
        null,
        catalog,
        ConnectEnvironment.detector());
  }

  private SailOperations operations(FakeShell shell) throws Exception {
    return operations(baseYaml(), shell);
  }

  /** {@code shell}, also answering what a live background launch runs in the container. */
  private static FakeShell launching(FakeShell shell) {
    return shell
        .on("mkdir -p /home/dev/workspace/specs", "")
        .on("printf '%s'", "")
        .on("mkdir -p /home/dev/.sail", "")
        .on("systemd-run --user", "")
        .on("claude", "");
  }

  private static FakeShell shell() {
    return new FakeShell();
  }

  private static final class FakeShell implements ShellExec {
    private final Map<String, Result> scripts = new LinkedHashMap<>();
    private final Map<String, Deque<Result>> sequences = new LinkedHashMap<>();
    private final Map<String, Exception> failures = new LinkedHashMap<>();
    private final List<String> invocations = new ArrayList<>();

    /**
     * Every launch reconciles the in-container sail helpers and installs sail's skill; answer both
     * as already installed, and the skills folder as holding nothing else of sail's.
     */
    FakeShell() {
      scripts.putAll(TestWorkspaces.answers("acme"));
      on("incus config device add", "");
      on("incus file push", "");
      on("cat " + ContainerSailSetup.STAMP_PATH, ContainerSailSetup.fingerprint());
      for (var skill : SailSkills.all()) {
        on("/" + skill.name() + "/" + StageSkill.STAMP, ProjectSkillInstaller.fingerprint(skill));
      }
      on("for d in", "");
    }

    FakeShell on(String pattern, String stdout) {
      return on(pattern, new Result(0, stdout, ""));
    }

    FakeShell on(String pattern, Result result) {
      scripts.put(pattern, result);
      return this;
    }

    /** Returns each result in turn for successive matches, then repeats the last one. */
    FakeShell onSequence(String pattern, Result... results) {
      sequences.put(pattern, new ArrayDeque<>(List.of(results)));
      return this;
    }

    FakeShell throwOn(String pattern, Exception failure) {
      failures.put(pattern, failure);
      return this;
    }

    @Override
    public Result exec(List<String> command) throws IOException {
      var joined = String.join(" ", command);
      invocations.add(joined);
      for (var entry : failures.entrySet()) {
        if (joined.contains(entry.getKey())) {
          throw (IOException) entry.getValue();
        }
      }
      for (var entry : sequences.entrySet()) {
        if (joined.contains(entry.getKey())) {
          var queue = entry.getValue();
          return queue.size() > 1 ? queue.poll() : queue.peek();
        }
      }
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

    List<String> invocations() {
      return List.copyOf(invocations);
    }
  }
}
