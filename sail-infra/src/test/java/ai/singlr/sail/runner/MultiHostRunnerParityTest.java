/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end loopback tests for B2-3 Multi-Host Runner Parity: flow-controlled {@link
 * RunnerStreamMux}, bidirectional reverse RPC, host-brokered {@link RemoteCompanySocketProxy},
 * tunneled HTTP Portals, remote Documents & Checkpoints, {@code SAILPT10} terminal/files relay over
 * {@link RunnerTunnelDoor}, {@link PersonAuthBundle} security/freshness, and offline/revoked runner
 * lifecycle protection.
 */
class MultiHostRunnerParityTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private RunnerStore runners;
  private RunnerRegistry registry;
  private RunnerTunnelDoor door;
  private RemoteTerminalRelay terminalRelay;
  private String ada;
  private String admin;
  private String threadId;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var log = new StreamLog(db, (event, audience) -> {});
    InstantSource clock = () -> Instant.parse("2026-12-20T12:00:00Z");
    runners = new RunnerStore(db, log, clock);
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    admin = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    var channels = new ChannelStore(db, log);
    var channelId = channels.createChannel(ada, "cli-1", "eng").value().id();
    var threads = new ThreadStore(db, log);
    threadId =
        threads
            .createThread(ada, channelId, "thr-1", "Multi-host test", "hello", null, null, null)
            .value()
            .id();
    db.execute(
        "INSERT INTO thread_computers"
            + " (thread_id, project, workspace, state, shared, since, attempt)"
            + " VALUES (?1, 'acme', 'ws-1', 'running', 0, ?2, 1)",
        threadId,
        clock.instant());

    registry = RunnerRegistry.defaultSinks(runners::markOffline);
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
    terminalRelay =
        new RemoteTerminalRelay(registry, new InetSocketAddress("127.0.0.1", door.port()));
    door.setRawProtocolHandler(terminalRelay::handleRawProtocol);
  }

  @AfterEach
  void tearDown() {
    door.close();
    db.close();
  }

  @Test
  void streamMuxFlowControlHandlesLargeTransfersAndCleanRejections() throws Exception {
    var enrolled =
        runners.enroll("hetzner-2", RunnerStore.Kind.CLOUD_INCUS, null, 16, admin).value();
    var runnerId = enrolled.runner().id();
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);

    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "cloud_incus",
            "linux",
            "amd64",
            Map.of("incus", true),
            Duration.ofSeconds(30),
            Duration.ofSeconds(30));

    var workerMuxRef = new AtomicReference<RunnerStreamMux>();
    try (var client =
        new RunnerClient(
            config,
            (method, params) -> Map.of("ok", true),
            frame -> {
              var mux = workerMuxRef.get();
              if (mux != null) {
                mux.onFrame(frame);
              }
            },
            () -> 0)) {
      var workerMux =
          new RunnerStreamMux(
              false,
              client::sendBinary,
              (header, stream) -> {
                var kind = header.get("kind");
                if ("reject".equals(kind)) {
                  throw new IllegalArgumentException("nope");
                }
                Thread.ofVirtual()
                    .start(
                        () -> {
                          try (stream) {
                            stream.inputStream().transferTo(stream.outputStream());
                          } catch (IOException ignored) {
                            var unused = ignored;
                          }
                        });
              });
      workerMuxRef.set(workerMux);
      client.startAsync();
      awaitOnline(runnerId);

      // Rejection returns error cleanly
      var rejected =
          assertThrows(
              IOException.class,
              () -> registry.openStream(runnerId, Map.of("kind", "reject"), Duration.ofSeconds(5)));
      assertTrue(rejected.getMessage().contains("nope"));

      // Large transfer (> 256 KiB initial window) exercises WINDOW credit updates
      var payload = new byte[400 * 1024];
      for (int i = 0; i < payload.length; i++) {
        payload[i] = (byte) (i * 31 + 7);
      }
      try (var stream =
          registry.openStream(runnerId, Map.of("kind", "echo"), Duration.ofSeconds(5))) {
        var writer =
            Thread.ofVirtual()
                .start(
                    () -> {
                      try {
                        stream.outputStream().write(payload);
                        stream.outputStream().flush();
                      } catch (IOException ignored) {
                        var unused = ignored;
                      }
                    });
        var received = stream.inputStream().readNBytes(payload.length);
        writer.join(5000);
        assertArrayEquals(payload, received);
      }
    }
  }

  @Test
  void reverseRpcCompanySocketProxyPortalDocsCheckpointsAndPtyRelayWorkEndToEnd() throws Exception {
    var enrolled = runners.enroll("mac-ada", RunnerStore.Kind.PERSONAL_MAC, ada, 4, ada).value();
    var runnerId = enrolled.runner().id();
    runners.assignRunner(threadId, runnerId);

    // Reverse RPC on control plane verifies runner ownership and returns response
    registry.setReverseRpcHandler(
        (callingRunner, method, params) -> {
          if ("company.call".equals(method)) {
            assertEquals(runnerId, callingRunner);
            assertEquals(threadId, params.get("thread_id"));
            return Map.of("response", "{\"ok\":true,\"echo\":" + params.get("request") + "}");
          }
          if ("terminal.event".equals(method)) {
            return Map.of("ok", true);
          }
          throw new UnsupportedOperationException("unexpected: " + method);
        });

    // Local HTTP backend simulating a dev server reachable via portal on worker
    var backendHttp =
        HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
    backendHttp.createContext(
        "/hello",
        ex -> {
          var body = "portal-ok-from-worker".getBytes(StandardCharsets.UTF_8);
          ex.sendResponseHeaders(200, body.length);
          try (var os = ex.getResponseBody()) {
            os.write(body);
          }
        });
    backendHttp.start();
    var portalPort = backendHttp.getAddress().getPort();

    var workRoot = tempDir.resolve("mac-ws");
    var executor = new PersonalMacComputerExecutor(workRoot);
    var brought = executor.bringUp("acme", "ws-1", threadId, "Test", false, Map.of());
    var wsDir = Path.of((String) brought.get("path"));
    Files.writeString(wsDir.resolve("README.md"), "# Remote Hello\n");
    Files.createDirectories(wsDir.resolve("node_modules/pkg"));
    Files.writeString(wsDir.resolve("node_modules/pkg/index.js"), "ignored\n");
    Files.createDirectories(wsDir.resolve("target"));
    Files.writeString(wsDir.resolve("target/out.class"), "ignored\n");
    // Initialize git repo so docs.list exercises real git status -z + changed_count over WS RPC.
    new ProcessBuilder("git", "init", "-q").directory(wsDir.toFile()).start().waitFor();
    new ProcessBuilder("git", "config", "user.email", "ada@example.com")
        .directory(wsDir.toFile())
        .start()
        .waitFor();
    new ProcessBuilder("git", "config", "user.name", "Ada")
        .directory(wsDir.toFile())
        .start()
        .waitFor();
    Files.writeString(wsDir.resolve(".gitignore"), "node_modules/\ntarget/\n.sail-thread\n");
    Files.writeString(wsDir.resolve("gone.txt"), "delete me\n");
    new ProcessBuilder("git", "add", ".gitignore", "README.md", "gone.txt")
        .directory(wsDir.toFile())
        .start()
        .waitFor();
    new ProcessBuilder("git", "commit", "-q", "-m", "init")
        .directory(wsDir.toFile())
        .start()
        .waitFor();
    Files.delete(wsDir.resolve("gone.txt"));
    Files.writeString(wsDir.resolve("notes.md"), "untracked\n");

    var chats =
        new LocalRunnerChatExecutor(RunnerStore.Kind.PERSONAL_MAC, executor::workspaceDirectory);
    var endpoint = URI.create("ws://127.0.0.1:" + door.port() + WebSocketHandshake.CONNECT_PATH);
    var config =
        new RunnerClient.Config(
            endpoint,
            enrolled.token(),
            "personal_mac",
            "macos",
            "arm64",
            Map.of(),
            Duration.ofSeconds(30),
            Duration.ofSeconds(30));

    try (var worker = new RunnerWorker(executor, chats, Map.of());
        var client =
            new RunnerClient(
                config, worker::handle, worker::onStreamFrame, worker::activeComputers);
        var ptyHost =
            new RunnerPtyHost(
                RunnerStore.Kind.PERSONAL_MAC, executor, tempDir.resolve("pty-rt"), client::call)) {
      var coProxy =
          new RemoteCompanySocketProxy(
              RunnerStore.Kind.PERSONAL_MAC,
              null,
              tempDir.resolve("locks"),
              tempDir.resolve("co"),
              client::call);
      worker.setCompanySocketProxy(coProxy);
      worker.setDocsAndCheckpoints(
          new RemoteDocsAndCheckpoints(
              RunnerStore.Kind.PERSONAL_MAC, executor, null, tempDir.resolve("locks")));
      worker.setPtyHost(ptyHost);
      var portalBridge = new RemotePortalBridge(RunnerStore.Kind.PERSONAL_MAC);
      worker.setStreamMux(
          new RunnerStreamMux(
              false,
              client::sendBinary,
              (header, stream) -> {
                var kind = header.get("kind") instanceof String s ? s : "";
                if ("portal".equals(kind)) {
                  portalBridge.openPortal(header, stream);
                } else if ("pty".equals(kind)) {
                  ptyHost.openStream(header, stream);
                } else {
                  throw new IllegalArgumentException("bad kind: " + kind);
                }
              }));
      client.startAsync();
      awaitOnline(runnerId);

      // 1. Company socket proxy round-trip over reverse RPC
      var sockPath = coProxy.openSession("sess-1", threadId, "acme", "ws-1");
      assertNotNull(sockPath);
      try (var unix = SocketChannel.open(java.net.StandardProtocolFamily.UNIX)) {
        unix.connect(java.net.UnixDomainSocketAddress.of(sockPath));
        var os = java.nio.channels.Channels.newOutputStream(unix);
        os.write("{\"action\":\"channels\"}\n".getBytes(StandardCharsets.UTF_8));
        os.flush();
        var is = java.nio.channels.Channels.newInputStream(unix);
        var line =
            new java.io.BufferedReader(new java.io.InputStreamReader(is, StandardCharsets.UTF_8))
                .readLine();
        assertNotNull(line);
        assertTrue(line.contains("\"ok\":true"));
        assertTrue(line.contains("\"action\":\"channels\""));
      }
      coProxy.closeSession("sess-1");

      // 2. CompositeDocumentBackend routes workspace listing & current file read remotely
      var localDocsCalled = new AtomicBoolean(false);
      DocumentBackend failingLocal =
          new DocumentBackend() {
            @Override
            public List<ListeningPort> listListeningPorts(String c) {
              localDocsCalled.set(true);
              throw new AssertionError("should not call local");
            }

            @Override
            public List<WorkspaceFile> listWorkspaceFiles(String c, int d, int f) {
              localDocsCalled.set(true);
              throw new AssertionError("should not call local");
            }

            @Override
            public FileRead readCurrentFile(String c, String p, int m) {
              localDocsCalled.set(true);
              throw new AssertionError("should not call local");
            }

            @Override
            public FileRead readGitHeadFile(String c, String p, int m) {
              localDocsCalled.set(true);
              throw new AssertionError("should not call local");
            }

            @Override
            public FileRead readSnapshotFile(String c, String s, String p, int m) {
              localDocsCalled.set(true);
              throw new AssertionError("should not call local");
            }

            @Override
            public Optional<String> gitHead(String c) {
              localDocsCalled.set(true);
              return Optional.empty();
            }
          };
      var compositeDocs = new CompositeDocumentBackend(failingLocal, runners, registry);
      var listing = compositeDocs.listWorkspaceWithChanges("acme-ws-1", 4, 100);
      var filePaths =
          listing.files().stream().map(DocumentBackend.WorkspaceFile::relativePath).toList();
      assertEquals(Set.of(".gitignore", "README.md", "notes.md"), Set.copyOf(filePaths));
      assertEquals(Set.of("notes.md"), listing.changedPaths());
      assertEquals(Optional.of(2), listing.changedCount());
      var read = compositeDocs.readCurrentFile("acme-ws-1", "README.md", 4096);
      var present = assertInstanceOf(DocumentBackend.FileRead.Present.class, read);
      assertEquals("# Remote Hello\n", new String(present.bytes(), StandardCharsets.UTF_8));
      assertFalse(localDocsCalled.get());

      // 3. CompositeSnapshotBackend cleanly refuses personal_mac with 409 conflict
      SnapshotBackend noopLocalSnaps =
          new SnapshotBackend() {
            @Override
            public void create(String c, String l, Duration t) {}

            @Override
            public void restore(String c, String l, Duration t) {}

            @Override
            public void delete(String c, String l, Duration t) {}
          };
      var compositeSnaps = new CompositeSnapshotBackend(noopLocalSnaps, runners, registry);
      assertThrows(
          MessagingConflictException.class,
          () -> compositeSnaps.create("acme-ws-1", "cp-1", Duration.ofSeconds(5)));

      // 4. CompositePortalDialer tunnels raw HTTP over RunnerStreamMux to worker loopback server
      PortalDialer localDialer =
          (c, p) -> {
            throw new AssertionError("should not call local dialer");
          };
      var compositeDialer = new CompositePortalDialer(localDialer, runners, registry);
      try (var conn = compositeDialer.dial("acme-ws-1", portalPort)) {
        conn.output()
            .write(
                ("GET /hello HTTP/1.1\r\nHost: 127.0.0.1:"
                        + portalPort
                        + "\r\nConnection: close\r\n\r\n")
                    .getBytes(StandardCharsets.UTF_8));
        conn.output().flush();
        var rawHttp = new String(conn.input().readAllBytes(), StandardCharsets.UTF_8);
        assertTrue(rawHttp.contains("200 OK"), "got: " + rawHttp);
        assertTrue(rawHttp.contains("portal-ok-from-worker"), "got: " + rawHttp);
      }

      // 5. RemoteTerminalRelay + RunnerTunnelDoor SAILPT10 demux + RunnerPtyHost (with ticket
      // scoping!)
      assertTrue(terminalRelay.listSessions(runnerId, "ada", "acme", "ws-1").isEmpty());
      var ticket = terminalRelay.issueTicket(runnerId, ada, "ada", "open", "acme", "ws-1", null);
      assertEquals("127.0.0.1:" + door.port(), ticket.address());
      try (var tcp = SocketChannel.open(new InetSocketAddress("127.0.0.1", door.port()))) {
        PtyWire.handshake(tcp, tcp);
        PtyWire.write(tcp, new PtyMessage.Hello(ticket.ticket()));
        var welcome = PtyWire.read(tcp, 65536);
        assertInstanceOf(PtyMessage.Welcome.class, welcome);
        // OPEN ticket for acme/ws-1 MUST refuse out-of-scope frames like ListSessions!
        PtyWire.write(tcp, new PtyMessage.ListSessions("", 50, ""));
        var refused = PtyWire.read(tcp, 65536);
        var err = assertInstanceOf(PtyMessage.Err.class, refused);
        assertTrue(
            err.message().contains("admits nothing else"),
            "expected scoped ticket refusal, got: " + err.message());
      }
      // Ticket is single-use: replaying it is refused with PtyMessage.Err
      try (var tcp = SocketChannel.open(new InetSocketAddress("127.0.0.1", door.port()))) {
        PtyWire.handshake(tcp, tcp);
        PtyWire.write(tcp, new PtyMessage.Hello(ticket.ticket()));
        var reply = PtyWire.read(tcp, 65536);
        assertInstanceOf(PtyMessage.Err.class, reply);
      }
    } finally {
      backendHttp.stop(0);
    }
  }

  private void awaitOnline(String runnerId) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (System.nanoTime() < deadline) {
      if (registry.isOnline(runnerId)
          && runners.findById(runnerId).filter(r -> !r.os().isBlank()).isPresent()) {
        return;
      }
      Thread.sleep(20);
    }
    throw new AssertionError("Runner did not come online: " + runnerId);
  }
}
