/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.SubscriptionEnv;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadStore;
import java.io.BufferedWriter;
import java.io.IOException;
import java.io.PipedReader;
import java.io.PipedWriter;
import java.io.Reader;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.Predicate;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class RunnerWorkerIntegrationTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private RunnerStore runners;
  private BlockingQueue<Map<String, Object>> turnEvents;
  private List<Runnable> onStoreEvent;
  private RunnerRegistry registry;
  private RunnerTunnelDoor door;
  private Instant now;
  private String ada;
  private String admin;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    onStoreEvent = new CopyOnWriteArrayList<>();
    StreamLog.Listener listener = (event, audience) -> onStoreEvent.forEach(Runnable::run);
    var log = new StreamLog(db, listener);
    now = Instant.parse("2026-12-17T06:30:00Z");
    InstantSource clock = () -> now;
    runners = new RunnerStore(db, log, clock);
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    admin = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    turnEvents = new LinkedBlockingQueue<>();
    registry =
        new RunnerRegistry(
            (runnerId, payload) -> turnEvents.add(payload),
            (runnerId, frame) -> {},
            runners::markOffline);
    door =
        new RunnerTunnelDoor(
            new InetSocketAddress("127.0.0.1", 0),
            runners,
            registry,
            Duration.ofSeconds(15),
            Duration.ofSeconds(45),
            Duration.ofSeconds(5),
            16,
            clock);
    door.start();
  }

  @AfterEach
  void tearDown() {
    door.close();
    db.close();
  }

  @Test
  void cloudIncusWorkerExecutesFullLifecycleFailClosedRetireAndHeartbeats() throws Exception {
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var ch = new ChannelStore(db, log).createChannel(ada, "c-cloud", "eng").value();
    var thread =
        new ThreadStore(db, log)
            .createThread(
                ada, ch.id(), "t-cloud", "Cloud", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?, 'acme', 'ws-1', 'starting', 0, ?)",
        thread.id(),
        now);

    var enrolled =
        runners.enroll("hetzner-zfs-1", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var runnerId = enrolled.runner().id();
    var fakeIncus = new RunnerCapabilitiesAndExecutorsTest.FakeIncusShell();
    fakeIncus.addInstance(
        "acme--tmpl", "Stopped", "zfs-pool", Map.of("user.sail.template.current", "v7"));

    var caps = RunnerCapabilities.probe(RunnerStore.Kind.CLOUD_INCUS, "zfs-pool", 16, fakeIncus);
    var computers = new CloudIncusComputerExecutor(fakeIncus, "zfs-pool", tempDir.resolve("locks"));
    var chats =
        new LocalRunnerChatExecutor(
            spec -> {
              throw new UnsupportedOperationException("not used");
            },
            computers::workspaceDirectory);
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            caps,
            Duration.ofSeconds(30),
            Duration.ofSeconds(30));

    try (var worker = new RunnerWorker(computers, chats, caps);
        var client =
            new RunnerClient(
                config, worker::handle, worker::onStreamFrame, worker::activeComputers)) {
      worker.setTurnEventSink(client::sendTurnEvent);
      worker.setActiveComputersListener(client::sendHeartbeat);
      client.startAsync();

      awaitStoreCondition(
          () ->
              registry.isOnline(runnerId)
                  && runners
                      .findById(runnerId)
                      .filter(r -> r.capabilitiesJson().contains("zfs-pool"))
                      .isPresent());

      var ping = registry.rpc(runnerId, "runner.ping", Map.of(), Duration.ofSeconds(5)).get();
      assertEquals(true, ping.get("ok"));
      var reportedCaps =
          registry.rpc(runnerId, "runner.capabilities", Map.of(), Duration.ofSeconds(5)).get();
      assertEquals("zfs-pool", reportedCaps.get("zfs_pool"));

      var composite = new CompositeComputerMaker(new UnusedLocalComputerMaker(), runners, registry);
      var place = new ComputerMaker.Place("acme", "ws-1");
      var whose = new ComputerMaker.Whose(thread.id(), null);

      var version = composite.bringUp(place, thread.id(), "Cloud", false);
      assertEquals("v7", version);
      awaitStoreCondition(() -> runners.findById(runnerId).orElseThrow().activeComputers() == 1);

      var inspected =
          registry
              .rpc(
                  runnerId,
                  "computer.inspect",
                  Map.of("project", "acme", "workspace", "ws-1"),
                  Duration.ofSeconds(5))
              .get();
      assertEquals(true, inspected.get("running"));

      composite.ends().stop(place, whose);
      awaitStoreCondition(() -> runners.findById(runnerId).orElseThrow().activeComputers() == 0);

      var started =
          registry
              .rpc(
                  runnerId,
                  "computer.start",
                  Map.of("project", "acme", "workspace", "ws-1", "thread_id", thread.id()),
                  Duration.ofSeconds(5))
              .get();
      assertEquals(true, started.get("running"));
      awaitStoreCondition(() -> runners.findById(runnerId).orElseThrow().activeComputers() == 1);

      assertTrue(composite.rest(place, thread.id()));
      awaitStoreCondition(() -> runners.findById(runnerId).orElseThrow().activeComputers() == 0);

      var holdings = composite.ends().holdings(place, whose);
      assertTrue(
          holdings.unread().isPresent(), "holdings fails closed until git inspection exists");

      var kept = composite.retire(place, thread.id());
      assertTrue(kept.isPresent());
      assertEquals(ComputerMaker.Why.UNREAD, kept.get().why());

      composite.ends().delete(place, whose, ignored -> true);
      var afterDelete =
          registry
              .rpc(
                  runnerId,
                  "computer.inspect",
                  Map.of("project", "acme", "workspace", "ws-1"),
                  Duration.ofSeconds(5))
              .get();
      assertEquals(false, afterDelete.get("exists"));

      assertThrows(
          ExecutionException.class,
          () ->
              registry
                  .rpc(
                      runnerId,
                      "computer.make",
                      Map.of("project", "../bad", "workspace", "ws-1"),
                      Duration.ofSeconds(5))
                  .get());
      assertThrows(
          ExecutionException.class,
          () -> registry.rpc(runnerId, "unknown.method", Map.of(), Duration.ofSeconds(5)).get());
    }
    awaitStoreCondition(
        () -> runners.findById(runnerId).orElseThrow().status() == RunnerStore.Status.OFFLINE);
  }

  @Test
  void personalMacWorkerHandlesStructuredDecisionAnswerScrubsTokensAndFailsClosed()
      throws Exception {
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var ch = new ChannelStore(db, log).createChannel(ada, "c-mac", "mac").value();
    var thread =
        new ThreadStore(db, log)
            .createThread(
                ada, ch.id(), "t-mac", "Mac", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var enrolled = runners.enroll("ada-mac", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value();
    var runnerId = enrolled.runner().id();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
            + " runner_id) VALUES (?, 'acme', 'ws-mac', 'running', 0, ?, ?)",
        thread.id(),
        now,
        runnerId);

    var workRoot = tempDir.resolve("ada-workspaces");
    var computers = new PersonalMacComputerExecutor(workRoot);
    var lastSpec = new AtomicReference<LocalRunnerChatExecutor.LaunchSpec>();
    var scriptProcess = new AtomicReference<ScriptedHarnessProcess>();
    var chats =
        new LocalRunnerChatExecutor(
            spec -> {
              lastSpec.set(spec);
              var proc = new ScriptedHarnessProcess();
              scriptProcess.set(proc);
              return proc;
            },
            computers::workspaceDirectory,
            () ->
                Map.of(
                    "PATH",
                    "/usr/bin:/bin",
                    "SAIL_RUNNER_TOKEN",
                    enrolled.token(),
                    "ANTHROPIC_API_KEY",
                    "sk-ant-should-be-scrubbed"));
    var caps =
        Map.<String, Object>of("protocol", 1, "incus", false, "harnesses", List.of("claude-code"));
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "personal_mac",
            "darwin",
            "aarch64",
            caps,
            Duration.ofSeconds(30),
            Duration.ofSeconds(30));

    try (var worker = new RunnerWorker(computers, chats, caps);
        var client =
            new RunnerClient(
                config, worker::handle, worker::onStreamFrame, worker::activeComputers)) {
      worker.setTurnEventSink(client::sendTurnEvent);
      worker.setActiveComputersListener(client::sendHeartbeat);
      client.startAsync();
      awaitStoreCondition(() -> registry.isOnline(runnerId));

      var made =
          registry
              .rpc(
                  runnerId,
                  "computer.make",
                  Map.of("project", "acme", "workspace", "ws-mac", "thread_id", thread.id()),
                  Duration.ofSeconds(5))
              .get();
      assertEquals(true, made.get("running"));
      assertTrue(Files.isDirectory(workRoot.resolve("acme").resolve("ws-mac")));
      awaitStoreCondition(() -> runners.findById(runnerId).orElseThrow().activeComputers() == 1);

      var hybrid =
          new HybridChatOfThread(HybridChatOfThread.LocalDelegate.REMOTE_ONLY, runners, registry);
      var ownerCtx =
          new HybridChatOfThread.Context(thread.id(), ada, ada, ThreadAgents.Direct.OWNER);

      var sessionId = hybrid.open(ownerCtx, "acme", "ws-mac", "claude-code", false);
      hybrid.say(ownerCtx, sessionId, "run tests", "client-1");
      assertNotNull(lastSpec.get());
      assertTrue(lastSpec.get().subscriptionMode());
      assertFalse(lastSpec.get().env().containsKey("SAIL_RUNNER_TOKEN"));
      for (var trap : SubscriptionEnv.BILLING_TRAP_VARS) {
        assertFalse(lastSpec.get().env().containsKey(trap));
      }

      var proc = scriptProcess.get();
      assertNotNull(proc.awaitInboundLine());

      proc.emitLine(
          "{\"type\":\"control_request\",\"request_id\":\"req-q1\","
              + "\"request\":{\"subtype\":\"can_use_tool\",\"tool_use_id\":\"toolu_q1\","
              + "\"tool_name\":\"AskUserQuestion\",\"input\":{\"questions\":[{\"question\":"
              + "\"Which target?\",\"header\":\"Target\",\"multiSelect\":false,"
              + "\"options\":[{\"label\":\"Staging\",\"description\":\"Pre-prod\"},"
              + "{\"label\":\"Prod\",\"description\":\"Live\"}]}]}}}");
      assertTrue(awaitTurnEventType("question"), "question request streamed over turn.event");

      assertThrows(
          IOException.class,
          () ->
              hybrid.answer(
                  ownerCtx,
                  sessionId,
                  "req-q1",
                  new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())),
          "invalid decision for question fails without consuming pending request");

      hybrid.answer(
          ownerCtx,
          sessionId,
          "req-q1",
          new ChatWire.Reply(
              ChatWire.Decision.ANSWER,
              null,
              List.of(
                  new ChatWire.Answer(
                      "Which target?", List.of(), "Staging, with [canary=10%] & checks"))));
      var answerLine = proc.awaitInboundLineContaining("control_response");
      assertNotNull(answerLine);
      assertTrue(answerLine.contains("Staging, with [canary=10%] & checks"), answerLine);

      proc.emitLine(
          "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"duration_ms\":15}");
      assertTrue(awaitTurnEventType("turn_ended"), "turn_ended streamed over turn.event");

      var itemsRes =
          registry
              .rpc(
                  runnerId,
                  "chat.items",
                  Map.of("session", sessionId, "thread_id", thread.id()),
                  Duration.ofSeconds(5))
              .get();
      assertTrue(((List<?>) itemsRes.get("items")).size() >= 3);

      var sentRes =
          registry
              .rpc(
                  runnerId,
                  "chat.sent",
                  Map.of("session", sessionId, "thread_id", thread.id(), "client_id", "client-1"),
                  Duration.ofSeconds(5))
              .get();
      assertEquals(true, sentRes.get("sent"));

      assertThrows(
          ExecutionException.class,
          () ->
              registry
                  .rpc(
                      runnerId,
                      "chat.items",
                      Map.of("session", sessionId, "thread_id", "wrong-thread"),
                      Duration.ofSeconds(5))
                  .get(),
          "cross-thread session access is rejected");

      assertFalse(hybrid.stop(ownerCtx, sessionId), "already idle after TurnEnded");

      hybrid.say(ownerCtx, sessionId, "start second turn", "client-2");
      assertNotNull(proc.awaitInboundLine());
      assertTrue(hybrid.stop(ownerCtx, sessionId), "active turn is stopped and reaped");
      awaitCondition(
          () -> {
            try {
              var idle =
                  registry
                      .rpc(
                          runnerId,
                          "chat.idle",
                          Map.of("session", sessionId, "thread_id", thread.id()),
                          Duration.ofSeconds(5))
                      .get();
              return Boolean.TRUE.equals(idle.get("idle"));
            } catch (Exception e) {
              return false;
            }
          });

      hybrid.end(ownerCtx, sessionId);
      assertThrows(
          ExecutionException.class,
          () ->
              registry
                  .rpc(
                      runnerId,
                      "chat.idle",
                      Map.of("session", sessionId, "thread_id", thread.id()),
                      Duration.ofSeconds(5))
                  .get());
    }
    awaitStoreCondition(
        () -> runners.findById(runnerId).orElseThrow().status() == RunnerStore.Status.OFFLINE);
  }

  @Test
  void stopTurnReapsProcessWithoutDeadlockingWhenStdinWriteIsBlocked() throws Exception {
    var writerEntered = new CountDownLatch(1);
    var releaseWriter = new CountDownLatch(1);
    var closed = new AtomicBoolean(false);
    var stdoutFeed = new PipedWriter();
    var stdoutReader = new PipedReader(stdoutFeed);
    var blockingStdin =
        new BufferedWriter(
            new java.io.Writer() {
              @Override
              public void write(char[] cbuf, int off, int len) throws IOException {
                writerEntered.countDown();
                try {
                  releaseWriter.await(5, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
                throw new IOException("stdin closed");
              }

              @Override
              public void flush() {}

              @Override
              public void close() {}
            });
    LocalRunnerChatExecutor.RunningProcess wedged =
        new LocalRunnerChatExecutor.RunningProcess() {
          @Override
          public Reader stdout() {
            return stdoutReader;
          }

          @Override
          public BufferedWriter stdin() {
            return blockingStdin;
          }

          @Override
          public boolean isAlive() {
            return !closed.get();
          }

          @Override
          public void close() {
            closed.set(true);
            releaseWriter.countDown();
            try {
              stdoutFeed.close();
            } catch (IOException ignored) {
              var unused = ignored;
            }
            try {
              stdoutReader.close();
            } catch (IOException ignored) {
              var unused = ignored;
            }
          }
        };

    try (var chatExec = new LocalRunnerChatExecutor(spec -> wedged, (p, w) -> Optional.empty())) {
      var session =
          (String) chatExec.open(Map.of("project", "acme", "workspace", "ws-1")).get("session");
      var blockedSay =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      chatExec.say(Map.of("session", session, "text", "hello"));
                    } catch (IOException ignored) {
                      var unused = ignored;
                    }
                  });
      assertTrue(writerEntered.await(5, TimeUnit.SECONDS), "say entered blocking stdin write");

      var stopRes = chatExec.stop(Map.of("session", session));
      assertEquals(true, stopRes.get("stopping"));
      assertTrue(closed.get(), "stopTurn reaped wedged process without waiting on writeLock");
      blockedSay.join(5000);
      assertFalse(blockedSay.isAlive());
      assertEquals(true, chatExec.idle(Map.of("session", session)).get("idle"));
    }
  }

  private boolean awaitTurnEventType(String expectedType) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      var event = turnEvents.poll(100, TimeUnit.MILLISECONDS);
      if (event != null
          && event.get("item") instanceof Map<?, ?> item
          && expectedType.equals(item.get("type"))) {
        return true;
      }
    }
    return false;
  }

  private void awaitStoreCondition(BooleanSupplier condition) throws InterruptedException {
    var latch = new CountDownLatch(1);
    Runnable check =
        () -> {
          if (condition.getAsBoolean()) {
            latch.countDown();
          }
        };
    onStoreEvent.add(check);
    try {
      check.run();
      assertTrue(latch.await(5, TimeUnit.SECONDS), "Timed out waiting for store condition.");
    } finally {
      onStoreEvent.remove(check);
    }
  }

  private static void awaitCondition(BooleanSupplier condition) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      if (condition.getAsBoolean()) {
        return;
      }
      TimeUnit.MILLISECONDS.sleep(20);
    }
    assertTrue(condition.getAsBoolean(), "Timed out waiting for condition.");
  }

  private static final class ScriptedHarnessProcess
      implements LocalRunnerChatExecutor.RunningProcess {
    private final PipedWriter stdoutFeed = new PipedWriter();
    private final Reader stdoutReader;
    private final BlockingQueue<String> inboundLines = new LinkedBlockingQueue<>();
    private final BufferedWriter stdinWriter;
    private final AtomicBoolean alive = new AtomicBoolean(true);

    private ScriptedHarnessProcess() throws IOException {
      this.stdoutReader = new PipedReader(stdoutFeed);
      this.stdinWriter =
          new BufferedWriter(
              new java.io.Writer() {
                private final StringBuilder buf = new StringBuilder();

                @Override
                public void write(char[] cbuf, int off, int len) {
                  for (var i = off; i < off + len; i++) {
                    if (cbuf[i] == '\n') {
                      inboundLines.add(buf.toString());
                      buf.setLength(0);
                    } else if (cbuf[i] != '\r') {
                      buf.append(cbuf[i]);
                    }
                  }
                }

                @Override
                public void flush() {}

                @Override
                public void close() {}
              });
    }

    void emitLine(String line) throws IOException {
      stdoutFeed.write(line);
      stdoutFeed.write('\n');
      stdoutFeed.flush();
    }

    String awaitInboundLine() throws InterruptedException {
      return inboundLines.poll(5, TimeUnit.SECONDS);
    }

    String awaitInboundLineContaining(String needle) throws InterruptedException {
      var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
      while (System.nanoTime() < deadline) {
        var line = inboundLines.poll(100, TimeUnit.MILLISECONDS);
        if (line != null && line.contains(needle)) {
          return line;
        }
      }
      return null;
    }

    @Override
    public Reader stdout() {
      return stdoutReader;
    }

    @Override
    public BufferedWriter stdin() {
      return stdinWriter;
    }

    @Override
    public boolean isAlive() {
      return alive.get();
    }

    @Override
    public void close() {
      alive.set(false);
      try {
        stdoutFeed.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
      try {
        stdoutReader.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
      try {
        stdinWriter.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
  }

  private static final class UnusedLocalComputerMaker implements ComputerMaker {
    @Override
    public boolean hasProject(String project) {
      return true;
    }

    @Override
    public Readiness readiness(String project) {
      return new Ready("local");
    }

    @Override
    public String bringUp(Place place, String threadId, String title, boolean shared) {
      throw new AssertionError("Should have routed to remote runner");
    }

    @Override
    public Seen seen() {
      return new Seen(Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty());
    }

    @Override
    public Ends ends() {
      return new Ends() {
        @Override
        public void stop(Place place, Whose whose) {
          throw new AssertionError("Should have routed to remote runner");
        }

        @Override
        public ai.singlr.sail.api.Holdings holdings(Place place, Whose whose) {
          throw new AssertionError("Should have routed to remote runner");
        }

        @Override
        public void delete(
            Place place, Whose whose, Predicate<ai.singlr.sail.api.Holdings> confirmed) {
          throw new AssertionError("Should have routed to remote runner");
        }
      };
    }

    @Override
    public boolean rest(Place place, String threadId) {
      throw new AssertionError("Should have routed to remote runner");
    }

    @Override
    public Optional<Kept> retire(Place place, String threadId) {
      throw new AssertionError("Should have routed to remote runner");
    }
  }
}
