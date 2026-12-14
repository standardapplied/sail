/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class TokenAuthTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  @TempDir Path tempDir;
  private Sqlite db;
  private TokenStore tokenStore;
  private SailApiServer server;
  private String validToken;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.open(tempDir.resolve("test.db"));
    new SchemaManager(db).migrate();
    tokenStore = new TokenStore(db);
    validToken = tokenStore.create("test-admin", "admin").token();
    server = new SailApiServer("127.0.0.1", 0, new FakeOps(), TestAuth.tokens(db), null, null);
    server.start();
  }

  @AfterEach
  void tearDown() {
    if (server != null) server.close();
    if (db != null) db.close();
  }

  @Test
  void validTokenSucceeds() throws Exception {
    var response = get("/v1/projects", validToken);
    assertEquals(200, response.statusCode());
  }

  @Test
  void invalidTokenReturns403() throws Exception {
    var response = get("/v1/projects", "sail_bogus_token_value_here");
    assertEquals(403, response.statusCode());
    assertTrue(response.body().contains("invalid_bearer_token"));
  }

  @Test
  void missingTokenReturns401() throws Exception {
    var response = get("/v1/projects", null);
    assertEquals(401, response.statusCode());
    assertTrue(response.body().contains("missing_bearer_token"));
  }

  @Test
  void revokedTokenReturns403() throws Exception {
    tokenStore.revoke("test-admin");
    var response = get("/v1/projects", validToken);
    assertEquals(403, response.statusCode());
  }

  @Test
  void constructorRejectsNullStore() {
    assertThrows(NullPointerException.class, () -> new TokenAuth(null, TestAuth.roles(db)));
    assertThrows(NullPointerException.class, () -> new TokenAuth(tokenStore, null));
  }

  @Test
  void duplicateAuthorizationHeadersAreRejected() throws Exception {
    var request =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + "/v1/projects"));
    request.header("Authorization", "Bearer " + validToken);
    request.header("Authorization", "Bearer " + validToken);
    var response = CLIENT.send(request.GET().build(), HttpResponse.BodyHandlers.ofString());
    assertEquals(403, response.statusCode());
    assertTrue(response.body().contains("invalid_bearer_token"));
  }

  @Test
  void multipleTokensWorkIndependently() throws Exception {
    var secondToken = tokenStore.create("second", "member").token();
    assertEquals(200, get("/v1/projects", validToken).statusCode());
    assertEquals(200, get("/v1/projects", secondToken).statusCode());

    tokenStore.revoke("test-admin");
    assertEquals(403, get("/v1/projects", validToken).statusCode());
    assertEquals(200, get("/v1/projects", secondToken).statusCode());
  }

  @Test
  void tokenOwnedByFdeAuthenticates() throws Exception {
    var fde = new FdeStore(db).add("uday", null, null);
    var token = tokenStore.create("uday-laptop", "admin", fde.id(), null).token();
    assertEquals(200, get("/v1/projects", token).statusCode());
  }

  @Test
  void aMachineTokenActsWithTheBoxsPersonRole() throws Exception {
    var roster = new FdeStore(db);
    roster.add("client", null, null, "member");
    var machine = tokenStore.create("ci-bot", "member").token();

    var actor = resolved(new TokenAuth(tokenStore, TestAuth.roles(db, "client")), machine);

    assertEquals(new Actor(null, Role.MEMBER, Actor.Lane.API), actor.withScope(ProjectScope.all()));
  }

  @Test
  void theHostTokenActsAsTheBoxsPersonAndAnFdeTokenAsItsFdeCappedByItsMint() throws Exception {
    var roster = new FdeStore(db);
    var client = roster.add("client", null, null, "member");
    var mady = roster.add("mady", null, null, "admin");
    var auth = new TokenAuth(tokenStore, TestAuth.roles(db, "client"));
    var host = tokenStore.create(HostToken.NAME, "admin").token();
    var capped = tokenStore.create("mady-dashboard", "viewer", mady.id(), null).token();

    var box = resolved(auth, host);

    assertEquals(
        new Actor("client", Role.ADMIN, Actor.Lane.API), box.withScope(ProjectScope.all()));
    assertEquals(
        new Actor("mady", Role.VIEWER, Actor.Lane.API),
        resolved(new TokenAuth(tokenStore, TestAuth.roles(db)), capped));
    assertEquals(client.handle(), box.handle());
  }

  @Test
  void theCredentialARequestWasAuthenticatedByIsKeptForItAndNoneBeforeIt() throws Exception {
    var token = tokenStore.create("uday-mac", "admin").token();
    var auth = new TokenAuth(tokenStore, TestAuth.roles(db));
    var before = new AtomicReference<String>();
    var after = new AtomicReference<String>();
    var http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    http.createContext(
        "/",
        exchange -> {
          try {
            ApiAuth.credentialOf(exchange);
          } catch (IllegalStateException none) {
            before.set(none.getMessage());
          }
          auth.require(exchange);
          after.set(ApiAuth.credentialOf(exchange));
          exchange.sendResponseHeaders(204, -1);
          exchange.close();
        });
    http.start();
    try (var client = HttpClient.newHttpClient()) {
      var request =
          HttpRequest.newBuilder(
                  URI.create("http://127.0.0.1:" + http.getAddress().getPort() + "/"))
              .header("Authorization", "Bearer " + token)
              .build();
      assertEquals(204, client.send(request, HttpResponse.BodyHandlers.discarding()).statusCode());
    } finally {
      http.stop(0);
    }

    assertEquals("No credential was resolved for this request.", before.get());
    assertEquals(token, after.get());
  }

  @Test
  void aHostTokenIsRefusedWhenBoxOwnerIsDisabled() throws Exception {
    var fdes = new FdeStore(db);
    fdes.add("ghost", "Ghost", null, "admin");
    db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'ghost'");
    var host = tokenStore.create(HostToken.NAME, "admin").token();
    var auth = new TokenAuth(tokenStore, TestAuth.roles(db, "ghost"));
    var http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    http.createContext(
        "/",
        exchange -> {
          try {
            auth.require(exchange);
            exchange.sendResponseHeaders(204, -1);
          } catch (ApiException refused) {
            exchange.sendResponseHeaders(403, -1);
          } finally {
            exchange.close();
          }
        });
    http.start();
    try (var client = HttpClient.newHttpClient()) {
      var request =
          HttpRequest.newBuilder(
                  URI.create("http://127.0.0.1:" + http.getAddress().getPort() + "/"))
              .header("Authorization", "Bearer " + host)
              .build();
      assertEquals(403, client.send(request, HttpResponse.BodyHandlers.discarding()).statusCode());
    } finally {
      http.stop(0);
    }
  }

  /** The principal {@code auth} stamps for a request bearing {@code token}. */
  private static Actor resolved(ApiAuth auth, String token) throws Exception {
    var stamped = new AtomicReference<Actor>();
    var http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    http.createContext(
        "/",
        exchange -> {
          auth.require(exchange);
          stamped.set(ApiAuth.actorOf(exchange));
          exchange.sendResponseHeaders(204, -1);
          exchange.close();
        });
    http.start();
    try (var client = HttpClient.newHttpClient()) {
      var request =
          HttpRequest.newBuilder(
                  URI.create("http://127.0.0.1:" + http.getAddress().getPort() + "/"))
              .header("Authorization", "Bearer " + token)
              .build();
      assertEquals(204, client.send(request, HttpResponse.BodyHandlers.discarding()).statusCode());
    } finally {
      http.stop(0);
    }
    return stamped.get();
  }

  private HttpResponse<String> get(String path, String token) throws Exception {
    var builder = HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path));
    if (token != null) builder.header("Authorization", "Bearer " + token);
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static final class FakeOps extends TestOperations {}
}
