/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import java.util.function.Predicate;

/**
 * Live {@link SailApiServer} with {@link MessagingRouter}, {@link StreamHandler} and real {@link
 * PreferenceOperations} backed by an in-memory SQLite database for HTTP router, stream and golden
 * tests.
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

  record SseFrame(String event, String id, String data, String comment, boolean eof) {
    static final SseFrame EOF = new SseFrame(null, null, null, null, true);

    Map<String, Object> json() {
      return YamlUtil.parseMap(data);
    }
  }

  static final class SseStream implements AutoCloseable {
    private final int statusCode;
    private final HttpResponse<InputStream> response;
    private final BlockingQueue<SseFrame> frames = new LinkedBlockingQueue<>();
    private final Thread reader;

    private SseStream(HttpResponse<InputStream> response) {
      this.statusCode = response.statusCode();
      this.response = response;
      this.reader = Thread.ofVirtual().start(this::readLoop);
    }

    static SseStream of(HttpResponse<InputStream> response) {
      return new SseStream(response);
    }

    int statusCode() {
      return statusCode;
    }

    Optional<String> header(String name) {
      return response.headers().firstValue(name);
    }

    SseFrame nextFrame(Duration timeout) throws InterruptedException {
      var frame = frames.poll(timeout.toMillis(), TimeUnit.MILLISECONDS);
      if (frame == null) {
        throw new AssertionError("Timed out waiting for SSE frame after " + timeout);
      }
      return frame;
    }

    SseFrame nextOfType(String type, Duration timeout) throws InterruptedException {
      return nextMatching(frame -> type.equals(frame.json().get("type")), timeout, "type " + type);
    }

    SseFrame nextMatching(Predicate<SseFrame> predicate, Duration timeout, String description)
        throws InterruptedException {
      var deadline = Instant.now().plus(timeout);
      for (var i = 0; i < 16; i++) {
        var remaining = Duration.between(Instant.now(), deadline);
        if (remaining.isNegative() || remaining.isZero()) {
          break;
        }
        var frame = nextFrame(remaining);
        if (predicate.test(frame)) {
          return frame;
        }
      }
      throw new AssertionError("Did not receive SSE frame matching " + description);
    }

    /** The {@code hello} of a stream that had nothing to replay, told at once that it is live. */
    SseFrame live(Duration timeout) throws InterruptedException {
      var hello = nextFrame(timeout);
      var live = nextFrame(timeout);
      if (!"hello".equals(hello.event()) || !"live".equals(live.event())) {
        throw new AssertionError("Expected hello and then live but got: " + hello + ", " + live);
      }
      return hello;
    }

    void awaitEnd(Duration timeout) throws InterruptedException {
      var frame = nextFrame(timeout);
      if (!frame.eof()) {
        throw new AssertionError("Expected end of stream but got: " + frame);
      }
    }

    private void readLoop() {
      try (var in =
          new BufferedReader(new InputStreamReader(response.body(), StandardCharsets.UTF_8))) {
        String event = null;
        String id = null;
        String data = null;
        String comment = null;
        String line;
        while ((line = in.readLine()) != null) {
          if (line.isEmpty()) {
            if (event != null || id != null || data != null || comment != null) {
              frames.put(new SseFrame(event, id, data, comment, false));
              event = null;
              id = null;
              data = null;
              comment = null;
            }
          } else if (line.startsWith("event: ")) {
            event = line.substring("event: ".length());
          } else if (line.startsWith("id: ")) {
            id = line.substring("id: ".length());
          } else if (line.startsWith("data: ")) {
            data = line.substring("data: ".length());
          } else if (line.startsWith(":")) {
            comment = line.startsWith(": ") ? line.substring(2) : line.substring(1);
          }
        }
      } catch (IOException | InterruptedException closed) {
        if (closed instanceof InterruptedException) {
          Thread.currentThread().interrupt();
        }
      } finally {
        frames.offer(SseFrame.EOF);
      }
    }

    @Override
    public void close() {
      try {
        response.body().close();
      } catch (IOException ignored) {
        reader.interrupt();
      }
      reader.interrupt();
    }
  }

  private final Sqlite db;
  private final FdeStore fdes;
  private final TokenStore tokens;
  private final AuthSessionStore sessions;
  private final MessagingRouter.Stores stores;
  private final SailApiServer server;
  private final HttpClient client;

  private MessagingServerFixture(
      Sqlite db,
      FdeStore fdes,
      TokenStore tokens,
      AuthSessionStore sessions,
      MessagingRouter.Stores stores,
      SailApiServer server) {
    this.db = db;
    this.fdes = fdes;
    this.tokens = tokens;
    this.sessions = sessions;
    this.stores = stores;
    this.server = server;
    this.client = HttpClient.newHttpClient();
  }

  static MessagingServerFixture start() throws IOException {
    return start(new RateLimitGate());
  }

  static MessagingServerFixture start(RateLimitGate rateLimits) throws IOException {
    return start(rateLimits, new StreamHub(StreamHub.Limits.DEFAULT), InstantSource.system());
  }

  static MessagingServerFixture start(RateLimitGate rateLimits, StreamHub hub, InstantSource clock)
      throws IOException {
    return start(rateLimits, hub, clock, null);
  }

  static MessagingServerFixture start(
      RateLimitGate rateLimits, StreamHub hub, InstantSource clock, String boxHandle)
      throws IOException {
    return start(
        rateLimits,
        hub,
        clock,
        boxHandle,
        SailApiServer.PrivateNetwork.NONE,
        stores -> Environments.withoutEngine(stores));
  }

  /** A fixture whose channels' Environments are {@code environments}' of its stores. */
  static MessagingServerFixture start(Function<MessagingRouter.Stores, Environments> environments)
      throws IOException {
    return start(InstantSource.system(), SailApiServer.PrivateNetwork.NONE, environments);
  }

  /**
   * As {@link #start(Function)}, its stores reading {@code clock} and its terminal tickets asked of
   * {@code network}'s door.
   */
  static MessagingServerFixture start(
      InstantSource clock,
      SailApiServer.PrivateNetwork network,
      Function<MessagingRouter.Stores, Environments> environments)
      throws IOException {
    return start(
        new RateLimitGate(),
        new StreamHub(StreamHub.Limits.DEFAULT),
        clock,
        null,
        network,
        environments);
  }

  static MessagingServerFixture wrap(
      Sqlite db, MessagingRouter.Stores stores, SailApiServer server) {
    return new MessagingServerFixture(
        db, new FdeStore(db), new TokenStore(db), new AuthSessionStore(db), stores, server);
  }

  private static MessagingServerFixture start(
      RateLimitGate rateLimits,
      StreamHub hub,
      InstantSource clock,
      String boxHandle,
      SailApiServer.PrivateNetwork network,
      Function<MessagingRouter.Stores, Environments> environments)
      throws IOException {
    var db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    var tokens = new TokenStore(db);
    var sessions = new AuthSessionStore(db);
    var stores = MessagingRouter.Stores.open(db, hub, clock);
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
            TestAuth.sessions(db, boxHandle),
            null,
            null,
            rateLimits,
            network,
            Optional.of(
                SailApiServer.Messaging.of(
                    stores, MessagingRouter.Turns.none(stores), environments.apply(stores))));
    server.start();
    return new MessagingServerFixture(db, fdes, tokens, sessions, stores, server);
  }

  Sqlite db() {
    return db;
  }

  FdeStore fdes() {
    return fdes;
  }

  TokenStore tokens() {
    return tokens;
  }

  AuthSessionStore sessions() {
    return sessions;
  }

  MessagingRouter.Stores stores() {
    return stores;
  }

  SailApiServer server() {
    return server;
  }

  int port() {
    return server.port();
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

  /**
   * Marks the one-time Chief of Staff seed as already applied so pre-existing golden cursors stay
   * pinned.
   */
  void skipDefaultRoutineSeed() {
    db.execute(
        "INSERT OR IGNORE INTO company_seeds (seed_key, seeded_at) VALUES (?, 1)",
        ai.singlr.sail.routine.RoutineSeeder.SEED_KEY);
  }

  String machineToken(String name, String role) {
    return tokens.create(name, role).token();
  }

  void addProject(String name, List<String> installs) {
    var yaml =
        "name: "
            + name
            + "\nagent:\n  type: "
            + installs.getFirst()
            + "\n  install: ["
            + String.join(", ", installs)
            + "]\n";
    Acting.as("ada", () -> new ProjectStore(db).upsert(TestDefinitions.yaml(yaml)));
  }

  SseStream openStream(String path, String token) throws Exception {
    return openStream(path, token, null);
  }

  SseStream openStream(String path, String token, String lastEventId) throws Exception {
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path)).GET();
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    if (lastEventId != null) {
      builder.header("Last-Event-ID", lastEventId);
    }
    var response = client.send(builder.build(), HttpResponse.BodyHandlers.ofInputStream());
    return new SseStream(response);
  }

  HttpResponse<String> send(String method, String path, String token, Map<String, Object> body)
      throws Exception {
    var json = body == null ? null : YamlUtil.dumpJson(body);
    return sendRaw(method, path, token, json == null ? null : "application/json", json);
  }

  /** As {@link #send(String, String, String, Map)}, naming the tag it writes over. */
  HttpResponse<String> send(
      String method, String path, String token, Map<String, Object> body, String ifMatch)
      throws Exception {
    return sendRaw(
        method,
        path,
        token,
        "application/json",
        body == null ? null : YamlUtil.dumpJson(body),
        Map.of("If-Match", ifMatch));
  }

  /** Links channel {@code channelId}'s Environment to project {@code project}. */
  void link(String channelId, String project) {
    stores.environments().link(channelId, project);
  }

  HttpResponse<String> sendRaw(
      String method, String path, String token, String contentType, String rawBody)
      throws Exception {
    return sendRaw(method, path, token, contentType, rawBody, Map.of());
  }

  HttpResponse<String> sendRaw(
      String method,
      String path,
      String token,
      String contentType,
      String rawBody,
      Map<String, String> headers)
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
    headers.forEach(builder::header);
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  HttpResponse<byte[]> sendBytes(
      String method,
      String path,
      String token,
      String contentType,
      byte[] body,
      Map<String, String> headers)
      throws Exception {
    var publisher =
        body == null
            ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.ofByteArray(body);
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .method(method, publisher);
    if (token != null) {
      builder.header("Authorization", "Bearer " + token);
    }
    if (contentType != null) {
      builder.header("Content-Type", contentType);
    }
    headers.forEach(builder::header);
    return client.send(builder.build(), HttpResponse.BodyHandlers.ofByteArray());
  }

  @Override
  public void close() {
    client.close();
    server.close();
    db.close();
  }
}
