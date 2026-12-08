/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.Map;
import java.util.Optional;

/**
 * Live {@link SailApiServer} with {@link MessagingRouter} and real {@link PreferenceOperations}
 * backed by an in-memory SQLite database for HTTP router and golden tests.
 */
final class MessagingServerFixture implements AutoCloseable {

  static final class Caller {
    private final String id;
    private final String handle;
    private final String token;

    Caller(String id, String handle, String token) {
      this.id = id;
      this.handle = handle;
      this.token = token;
    }

    String id() {
      return id;
    }

    String handle() {
      return handle;
    }

    String token() {
      return token;
    }
  }

  private final Sqlite db;
  private final FdeStore fdes;
  private final TokenStore tokens;
  private final SailApiServer server;
  private final HttpClient client;

  private MessagingServerFixture(
      Sqlite db, FdeStore fdes, TokenStore tokens, SailApiServer server) {
    this.db = db;
    this.fdes = fdes;
    this.tokens = tokens;
    this.server = server;
    this.client = HttpClient.newHttpClient();
  }

  static MessagingServerFixture start() throws IOException {
    return start(new RateLimitGate());
  }

  static MessagingServerFixture start(RateLimitGate rateLimits) throws IOException {
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    var tokens = new TokenStore(db);
    var operations =
        new TestOperations() {
          @Override
          public PreferenceOperations preferences() {
            return new PreferenceOperations(db);
          }
        };
    var server =
        new SailApiServer(
            "127.0.0.1",
            0,
            operations,
            TestAuth.sessions(db),
            null,
            null,
            null,
            null,
            null,
            null,
            rateLimits,
            project -> null,
            SseHandler.RoomTurns.NONE,
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(MessagingRouter.Stores.open(db)));
    server.start();
    return new MessagingServerFixture(db, fdes, tokens, server);
  }

  Sqlite db() {
    return db;
  }

  Caller addPerson(String handle, String displayName, String role) {
    var fde = fdes.add(handle, displayName, handle + "@example.com", role);
    var token = tokens.create("tok-" + handle, role, fde.id(), null).token();
    return new Caller(fde.id(), handle, token);
  }

  Caller addPinnedPerson(String id, String handle, String displayName, String role) {
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES (?, ?, ?, ?, ?, 'active', 1)",
        id,
        handle,
        displayName,
        handle + "@example.com",
        role);
    var token = tokens.create("tok-" + handle, role, id, null).token();
    return new Caller(id, handle, token);
  }

  String machineToken(String name, String role) {
    return tokens.create(name, role).token();
  }

  HttpResponse<String> send(String method, String path, String token, Map<String, Object> body)
      throws Exception {
    var json = body == null ? null : YamlUtil.dumpJson(body);
    return sendRaw(method, path, token, json == null ? null : "application/json", json);
  }

  HttpResponse<String> sendRaw(
      String method, String path, String token, String contentType, String rawBody)
      throws Exception {
    var publisher =
        rawBody == null
            ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.ofString(rawBody);
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .method(method, publisher);
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    if (contentType != null) {
      builder.header("Content-Type", contentType);
    }
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  @Override
  public void close() {
    client.close();
    server.close();
    db.close();
  }
}
