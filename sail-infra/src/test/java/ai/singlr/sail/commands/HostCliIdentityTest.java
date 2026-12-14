/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.api.SailApiClient;
import ai.singlr.sail.api.SailApiServer;
import ai.singlr.sail.api.SailOperations;
import ai.singlr.sail.api.SessionYield;
import ai.singlr.sail.api.TestAuth;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The host CLI is the box's FDE: the token {@code sail server init} mints, and the FDE-less one an
 * existing box already holds, acts over HTTP as the FDE the box's handle names when it is used,
 * with the role the role rule gives it.
 */
class HostCliIdentityTest {

  private static final String OWNER = "uday";

  private static final ShellExec SHELL =
      new ShellExec() {
        public Result exec(List<String> command) {
          return new Result(0, "[]", "");
        }

        public Result exec(List<String> command, Path workDir, Duration timeout) {
          return exec(command);
        }

        public boolean isDryRun() {
          return false;
        }
      };

  @TempDir Path tempDir;
  private Sqlite db;
  private FdeStore fdes;
  private ProjectStore projects;
  private Path configPath;
  private SailOperations operations;
  private SailApiServer server;
  private final AtomicReference<String> box = new AtomicReference<>();

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    fdes = new FdeStore(db);
    projects = new ProjectStore(db);
    configPath = tempDir.resolve("config.yaml");
  }

  @AfterEach
  void tearDown() {
    if (server != null) {
      server.close();
    }
    if (operations != null) {
      operations.close();
    }
    db.close();
  }

  @Test
  void afterServerInitAHostCliWriteRecordsTheBoxsFde() throws Exception {
    fdes.add("uday", null, null, "member");
    serve(OWNER);

    operations.identity().mintHostToken(configPath);

    assertEquals(201, createProject(savedToken(), "auth"));
    assertEquals("uday", projects.findByName("auth").orElseThrow().updatedBy());
    assertTrue(HostToken.describe(operations.identity().boxHandle()).contains("'uday'"));
  }

  @Test
  void theFdeLessHostTokenAnExistingBoxHoldsActsAsItsFdeWithNoMigration() throws Exception {
    var token = new TokenStore(db).create(HostToken.NAME, "admin").token();
    serve(OWNER);

    assertEquals(201, createProject(token, "auth"), "operator is admin before its FDE is added");
    assertEquals("uday", projects.findByName("auth").orElseThrow().updatedBy());
  }

  @Test
  void aBoxWithNoHandleHasAHostTokenThatActsAsNoFde() throws Exception {
    serve(null);

    operations.identity().mintHostToken(configPath);

    assertEquals(201, createProject(savedToken(), "auth"));
    assertNull(projects.findByName("auth").orElseThrow().updatedBy());
    assertTrue(HostToken.describe(operations.identity().boxHandle()).contains("no handle"));
  }

  @Test
  void theHostTokenFollowsTheBoxsHandle() throws Exception {
    fdes.add("uday", null, null, "member");
    fdes.add("raj", null, null, "member");
    serve(OWNER);
    operations.identity().mintHostToken(configPath);
    assertEquals("uday", whoami(savedToken()).get("fde"));

    box.set("raj");

    assertEquals(201, createProject(savedToken(), "auth"));
    assertEquals("raj", projects.findByName("auth").orElseThrow().updatedBy());
  }

  @Test
  void aTokenNeverOutranksItsFdesRosterRole() throws Exception {
    var raj = fdes.add("raj", null, null, "member");
    var token = new TokenStore(db).create("raj", "admin", raj.id(), null).token();
    serve(OWNER);

    var whoami = whoami(token);

    assertEquals("raj", whoami.get("fde"));
    assertEquals("member", whoami.get("role"), "the roster caps a token minted as admin");
  }

  @Test
  void aDemotedFdesTokenActsWithTheDemotedRole() throws Exception {
    var raj = fdes.add("raj", null, null, "admin");
    var token = new TokenStore(db).create("raj", "admin", raj.id(), null).token();
    serve(OWNER);
    assertEquals(201, createProject(token, "before"));

    fdes.update("raj", null, null, "viewer");

    assertNotEquals(201, createProject(token, "after"));
    assertTrue(projects.findByName("after").isEmpty());
  }

  @Test
  void aBoxSetUpAgainFromAnotherBoxsCopyReissuesItsHostTokenAndKeepsEveryOther() throws Exception {
    fdes.add("uday", null, null, "admin");
    var tokens = new TokenStore(db);
    var ci = tokens.create("ci", "member").token();
    tokens.create(HostToken.NAME, "admin");
    try (var own = Sqlite.open(tempDir.resolve("own.db"))) {
      new SchemaManager(own).migrate();
      HostToken.mint(new TokenStore(own), null, configPath);
    }
    serve(OWNER);
    assertNotEquals(201, createProject(savedToken(), "refused"), "copy holds another box's token");

    var outcome = HostToken.ensure(tokens, configPath);

    assertEquals(HostToken.Outcome.REISSUED, outcome);
    assertEquals(
        "API token re-issued for this box: the database came from another box.",
        HostToken.said(outcome, configPath, OWNER).orElseThrow());
    assertEquals(201, createProject(savedToken(), "auth"));
    assertEquals("uday", projects.findByName("auth").orElseThrow().updatedBy());
    assertEquals("uday", whoami(savedToken()).get("fde"));
    assertEquals("ci", whoami(ci).get("name"), "every other token in the copy is kept");
    assertEquals(
        List.of("admin", "ci"),
        tokens.list().stream().map(TokenStore.TokenInfo::name).sorted().toList());
  }

  @Test
  void aConfigTokenTheDatabaseHoldsIsLeftAsItIs() throws Exception {
    var tokens = new TokenStore(db);
    HostToken.mint(tokens, null, configPath);
    var before = Files.readString(configPath);

    var outcome = HostToken.ensure(tokens, configPath);

    assertEquals(HostToken.Outcome.HELD, outcome);
    assertEquals(before, Files.readString(configPath));
    assertEquals(1, tokens.list().size());
    assertEquals(Optional.empty(), HostToken.said(outcome, configPath, OWNER));
  }

  @Test
  void aDatabaseWithNoTokenMintsTheHostToken() throws Exception {
    var outcome = HostToken.ensure(new TokenStore(db), configPath);

    assertEquals(HostToken.Outcome.MINTED, outcome);
    assertEquals(
        "API token created and saved to " + configPath + "; it acts as this box's FDE 'uday'",
        HostToken.said(outcome, configPath, OWNER).orElseThrow());
    assertEquals(HostToken.NAME, new TokenStore(db).validate(savedToken()).orElseThrow().name());
  }

  @Test
  void aConfigWithNoHostTokenToWeighIsLeftAsItIs() throws Exception {
    var tokens = new TokenStore(db);
    tokens.create("ci", "member");
    assertEquals(HostToken.Outcome.HELD, HostToken.ensure(tokens, configPath), "no config");

    Files.writeString(configPath, "server: http://localhost:7070\n");
    assertEquals(HostToken.Outcome.HELD, HostToken.ensure(tokens, configPath), "no token");

    Files.writeString(configPath, "server: http://localhost:7070\ntoken: sess_0123\n");
    assertEquals(HostToken.Outcome.HELD, HostToken.ensure(tokens, configPath), "a session");

    var remote = "server: https://sail.example.dev\ntoken: sail_0123\n";
    Files.writeString(configPath, remote);
    assertEquals(HostToken.Outcome.HELD, HostToken.ensure(tokens, configPath), "another server");
    assertEquals(remote, Files.readString(configPath));
    assertEquals(List.of("ci"), tokens.list().stream().map(TokenStore.TokenInfo::name).toList());
  }

  @Test
  void aConfigThatCannotBeReadIsRefusedLoudlyNotWeighed() throws Exception {
    var tokens = new TokenStore(db);
    tokens.create("ci", "member");
    Files.writeString(configPath, "token: [unclosed\n");

    assertThrows(Exception.class, () -> HostToken.ensure(tokens, configPath));

    assertEquals(List.of("ci"), tokens.list().stream().map(TokenStore.TokenInfo::name).toList());
  }

  private void serve(String handle) throws IOException {
    box.set(handle);
    operations =
        OperationsFactory.create(db, SHELL, SessionYield.NONE)
            .useControlPlane(db, tempDir, box::get);
    server =
        new SailApiServer("127.0.0.1", 0, operations, TestAuth.sessions(db, box::get), null, null);
    server.start();
  }

  private String savedToken() throws IOException {
    return YamlUtil.parseFile(configPath).get("token").toString();
  }

  private Map<String, Object> whoami(String token) throws IOException {
    try (var client = new SailApiClient("http://127.0.0.1:" + server.port(), token)) {
      return client.get("/v1/whoami");
    }
  }

  private int createProject(String token, String name) {
    try (var client = new SailApiClient("http://127.0.0.1:" + server.port(), token)) {
      client.post("/v1/projects", Map.of("name", name));
      return 201;
    } catch (IOException refused) {
      return 403;
    }
  }
}
