/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.CliOperator;
import ai.singlr.sail.engine.HostAccess;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.ssh.SshGateway;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A disabled FDE's credential is refused through every door: an API token, a passkey session, the
 * host CLI, the SSH gateway and the terminal.
 */
class DisabledFdeTest {

  private static final String HANDLE = "mady";

  private static final ShellExec SHELL =
      new ShellExec() {
        @Override
        public Result exec(List<String> command) {
          return new Result(0, "[]", "");
        }

        @Override
        public Result exec(List<String> command, Path workDir, Duration timeout) {
          return exec(command);
        }

        @Override
        public boolean isDryRun() {
          return false;
        }
      };

  @TempDir Path tempDir;
  private Sqlite db;
  private SailOperations operations;
  private SailApiServer server;
  private String token;
  private String session;

  @BeforeEach
  void setUp() throws IOException {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var mady = new FdeStore(db).add("mady", null, null, "admin");
    token = new TokenStore(db).create("mady", "admin", mady.id(), null).token();
    session = new AuthSessionStore(db).create(mady.id(), Duration.ofHours(1)).token();
    operations =
        OperationsFactory.create(db, SHELL, SessionYield.NONE).useControlPlane(db, tempDir);
    server =
        new SailApiServer("127.0.0.1", 0, operations, TestAuth.sessions(db, HANDLE), null, null);
    server.start();
  }

  @AfterEach
  void tearDown() {
    server.close();
    operations.close();
    db.close();
  }

  @Test
  void everyDoorAdmitsTheFdeWhileItIsActive() throws Exception {
    assertEquals(200, get(token).statusCode());
    assertEquals(200, get(session).statusCode());
    assertEquals("mady", CliOperator.of(HANDLE, new FdeStore(db)).handle());
    assertInstanceOf(SshGateway.Authorized.class, gateway());
    assertEquals("mady", new HostAccess(db, TestAuth.roles(db, HANDLE)).identity(session).fde());
  }

  @Test
  void everyDoorRefusesTheFdeOnceItIsDisabled() throws Exception {
    db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'mady'");

    assertEquals(403, get(token).statusCode(), "an API token");
    assertEquals(403, get(session).statusCode(), "a passkey session");
    var cli = assertThrows(ApiException.class, () -> CliOperator.of(HANDLE, new FdeStore(db)));
    assertEquals(ErrorCode.CONFLICT, cli.failure().errorCode(), "the host CLI");
    assertInstanceOf(SshGateway.Rejected.class, gateway(), "the SSH gateway");
    var terminal =
        assertThrows(
            IOException.class,
            () -> new HostAccess(db, TestAuth.roles(db, HANDLE)).identity(session));
    assertTrue(terminal.getMessage().contains("disabled"), "the terminal");
  }

  private HttpResponse<String> get(String credential) throws Exception {
    var request =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/v1/projects"))
            .header("Authorization", "Bearer " + credential)
            .GET()
            .build();
    try (var client = HttpClient.newHttpClient()) {
      return client.send(request, HttpResponse.BodyHandlers.ofString());
    }
  }

  private SshGateway.Decision gateway() {
    return SshGateway.authorize(
        "sail git status",
        "mady",
        new FdeStore(db),
        TestAuth.roles(db, HANDLE),
        new AuthSessionStore(db));
  }
}
