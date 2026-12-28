/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerClient;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Exhaustive unit coverage for remote runner surfaces in {@code ai.singlr.sail.api}: {@link
 * ComputerLifecycle}, {@link ThreadWorkspaces}, {@link PortalsAndDocs}, {@link
 * CheckpointSnapshots}, {@link TurnComputers}, {@link ThreadComputers}, {@link
 * RemoteThreadTerminals}, {@link ComputerEndpoints}, {@link ComputerDoors}, and {@link
 * MessagingRouter.Stores}.
 */
class RemoteApiSurfacesCoverageTest {

  @TempDir Path tempDir;

  @Test
  void remoteSurfacesLifecycleHolderSignInCheckpointsAndTerminalsReachFullCoverage()
      throws Exception {
    try (var bench = new ThreadBench(Files.createDirectories(tempDir.resolve("surfaces")))) {
      var stores = bench.stores;
      var db = stores.db();
      var sam = bench.samId;
      var admin = bench.adaId;
      var channelId = bench.acmeChannel.id();

      // 1. MessagingRouter.Stores.notifyTerminalSessionsChanged
      var posBefore = stores.streamLog().position();
      var t0 =
          stores
              .threads()
              .createThread(sam, channelId, "c-s0", "S0", "hi", null, null, null)
              .value()
              .id();
      stores.notifyTerminalSessionsChanged(sam, t0);
      assertTrue(stores.streamLog().position() > posBefore);

      // 2. ComputerDoors default methods via NoComputers and a stub
      var noComputers = ComputerDoors.none(stores);
      noComputers.requireUsableRunner(sam, null);
      noComputers.startRequestedIfCreated(sam, t0, null, true);
      var samActor = new Actor("sam", Role.MEMBER, Actor.Lane.API);
      assertThrows(
          ApiException.class,
          () ->
              Actor.run(samActor, () -> noComputers.startRequestedIfCreated(sam, t0, "r-1", true)));
      ComputerDoors stubDoors =
          new ComputerDoors() {
            @Override
            public ai.singlr.sail.store.Positioned<ComputerStore.Begun> start(String p, String t) {
              return null;
            }

            @Override
            public ai.singlr.sail.store.Positioned<ComputerStore.Begun> stop(String p, String t) {
              return null;
            }

            @Override
            public ai.singlr.sail.store.Positioned<Map<String, Object>> holdings(
                String p, String t) {
              return null;
            }

            @Override
            public ai.singlr.sail.store.Positioned<ComputerStore.Begun> delete(
                String p, String t, String c) {
              return null;
            }

            @Override
            public SignInPlace prepareSignIn(String p, String h, String t) {
              return null;
            }

            @Override
            public ai.singlr.sail.store.Positioned<Map<String, Object>> setKeepAlive(
                String p, String t, boolean keepAlive) {
              return null;
            }
          };
      stubDoors.start(sam, t0, "r-1");
      stubDoors.startRequestedIfCreated(sam, t0, "r-1", true);

      // 3. PortalsAndDocs.onTheBox with RunnerRegistry
      var registry = RunnerRegistry.defaultSinks(stores.runners()::markOffline);
      ShellExec noopShell = new ai.singlr.sail.engine.ShellExecutor(true);
      var portals =
          PortalsAndDocs.onTheBox(
              stores, bench.turns, noopShell, new RoleRule(() -> "sam", stores.fdes()), registry);
      assertNotNull(portals.documents());

      // 4. CheckpointSnapshots skips MessagingConflictException quietly (personal_mac)
      var cpStore = new CheckpointStore(db, stores.clock());
      SnapshotBackend throwingSnaps =
          new SnapshotBackend() {
            @Override
            public void create(String container, String name, Duration timeout) {
              throw new MessagingConflictException("personal_mac has no ZFS");
            }

            @Override
            public void restore(String container, String name, Duration timeout) {}

            @Override
            public void delete(String container, String name, Duration timeout) {}
          };
      CheckpointSnapshots.captureAutoPreTurn(
          cpStore,
          throwingSnaps,
          RecordingTurns.emptyBackend(Optional.empty()),
          stores.clock(),
          t0,
          "acme",
          "ws-mac",
          sam,
          "turn-1");
      assertEquals(0, cpStore.countByKind(t0, CheckpointStore.Kind.AUTO_PRE_TURN));

      // 5. ComputerLifecycle skips unreachableRunners
      var cloud =
          stores.runners().enroll("cloud-s", RunnerStore.Kind.CLOUD_INCUS, null, 8, admin).value();
      var runnerId = cloud.runner().id();
      var t1 =
          stores
              .threads()
              .createThread(sam, channelId, "c-s1", "S1", "hi", null, null, null)
              .value()
              .id();
      db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since, attempt, runner_id)"
              + " VALUES (?1, 'acme', 'ws-1', 'running', 0, ?2, 1, ?3)",
          t1,
          stores.clock().instant(),
          runnerId);
      var lifecycle =
          new ComputerLifecycle(
              stores.computers(),
              new ComputerMaker() {
                @Override
                public boolean hasProject(String project) {
                  return true;
                }

                @Override
                public Readiness readiness(String project) {
                  return new Ready("v1");
                }

                @Override
                public String bringUp(Place place, String threadId, String title, boolean shared) {
                  return "v1";
                }

                @Override
                public Seen seen() {
                  return new Seen(
                      Map.of(),
                      Set.of(),
                      Set.of(),
                      Map.of(),
                      Optional.empty(),
                      Set.of(runnerId),
                      Map.of());
                }

                @Override
                public Ends ends() {
                  throw new UnsupportedOperationException();
                }

                @Override
                public boolean rest(Place place, String threadId) {
                  return true;
                }

                @Override
                public Optional<Kept> retire(Place place, String threadId) {
                  return Optional.empty();
                }
              },
              new ComputerStarts(
                  stores.computers(),
                  bench.computers,
                  id -> Optional.of(samActor),
                  4,
                  Runnable::run,
                  ignored -> {},
                  () -> false),
              stores.clock());
      lifecycle.sweep();
      assertEquals(
          ComputerStore.State.RUNNING, stores.threads().thread(sam, t1).value().computer().state());

      // 6. ThreadWorkspaces remote holder + RemoteThreadTerminals + TurnComputers +
      // ComputerEndpoints
      var door =
          new RunnerTunnelDoor(
              new InetSocketAddress("127.0.0.1", 0),
              stores.runners(),
              registry,
              Duration.ofSeconds(15),
              Duration.ofSeconds(60),
              Duration.ofSeconds(10),
              8,
              stores.clock());
      door.start();
      var relay =
          new RemoteTerminalRelay(registry, new InetSocketAddress("127.0.0.1", door.port()));
      var inspectResponse =
          new AtomicReference<Map<String, Object>>(Map.of("exists", true, "thread_id", t1));
      var failInspect = new AtomicReference<>(false);
      var slowInspect = new AtomicReference<>(false);
      var ptySessions = new AtomicReference<List<Map<String, Object>>>(List.of());

      var config =
          new RunnerClient.Config(
              URI.create("ws://127.0.0.1:" + door.port() + "/v1/runner/connect"),
              cloud.token(),
              "cloud_incus",
              "linux",
              "amd64",
              Map.of(),
              Duration.ofSeconds(30),
              Duration.ofSeconds(30));
      try (var client =
          new RunnerClient(
              config,
              (method, params) -> {
                return switch (method) {
                  case "computer.inspect" -> {
                    if (slowInspect.get()) {
                      Thread.sleep(500);
                    }
                    if (failInspect.get()) {
                      throw new IllegalStateException("inspect failed");
                    }
                    yield inspectResponse.get();
                  }
                  case "pty.sessions" -> Map.of("sessions", ptySessions.get());
                  default -> Map.of("ok", true);
                };
              },
              frame -> {},
              () -> 0)) {
        client.startAsync();
        awaitOnline(registry, runnerId);

        var holder =
            ThreadWorkspaces.holder(new BoxInstances(noopShell), stores.runners(), registry);
        assertTrue(holder.holds(sam, "acme", "ws-1", t1));
        inspectResponse.set(Map.of("exists", false));
        assertFalse(holder.holds(sam, "acme", "ws-1", t1));
        inspectResponse.set(Map.of("exists", true, "thread_id", "other-thread"));
        assertFalse(holder.holds(sam, "acme", "ws-1", t1));
        failInspect.set(true);
        assertThrows(ApiException.class, () -> holder.holds(sam, "acme", "ws-1", t1));
        failInspect.set(false);
        inspectResponse.set(Map.of("exists", true, "thread_id", t1));

        // RemoteThreadTerminals states: STARTING, FAILED, STOPPED, explicit session attach & 404
        Actor.call(
            samActor,
            () ->
                bench.computers.bringUp(new ComputerMaker.Place("acme", "ws-1"), t1, "S1", false));
        var titles = new TerminalSessionTitleStore(db, stores.streamLog(), stores.clock());
        var remoteTerms =
            new RemoteThreadTerminals(stores.runners(), Optional.of(relay), titles, bench.turns);
        var tc =
            new ThreadComputers(
                stores.computers(),
                titles,
                stores.fdes(),
                Optional.empty(),
                remoteTerms,
                bench.turns);

        db.execute("UPDATE thread_computers SET state = 'starting' WHERE thread_id = ?1", t1);
        assertThrows(
            MessagingConflictException.class,
            () -> Actor.call(samActor, () -> tc.terminal(sam, "c", t1, null, false)));

        db.execute("UPDATE thread_computers SET state = 'failed' WHERE thread_id = ?1", t1);
        assertThrows(
            MessagingConflictException.class,
            () -> Actor.call(samActor, () -> tc.terminal(sam, "c", t1, null, false)));

        db.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", t1);
        var openedFromStopped = Actor.call(samActor, () -> tc.terminal(sam, "c", t1, null, true));
        assertNotNull(openedFromStopped.ticket().ticket());

        db.execute("UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", t1);
        ptySessions.set(
            List.of(
                Map.of(
                    "name", "app-s1",
                    "instance_id", "i-1",
                    "live", true,
                    "attached", 0,
                    "project", "acme",
                    "workspace", "ws-1",
                    "opener", "sam")));
        var attached = Actor.call(samActor, () -> tc.terminal(sam, "c", t1, "app-s1", false));
        assertEquals("attach", attached.toMap().get("start"));
        assertThrows(
            MessagingNotFoundException.class,
            () -> Actor.call(samActor, () -> tc.terminal(sam, "c", t1, "app-missing", false)));

        // ComputerEndpoints remote cloud_incus sign-in ticket via HTTP
        try (var http =
            new ThreadHttp(
                bench,
                new SailApiServer.PrivateNetwork(
                    Optional.empty(), Optional.empty(), Optional.of(relay)))) {
          var samTok = http.tokenFor("sam");
          var res =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(201, res.statusCode(), res.body());

          // TurnComputers.prepareSignIn when stopped -> starts -> runs
          db.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", t1);
          var res2 =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(201, res2.statusCode(), res2.body());

          // TurnComputers.prepareSignIn when start fails -> 409
          db.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", t1);
          bench.computers.failure = new IllegalStateException("remote boot failed");
          var resFail =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(409, resFail.statusCode(), resFail.body());
          bench.computers.failure = null;

          // TurnComputers.requireUsableRunner via POST /v1/threads/{t}/computer:start
          db.execute("UPDATE thread_computers SET state = 'running' WHERE thread_id = ?1", t1);
          var startOk =
              http.send(
                  "POST",
                  "/v1/threads/" + t1 + "/computer:start",
                  samTok,
                  Map.of("runner_id", runnerId));
          assertEquals(200, startOk.statusCode(), startOk.body());

          // InterruptedException path on holder.holds while worker sleeps in RPC handler
          slowInspect.set(true);
          var caller = Thread.currentThread();
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      Thread.sleep(60);
                    } catch (InterruptedException ignored) {
                      var unused = ignored;
                    }
                    caller.interrupt();
                  });
          try {
            assertThrows(ApiException.class, () -> holder.holds(sam, "acme", "ws-1", t1));
          } finally {
            Thread.interrupted();
            slowInspect.set(false);
          }

          // Revoked runner: holder returns true, terminals() returns empty sessions, sign-in
          // returns 409
          stores.runners().revoke(runnerId);
          assertTrue(holder.holds(sam, "acme", "ws-1", t1));
          var terms = tc.terminals(sam, "c", stores.threads().runningActive(sam)).value();
          assertEquals(1, terms.size());
          assertTrue(((List<?>) terms.getFirst().get("sessions")).isEmpty());
          var revokedSignIn =
              http.send(
                  "POST", "/v1/agents/claude-code:sign-in-ticket", samTok, Map.of("thread_id", t1));
          assertEquals(409, revokedSignIn.statusCode(), revokedSignIn.body());
        }

        // Offline runner issueTicket -> 503 TERMINAL_UNAVAILABLE
        assertThrows(
            ApiException.class,
            () ->
                RemoteThreadTerminals.issueTicket(
                    relay, "offline-runner", sam, "sam", "open", "acme", "ws-1", null));
      } finally {
        door.close();
      }
    }
  }

  @Test
  void seenScopesByRunnerAndParserHandlesUnknownDecisionFailClosed() {
    var emptySeen =
        new ComputerMaker.Seen(Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty());
    assertEquals(emptySeen, emptySeen.forRunner(null));
    assertEquals(ComputerMaker.Seen.EMPTY, emptySeen.forRunner("missing-runner"));
    var remoteSeen =
        new ComputerMaker.Seen(
            Map.of(new ComputerMaker.Place("p", "w"), true),
            Set.of(),
            Set.of(),
            Map.of(new ComputerMaker.Place("p", "w"), "tid-1"),
            Optional.empty());
    var combinedSeen =
        new ComputerMaker.Seen(
            Map.of(),
            Set.of(),
            Set.of(),
            Map.of(),
            Optional.empty(),
            Set.of(),
            Map.of("r1", remoteSeen));
    assertEquals(remoteSeen, combinedSeen.forRunner("r1"));
    assertEquals(ComputerMaker.Seen.EMPTY, combinedSeen.forRunner("r2"));
    var nullRemoteSeen =
        new ComputerMaker.Seen(
            Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty(), null, null);
    assertEquals(Set.of(), nullRemoteSeen.unreachableRunners());
    assertEquals(Map.of(), nullRemoteSeen.remote());

    var parsed =
        RemoteChatItemParser.parse(
            Map.of("type", "answered", "request", "req-1", "decision", "not-a-valid-decision"));
    assertEquals(
        ai.singlr.sail.engine.ChatWire.Decision.DENY,
        ((ai.singlr.sail.engine.ChatWire.Answered) parsed).decision());
  }

  private static void awaitOnline(RunnerRegistry registry, String runnerId)
      throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      if (registry.isOnline(runnerId)) {
        return;
      }
      Thread.sleep(20);
    }
    throw new AssertionError("Runner did not come online: " + runnerId);
  }
}
