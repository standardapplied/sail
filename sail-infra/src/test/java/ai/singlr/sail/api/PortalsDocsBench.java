/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/** Shared server fixture for portals, checkpoints and document diff API tests. */
final class PortalsDocsBench implements AutoCloseable {

  final Sqlite db;
  final ManualClock clock;
  final MessagingRouter.Stores stores;
  final RecordingTurns turns;
  final CheckpointStore checkpoints;
  final SailApiServer server;
  final HttpClient http;
  final String ownerId;
  final String ownerToken;
  final String hostCliToken;
  final String ownerSession;
  final String ownerViewerToken;
  final String otherToken;
  final String adminToken;
  final String threadId;
  final String adminThreadId;
  private int nextTurn = 1;

  PortalsDocsBench(
      Path dir,
      DocumentBackend backend,
      PortalDialer dialer,
      ShellExec snapshotShell,
      RecordingTurns customTurns,
      int maxProxyBody,
      int maxDiffBytes)
      throws IOException {
    this(
        dir,
        backend,
        dialer,
        snapshotShell,
        customTurns,
        maxProxyBody,
        maxDiffBytes,
        PortalProxy.DEFAULT_HEADER_TIMEOUT,
        Duration.ofMillis(200),
        Duration.ofMillis(10),
        new RateLimitGate());
  }

  PortalsDocsBench(
      Path dir,
      DocumentBackend backend,
      PortalDialer dialer,
      ShellExec snapshotShell,
      RecordingTurns customTurns,
      int maxProxyBody,
      int maxDiffBytes,
      Duration headerTimeout,
      Duration interruptWait,
      Duration interruptPoll,
      RateLimitGate rateLimits)
      throws IOException {
    this.db = Sqlite.open(dir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    this.clock = new ManualClock(Instant.parse("2026-12-14T22:00:00Z"), Duration.ofHours(2));
    this.stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
    this.checkpoints = new CheckpointStore(db, clock);

    var owner = stores.fdes().add("ada", "Ada", "ada@acme.dev", "member");
    var other = stores.fdes().add("bob", "Bob", "bob@acme.dev", "member");
    var admin = stores.fdes().add("ceo", "Ceo", "ceo@acme.dev", "admin");
    this.ownerId = owner.id();

    var tokens = new TokenStore(db);
    this.ownerToken = tokens.create("ada-tok", "member", owner.id(), null).token();
    this.hostCliToken = tokens.create(HostToken.NAME, "member", null, null).token();
    this.ownerViewerToken = tokens.create("ada-view", "viewer", owner.id(), null).token();
    this.otherToken = tokens.create("bob-tok", "member", other.id(), null).token();
    this.adminToken = tokens.create("ceo-tok", "admin", admin.id(), null).token();
    this.ownerSession = new AuthSessionStore(db).create(owner.id(), Duration.ofHours(1)).token();

    var channel = stores.channels().createChannel(owner.id(), "ch-1", "eng").value();
    stores.channels().addMember(owner.id(), channel.id(), other.id());
    stores.channels().addMember(owner.id(), channel.id(), admin.id());
    this.threadId =
        stores
            .threads()
            .createThread(
                owner.id(),
                channel.id(),
                "th-1",
                "Work",
                "Hello",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();

    this.adminThreadId =
        stores
            .threads()
            .createThread(
                admin.id(),
                channel.id(),
                "th-admin",
                "Admin Work",
                "Hello",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();

    this.turns = customTurns != null ? customTurns : new RecordingTurns();
    this.turns.stores = stores;
    var roles = new RoleRule(() -> "ceo", stores.fdes());
    var auth =
        new SessionAwareAuth(
            new AuthSessionStore(db), roles, new TokenAuth(new TokenStore(db), roles));
    var portalTokens = PortalTokens.random(clock);
    var portalService =
        new PortalService(
            stores,
            turns,
            backend,
            portalTokens,
            new PortalProxy(dialer, maxProxyBody, headerTimeout),
            roles);
    var checkpointService =
        new CheckpointService(
            stores,
            checkpoints,
            new SnapshotManager(snapshotShell, dir.resolve("locks")),
            backend,
            turns,
            interruptWait,
            interruptPoll);
    var documentService =
        new DocumentDiffService(stores, turns, checkpoints, backend, maxDiffBytes);
    var portalsAndDocs =
        new PortalsAndDocs(portalService, checkpointService, documentService, backend);

    this.server =
        new SailApiServer(
            "127.0.0.1",
            0,
            new TestOperations(),
            auth,
            null,
            null,
            rateLimits,
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(
                SailApiServer.Messaging.of(
                    stores, turns, Environments.withoutEngine(stores), portalsAndDocs)));
    this.server.start();
    this.http = HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER).build();
  }

  void setComputer(String project, String workspace, String state) {
    setComputer(threadId, project, workspace, state);
  }

  void setComputer(String targetThreadId, String project, String workspace, String state) {
    db.execute("DELETE FROM thread_computers WHERE thread_id = ?1", targetThreadId);
    if (state != null) {
      db.execute(
          """
          INSERT INTO thread_computers
              (thread_id, project, workspace, state, shared, since, attempt)
          VALUES (?1, ?2, ?3, ?4, 0, ?5, 1)""",
          targetThreadId,
          project,
          workspace,
          state,
          clock.instant());
    }
  }

  void openTurn() {
    var turn = nextTurn++;
    db.execute(
        """
        INSERT INTO thread_turns
            (thread_id, turn, agent, session, handed_from, handed_to, since)
        VALUES (?1, ?2, 'claude-code', ?3, 0, 1, ?4)""",
        threadId,
        turn,
        "sess-" + turn,
        clock.instant());
  }

  void closeTurn() {
    db.execute(
        "UPDATE thread_turns SET ended_at = ?2 WHERE thread_id = ?1 AND ended_at IS NULL",
        threadId,
        clock.instant());
  }

  HttpResponse<String> send(String method, String path, String bearer, String cookie, String body)
      throws Exception {
    return send(method, path, bearer, cookie, body, Map.of());
  }

  HttpResponse<String> send(
      String method,
      String path,
      String bearer,
      String cookie,
      String body,
      Map<String, String> extraHeaders)
      throws Exception {
    var publisher =
        body == null
            ? HttpRequest.BodyPublishers.noBody()
            : HttpRequest.BodyPublishers.ofString(body);
    var req =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .method(method, publisher);
    if (bearer != null) {
      req.header("Authorization", "Bearer " + bearer);
    }
    if (cookie != null) {
      req.header("Cookie", cookie);
    }
    if (body != null && !extraHeaders.containsKey("Content-Type")) {
      req.header("Content-Type", "application/json");
    }
    extraHeaders.forEach(req::header);
    return http.send(req.build(), HttpResponse.BodyHandlers.ofString());
  }

  static Map<String, Object> json(HttpResponse<String> response) {
    return YamlUtil.parseMap(response.body());
  }

  @Override
  public void close() {
    http.close();
    server.close();
    db.close();
  }
}
