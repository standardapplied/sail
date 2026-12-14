/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.commands.CliCommand;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ContainerAgentProcess;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * sail-api cannot see who reads its answer, so a refusal's remedy leaves it as data, and the
 * terminal that prints it renders each command for the account reading it: the same answer reads
 * {@code sudo sail} to a {@code sudo} caller and plain {@code sail} to root logged in directly.
 */
class RemedyOverHttpTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  @TempDir Path tempDir;
  private Sqlite db;
  private SailApiServer server;
  private String token;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var fde = new FdeStore(db).add("ada", "Ada", "ada@example.com", "admin");
    token = new TokenStore(db).create("ada", "admin", fde.id(), null).token();
    var shell = new ShellExecutor(false);
    var projects = new ProjectStore(db);
    var operations =
        new SailOperations(
                shell,
                ProjectReader.ofCatalog(projects),
                projects,
                new FdeStore(db),
                SessionYield.NONE,
                new ContainerAgentProcess(shell),
                Workspaces.onThisBox(shell),
                () -> "ada")
            .useControlPlane(db, tempDir);
    server = new SailApiServer("127.0.0.1", 0, operations, TestAuth.tokens(db), null, null);
    server.start();
  }

  @AfterEach
  void tearDown() {
    server.close();
    db.close();
  }

  private SailApiClient client() {
    return new SailApiClient("http://127.0.0.1:" + server.port(), token);
  }

  private SailApiClient.Refused refusedMissingProject() {
    try (var client = client()) {
      return assertThrows(SailApiClient.Refused.class, () -> client.get("/v1/projects/missing"));
    }
  }

  @Test
  void theRefusalCarriesItsRemedyAsDataAndNoSailSentence() throws Exception {
    var response =
        CLIENT.send(
            HttpRequest.newBuilder(
                    URI.create("http://127.0.0.1:" + server.port() + "/v1/projects/missing"))
                .header("Authorization", "Bearer " + token)
                .GET()
                .build(),
            HttpResponse.BodyHandlers.ofString());

    assertEquals(404, response.statusCode());
    var error = YamlUtil.parseMap(response.body()).get("error");
    assertEquals(
        Map.of(
            "code",
            "project_not_in_catalog",
            "message",
            "Project 'missing' is not in the catalog.",
            "action",
            "Create it with 'project create missing'.",
            "remedy",
            List.of(
                Map.of("text", "Create it with '"),
                Map.of("run", "sail", "verb", "project create", "args", List.of("missing")),
                Map.of("text", "'.")),
            "field_errors",
            List.of()),
        error);
    assertFalse(response.body().contains("sail project"), response.body());
  }

  @Test
  void aSudoCallerOnASystemBoxIsToldToCreateItWithSudo() {
    assertEquals(
        List.of(
            "Project 'missing' is not in the catalog. Create it with 'sudo sail project create"
                + " missing'. (HTTP 404)"),
        CliCommand.lines(refusedMissingProject(), OperatorCommand.SUDO));
  }

  @Test
  void aThinClientThroughTheGatewayIsToldPlainSail() {
    assertEquals(
        List.of(
            "Project 'missing' is not in the catalog. Create it with 'sail project create"
                + " missing'. (HTTP 404)"),
        CliCommand.lines(refusedMissingProject(), OperatorCommand.UNPRIVILEGED));
  }

  @Test
  void rootLoggedInDirectlyIsToldPlainSail() {
    assertEquals(
        List.of(
            "Project 'missing' is not in the catalog. Create it with 'sail project create"
                + " missing'. (HTTP 404)"),
        CliCommand.lines(refusedMissingProject(), OperatorCommand.PLAIN));
  }

  @Test
  void aCatalogDefinitionRefusedByItsReaderSaysWhyOverHttp() {
    Actor.run(Actor.system(), () -> new ProjectStore(db).upsert(TestDefinitions.named("beta")));
    db.execute(
        "UPDATE projects SET definition = ? WHERE name = 'beta'",
        "{\"name\": \"beta\", \"agent_context\": \"old\"}");
    SailApiClient.Refused refused;
    try (var client = client()) {
      refused = assertThrows(SailApiClient.Refused.class, () -> client.get("/v1/projects/beta"));
    }

    var reason =
        "The definition of project 'beta' in the catalog could not be read: agent_context is not"
            + " a key of a project definition. Its keys are: name, description, image, resources,"
            + " runtimes, repos, services, processes, packages, agent. (HTTP 500)";
    assertEquals(List.of(reason), CliCommand.lines(refused, OperatorCommand.SUDO));
    assertEquals(List.of(reason), CliCommand.lines(refused, OperatorCommand.PLAIN));
  }

  @Test
  void anEnvelopeFromAServerThatPredatesRemediesStillReadsWhole() {
    var refused =
        assertInstanceOf(
            SailApiClient.Refused.class,
            SailApiClient.Refused.of(
                409, Map.of("message", "Busy.", "action", "Wait for it, then retry.")));
    var bare = SailApiClient.Refused.of(500, null);

    assertEquals("Busy. Wait for it, then retry. (HTTP 409)", refused.getMessage());
    assertEquals("API request failed (HTTP 500)", bare.getMessage());
    assertEquals(
        "Busy. (HTTP 409)", SailApiClient.Refused.of(409, Map.of("message", "Busy.")).getMessage());
  }
}
