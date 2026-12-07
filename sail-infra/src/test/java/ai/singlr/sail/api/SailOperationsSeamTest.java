/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.FileLimits;
import ai.singlr.sail.config.Lane;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxCredentialFile;
import ai.singlr.sail.engine.PipedSyncChannel;
import ai.singlr.sail.engine.ProjectFileFixtures;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SyncOperations;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.ssh.SshGateway;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.BoxCredentialStore;
import ai.singlr.sail.store.ChangeLog;
import ai.singlr.sail.store.ContentFixtures;
import ai.singlr.sail.store.EraseRequests;
import ai.singlr.sail.store.EventStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ReviewRuns;
import ai.singlr.sail.store.ReviewStore;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Snapshots;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.SyncConflicts;
import ai.singlr.sail.store.TestRuns;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.sync.ConflictMerge;
import ai.singlr.sail.sync.MainReplica;
import ai.singlr.sail.sync.SyncBox;
import ai.singlr.sail.sync.SyncEngine;
import ai.singlr.sail.sync.SyncRpcServer;
import ai.singlr.sail.sync.SyncTransitionSink;
import ai.singlr.sail.sync.SyncTransportException;
import ai.singlr.sail.sync.SyncedEntities;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.PrintStream;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;
import java.util.function.Predicate;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;

class SailOperationsSeamTest {
  @TempDir Path tempDir;
  private final ShellExec shell =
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

  private SailOperations operations(Sqlite db) {
    return OperationsFactory.create(db, shell, null, SyncScheduler.disabled(), SessionYield.NONE)
        .useControlPlane(
            db,
            tempDir,
            new SyncOperations(
                db,
                "node",
                tempDir,
                SyncConfig::unset,
                target -> {
                  throw new IOException("main unavailable");
                }));
  }

  /**
   * What a node's server start writes, the ambient file of the FDE its sync handle names, stands
   * for that person at the socket: across a restart onto a new release, which finds the file and
   * mints nothing. Once the handle names another FDE the old credential is refused, until the next
   * start or handle change mints that FDE's.
   */
  @Test
  void theAmbientCredentialAStartMintsStandsForTheNodesPersonAcrossARestartThatMintsNothing()
      throws Exception {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var roster = new FdeStore(db);
      roster.add("it", null, null, "admin");
      roster.add("raj", null, null, "member");
      var box = new AtomicReference<>(new SyncConfig("node", "sail@main", "it"));
      var operations =
          OperationsFactory.create(db, shell, null, SyncScheduler.disabled(), SessionYield.NONE)
              .useControlPlane(
                  db,
                  tempDir,
                  new SyncOperations(
                      db,
                      "box",
                      tempDir,
                      box::get,
                      target -> {
                        throw new IOException("unused");
                      }));
      var store = new BoxCredentialStore(db);
      var dir = tempDir.resolve("api");
      var file = dir.resolve(BoxCredentialFile.FILE_NAME);
      BoxCredentialFile.reconcile(store, box.get(), dir);
      var minted = Files.readString(file).strip();

      assertEquals(
          BoxCredentialFile.Outcome.ALREADY_PRESENT,
          BoxCredentialFile.reconcile(store, box.get(), dir));
      assertEquals(minted, Files.readString(file).strip(), "a restart mints nothing new");
      assertEquals(
          Optional.of(new Actor("it", Role.ADMIN, Actor.Lane.CONTAINER)),
          operations.boxActorForCredential(minted));

      box.set(new SyncConfig("node", "sail@main", "raj"));
      assertEquals(Optional.empty(), operations.boxActorForCredential(minted));
      BoxCredentialFile.reconcile(store, box.get(), dir);
      assertEquals(
          Optional.of("raj"),
          operations.boxActorForCredential(Files.readString(file).strip()).map(Actor::handle));
    }
  }

  /**
   * N2: a round's failure that cannot be recorded is said, once for its cause, never dropped: the
   * round still fails with its own error, and the recording failure rides on it.
   */
  @Test
  void aFailureThatCannotBeRecordedIsSaidOnceAndRidesOnTheRoundsError() throws Exception {
    try (var db = Sqlite.open(tempDir.resolve("unrecorded.db"))) {
      new SchemaManager(db).migrate();
      var operations =
          OperationsFactory.create(db, shell, null, SyncScheduler.disabled(), SessionYield.NONE)
              .useControlPlane(
                  db,
                  tempDir,
                  new SyncOperations(
                      db,
                      "box",
                      tempDir,
                      () -> new SyncConfig("node", "sail@main", "eng", "box-1"),
                      target -> {
                        throw new IOException("connection refused");
                      }));
      db.execute("DROP TABLE sync_health");
      var err = new ByteArrayOutputStream();
      var before = System.err;
      System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
      List<Exception> failed = new ArrayList<>();
      try {
        for (var round = 0; round < 2; round++) {
          failed.add(assertThrows(Exception.class, () -> operations.sync(new SyncRequest(null))));
        }
      } finally {
        System.setErr(before);
      }

      var said =
          err.toString(StandardCharsets.UTF_8)
              .lines()
              .filter(line -> line.startsWith("  sync: this round's failure could not be recorded"))
              .toList();
      assertEquals(1, said.size(), err.toString(StandardCharsets.UTF_8));
      assertTrue(said.getFirst().contains("sync_health"), said.getFirst());
      assertEquals(1, failed.getFirst().getSuppressed().length);
    }
  }

  @Test
  void healthIsStoredAcrossOperationsInstancesAndVisibleWhileARoundRuns() throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db)) {
      var offline = new AtomicBoolean(true);
      var clock = new BackoffTest.TestClock();
      operations.useSyncClock(clock);
      var sync =
          new SyncOperations(
              node.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main", "node", "node-box"),
              target -> {
                assertEquals("syncing", operations.syncStatus().state());
                if (offline.get()) {
                  clock.advance(Duration.ofSeconds(10));
                  throw new IOException("connection refused");
                }
                return channel(main);
              });
      operations.useControlPlane(node.db, tempDir, sync);
      assertThrows(IOException.class, () -> operations.sync(new SyncRequest(null)));
      var first = operations.syncStatus();
      assertEquals("stale", first.state());
      assertEquals("unreachable", first.lastErrorKind());
      assertEquals(Remedy.of("connection refused"), first.lastError());
      assertEquals(1, first.consecutiveFailures());
      assertEquals(
          clock.instant(), first.lastAttemptAt(), "backoff starts after the failure completes");
      clock.advance(Duration.ofDays(3));
      assertThrows(IOException.class, () -> operations.sync(new SyncRequest(null)));
      assertEquals(first.staleSince(), operations.syncStatus().staleSince());
      assertEquals(2, operations.syncStatus().consecutiveFailures());
      try (var reopened = operations(node.db)) {
        reopened.useControlPlane(node.db, tempDir, sync);
        assertEquals(operations.syncStatus(), reopened.syncStatus());
      }
      offline.set(false);
      operations.sync(new SyncRequest(null));
      assertEquals("in_sync", operations.syncStatus().state());
      assertEquals(0, operations.syncStatus().consecutiveFailures());
      assertNull(operations.syncStatus().lastError());
      assertEquals(clock.instant(), operations.syncStatus().lastSuccessAt());
      assertNotNull(operations.syncStatus().lastReport());
    }
  }

  @Test
  void automaticRoundsBackOffExposeStaleThroughHttpAndRecoverOnceWithoutAWrite() throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var bus = new EventBus();
        var operations =
            OperationsFactory.create(
                node.db, shell, bus, SyncScheduler.disabled(), SessionYield.NONE);
        var server = server(operations, node.db, "owner")) {
      var clock = new BackoffTest.TestClock();
      var nanos = new AtomicLong();
      var attempts = new AtomicInteger();
      var offline = new AtomicBoolean(true);
      var events = new LinkedBlockingQueue<Event>();
      bus.subscribe(
          new EventSubscriber() {
            public String name() {
              return "health-test";
            }

            public Predicate<Event> filter() {
              return e -> e.type().startsWith("sync_");
            }

            public void onEvent(Event event) {
              events.add(event);
            }
          });
      operations
          .useSyncClock(clock)
          .useControlPlane(
              node.db,
              tempDir,
              new SyncOperations(
                  node.db,
                  "node",
                  tempDir,
                  () -> new SyncConfig("node", "main", "owner", "node-box"),
                  target -> {
                    attempts.incrementAndGet();
                    if (offline.get()) throw new IOException("main port blocked");
                    return channel(main, "owner");
                  }));
      Consumer<Duration> advance =
          duration -> {
            clock.advance(duration);
            nanos.addAndGet(duration.toNanos());
          };
      var scheduler =
          new SyncScheduler(
              () -> operations.sync(new SyncRequest(null)),
              Duration.ZERO,
              Duration.ofSeconds(15),
              new DirectExecutorService(),
              nanos::get,
              advance::accept,
              clock::instant);
      operations.useSyncScheduler(scheduler);
      knownToMain(main, node, "owner", "member");
      var token = credential(node.db, "owner", "member", "token");
      scheduler.freshenRead();
      assertEquals(1, attempts.get());
      var stale = send(server, "GET", "/v1/sync", token, "");
      assertEquals("stale", YamlUtil.parseMap(stale.body()).get("state"));
      assertTrue(stale.body().contains("main port blocked"));
      assertEquals(
          Set.of(
              "schema_version",
              "role",
              "main",
              "state",
              "last_attempt_at",
              "consecutive_failures",
              "last_error_kind",
              "last_error",
              "stale_since",
              "bytes_fetched",
              "bytes_sent",
              "bytes_freed",
              "denials"),
          YamlUtil.parseMap(stale.body()).keySet());
      scheduler.freshenRead();
      assertEquals(1, attempts.get());
      for (var count = 2; count <= 5; count++) {
        advance.accept(Duration.ofSeconds(145));
        scheduler.tick();
        assertEquals(count, attempts.get());
      }
      advance.accept(Duration.ofMinutes(5));
      scheduler.freshenRead();
      assertEquals(5, attempts.get(), "freshen never probes an open circuit");
      scheduler.tick();
      scheduler.tick();
      assertEquals(6, attempts.get(), "half-open probes once");
      offline.set(false);
      advance.accept(Duration.ofMinutes(5));
      scheduler.tick();
      assertEquals(7, attempts.get());
      assertEquals(
          "in_sync",
          YamlUtil.parseMap(send(server, "GET", "/v1/sync", token, "").body()).get("state"));
      scheduler.syncNow();
      assertEquals(Event.WellKnownTypes.SYNC_DEGRADED, events.poll(5, TimeUnit.SECONDS).type());
      assertEquals(Event.WellKnownTypes.SYNC_RECOVERED, events.poll(5, TimeUnit.SECONDS).type());
      assertTrue(events.isEmpty());
    }
  }

  @ParameterizedTest
  @ValueSource(booleans = {false, true})
  void preparationFailuresMarkHealthStaleBackOffAndRecover(boolean previouslySynced)
      throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db)) {
      var clock = new BackoffTest.TestClock();
      operations
          .useSyncClock(clock)
          .useControlPlane(
              node.db,
              tempDir,
              new SyncOperations(
                  node.db,
                  "node",
                  tempDir,
                  () -> new SyncConfig("node", "main", "node", "node-box"),
                  target -> channel(main),
                  SyncOperations.PLAIN_NOTICES));
      if (previouslySynced) operations.sync(new SyncRequest(null));
      var lastSuccess = operations.syncStatus().lastSuccessAt();
      var newerVersion = new SchemaManager(node.db).currentVersion() + 1;
      node.db.execute(
          "INSERT INTO schema_version (version, applied_at) VALUES (?, ?)",
          newerVersion,
          DateTimeUtils.now());
      clock.advance(Duration.ofMinutes(1));
      var attempts = new AtomicInteger();
      try (var scheduler =
          new SyncScheduler(
              () -> {
                attempts.incrementAndGet();
                operations.sync(new SyncRequest(null));
              },
              Duration.ZERO,
              SyncScheduler.DEFAULT_FRESHEN_TTL,
              new DirectExecutorService(),
              () -> TimeUnit.MILLISECONDS.toNanos(clock.millis()),
              clock::advance,
              clock::instant)) {
        operations.useSyncScheduler(scheduler);
        for (var count = 1; count <= 5; count++) {
          scheduler.tick();
          var status = operations.syncStatus();
          assertEquals("stale", status.state());
          assertEquals("store", status.lastErrorKind());
          assertTrue(status.lastError().plain().contains("newer than this Sail binary supports"));
          assertEquals(lastSuccess, status.lastSuccessAt());
          assertEquals(clock.instant(), status.lastAttemptAt());
          assertEquals(count, status.consecutiveFailures());
          scheduler.tick();
          assertEquals(count, attempts.get());
          var minimumDelay = Duration.ofSeconds(count == 5 ? 300 : 12L << (count - 1));
          clock.advance(minimumDelay.minusSeconds(1));
          scheduler.tick();
          assertEquals(count, attempts.get(), "retries must wait beyond the freshness window");
          clock.advance(Duration.ofSeconds(145));
        }
        assertEquals(
            List.of(Event.WellKnownTypes.SYNC_DEGRADED),
            new EventStore(node.db).recent(10).stream().map(EventStore.EventRow::type).toList());
        node.db.execute("DELETE FROM schema_version WHERE version = ?", newerVersion);
        scheduler.freshenRead();
        assertEquals(5, attempts.get(), "freshen must not probe the open circuit");
        scheduler.tick();
        assertEquals(6, attempts.get());
        assertEquals("in_sync", operations.syncStatus().state());
        assertEquals(0, operations.syncStatus().consecutiveFailures());
        assertEquals(
            List.of(Event.WellKnownTypes.SYNC_RECOVERED, Event.WellKnownTypes.SYNC_DEGRADED),
            new EventStore(node.db).recent(10).stream().map(EventStore.EventRow::type).toList());
      }
    }
  }

  @Test
  void anUnavailableHealthStoreDoesNotMaskThePreparationFailure() {
    try (var node = new SyncBox("node");
        var operations = operations(node.db)) {
      node.db.execute("UPDATE schema_version SET version = version + 1");
      node.db.execute("DROP TABLE sync_health");

      var failure =
          assertThrows(IllegalStateException.class, () -> operations.sync(new SyncRequest("main")));

      assertTrue(failure.getMessage().contains("newer than this Sail binary supports"));
      assertEquals(1, failure.getSuppressed().length);
      assertTrue(failure.getSuppressed()[0].getMessage().contains("sync_health"));
    }
  }

  @Test
  void anEmptyDatabaseHoldsNoProjectAndIsPreparedByTheRead() {
    try (var db = Sqlite.openMemory();
        var operations = operations(db)) {
      var refused =
          assertThrows(
              ApiException.class, () -> operations.catalog().definitions().require("acme"));

      assertEquals("Project 'acme' is not in the catalog.", refused.getMessage());
      assertTrue(new SchemaManager(db).currentVersion() > 0, "the read prepared the database");
    }
  }

  @Test
  void aFreshDatabaseIsPreparedBeforeRecordingHealth() throws Exception {
    try (var main = new SyncBox("main");
        var db = Sqlite.openMemory();
        var operations = operations(db)) {
      operations.useControlPlane(
          db,
          tempDir,
          new SyncOperations(
              db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main", "node", "node-box"),
              target -> channel(main),
              SyncOperations.PLAIN_NOTICES));

      operations.sync(new SyncRequest(null));

      assertEquals("in_sync", operations.syncStatus().state());
      assertNotNull(operations.syncStatus().lastSuccessAt());
      assertEquals(0, operations.syncStatus().consecutiveFailures());
    }
  }

  @ParameterizedTest
  @ValueSource(strings = {"refused", "protocol", "store"})
  void healthKeepsTheFailureKindAndEntityContext(String kind) {
    try (var box = new SyncBox("node");
        var operations = operations(box.db)) {
      operations.useControlPlane(
          box.db,
          tempDir,
          new SyncOperations(
              box.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main", "node", "node-box"),
              target -> {
                throw new SyncTransportException(kind, "message m1: failure cause", null);
              }));
      assertThrows(SyncTransportException.class, () -> operations.sync(new SyncRequest(null)));
      assertEquals(kind, operations.syncStatus().lastErrorKind());
      assertEquals(Remedy.of("message m1: failure cause"), operations.syncStatus().lastError());
    }
  }

  @Test
  void lifecycleAndMessageConflictsResolveThroughTheOperationsRegistry() {
    try (var box = new SyncBox("node");
        var operations = operations(box.db)) {
      var runs = new RunStore(box.db);
      var run = DateTimeUtils.newId().toString();
      Acting.system(
          () ->
              runs.create(
                  run, "proj", "auth", "node", "build", "codex", "branch", "task", 1, null, "/log",
                  "unit"));
      var review = Acting.system(() -> new ReviewStore(box.db).createReview("auth", 1));
      Acting.system(
          () ->
              new RoomStore(box.db)
                  .create(
                      new RoomStore.RoomRow(
                          "room", "proj", "Room", "node", "on", "[]", "node", null, null, "node")));
      var message =
          Acting.system(() -> new MessageStore(box.db).append("room", "node", "local", null).id());
      for (var entry : Map.of("run", run, "review", review, "message", message).entrySet()) {
        var store = SyncedEntities.require(entry.getKey()).store(box.db);
        var local = store.comparableSnapshot(entry.getValue());
        var remote = new LinkedHashMap<>(local);
        var field = entry.getKey().equals("message") ? "body" : "status";
        var value = entry.getKey().equals("message") ? "remote" : "failed";
        remote.put(field, value);
        box.conflicts.record(
            entry.getKey(),
            entry.getValue(),
            null,
            YamlUtil.dumpJson(local),
            YamlUtil.dumpJson(remote),
            "9-main",
            "main",
            List.of(field));
        TestAuth.asOperator(
            operations,
            () ->
                operations.resolveConflict(
                    entry.getKey(),
                    entry.getValue(),
                    new Resolution(Resolution.Strategy.THEIRS, null)));
        assertEquals(value, store.comparableSnapshot(entry.getValue()).get(field));
      }
      assertTrue(operations.conflicts().isEmpty());
    }
  }

  /** A conflict on spec {@code auth}, whose owner is {@code owner}: main retitled it. */
  private static void parkRetitle(SyncBox box, String owner) {
    Acting.as(owner, () -> box.specs.create(SyncBox.spec("auth", "local", "pending")));
    var local = box.specs.comparableSnapshot("auth");
    var remote = new LinkedHashMap<>(local);
    remote.put("title", "remote");
    box.conflicts.record(
        "spec",
        "auth",
        null,
        YamlUtil.dumpJson(local),
        YamlUtil.dumpJson(remote),
        "9-main",
        "main",
        List.of("title"));
  }

  @ParameterizedTest
  @CsvSource({"owner,member,200,", "owner,admin,200,", "owner,viewer,403,read_only_credential"})
  void keepingMineOnTheBoxCredentialIsAnEditTheSpecRuleDecides(
      String handle, String role, int expected, String code) {
    try (var box = new SyncBox("node");
        var operations = operations(box.db);
        var bus = new EventBus()) {
      operations.useControlPlane(
          box.db,
          tempDir,
          new SyncOperations(
              box.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main", "owner", "node-box"),
              target -> {
                throw new IOException("unused");
              }));
      new FdeStore(box.db).add(handle, null, null, role);
      var token = new BoxCredentialStore(box.db).replace(handle);
      parkRetitle(box, "owner");
      var head = box.specs.latestRev("auth");
      var response =
          new SocketDoor(operations)
              .ask("POST", "/v1/conflicts/auth/resolve", token, "strategy=mine");
      assertEquals(expected, response.status(), response.body().toString());
      assertEquals(expected == 200, box.conflicts.pending().isEmpty());
      if (expected != 200) {
        assertEquals(code, assertInstanceOf(Map.class, response.body().get("error")).get("code"));
        assertEquals(head, box.specs.latestRev("auth"), "a refused resolve adopts nothing either");
      }
    }
  }

  /** No agent resolves a conflict, whose spec its person owns or not: they are its person's. */
  @ParameterizedTest
  @CsvSource({
    "uday,sailrun_test,mine,403,forbidden_not_assignee",
    "other,sailrun_test,mine,403,forbidden_not_assignee",
    "other,sailrun_test,theirs,403,forbidden_not_assignee",
    "uday,sailroom_test,mine,403,read_only_credential",
    "uday,sailroom_test,theirs,403,read_only_credential"
  })
  void anAgentResolvesNoConflictAndARoomLaneNoneEither(
      String specOwner, String credential, String strategy, int expected, String code) {
    try (var box = new SyncBox("node");
        var operations = operations(box.db);
        var bus = new EventBus()) {
      parkRetitle(box, specOwner);
      var lane =
          new TestOperations() {
            @Override
            public SyncConflicts.Conflict resolveConflict(
                String type, String id, Resolution resolution) {
              return operations.resolveConflict(type, id, resolution);
            }
          };
      var response =
          new SocketDoor(lane)
              .ask(
                  new LocalApiRequest(
                      "POST",
                      "/v1/conflicts/auth/resolve",
                      Map.of(),
                      Map.of(
                          "authorization",
                          "Bearer " + credential,
                          "content-type",
                          "application/json"),
                      ("{\"strategy\":\"" + strategy + "\"}").getBytes(StandardCharsets.UTF_8)));
      assertEquals(expected, response.status(), response.body().toString());
      assertEquals(expected == 200, box.conflicts.pending().isEmpty());
      if (expected != 200) {
        assertEquals(code, assertInstanceOf(Map.class, response.body().get("error")).get("code"));
      }
    }
  }

  @ParameterizedTest
  @CsvSource({
    "owner,member,mine,200,",
    "other,member,mine,403,forbidden_not_assignee",
    "other,admin,mine,200,",
    "owner,viewer,mine,403,read_only_credential",
    "other,member,theirs,200,",
    "other,viewer,theirs,403,read_only_credential"
  })
  void adoptingMainsSideDecidesNoRowAndKeepingMineIsAnEditInBothWebCredentialLanes(
      String handle, String role, String strategy, int expected, String code) throws Exception {
    for (var lane : List.of("token", "session")) {
      try (var box = new SyncBox("node");
          var operations = operations(box.db);
          var server = server(operations, box.db, "node")) {
        parkRetitle(box, "owner");
        var token = credential(box.db, handle, role, lane);
        var result =
            send(
                server,
                "POST",
                "/v1/conflicts/auth/resolve",
                token,
                "{\"strategy\":\"" + strategy + "\"}");
        assertEquals(expected, result.statusCode(), result.body());
        assertEquals(
            expected == 200 && strategy.equals("theirs") ? "remote" : "local",
            box.specs.findById("auth").orElseThrow().title());
        assertEquals(expected == 200, box.conflicts.pending().isEmpty());
        if (expected != 200) {
          assertTrue(result.body().contains("\"" + code + "\""), result.body());
        }
      }
    }
  }

  @ParameterizedTest
  @ValueSource(strings = {"token", "session"})
  void theBoxsOwnPersonOrAnAdminRunsItsRoundsAndChoosesItsPeerThroughHttp(String lane)
      throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db);
        var server = server(operations, node.db, "node")) {
      var targets = new ArrayList<String>();
      operations.useControlPlane(
          node.db,
          tempDir,
          new SyncOperations(
              node.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "trusted-main", "node", "node-box"),
              target -> {
                targets.add(target);
                return channel(main);
              }));
      knownToMain(main, node, "member", "member");
      knownToMain(main, node, "node", "member");
      knownToMain(main, node, "admin", "admin");
      var member = credential(node.db, "member", "member", lane);
      for (var body : List.of("{}", "{\"main\":\"untrusted-peer\"}")) {
        var denied = send(server, "POST", "/v1/sync", member, body);
        assertEquals(403, denied.statusCode(), denied.body());
        assertEquals(
            Map.of(
                "code",
                "forbidden_not_assignee",
                "message",
                "Box 'node' belongs to 'node', not you.",
                "action",
                "Ask node to operate it, or have an admin do it.",
                "field_errors",
                List.of()),
            YamlUtil.parseMap(denied.body()).get("error"));
      }
      assertTrue(targets.isEmpty());
      assertEquals("member", new FdeStore(node.db).byHandle("member").orElseThrow().role());

      var owner = credential(node.db, "node", "member", lane);
      for (var body : List.of("{}", "{\"main\":null}", "{\"main\":\"\"}", "{\"main\":\" \"}")) {
        var response = send(server, "POST", "/v1/sync", owner, body);
        assertEquals(200, response.statusCode(), response.body());
      }
      var repointed = send(server, "POST", "/v1/sync", owner, "{\"main\":\"own-choice\"}");
      assertEquals(200, repointed.statusCode(), repointed.body());
      assertEquals(
          List.of("trusted-main", "trusted-main", "trusted-main", "trusted-main", "own-choice"),
          targets);

      var admin = credential(node.db, "admin", "admin", lane);
      var allowed = send(server, "POST", "/v1/sync", admin, "{\"main\":\"alternate\"}");
      assertEquals(200, allowed.statusCode(), allowed.body());
      assertEquals("alternate", targets.getLast());
    }
  }

  @ParameterizedTest
  @CsvSource({"token,mine", "token,merge", "session,mine", "session,merge"})
  void aResolveThatMovesTheAssigneeIsAnAdminsAsAnyReassignmentIs(String lane, String strategy)
      throws Exception {
    try (var box = new SyncBox("node");
        var operations = operations(box.db);
        var server = server(operations, box.db, "node")) {
      Acting.as("uday", () -> box.specs.create(SyncBox.spec("auth", "local", "pending")));
      var local = box.specs.comparableSnapshot("auth");
      var remote = new LinkedHashMap<>(local);
      remote.put("title", "remote");
      remote.put("assignee", "someone-else");
      box.conflicts.record(
          "spec",
          "auth",
          YamlUtil.dumpJson(local),
          YamlUtil.dumpJson(local),
          YamlUtil.dumpJson(remote),
          "9-main",
          "main",
          List.of("title"));
      var merged =
          new LinkedHashMap<>(
              ConflictMerge.parseTemplate(operations.conflictMergeTemplate("spec", "auth")));
      merged.put("title", "merged");
      merged.put("assignee", "carol");
      var body =
          YamlUtil.dumpJson(Map.of("strategy", strategy, "merged", YamlUtil.dumpToString(merged)));
      var head = box.specs.latestRev("auth");
      for (var handle : List.of("uday", "other")) {
        var member = credential(box.db, handle, "member", lane);
        assertEquals(200, send(server, "GET", "/v1/conflicts/auth", member, "").statusCode());
        var denied = send(server, "POST", "/v1/conflicts/auth/resolve", member, body);
        assertEquals(403, denied.statusCode(), denied.body());
        assertTrue(denied.body().contains("\"forbidden_admin_only\""), denied.body());
        assertEquals(local, box.specs.comparableSnapshot("auth"));
        assertEquals(head, box.specs.latestRev("auth"), "main's side is not adopted either");
        assertEquals(1, box.conflicts.pending().size());
      }

      var admin = credential(box.db, "admin", "admin", lane);
      var allowed = send(server, "POST", "/v1/conflicts/auth/resolve", admin, body);
      assertEquals(200, allowed.statusCode(), allowed.body());
      var resolved = box.specs.findById("auth").orElseThrow();
      assertEquals(strategy.equals("mine") ? "local" : "merged", resolved.title());
      assertEquals(strategy.equals("mine") ? null : "carol", resolved.assignee());
      assertEquals(
          "admin",
          box.specs.comparableSnapshot("auth").get(Snapshots.ACTOR),
          "keeping or merging is the resolver's edit");
      assertTrue(box.conflicts.pending().isEmpty());
    }
  }

  @Test
  void httpUploadsMaterializeNewAndUpdatedFilesWhilePreservingLocalEdits() throws Exception {
    try (var box = new SyncBox("node");
        var operations = operations(box.db);
        var server = server(operations, box.db, "node")) {
      var member = credential(box.db, "member", "member", "token");
      var path = "/v1/projects/proj/files/dir/config";
      var local = tempDir.resolve("proj/files/dir/config");
      assertEquals(200, send(server, "PUT", path, member, "first\u0000bytes").statusCode());
      assertEquals("first\u0000bytes", Files.readString(local));
      assertEquals(200, send(server, "PUT", path, member, "updated").statusCode());
      assertEquals("updated", Files.readString(local));
      Files.writeString(local, "local edit");
      assertEquals(200, send(server, "PUT", path, member, "latest").statusCode());
      assertEquals("local edit", Files.readString(local));
      assertEquals("latest", send(server, "GET", path, member, "").body());
    }
  }

  @ParameterizedTest
  @ValueSource(strings = {"GET", "POST"})
  void httpConflictRoutesPreserveWhitespaceInsteadOfAddressingAnotherFile(String method)
      throws Exception {
    try (var box = new SyncBox("node");
        var operations = operations(box.db);
        var server = server(operations, box.db, "node")) {
      var files = new FileStore(box.db);
      for (var path : List.of("dir/ /config", "dir/config")) {
        ContentFixtures.put(files, "proj", path, "local");
        var id = "proj/" + path;
        var local = files.comparableSnapshot(id);
        var remote = new LinkedHashMap<>(local);
        remote.put("content_hash", files.blobs().putText("remote"));
        box.conflicts.record(
            "file",
            id,
            null,
            YamlUtil.dumpJson(local),
            YamlUtil.dumpJson(remote),
            "9-main",
            "main",
            List.of("content"));
      }
      var admin = credential(box.db, "admin", "admin", "token");
      var path = "/v1/conflicts/proj/dir/%20/config" + (method.equals("POST") ? "/resolve" : "");
      var response = send(server, method, path, admin, "{\"strategy\":\"theirs\"}");
      assertEquals(200, response.statusCode(), response.body());
      assertEquals("proj/dir/ /config", YamlUtil.parseMap(response.body()).get("entity_id"));
      assertNotNull(operations.conflict("file", "proj/dir/config"));
      assertArrayEquals(
          "local".getBytes(StandardCharsets.UTF_8),
          operations.projectFiles("proj").get("dir/config").orElseThrow().readAllBytes());
      if (method.equals("POST")) {
        assertNull(operations.conflict(null, "proj/dir/ /config"));
        assertArrayEquals(
            "remote".getBytes(StandardCharsets.UTF_8),
            operations.projectFiles("proj").get("dir/ /config").orElseThrow().readAllBytes());
      }
    }
  }

  /** The web API over {@code operations} and {@code db}'s roster, on the box FDE {@code box} is. */
  private static Api server(SailOperations operations, Sqlite db, String box) throws IOException {
    var auth = TestAuth.sessions(db);
    var http = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    PrivateAttributes.context(
        http,
        "/",
        new ApiRouter(
            operations, auth, new RateLimitGate(), new AgentLogStreamer(auth), Optional.empty()));
    http.start();
    return new Api(http);
  }

  private record Api(HttpServer http) implements AutoCloseable {
    int port() {
      return http.getAddress().getPort();
    }

    @Override
    public void close() {
      http.stop(0);
    }
  }

  /** A node's roster mirrors main's, so an FDE a node acts as must be on main's roster too. */
  private static void knownToMain(SyncBox main, SyncBox node, String handle, String role) {
    var known = new FdeStore(main.db).add(handle, null, handle + "@sail.invalid", role);
    new FdeStore(node.db)
        .replicate(handle, known.id(), null, known.email(), role, "active", known.createdAt());
  }

  private static String credential(Sqlite db, String handle, String role, String lane) {
    var fdes = new FdeStore(db);
    var fde = fdes.byHandle(handle).orElseGet(() -> fdes.add(handle, null, null, role));
    return lane.equals("session")
        ? new AuthSessionStore(db).create(fde.id(), Duration.ofMinutes(30)).token()
        : new TokenStore(db).create(handle, role, fde.id(), null).token();
  }

  private static HttpResponse<String> send(
      Api server, String method, String path, String token, String body) throws Exception {
    var request =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .header("Authorization", "Bearer " + token)
            .method(method, HttpRequest.BodyPublishers.ofString(body))
            .build();
    try (var client = HttpClient.newHttpClient()) {
      return client.send(request, HttpResponse.BodyHandlers.ofString());
    }
  }

  @Test
  void aProjectThisBoxDoesNotHoldIsRefusedAtEveryReadNeverAnsweredAsEmpty() throws Exception {
    try (var db = Sqlite.openMemory();
        var operations = operations(db)) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");

      for (var absent : List.of("beta", "nosuch")) {
        var files = assertThrows(ApiException.class, () -> operations.projectFiles(absent));
        assertEquals("Project '" + absent + "' is not in the catalog.", files.getMessage());
        var specs = operations.specs(absent);
        assertFalse(specs.isSuccess(), specs.toString());
        assertEquals(ErrorCode.PROJECT_NOT_IN_CATALOG, ((Result.Failure<?>) specs).errorCode());
      }
      assertTrue(operations.projectFiles("acme").list().isEmpty());
      var held = operations.specs("acme");
      assertFalse(
          held instanceof Result.Failure<?> refused
              && refused.errorCode() == ErrorCode.PROJECT_NOT_IN_CATALOG,
          "a held project passes the catalog's gate: " + held);
    }
  }

  @Test
  void filesAreSharedReadRemovedAndMaterializedThroughOperations() throws Exception {
    try (var db = Sqlite.openMemory();
        var operations = operations(db)) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, "acme");
      var files = operations.projectFiles("acme");
      assertTrue(files.list().isEmpty());
      assertTrue(files.get("missing").isEmpty());
      var bytes = new byte[] {0, 1, 2, -1};
      assertEquals("dir/config", ProjectFileFixtures.put(files, "dir/config", bytes));
      assertArrayEquals(bytes, files.get("dir/config").orElseThrow().readAllBytes());
      assertEquals(List.of("acme"), operations.catalog().projectsWithFiles());
      assertEquals("dir/config", files.list().getFirst().path());
      assertEquals(1, files.materialize().written());
      var local = tempDir.resolve("acme/files/dir/config");
      assertArrayEquals(bytes, Files.readAllBytes(local));
      assertEquals(0, files.materialize().written());
      Files.writeString(local, "local edit");
      ProjectFileFixtures.put(files, "dir/config", new byte[] {5});
      assertEquals(List.of("dir/config"), files.materialize().skipped());
      Files.delete(local);
      assertEquals(1, files.materialize().written());
      assertTrue(Acting.system(() -> files.remove("dir/config")));
      assertFalse(Files.exists(local));
      assertFalse(Acting.system(() -> files.remove("dir/config")));
      assertTrue(files.list().isEmpty());
      assertThrows(
          IllegalArgumentException.class, () -> ProjectFileFixtures.put(files, "../escape", bytes));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              files.put("large", InputStream.nullInputStream(), FileLimits.DEFAULT_MAX + 1, 0644));
      assertThrows(IllegalArgumentException.class, () -> operations.projectFiles("../escape"));
      assertEquals(
          "cap",
          Acting.system(
              () -> files.put("cap", InputStream.nullInputStream(), FileLimits.DEFAULT_MAX, 0644)));
    }
  }

  @Test
  void conflictsCanBeListedInspectedAndResolvedWithoutOpeningStoresInCommands() {
    try (var box = new SyncBox("node");
        var operations = operations(box.db)) {
      Acting.system(() -> box.specs.create(SyncBox.spec("auth", "local", "pending")));
      var local = box.specs.comparableSnapshot("auth");
      var remote = new LinkedHashMap<>(local);
      remote.put("title", "remote");
      var base = new LinkedHashMap<>(local);
      base.put("title", "base");
      box.conflicts.record(
          "spec",
          "auth",
          YamlUtil.dumpJson(base),
          YamlUtil.dumpJson(local),
          YamlUtil.dumpJson(remote),
          "9-main",
          "main",
          List.of("title"));
      assertEquals(1, operations.conflicts().size());
      assertEquals("auth", operations.conflict(null, "auth").entityId());
      assertNull(operations.conflict(null, "missing"));
      var resolved =
          TestAuth.asOperator(
              operations,
              () ->
                  operations.resolveConflict(
                      null, "auth", new Resolution(Resolution.Strategy.THEIRS, null)));
      assertEquals("resolved", resolved.status());
      assertNotNull(resolved.resolvedRev());
      assertEquals("remote", box.specs.findById("auth").orElseThrow().title());
      assertTrue(operations.conflicts().isEmpty());
      var settled =
          assertThrows(
              ApiException.class,
              () ->
                  TestAuth.asOperator(
                      operations,
                      () ->
                          operations.resolveConflict(
                              "spec", "auth", new Resolution(Resolution.Strategy.MINE, null))));
      assertEquals(404, settled.status());
      Acting.system(() -> box.specs.update(SyncBox.spec("auth", "local", "pending")));
      box.conflicts.record(
          "spec",
          "auth",
          YamlUtil.dumpJson(base),
          YamlUtil.dumpJson(local),
          YamlUtil.dumpJson(remote),
          "9-main",
          "main",
          List.of("title"));
      TestAuth.asOperator(
          operations,
          () ->
              operations.resolveConflict(
                  "spec", "auth", new Resolution(Resolution.Strategy.MINE, null)));
      assertEquals("local", box.specs.findById("auth").orElseThrow().title());
      box.conflicts.record(
          "spec",
          "auth",
          YamlUtil.dumpJson(base),
          YamlUtil.dumpJson(local),
          YamlUtil.dumpJson(remote),
          "9-main",
          "main",
          List.of("title"));
      var merged =
          new LinkedHashMap<>(
              ConflictMerge.parseTemplate(operations.conflictMergeTemplate("spec", "auth")));
      merged.put("title", "merged");
      TestAuth.asOperator(
          operations,
          () ->
              operations.resolveConflict(
                  "spec",
                  "auth",
                  new Resolution(Resolution.Strategy.MERGE, YamlUtil.dumpJson(merged))));
      assertEquals("merged", box.specs.findById("auth").orElseThrow().title());
      box.conflicts.record("file", "auth", null, null, null, "1-main", "main", List.of("content"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              TestAuth.asOperator(
                  operations,
                  () ->
                      operations.resolveConflict(
                          "file",
                          "auth",
                          new Resolution(Resolution.Strategy.MERGE, "title: edited"))));
      box.conflicts.record("spec", "auth", null, null, null, null, null, List.of("title"));
      var ambiguous = assertThrows(ApiException.class, () -> operations.conflict(null, "auth"));
      assertEquals(
          "'auth' has open conflicts as file and spec: pass --type", ambiguous.getMessage());
      assertEquals("spec", operations.conflict("spec", "auth").entityType());
    }
  }

  @Test
  void aRoundAcrossTheTwoNodeHarnessReturnsTheAggregateAndProjectsThePulledFiles()
      throws Exception {
    try (var main = new SyncBox("main");
        var node = SyncBox.holdingNoProject("node");
        var operations = operations(node.db)) {
      Acting.system(() -> main.specs.create(SyncBox.spec("auth", "main spec", "pending")));
      var content = "shared config".getBytes(StandardCharsets.UTF_8);
      Acting.system(
          () ->
              new FileStore(main.db)
                  .put("proj", "config", new ByteArrayInputStream(content), 0644));
      var targets = new ArrayList<String>();
      operations.useControlPlane(
          node.db,
          tempDir,
          new SyncOperations(
              node.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main-target", "node", "node-box"),
              target -> {
                targets.add(target);
                return channel(main);
              }));
      operations.schema().prepareSync();
      assertNull(operations.syncStatus().lastReport());
      var expected = new SyncEngine.Report(2, 0, 0, 0);
      assertEquals(expected, operations.sync(new SyncRequest(null)).report());
      assertEquals(expected, operations.syncStatus().lastReport());
      assertEquals("main-target", operations.syncStatus().main());
      assertEquals("node", operations.syncStatus().role());
      assertArrayEquals(content, Files.readAllBytes(tempDir.resolve("proj/files/config")));
      assertEquals("main spec", node.specs.findById("auth").orElseThrow().title());
      assertEquals(0, operations.sync(new SyncRequest("override")).report().total());
      assertEquals(List.of("main-target", "override"), targets);
    }
  }

  private SyncOperations syncingAs(SyncBox main, SyncBox node, String configured, Actor session) {
    return new SyncOperations(
        node.db,
        "node",
        tempDir,
        () -> new SyncConfig("node", "main-target", configured, node.id),
        target ->
            channel(
                SyncRpcServer.over(
                    main.db, "main", null, session, List::of, SyncTransitionSink.NONE, "1.0.0")),
        SyncOperations.PLAIN_NOTICES);
  }

  private static String finishedRunStampedFor(SyncBox box, String handle) {
    var id = DateTimeUtils.newId().toString();
    var runs = new RunStore(box.db);
    Acting.system(
        () -> {
          runs.reserveDispatch(
              id, "acme", null, handle, "adhoc", List.of(), "claude-code", "b", "t", "/l", "u");
          TestRuns.complete(runs, id, "completed", 0);
        });
    return id;
  }

  @Test
  void aRoundStampsTheRunsTheBoxMadeBeforeItHadAHandleAndMainTakesThem() throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db)) {
      operations.useControlPlane(
          node.db,
          tempDir,
          syncingAs(main, node, "node", new Actor("node", Role.MEMBER, Actor.Lane.SYNC)));
      operations.schema().prepareSync();
      var run = finishedRunStampedFor(node, null);

      operations.sync(new SyncRequest(null));

      assertEquals("node", new RunStore(main.db).findById(run).orElseThrow().owner());
      assertEquals("node", new RunStore(node.db).findById(run).orElseThrow().node());
      SyncBox.assertConverged(main, node);
    }
  }

  @Test
  void aRoundMainKnowsByAnotherHandleFailsHavingDoneNothing() throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db)) {
      var run = finishedRunStampedFor(node, "node");
      Acting.system(() -> main.specs.create(SyncBox.spec("auth", "main spec", "pending")));
      operations.useControlPlane(
          node.db,
          tempDir,
          syncingAs(main, node, "node", new Actor("uday", Role.MEMBER, Actor.Lane.SYNC)));
      operations.schema().prepareSync();

      var failure =
          assertThrows(SyncTransportException.class, () -> operations.sync(new SyncRequest(null)));

      assertTrue(failure.getMessage().contains("'uday'"), failure.getMessage());
      assertTrue(new RunStore(main.db).findById(run).isEmpty(), "nothing is offered");
      assertTrue(node.specs.findById("auth").isEmpty(), "nothing is adopted");
      assertTrue(new RunStore(node.db).findById(run).isPresent(), "nothing is removed");
      SyncBox.assertConverged(main, node);
      assertEquals("node", new RunStore(main.db).findById(run).orElseThrow().owner());
    }
  }

  @Test
  void aRoundDisablesAnFdeMainsRosterNoLongerLists() throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db)) {
      var fdes = new FdeStore(node.db);
      fdes.add("node", null, null, "member");
      fdes.add("gone", null, null, "admin");
      operations.useControlPlane(
          node.db,
          tempDir,
          new SyncOperations(
              node.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main-target", "node", "node-box"),
              target ->
                  channel(
                      SyncRpcServer.over(
                          main.db,
                          "main",
                          null,
                          new Actor("node", Role.MEMBER, Actor.Lane.SYNC),
                          () ->
                              List.of(
                                  Map.of("handle", "node", "role", "viewer", "status", "active")),
                          SyncTransitionSink.NONE,
                          "1.0.0")),
              SyncOperations.PLAIN_NOTICES));
      operations.schema().prepareSync();

      operations.sync(new SyncRequest(null));

      assertFalse(fdes.byHandle("gone").orElseThrow().active(), "main removed it");
      assertTrue(fdes.byHandle("node").orElseThrow().active());
      assertEquals("viewer", fdes.byHandle("node").orElseThrow().role());
    }
  }

  @Test
  void aPartiallyFailedRoundStillAnnouncesTheMessagesItPulledExactlyOnce() throws Exception {
    try (var main = new SyncBox("main");
        var node = SyncBox.holdingNoProject("node");
        var operations = operations(node.db)) {
      Acting.system(() -> main.specs.create(SyncBox.spec("auth", "main spec", "pending")));
      Acting.system(() -> new MessageStore(main.db).append("auth", "raj", "hello from main", null));
      var replicas =
          new LinkedHashMap<String, MainReplica>(SyncedEntities.replicas(main.db, "main", "node"));
      replicas.remove("file");
      var events = new ArrayList<Event>();
      operations.useControlPlane(
          node.db,
          tempDir,
          new SyncOperations(
              node.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main", "node", "node-box"),
              target ->
                  channel(
                      new SyncRpcServer(
                              replicas,
                              new Actor("node", Role.MEMBER, Actor.Lane.SYNC),
                              List::of,
                              SyncTransitionSink.NONE,
                              new ChangeLog(main.db)::headsAfter,
                              "1.0.0")
                          .content(main.db, FileLimits.defaults())),
              events::add,
              SyncOperations.PLAIN_NOTICES));
      operations.schema().prepareSync();
      Supplier<List<String>> posted =
          () ->
              events.stream()
                  .map(Event::type)
                  .filter(Event.WellKnownTypes.SPEC_MESSAGE_POSTED::equals)
                  .toList();

      var failure = assertThrows(Exception.class, () -> operations.sync(new SyncRequest(null)));
      assertTrue(failure.getMessage().contains("file"), failure.getMessage());
      assertEquals("hello from main", body(node, "auth"));
      assertEquals(
          List.of(Event.WellKnownTypes.SPEC_MESSAGE_POSTED),
          posted.get(),
          "a message the failed round still pulled is announced");

      events.clear();
      assertThrows(Exception.class, () -> operations.sync(new SyncRequest(null)));
      assertEquals(List.of(), posted.get(), "the next round never announces it again");
    }
  }

  @Test
  void aFailedRoundStillReportsTheDenialsItsOtherTypesSettled() throws Exception {
    try (var main = new SyncBox("main");
        var node = new SyncBox("node");
        var operations = operations(node.db)) {
      Acting.system(() -> main.specs.create(SyncBox.spec("auth", "Auth", "pending")));
      var replicas =
          new LinkedHashMap<String, MainReplica>(SyncedEntities.replicas(main.db, "main", "node"));
      replicas.remove("file");
      operations.useControlPlane(
          node.db,
          tempDir,
          new SyncOperations(
              node.db,
              "node",
              tempDir,
              () -> new SyncConfig("node", "main", "node", "node-box"),
              target ->
                  channel(
                      new SyncRpcServer(
                              replicas,
                              new Actor("node", Role.VIEWER, Actor.Lane.SYNC),
                              List::of,
                              SyncTransitionSink.NONE,
                              new ChangeLog(main.db)::headsAfter,
                              "1.0.0")
                          .content(main.db, FileLimits.defaults())),
              SyncOperations.PLAIN_NOTICES));
      operations.schema().prepareSync();
      assertThrows(Exception.class, () -> operations.sync(new SyncRequest(null)));
      Acting.system(() -> node.specs.update(SyncBox.spec("auth", "Viewer edit", "pending")));
      var err = new ByteArrayOutputStream();
      var original = System.err;
      System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
      try {
        var failure = assertThrows(Exception.class, () -> operations.sync(new SyncRequest(null)));
        assertTrue(failure.getMessage().contains("file"), failure.getMessage());
      } finally {
        System.setErr(original);
      }

      assertTrue(
          err.toString(StandardCharsets.UTF_8)
              .contains(
                  "spec auth: main denied this change — Your credential is read-only and cannot"
                      + " change specs. Yours is in its history: sail spec history auth."),
          err.toString(StandardCharsets.UTF_8));
      assertEquals("Auth", node.specs.findById("auth").orElseThrow().title());
    }
  }

  private static String body(SyncBox box, String room) {
    return new MessageStore(box.db).list(room, null, 10).getFirst().body();
  }

  @Test
  void standaloneAndMainAreNoOpsAndTransportFailuresRemainFailures() throws Exception {
    try (var db = Sqlite.openMemory();
        var operations = operations(db)) {
      new SchemaManager(db).migrate();
      assertTrue(
          operations.sync(new SyncRequest(null)).message().plain().startsWith("Single devbox"));
      assertThrows(IOException.class, () -> operations.sync(new SyncRequest("offline")));
      assertNull(operations.syncStatus().lastReport());
      operations.useControlPlane(
          db,
          tempDir,
          new SyncOperations(
              db,
              "main",
              tempDir,
              () -> new SyncConfig("main", null, "owner", "main-box"),
              target -> {
                throw new IOException("unexpected connection");
              }));
      assertTrue(
          operations
              .sync(new SyncRequest(null))
              .message()
              .plain()
              .startsWith("This box is the main"));
      assertThrows(IllegalArgumentException.class, () -> new SyncRequest("-oProxyCommand=bad"));
      assertThrows(IllegalArgumentException.class, () -> new SyncRequest("bad\u0000host"));
    }
  }

  @Test
  void pruneAndTheRetentionSweeperWorkOnTheHostsOneDatabase() {
    try (var box = new SyncBox("main");
        var operations = operations(box.db)) {
      Acting.system(() -> box.specs.create(SyncBox.spec("old", "Old", "archived")));
      Acting.system(() -> box.specs.create(SyncBox.spec("kept", "Kept", "pending")));
      var admin = new Actor("uday", Role.ADMIN, Actor.Lane.API);

      var rehearsed =
          Acting.by(admin, () -> operations.pruneSpecs(PruneRequest.ids(List.of("old"), true)));
      var erased =
          Acting.by(admin, () -> operations.pruneSpecs(PruneRequest.ids(List.of("old"), false)));

      assertEquals(1, ((Result.Success<PruneReport>) rehearsed).value().specs());
      assertEquals(1, ((Result.Success<PruneReport>) erased).value().specs());
      assertTrue(box.specs.findById("old").isEmpty(), "a standalone box authors the erasure");
      assertEquals(
          List.of("kept"),
          ((Result.Success<GlobalSpecsListResponse>)
                  operations.globalSpecs(SpecStore.SpecFilter.all()))
              .value().specs().stream().map(GlobalSpecView::id).toList(),
          "the board reads the same stores the prune erased from");
      try (var sweeper = operations.retentionSweeper()) {
        assertNull(sweeper.retain(), "a box with no retention block erases nothing on its own");
      }
    }
  }

  @Test
  void aNodesPurgeIsAskedOfMainAndErasesNothingHereYet() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      Acting.system(() -> new ProjectStore(db).upsert(TestDefinitions.named("old")));
      db.execute("UPDATE projects SET base_rev = rev WHERE name = 'old'");
      new FdeStore(db).add("node", "Node", "node@example.com", "admin");
      try (var operations =
          OperationsFactory.create(db, shell, null, SyncScheduler.disabled(), SessionYield.NONE)
              .useControlPlane(
                  db,
                  tempDir,
                  new SyncOperations(
                      db,
                      "node",
                      tempDir,
                      () -> new SyncConfig("node", "main", "node", "node-box"),
                      target -> {
                        throw new IOException("main unavailable");
                      }))) {
        var destroyed = operations.catalog().destroy("old", true);

        assertTrue(destroyed.purged());
        assertTrue(destroyed.requested());
        assertTrue(
            operations.catalog().project("old").isPresent(), "main erases; this box follows");
        assertEquals(List.of("old"), new EraseRequests(db).pending("project"));
      }
    }
  }

  @Test
  void aNodeThatHasNotSyncedItsRosterSaysSoInsteadOfGuessingARole() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      Acting.system(() -> new ProjectStore(db).upsert(TestDefinitions.named("old")));
      try (var operations =
          OperationsFactory.create(db, shell, null, SyncScheduler.disabled(), SessionYield.NONE)
              .useControlPlane(
                  db,
                  tempDir,
                  new SyncOperations(
                      db,
                      "node",
                      tempDir,
                      () -> new SyncConfig("node", "main", "node", "node-box"),
                      target -> {
                        throw new IOException("main unavailable");
                      }))) {
        var refused =
            assertThrows(ApiException.class, () -> operations.catalog().purgeSummary("old"));

        assertEquals(ErrorCode.CONFLICT, refused.failure().errorCode());
        assertTrue(refused.getMessage().contains("does not know its FDE's role"));
      }
    }
  }

  @Test
  void aMembersNodeIsToldAPurgeIsAdminOnlyBeforeAnythingIsAsked() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      Acting.system(() -> new ProjectStore(db).upsert(TestDefinitions.named("old")));
      new FdeStore(db).add("node", "Node", "node@example.com", "member");
      try (var operations =
          OperationsFactory.create(db, shell, null, SyncScheduler.disabled(), SessionYield.NONE)
              .useControlPlane(
                  db,
                  tempDir,
                  new SyncOperations(
                      db,
                      "node",
                      tempDir,
                      () -> new SyncConfig("node", "main", "node", "node-box"),
                      target -> {
                        throw new IOException("main unavailable");
                      }))) {
        var refused =
            assertThrows(ApiException.class, () -> operations.catalog().purgeSummary("old"));

        assertEquals(ErrorCode.FORBIDDEN_ADMIN_ONLY, refused.failure().errorCode());
        assertEquals(List.of(), new EraseRequests(db).pending("project"));
      }
    }
  }

  @Test
  void renameChangesOnlyTheCatalogAndPurgeErasesTheProjectWithItsFiles() {
    try (var db = Sqlite.openMemory();
        var operations = operations(db)) {
      new SchemaManager(db).migrate();
      var projects = new ProjectStore(db);
      var definition = "name: old\n";
      Acting.system(() -> projects.upsert(TestDefinitions.yaml(definition)));
      ProjectFileFixtures.put(operations.projectFiles("old"), "config", new byte[] {1});
      assertFalse(operations.catalog().destroy("old", false).purged());
      var renamed = operations.catalog().rename("old", "new");
      assertTrue(operations.catalog().project("old").isEmpty());
      assertTrue(operations.catalog().project("new").isPresent());
      assertEquals("config", operations.projectFiles("new").list().getFirst().path());
      operations.catalog().undoRename(renamed);
      assertEquals(
          TestDefinitions.yaml(definition),
          operations.catalog().project("old").orElseThrow().definition());
      assertEquals(1, operations.catalog().projects().size());
      assertEquals(
          "0 specs, 0 rooms, 0 messages, 0 runs, 0 reviews, 1 files, 1 projects, 0 events and 0"
              + " bytes of content",
          operations.catalog().purgeSummary("old"),
          "the purge is rehearsed first; the rename's history still holds the file's content");
      assertEquals("config", operations.projectFiles("old").list().getFirst().path());
      assertTrue(operations.catalog().destroy("old", true).purged());
      assertTrue(new FileStore(db).list("old").isEmpty(), "its files go with it");
      assertThrows(
          ApiException.class,
          () -> operations.projectFiles("old"),
          "a purged project's files are refused, never answered as none");
      assertEquals(
          List.of("erasure"),
          db.query(
              "SELECT kind FROM change_log WHERE entity_type = 'project' AND entity_id = 'old'",
              row -> row.text(0)),
          "a purge leaves only the audit row of the project");
      assertFalse(operations.catalog().destroy("old", true).purged());
    }
  }

  /**
   * Item 3: the host commands clone with the box person's stored git tokens, keyed by the host as
   * {@code sail git login} keys it, port included; none on a box that names no person.
   */
  @Test
  void theHostCommandsGitTokensAreTheBoxPersonsStoredOnes() {
    try (var db = Sqlite.open(tempDir.resolve("tokens.db"))) {
      new SchemaManager(db).migrate();
      var fdes = new FdeStore(db);
      var uday = Acting.system(() -> fdes.add("uday", null, null, "admin"));
      fdes.logins().storeGit(uday.id(), "Git.Example:8443", "tok-stored-for-8443");

      assertEquals(
          Optional.of(Map.of("git.example:8443", "tok-stored-for-8443")),
          new HostLanes.Identity(db, () -> new SyncConfig(null, null, "uday", null), null, null)
              .gitTokens());
      assertEquals(
          Optional.empty(),
          new HostLanes.Identity(db, () -> new SyncConfig(null, null, null, null), null, null)
              .gitTokens(),
          "a box that names no person");
    }
  }

  @Test
  void hostReadsAndCredentialsUseTheSameDatabaseAsTheApi() throws Exception {
    try (var box = new SyncBox("node");
        var operations = operations(box.db)) {
      Acting.system(() -> box.specs.create(SyncBox.spec("auth", "task", "pending")));
      Acting.system(() -> box.specs.setContent("auth", "body", "plan"));
      assertEquals("auth", operations.catalog().projectSpecs("proj").getFirst().id());
      assertEquals("body", operations.catalog().specContent("auth").orElseThrow().body());
      assertTrue(operations.dispatching().runningRuns("proj", "node").isEmpty());
      assertNull(operations.dispatching().projectSession("proj", "node"));
      assertFalse(operations.catalog().roomKnown(null));
      assertFalse(operations.catalog().roomKnown("auth"));
      Acting.system(
          () ->
              new RoomStore(box.db)
                  .create(
                      new RoomStore.RoomRow(
                          "auth", "proj", "room", "owner", "on", "[]", "owner", null, null,
                          "owner")));
      assertTrue(operations.catalog().roomKnown("auth"));
      var owner = new FdeStore(box.db).add("owner", null, null, "admin");
      assertEquals(owner, operations.identity().fde("owner").orElseThrow());
      var token =
          operations.identity().createToken("test", "admin", owner.id(), Duration.ofDays(1));
      assertNotNull(token.token());
      assertEquals("test", operations.identity().tokens().getFirst().name());
      assertTrue(operations.identity().revokeToken("test"));
      assertFalse(operations.identity().revokeToken("test"));
      assertTrue(operations.identity().tokens().isEmpty());
      assertTrue(operations.identity().sshKeys().isEmpty());
      assertEquals(
          "owner", operations.identity().workspaceOwner("owner").handle(), "the box's person");
      assertEquals(
          Map.of(),
          operations.identity().gitTokens().orElse(Map.of()),
          "an in-memory box keeps none");
      assertTrue(operations.schema().version() > 0);
      assertEquals(
          "This box has no FDE identity. Set one with 'sail host config set sync-handle <handle>'"
              + " or connect through the gateway.",
          assertThrows(IOException.class, () -> operations.pty().identity(null)).getMessage());
      var session = new AuthSessionStore(box.db).create(owner.id(), Duration.ofHours(1));
      assertEquals("owner", operations.pty().identity(session.token()).fde());
      operations
          .pty()
          .admitProject(
              "proj", new PtyIdentity.Person(new Actor("owner", Role.ADMIN, Actor.Lane.API)));
      var scoped =
          new Actor("owner", Role.MEMBER, Actor.Lane.CLI)
              .withScope(ProjectScope.of(List.of("proj")));
      assertEquals("proj", Actor.call(scoped, () -> operations.catalog().readable("proj")).name());
      operations
          .pty()
          .admitRoom(
              "auth",
              "proj",
              new PtyIdentity.Person(new Actor("owner", Role.ADMIN, Actor.Lane.API)));
      assertThrows(
          IOException.class,
          () ->
              operations
                  .pty()
                  .admitRoom(
                      "auth",
                      "other",
                      new PtyIdentity.Person(new Actor("owner", Role.ADMIN, Actor.Lane.API))));
      assertTrue(
          operations.identity().authorizeGateway("not-allowed", "owner")
              instanceof SshGateway.Rejected);
      assertEquals(
          new SshGateway.Rejected(SshGateway.NO_LONGER_HERE),
          operations.identity().authorizeGatewayById("sail spec list", "fde_nobody"));
      assertFalse(operations.identity().activePerson("fde_nobody"));
      operations
          .pty()
          .recordEvent(
              new EventStore.EventRow(
                  0,
                  DateTimeUtils.now(),
                  "pty_session_started",
                  "proj",
                  "auth",
                  "owner",
                  "node",
                  "{}"));
      assertEquals(
          1L, box.db.queryOne("SELECT count(*) FROM events", row -> row.integer(0)).orElseThrow());
      assertTrue(
          operations.catalog().definitions().read("demo").isEmpty(),
          "no demo until it is asked for");
      assertEquals("demo", operations.catalog().demoDefinition(true).name());
      assertTrue(
          operations.catalog().definitions().read("demo").isEmpty(), "a dry run enters nothing");
      assertEquals("demo", operations.catalog().demoDefinition(false).name());
      assertEquals("demo", operations.catalog().definitions().require("demo").name());
      assertTrue(operations.catalog().destroy("demo", true).purged());
      assertTrue(operations.catalog().definitions().read("demo").isEmpty());
      var missing =
          assertThrows(
              IllegalStateException.class, () -> operations.catalog().demoDefinition(false));
      assertEquals(
          "The demo project isn't on this box. A box that purged it does not create it again;"
              + " a node gets it from main, once it is created there and an admin grants it: sail"
              + " fde grant <handle> demo.",
          missing.getMessage(),
          "a purged demo is not resurrected");
      operations.useSyncScheduler(SyncScheduler.disabled());
    }
  }

  @Test
  void localRunQueriesAndReviewLogsRemainScopedToTheExecutingNode() throws Exception {
    try (var box = new SyncBox("node");
        var operations = operations(box.db)) {
      var runs = new RunStore(box.db);
      var id = DateTimeUtils.newId().toString();
      Acting.system(
          () ->
              runs.create(
                  id, "proj", "auth", "node", "build", "codex", "branch", "task", 1, null, "/log",
                  "unit"));
      assertEquals(id, operations.dispatching().activeRun("proj", "node").orElseThrow().id());
      assertTrue(operations.dispatching().activeRun("proj", "other").isEmpty());
      assertEquals(1, operations.dispatching().runningRuns("proj", "node").size());
      assertEquals(
          List.of(id),
          operations.dispatching().liveRuns("node").stream().map(RunStore.RunRow::id).toList());
      assertEquals(List.of(), operations.dispatching().liveRuns("other"));
      assertTrue(
          Acting.system(
                  () ->
                      operations
                          .dispatching()
                          .latestOperable("proj", "node", run -> Lane.REVIEW.matches(run.role())))
              .isEmpty());
      Acting.system(() -> TestRuns.complete(runs, id, "completed", 0));
      var reviewer = DateTimeUtils.newId().toString();
      Acting.system(
          () ->
              ReviewRuns.reserve(
                  runs,
                  reviewer,
                  DateTimeUtils.newId().toString(),
                  "proj",
                  "auth",
                  "node",
                  Lane.REVIEW,
                  "codex",
                  List.of()));
      assertEquals(
          reviewer,
          Acting.system(
                  () ->
                      operations
                          .dispatching()
                          .latestOperable("proj", "node", run -> Lane.REVIEW.matches(run.role())))
              .orElseThrow()
              .id());
      assertEquals(
          id,
          Acting.system(
                  () ->
                      operations
                          .dispatching()
                          .latestOperable("proj", "node", run -> Lane.BUILD.matches(run.role())))
              .orElseThrow()
              .id());
      assertTrue(
          Acting.system(
                  () ->
                      operations
                          .dispatching()
                          .latestOperable("proj", "node", run -> Lane.FIX.matches(run.role())))
              .isEmpty());
      assertTrue(
          Acting.system(
                  () ->
                      operations
                          .dispatching()
                          .latestOperable("proj", "other", run -> Lane.REVIEW.matches(run.role())))
              .isEmpty());
      assertEquals(
          reviewer,
          Acting.system(() -> operations.dispatching().latestOperable("proj", "node", run -> true))
              .orElseThrow()
              .id());
    }
  }

  @Test
  void hostLaunchEntryPointsRejectMissingProjectsBeforeStartingAnything() {
    try (var box = new SyncBox("node");
        var operations = operations(box.db)) {
      var request = new DispatchOperations.AdhocRequest("task", null, null, true, false);
      assertThrows(
          ApiException.class, () -> operations.dispatching().startAdhoc("absent", request, "node"));
      assertThrows(
          ApiException.class,
          () -> operations.dispatching().startAdhoc("absent", request, "node", () -> {}));
      assertThrows(
          ApiException.class,
          () ->
              Actor.call(
                  new Actor("node", Role.ADMIN, Actor.Lane.CLI),
                  () ->
                      operations
                          .dispatching()
                          .stop(new StopOperations.RunTarget("missing", null), "node", false)));
    }
  }

  private static SyncOperations.Channel channel(SyncBox main) throws IOException {
    return channel(main, "node");
  }

  /** A session to {@code main} authenticated as {@code handle}, the node's own FDE. */
  private static SyncOperations.Channel channel(SyncBox main, String handle) throws IOException {
    return channel(
        SyncRpcServer.over(
            main.db,
            "main",
            null,
            new Actor(handle, Role.MEMBER, Actor.Lane.SYNC),
            () -> rosterOf(main),
            SyncTransitionSink.NONE,
            "1.0.0"));
  }

  /** Main's roster as its sync server serves it to a node. */
  private static List<Map<String, Object>> rosterOf(SyncBox main) {
    return new FdeStore(main.db)
        .list().stream()
            .map(
                fde ->
                    Map.<String, Object>of(
                        "handle", fde.handle(), "role", fde.role(), "status", fde.status()))
            .toList();
  }

  private static SyncOperations.Channel channel(SyncRpcServer server) throws IOException {
    return PipedSyncChannel.to(server);
  }
}
