/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TokenStore;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class FastPortalsEngineTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private MessagingRouter.Stores stores;
  private FdeStore.Fde ada;
  private FdeStore.Fde bob;
  private String adaToken;
  private String bobToken;
  private String threadId;
  private InstantSource clock;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    clock = () -> Instant.parse("2026-12-21T07:00:00Z");
    stores = MessagingRouter.Stores.open(db, new StreamHub(StreamHub.Limits.DEFAULT), clock);
    var tokens = new TokenStore(db);
    ada = stores.fdes().add("ada", "Ada", "ada@example.com", "admin");
    bob = stores.fdes().add("bob", "Bob", "bob@example.com", "member");
    adaToken = tokens.create("ada-tok", "admin", ada.id(), null).token();
    bobToken = tokens.create("bob-tok", "member", bob.id(), null).token();
    var ch = stores.channels().createChannel(ada.id(), "c-ch", "eng").value();
    stores.channels().addMember(ada.id(), ch.id(), bob.id());
    threadId =
        stores
            .threads()
            .createThread(
                ada.id(),
                ch.id(),
                "c-th",
                "Portal Thread",
                "Hello",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    db.execute(
        """
        INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since, attempt)
        VALUES (?1, 'acme', 'ws1', 'running', 0, ?2, 1)""",
        threadId,
        clock.instant());
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void derivedPortalTokensSurviveRestartAndHostYamlPersistsPortalDomain() {
    var keyFile = tempDir.resolve("secrets.key");
    var tokens1 = PortalTokens.derivedFrom(IntegrationSecrets.at(keyFile), clock);
    var issued = tokens1.mint(ada.id(), threadId, 3000, "credhash");

    // Simulate process restart loading the same secrets.key
    var tokens2 = PortalTokens.derivedFrom(IntegrationSecrets.at(keyFile), clock);
    var verified = tokens2.verify(issued.token(), threadId, 3000).orElseThrow();
    assertEquals(ada.id(), verified.personId());
    assertEquals(threadId, verified.threadId());
    assertEquals(3000, verified.port());
    assertTrue(PortalTokens.setHostCookieHeader(issued.token(), true).contains("Path=/; HttpOnly"));
    assertFalse(PortalTokens.setHostCookieHeader(issued.token(), false).contains("Domain="));

    var yaml =
        new HostYaml(
                "zfs",
                "devpool",
                "/dev/sda",
                "incusbr0",
                "singlr-base",
                "ubuntu/24.04",
                "6.0",
                "10.0.0.1",
                "2026-01-01T00:00:00Z")
            .withPortalDomain("portals.example.com");
    var roundTripped = HostYaml.fromMap(yaml.toMap());
    assertEquals("portals.example.com", roundTripped.portalDomain());
  }

  @Test
  void subdomainParserAndCswshOriginGuardEnforceStrictBoundaries() {
    assertEquals("portals.example.com", PortalSubdomain.normalizeDomain("Portals.Example.COM"));
    assertEquals(null, PortalSubdomain.normalizeDomain("https://portals.example.com"));
    assertEquals(null, PortalSubdomain.normalizeDomain("*.portals.example.com"));
    assertEquals(null, PortalSubdomain.normalizeDomain("localhost"));

    var url =
        PortalSubdomain.subdomainUrl("portals.example.com", threadId, 5173, true).orElseThrow();
    var host = java.net.URI.create(url).getHost();
    var parsed = PortalSubdomain.parseHost(host + ":443", "portals.example.com").orElseThrow();
    assertEquals(threadId, parsed.threadId());
    assertEquals(5173, parsed.port());
    assertTrue(parsed.subdomain());

    assertTrue(
        PortalSubdomain.parseHost(
                "p-22-" + PortalSubdomain.compactUuid(threadId) + ".portals.example.com",
                "portals.example.com")
            .isEmpty());
    assertTrue(
        PortalSubdomain.parsePath("/v1/threads/" + threadId + "/portals/5173/index.html")
            .isPresent());
    assertTrue(PortalSubdomain.parsePath("/v1/threads/" + threadId + "/portals/22/ssh").isEmpty());

    var origins = List.of("https://sail.example.com", "https://alt.example.com:8443", "");
    // Bearer-auth non-browser clients may omit Origin; cookie-auth MUST send Origin
    assertTrue(PortalOrigins.isAllowedWebSocketOrigin(null, host, true, origins, false));
    assertFalse(PortalOrigins.isAllowedWebSocketOrigin(null, host, true, origins, true));
    // Exact tuple (scheme, host, port) matches
    assertTrue(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://" + host), host, true, origins, true));
    assertTrue(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://sail.example.com"), host, true, origins, true));
    assertTrue(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://alt.example.com:8443"), host, true, origins, true));
    // Cross-port CSWSH on localhost MUST be blocked
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("http://localhost:9999"), "localhost:8090", false, origins, true));
    // Scheme downgrade MUST be blocked
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("http://" + host), host, true, origins, true));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("http://sail.example.com"), host, true, origins, true));
    // Duplicate Origin headers MUST be blocked
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://" + host, "https://evil.example.com"), host, true, origins, true));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://evil.example.com"), host, true, origins, true));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("javascript:alert(1)"), host, true, origins, true));
  }

  @Test
  void portalTcpDoorSupportsKeepAlivePoolSubdomainSessionNativeWebSocketAndSse() throws Exception {
    var upstreamDials = new AtomicInteger();
    try (var upstreamServer = new ServerSocket(0, 16, InetAddress.getLoopbackAddress())) {
      var upstreamPort = upstreamServer.getLocalPort();
      var serverThread =
          Thread.ofVirtual()
              .start(
                  () -> {
                    while (!upstreamServer.isClosed()) {
                      try {
                        var s = upstreamServer.accept();
                        Thread.ofVirtual().start(() -> serveFakeApp(s));
                      } catch (IOException e) {
                        return;
                      }
                    }
                  });

      PortalDialer directLoopbackDialer =
          (container, port) -> {
            upstreamDials.incrementAndGet();
            var sock = new Socket();
            sock.connect(
                new InetSocketAddress(InetAddress.getLoopbackAddress(), upstreamPort), 2000);
            sock.setTcpNoDelay(true);
            return new PortalDialer.Connection() {
              @Override
              public InputStream input() {
                try {
                  return sock.getInputStream();
                } catch (IOException e) {
                  throw new IllegalStateException(e);
                }
              }

              @Override
              public OutputStream output() {
                try {
                  return sock.getOutputStream();
                } catch (IOException e) {
                  throw new IllegalStateException(e);
                }
              }

              @Override
              public boolean isPoolable() {
                return !sock.isClosed() && sock.isConnected();
              }

              @Override
              public void close() throws IOException {
                sock.close();
              }
            };
          };

      DocumentBackend fakeDocs =
          new DocumentBackend() {
            @Override
            public List<ListeningPort> listListeningPorts(String containerName) {
              return List.of(new ListeningPort(3000, "vite"));
            }

            @Override
            public List<WorkspaceFile> listWorkspaceFiles(String c, int d, int f) {
              return List.of();
            }

            @Override
            public FileRead readCurrentFile(String c, String p, int m) {
              return new FileRead.Missing();
            }

            @Override
            public FileRead readGitHeadFile(String c, String p, int m) {
              return new FileRead.Missing();
            }

            @Override
            public FileRead readSnapshotFile(String c, String s, String p, int m) {
              return new FileRead.Missing();
            }

            @Override
            public Optional<String> gitHead(String c) {
              return Optional.empty();
            }
          };
      var fakeSnaps = new SnapshotManager(new ScriptedShellExecutor());
      var turns = new RecordingTurns();
      turns.stores = stores;
      var roles = new RoleRule(() -> "ada", stores.fdes());
      var tokens = PortalTokens.derivedFrom(IntegrationSecrets.at(tempDir.resolve("s.key")), clock);
      var bundle =
          PortalsAndDocs.of(
              stores,
              turns,
              fakeDocs,
              directLoopbackDialer,
              fakeSnaps,
              roles,
              tokens,
              "portals.example.com");

      var subUrl =
          PortalSubdomain.subdomainUrl("portals.example.com", threadId, 3000, false).orElseThrow();
      var subHost = java.net.URI.create(subUrl).getHost();

      try (var door =
          bundle.createTcpDoor(
              new InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
              List.of("https://sail.example.com"),
              new RateLimitGate())) {
        door.start();
        var doorPort = door.port();

        // 1. Subdomain session mint sets host-only cookie (no Domain=)
        var sessionResp =
            rawExchange(
                doorPort,
                "POST /_sail_portal/session HTTP/1.1\r\n"
                    + "Host: "
                    + subHost
                    + "\r\n"
                    + "Authorization: Bearer "
                    + adaToken
                    + "\r\n"
                    + "Content-Length: 0\r\n\r\n");
        assertTrue(sessionResp.startsWith("HTTP/1.1 200"), sessionResp);
        var cookieLine =
            sessionResp
                .lines()
                .filter(l -> l.toLowerCase().startsWith("set-cookie:"))
                .findFirst()
                .orElseThrow();
        assertTrue(cookieLine.contains("sail_portal="));
        assertTrue(cookieLine.contains("Path=/; HttpOnly"));
        assertFalse(cookieLine.contains("Domain="));
        var cookiePair = cookieLine.substring(cookieLine.indexOf("sail_portal=")).split(";")[0];

        // 2. Multiple HTTP/1.1 requests over subdomain reuse pooled keep-alive socket!
        var r1 =
            rawExchange(
                doorPort,
                "GET /hello HTTP/1.1\r\nHost: "
                    + subHost
                    + "\r\nCookie: "
                    + cookiePair
                    + "\r\n\r\n");
        assertTrue(r1.contains("HTTP/1.1 200") && r1.contains("hello-body"), r1);
        var r2 =
            rawExchange(
                doorPort,
                "GET /hello HTTP/1.1\r\nHost: "
                    + subHost
                    + "\r\nCookie: "
                    + cookiePair
                    + "\r\n\r\n");
        assertTrue(r2.contains("HTTP/1.1 200") && r2.contains("hello-body"), r2);
        assertEquals(
            1, upstreamDials.get(), "Keep-alive pool must reuse single upstream TCP socket");

        // 3. Non-owner is refused 403
        var nonOwner =
            rawExchange(
                doorPort,
                "GET /hello HTTP/1.1\r\nHost: "
                    + subHost
                    + "\r\nAuthorization: Bearer "
                    + bobToken
                    + "\r\n\r\n");
        assertTrue(nonOwner.startsWith("HTTP/1.1 403"), nonOwner);

        // 4. Cross-origin WebSocket upgrade blocked (CSWSH protection -> 403)
        var evilWs =
            rawExchange(
                doorPort,
                "GET /ws HTTP/1.1\r\n"
                    + "Host: "
                    + subHost
                    + "\r\n"
                    + "Cookie: "
                    + cookiePair
                    + "\r\n"
                    + "Origin: https://evil.example.com\r\n"
                    + "Upgrade: websocket\r\n"
                    + "Connection: Upgrade\r\n"
                    + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                    + "Sec-WebSocket-Version: 13\r\n\r\n");
        assertTrue(evilWs.startsWith("HTTP/1.1 403"), evilWs);

        // 5. Same-origin WebSocket 101 Switching Protocols + full bidirectional splice!
        try (var ws = new Socket(InetAddress.getLoopbackAddress(), doorPort)) {
          ws.setSoTimeout(3000);
          var out = ws.getOutputStream();
          var in = new BufferedInputStream(ws.getInputStream());
          out.write(
              ("GET /v1/threads/"
                      + threadId
                      + "/portals/3000/ws HTTP/1.1\r\n"
                      + "Host: localhost:"
                      + doorPort
                      + "\r\n"
                      + "Authorization: Bearer "
                      + adaToken
                      + "\r\n"
                      + "Origin: http://localhost:"
                      + doorPort
                      + "\r\n"
                      + "Upgrade: websocket\r\n"
                      + "Connection: Upgrade\r\n"
                      + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
                      + "Sec-WebSocket-Version: 13\r\n\r\n")
                  .getBytes(StandardCharsets.ISO_8859_1));
          out.flush();
          var status = PortalWire.readHeaderLine(in);
          assertEquals("HTTP/1.1 101 Switching Protocols", status);
          String line;
          var sawAccept = false;
          while ((line = PortalWire.readHeaderLine(in)) != null && !line.isEmpty()) {
            if (line.toLowerCase().startsWith("sec-websocket-accept:")) {
              sawAccept = true;
            }
          }
          assertTrue(sawAccept);
          out.write("ping-ws\n".getBytes(StandardCharsets.UTF_8));
          out.flush();
          assertEquals("echo:ping-ws", PortalWire.readHeaderLine(in));
        }

        // 6. Chunked SSE stream flushes immediately
        var sse =
            rawExchange(
                doorPort,
                "GET /events HTTP/1.1\r\nHost: "
                    + subHost
                    + "\r\nCookie: "
                    + cookiePair
                    + "\r\n\r\n");
        assertTrue(sse.contains("text/event-stream") && sse.contains("data: tick1"), sse);

        // 7. Unknown route -> 404
        var missing =
            rawExchange(doorPort, "GET /nope HTTP/1.1\r\nHost: unknown.example.com\r\n\r\n");
        assertTrue(missing.startsWith("HTTP/1.1 404"), missing);
      } finally {
        bundle.closePool();
        upstreamServer.close();
        serverThread.join(1_000);
      }
    }
  }

  private static void serveFakeApp(Socket socket) {
    try (socket) {
      socket.setSoTimeout(3000);
      var in = new BufferedInputStream(socket.getInputStream());
      var out = socket.getOutputStream();
      while (true) {
        var reqLine = PortalWire.readHeaderLine(in);
        if (reqLine == null || reqLine.isEmpty()) {
          return;
        }
        var isWs = false;
        String line;
        while ((line = PortalWire.readHeaderLine(in)) != null && !line.isEmpty()) {
          if (line.toLowerCase().startsWith("upgrade:")
              && line.toLowerCase().contains("websocket")) {
            isWs = true;
          }
        }
        if (isWs) {
          out.write(
              ("HTTP/1.1 101 Switching Protocols\r\n"
                      + "Upgrade: websocket\r\n"
                      + "Connection: Upgrade\r\n"
                      + "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n")
                  .getBytes(StandardCharsets.ISO_8859_1));
          out.flush();
          var msg = PortalWire.readHeaderLine(in);
          if (msg != null) {
            out.write(("echo:" + msg + "\n").getBytes(StandardCharsets.UTF_8));
            out.flush();
          }
          return;
        }
        if (reqLine.startsWith("GET /events ")) {
          var chunk = "data: tick1\n\n";
          out.write(
              ("HTTP/1.1 200 OK\r\n"
                      + "Content-Type: text/event-stream\r\n"
                      + "Transfer-Encoding: chunked\r\n"
                      + "Connection: close\r\n\r\n"
                      + Integer.toHexString(chunk.length())
                      + "\r\n"
                      + chunk
                      + "\r\n0\r\n\r\n")
                  .getBytes(StandardCharsets.ISO_8859_1));
          out.flush();
          return;
        }
        var body = "hello-body";
        out.write(
            ("HTTP/1.1 200 OK\r\n"
                    + "Content-Type: text/plain\r\n"
                    + "Content-Length: "
                    + body.length()
                    + "\r\n"
                    + "Connection: keep-alive\r\n\r\n"
                    + body)
                .getBytes(StandardCharsets.ISO_8859_1));
        out.flush();
      }
    } catch (IOException ignored) {
      return;
    }
  }

  private static String rawExchange(int port, String rawRequest) throws IOException {
    try (var socket = new Socket(InetAddress.getLoopbackAddress(), port)) {
      socket.setSoTimeout(3000);
      socket.getOutputStream().write(rawRequest.getBytes(StandardCharsets.ISO_8859_1));
      socket.getOutputStream().flush();
      return new String(socket.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
    }
  }

  @Test
  void connectionPoolEnforcesTtlPerTargetCapGlobalCapAndCloseSafety() throws Exception {
    var clockRef =
        new java.util.concurrent.atomic.AtomicReference<>(Instant.parse("2026-12-21T07:00:00Z"));
    var closedCount = new AtomicInteger();
    var dialCount = new AtomicInteger();
    PortalDialer fakeDialer =
        (c, p) -> {
          dialCount.incrementAndGet();
          var open = new java.util.concurrent.atomic.AtomicBoolean(true);
          return new PortalDialer.Connection() {
            @Override
            public InputStream input() {
              return InputStream.nullInputStream();
            }

            @Override
            public OutputStream output() {
              return OutputStream.nullOutputStream();
            }

            @Override
            public boolean isPoolable() {
              return open.get();
            }

            @Override
            public void close() {
              if (open.compareAndSet(true, false)) {
                closedCount.incrementAndGet();
              }
            }
          };
        };

    var pool = new PortalConnectionPool(fakeDialer, clockRef::get);
    // Non-poolable connection is closed immediately on release
    var nonPoolClosed = new AtomicInteger();
    pool.release(
        "c1",
        3000,
        new PortalDialer.Connection() {
          @Override
          public InputStream input() {
            return InputStream.nullInputStream();
          }

          @Override
          public OutputStream output() {
            return OutputStream.nullOutputStream();
          }

          @Override
          public void close() {
            nonPoolClosed.incrementAndGet();
          }
        });
    assertEquals(1, nonPoolClosed.get());

    // Per-target cap (MAX_IDLE_PER_TARGET = 8) evicts oldest
    for (var i = 0; i < PortalConnectionPool.MAX_IDLE_PER_TARGET + 2; i++) {
      pool.release("c1", 3000, pool.dialFresh("c1", 3000));
    }
    assertEquals(2, closedCount.get());

    // Expired idle sockets are closed & discarded on acquire
    clockRef.set(clockRef.get().plus(Duration.ofSeconds(60)));
    var fresh = pool.acquire("c1", 3000);
    assertFalse(fresh.reused());
    fresh.connection().close();

    // Global cap (MAX_TOTAL_IDLE = 128) evicts oldest target
    for (var i = 0; i < PortalConnectionPool.MAX_TOTAL_IDLE + 3; i++) {
      pool.release("c-" + i, 3000, pool.dialFresh("c-" + i, 3000));
    }
    assertTrue(closedCount.get() >= 3);

    // Close closes all remaining idle sockets, and post-close release immediately closes
    pool.close();
    var postClose = pool.dialFresh("c-after", 3000);
    pool.release("c-after", 3000, postClose);
    assertFalse(postClose.isPoolable());
  }

  @Test
  void subdomainRawHttpStreamsAndServiceAuthCoverAllEdgeCases() throws Exception {
    // PortalSubdomain edge cases
    assertTrue(PortalSubdomain.subdomainUrl(null, threadId, 3000, true).isEmpty());
    assertTrue(
        PortalSubdomain.subdomainUrl("portals.example.com", "not-uuid", 3000, true).isEmpty());
    assertTrue(PortalSubdomain.parseHost(null, "portals.example.com").isEmpty());
    assertTrue(PortalSubdomain.parseHost("other.example.com", "portals.example.com").isEmpty());
    assertTrue(
        PortalSubdomain.parseHost("badlabel.portals.example.com", "portals.example.com").isEmpty());
    assertTrue(
        PortalSubdomain.parseHost(
                "p-999999999999-" + PortalSubdomain.compactUuid(threadId) + ".portals.example.com",
                "portals.example.com")
            .isEmpty());
    assertTrue(PortalSubdomain.parsePath(null).isEmpty());
    assertTrue(PortalSubdomain.parsePath("/other").isEmpty());
    assertTrue(PortalSubdomain.parsePath("/v1/threads//portals/3000").isEmpty());
    assertTrue(PortalSubdomain.parsePath("/v1/threads/ /portals/3000").isEmpty());
    assertTrue(PortalSubdomain.parsePath("/v1/threads/" + threadId + "/portals/abc").isEmpty());
    assertTrue(PortalSubdomain.parsePath("/v1/threads/" + threadId + "/other/3000").isEmpty());
    assertEquals("[::1]", PortalSubdomain.stripPort("[::1]:8080"));
    assertEquals("[::1", PortalSubdomain.stripPort("[::1"));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("http://bad host"), "a.com", false, List.of("http://bad origin"), true));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://other.com"), "a.com", true, List.of("http://bad origin", ""), true));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://other.com"), null, true, null, true));
    assertFalse(
        PortalOrigins.isAllowedWebSocketOrigin(
            List.of("https://other.com"), "", true, List.of("ftp://other.com"), true));

    // PortalRawHttp edge cases (head + body split, strict framing, chunked POST)
    assertTrue(PortalRawHttp.readHead(new java.io.ByteArrayInputStream(new byte[0])) == null);
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "BADLINE\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET / HTTP/1.9\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET relative HTTP/1.1\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET //evil.com HTTP/1.1\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET / HTTP/1.1\r\nNoColonLine\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET / HTTP/1.1\r\nBad Name : v\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET / HTTP/1.1\r\nHost: a\r\n".getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\nContent-Length: 3\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "POST / HTTP/1.1\r\nTransfer-Encoding: gzip\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    "POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1))));
    var manyHeaders = new StringBuilder("GET / HTTP/1.1\r\n");
    for (var i = 0; i <= PortalWire.MAX_HEADERS; i++) {
      manyHeaders.append("X-H-").append(i).append(": v\r\n");
    }
    manyHeaders.append("\r\n");
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    manyHeaders.toString().getBytes(StandardCharsets.ISO_8859_1))));
    var hugeHeaders = new StringBuilder("GET / HTTP/1.1\r\n");
    for (var i = 0; i < 20; i++) {
      hugeHeaders.append("X-Big-").append(i).append(": ").append("a".repeat(4096)).append("\r\n");
    }
    hugeHeaders.append("\r\n");
    assertThrows(
        ApiException.class,
        () ->
            PortalRawHttp.readHead(
                new java.io.ByteArrayInputStream(
                    hugeHeaders.toString().getBytes(StandardCharsets.ISO_8859_1))));

    var tooBigStream =
        new java.io.ByteArrayInputStream(
            "POST / HTTP/1.1\r\nContent-Length: 100\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1));
    var tooBigHead = PortalRawHttp.readHead(tooBigStream);
    assertThrows(
        ApiException.class,
        () -> PortalStreams.readBoundedBody(tooBigStream, tooBigHead.headers(), 10));

    var truncStream =
        new java.io.ByteArrayInputStream(
            "POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc"
                .getBytes(StandardCharsets.ISO_8859_1));
    var truncHead = PortalRawHttp.readHead(truncStream);
    assertThrows(
        IOException.class,
        () -> PortalStreams.readBoundedBody(truncStream, truncHead.headers(), 100));

    var postStream =
        new java.io.ByteArrayInputStream(
            "POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 3\r\n\r\nabc"
                .getBytes(StandardCharsets.ISO_8859_1));
    var parsedPost = PortalRawHttp.readHead(postStream);
    assertEquals(
        "abc",
        new String(
            PortalStreams.readBoundedBody(postStream, parsedPost.headers(), 100),
            StandardCharsets.UTF_8));
    assertFalse(parsedPost.isWebSocketUpgrade());

    // Chunked POST body decoding & overflow/truncation rejection
    var chunkedStream =
        new java.io.ByteArrayInputStream(
            "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n"
                .getBytes(StandardCharsets.ISO_8859_1));
    var chunkedHead = PortalRawHttp.readHead(chunkedStream);
    assertEquals(
        "abc",
        new String(
            PortalStreams.readBoundedBody(chunkedStream, chunkedHead.headers(), 100),
            StandardCharsets.UTF_8));
    var chunkedOverStream =
        new java.io.ByteArrayInputStream(
            "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"
                .getBytes(StandardCharsets.ISO_8859_1));
    var chunkedOverHead = PortalRawHttp.readHead(chunkedOverStream);
    assertThrows(
        ApiException.class,
        () -> PortalStreams.readBoundedBody(chunkedOverStream, chunkedOverHead.headers(), 2));
    var chunkedTruncStream =
        new java.io.ByteArrayInputStream(
            "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhe"
                .getBytes(StandardCharsets.ISO_8859_1));
    var chunkedTruncHead = PortalRawHttp.readHead(chunkedTruncStream);
    assertThrows(
        IOException.class,
        () -> PortalStreams.readBoundedBody(chunkedTruncStream, chunkedTruncHead.headers(), 100));

    // PortalStreams edge cases (truncated chunk / bad chunk CRLF / EOF & unbounded trailers)
    assertFalse(
        PortalStreams.copyChunked(
            new java.io.ByteArrayInputStream("5\r\nab".getBytes(StandardCharsets.ISO_8859_1)),
            new java.io.ByteArrayOutputStream()));
    assertFalse(
        PortalStreams.copyChunked(
            new java.io.ByteArrayInputStream(
                "2\r\nhiBAD\r\n0\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1)),
            new java.io.ByteArrayOutputStream()));
    assertFalse(
        PortalStreams.copyChunked(
            new java.io.ByteArrayInputStream(
                "0\r\nX-Trunc: 1".getBytes(StandardCharsets.ISO_8859_1)),
            new java.io.ByteArrayOutputStream()));
    var manyTrailers = new StringBuilder("0\r\n");
    for (var i = 0; i <= PortalWire.MAX_HEADERS; i++) {
      manyTrailers.append("X-T-").append(i).append(": v\r\n");
    }
    manyTrailers.append("\r\n");
    assertThrows(
        IOException.class,
        () ->
            PortalStreams.copyChunked(
                new java.io.ByteArrayInputStream(
                    manyTrailers.toString().getBytes(StandardCharsets.ISO_8859_1)),
                new java.io.ByteArrayOutputStream()));
    assertFalse(
        PortalStreams.writeChunkedStream(
            new java.io.ByteArrayInputStream(new byte[0]), new java.io.ByteArrayOutputStream()));
    assertFalse(
        PortalStreams.writeChunkedStream(
            new java.io.ByteArrayInputStream(
                "2\r\nhiBAD\r\n0\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1)),
            new java.io.ByteArrayOutputStream()));
    assertFalse(
        PortalStreams.writeChunkedStream(
            new java.io.ByteArrayInputStream("0\r\n".getBytes(StandardCharsets.ISO_8859_1)),
            new java.io.ByteArrayOutputStream()));
    assertFalse(
        PortalStreams.writeChunkedStream(
            new java.io.ByteArrayInputStream("5\r\nab".getBytes(StandardCharsets.ISO_8859_1)),
            new java.io.ByteArrayOutputStream()));
    var chunkWithTrailer = new java.io.ByteArrayOutputStream();
    assertTrue(
        PortalStreams.writeChunkedStream(
            new java.io.ByteArrayInputStream(
                "2\r\nhi\r\n0\r\nX-Trailer: 1\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1)),
            chunkWithTrailer));
    assertTrue(chunkWithTrailer.toString(StandardCharsets.ISO_8859_1).contains("hi"));

    // PortalWire subdomain Location + Set-Cookie + non-colon upgrade header
    var subHeaders = new com.sun.net.httpserver.Headers();
    PortalWire.readRawResponseHead(
        subHeaders,
        new java.io.ByteArrayInputStream(
            "HTTP/1.1 302 Found\r\nLocation: /next\r\nSet-Cookie: app=1; Path=/foo\r\n\r\n"
                .getBytes(StandardCharsets.ISO_8859_1)),
        threadId,
        3000,
        true,
        false);
    assertEquals("/next", subHeaders.getFirst("Location"));
    assertEquals("app=1; Path=/", subHeaders.getFirst("Set-Cookie"));
    var upgHeaders = new com.sun.net.httpserver.Headers();
    PortalWire.readRawResponseHead(
        upgHeaders,
        new java.io.ByteArrayInputStream(
            "HTTP/1.1 101 Switching Protocols\r\nBadLineNoColon\r\nUpgrade: websocket\r\n\r\n"
                .getBytes(StandardCharsets.ISO_8859_1)),
        threadId,
        3000,
        false,
        true);
    assertEquals("websocket", upgHeaders.getFirst("Upgrade"));

    // PortalService raw auth edge cases (session token, revoked cookie, invalid bearer, missing
    // auth)
    var sessionTok =
        new ai.singlr.sail.store.AuthSessionStore(db).create(ada.id(), Duration.ofHours(1)).token();
    var roles = new RoleRule(() -> "ada", stores.fdes());
    var tokens = PortalTokens.derivedFrom(IntegrationSecrets.at(tempDir.resolve("svc.key")), clock);
    var bundle =
        PortalsAndDocs.of(
            stores,
            new RecordingTurns(),
            new ai.singlr.sail.engine.IncusDocumentBackend(new ScriptedShellExecutor()),
            (c, p) -> {
              throw new IOException("unused");
            },
            new SnapshotManager(new ScriptedShellExecutor()),
            roles,
            tokens,
            "portals.example.com");
    var svc = bundle.portals();
    var sessHeaders = new com.sun.net.httpserver.Headers();
    sessHeaders.set("Authorization", "Bearer " + sessionTok);
    assertEquals(
        ada.id(), svc.authenticateRaw(sessHeaders, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    var badPrefix = new com.sun.net.httpserver.Headers();
    badPrefix.set("Authorization", "Basic abc");
    assertThrows(
        ApiException.class,
        () -> svc.authenticateRaw(badPrefix, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    var badTok = new com.sun.net.httpserver.Headers();
    badTok.set("Authorization", "Bearer unknown_tok");
    assertThrows(
        ApiException.class,
        () -> svc.authenticateRaw(badTok, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    var ghost = stores.fdes().add("ghost", "Ghost", "ghost@acme.dev", "member");
    var ghostToken = new TokenStore(db).create("ghost-tok", "member", ghost.id(), null).token();
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", ghost.id());
    var ghostHeaders = new com.sun.net.httpserver.Headers();
    ghostHeaders.set("Authorization", "Bearer " + ghostToken);
    assertThrows(
        ApiException.class,
        () -> svc.authenticateRaw(ghostHeaders, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    assertThrows(
        ApiException.class,
        () ->
            svc.authenticateRaw(
                new com.sun.net.httpserver.Headers(), threadId, 3000, Gate.MEMBERSHIP_WRITES));
    var badCookie = new com.sun.net.httpserver.Headers();
    badCookie.set("Cookie", "sail_portal=invalid.sig");
    assertThrows(
        ApiException.class,
        () -> svc.authenticateRaw(badCookie, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    var revokedIssued = tokens.mint(ada.id(), threadId, 3000, "revokedhash");
    var revokedCookie = new com.sun.net.httpserver.Headers();
    revokedCookie.set("Cookie", "sail_portal=" + revokedIssued.token());
    assertThrows(
        ApiException.class,
        () -> svc.authenticateRaw(revokedCookie, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    assertThrows(
        ApiException.class,
        () -> svc.mintSubdomainSession(new com.sun.net.httpserver.Headers(), threadId, 3000));
    bundle.closePool();
  }

  @Test
  void portalTcpDoorHandlesStalePoolRetryNon101WsHead204EofStreamAndErrors() throws Exception {
    var attempt = new AtomicInteger();
    PortalDialer scriptedDialer =
        (container, port) -> {
          var n = attempt.incrementAndGet();
          return new PortalDialer.Connection() {
            private final java.io.ByteArrayOutputStream reqBuf =
                new java.io.ByteArrayOutputStream();
            private boolean closed;

            @Override
            public InputStream input() {
              var req = reqBuf.toString(StandardCharsets.ISO_8859_1);
              if (n == 1) {
                return new java.io.ByteArrayInputStream(
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n\r\nok"
                        .getBytes(StandardCharsets.ISO_8859_1));
              }
              if (req.contains("/non101")) {
                return new java.io.ByteArrayInputStream(
                    "HTTP/1.1 400 Bad Request\r\nContent-Length: 3\r\n\r\nerr"
                        .getBytes(StandardCharsets.ISO_8859_1));
              }
              if (req.contains("/nocontent")) {
                return new java.io.ByteArrayInputStream(
                    "HTTP/1.1 204 No Content\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1));
              }
              if (req.contains("/zero")) {
                return new java.io.ByteArrayInputStream(
                    "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1));
              }
              if (req.contains("/eof")) {
                return new java.io.ByteArrayInputStream(
                    "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nstreamed"
                        .getBytes(StandardCharsets.ISO_8859_1));
              }
              if (req.contains("/slow")) {
                return new InputStream() {
                  @Override
                  public int read() throws IOException {
                    try {
                      Thread.sleep(500);
                    } catch (InterruptedException e) {
                      throw new IOException("interrupted");
                    }
                    throw new IOException("timeout closed");
                  }
                };
              }
              return new java.io.ByteArrayInputStream(
                  "HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\nretried"
                      .getBytes(StandardCharsets.ISO_8859_1));
            }

            @Override
            public OutputStream output() {
              return new OutputStream() {
                @Override
                public void write(int b) throws IOException {
                  if (n == 1 && reqBuf.size() > 0 && reqBuf.toString().contains("/retry")) {
                    throw new IOException("stale socket");
                  }
                  reqBuf.write(b);
                }

                @Override
                public void write(byte[] b, int off, int len) throws IOException {
                  var s = new String(b, off, len, StandardCharsets.ISO_8859_1);
                  if (n == 1 && s.contains("/retry")) {
                    throw new IOException("stale socket");
                  }
                  reqBuf.write(b, off, len);
                }
              };
            }

            @Override
            public boolean isPoolable() {
              return !closed && n == 1;
            }

            @Override
            public void close() {
              closed = true;
            }
          };
        };

    var turns = new RecordingTurns();
    turns.stores = stores;
    var roles = new RoleRule(() -> "ada", stores.fdes());
    var tokens = PortalTokens.derivedFrom(IntegrationSecrets.at(tempDir.resolve("s2.key")), clock);
    var pool = new PortalConnectionPool(scriptedDialer, clock);
    var svc =
        new PortalService(
            stores,
            turns,
            new ai.singlr.sail.engine.IncusDocumentBackend(new ScriptedShellExecutor()),
            tokens,
            new PortalProxy(pool, PortalProxy.MAX_REQUEST_BODY_BYTES, Duration.ofMillis(100)),
            roles,
            "portals.example.com");

    try (var door =
        new PortalTcpDoor(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
            svc,
            pool,
            "portals.example.com",
            List.of("https://sail.example.com"),
            new RateLimitGate(),
            Duration.ofMillis(80))) {
      door.start();
      var p = door.port();
      var prefix = "/v1/threads/" + threadId + "/portals/3000";

      // Seed pool with n=1, then hit stale write failure on /retry -> transparently retries!
      assertTrue(
          rawExchange(
                  p,
                  "GET "
                      + prefix
                      + "/ok HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\n\r\n")
              .contains("ok"));
      assertTrue(
          rawExchange(
                  p,
                  "GET "
                      + prefix
                      + "/retry HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\n\r\n")
              .contains("retried"));

      // Non-101 WS upstream response, 204, zero-length, EOF stream
      assertTrue(
          rawExchange(
                  p,
                  "GET "
                      + prefix
                      + "/non101 HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: abc\r\nSec-WebSocket-Version: 13\r\n\r\n")
              .startsWith("HTTP/1.1 400"));
      // Pre-auth huge Content-Length is rejected 401 BEFORE buffering any body bytes!
      assertTrue(
          rawExchange(
                  p,
                  "POST "
                      + prefix
                      + "/ok HTTP/1.1\r\nHost: localhost\r\nContent-Length: 10000000\r\n\r\n")
              .startsWith("HTTP/1.1 401"));
      // 204 emits NO Content-Length header (RFC 9110 §8.6)
      var noContentResp =
          rawExchange(
              p,
              "GET "
                  + prefix
                  + "/nocontent HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                  + adaToken
                  + "\r\n\r\n");
      assertTrue(noContentResp.startsWith("HTTP/1.1 204"));
      assertFalse(noContentResp.toLowerCase().contains("content-length:"));
      assertTrue(
          rawExchange(
                  p,
                  "GET "
                      + prefix
                      + "/zero HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\n\r\n")
              .startsWith("HTTP/1.1 200"));
      assertTrue(
          rawExchange(
                  p,
                  "GET "
                      + prefix
                      + "/eof HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\n\r\n")
              .contains("streamed"));

      // Error translations: 400 (bad method), 401 (no auth), 404 (missing thread), 409 (stopped
      // computer), slow timeout
      assertTrue(rawExchange(p, "BAD\r\n\r\n").startsWith("HTTP/1.1 400"));
      assertTrue(
          rawExchange(p, "GET " + prefix + "/ok HTTP/1.1\r\nHost: localhost\r\n\r\n")
              .startsWith("HTTP/1.1 401"));
      assertTrue(
          rawExchange(
                  p,
                  "GET /v1/threads/0195b6c0-0000-7000-8000-000000000099/portals/3000/ok HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\n\r\n")
              .startsWith("HTTP/1.1 404"));
      rawExchange(
          p,
          "GET "
              + prefix
              + "/slow HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
              + adaToken
              + "\r\n\r\n");

      // Stopped computer -> 409 Conflict
      db.execute("UPDATE thread_computers SET state = 'stopped' WHERE thread_id = ?1", threadId);
      assertTrue(
          rawExchange(
                  p,
                  "GET "
                      + prefix
                      + "/ok HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                      + adaToken
                      + "\r\n\r\n")
              .startsWith("HTTP/1.1 409"));
      // Empty socket close -> no exception
      try (var empty = new Socket(InetAddress.getLoopbackAddress(), p)) {
        empty.shutdownOutput();
        empty.getInputStream().read();
      }
      // writeErrorQuietly on already-closed socket handles IOException cleanly
      var closedSock = new Socket();
      closedSock.close();
      PortalRawResponses.writeErrorQuietly(closedSock, 500, null);
    } finally {
      pool.close();
    }
  }

  @Test
  void portalProxyPoolReuseStaleRetryAndSubdomainMetadata() throws Exception {
    var dialCount = new AtomicInteger();
    var evictions = new java.util.concurrent.CopyOnWriteArrayList<String>();
    try (var upstream = new ServerSocket(0, 16, InetAddress.getLoopbackAddress())) {
      var upstreamPort = upstream.getLocalPort();
      var acceptLoop =
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      // First connection serves one response, then closes immediately on next read
                      // (simulating stale keep-alive eviction)
                      try (var s1 = upstream.accept()) {
                        var in = new BufferedInputStream(s1.getInputStream());
                        PortalRawHttp.readHead(in);
                        s1.getOutputStream()
                            .write(
                                "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nfirst"
                                    .getBytes(StandardCharsets.ISO_8859_1));
                        s1.getOutputStream().flush();
                        in.read();
                      }
                      // Second connection serves the retried request cleanly
                      try (var s2 = upstream.accept()) {
                        var in = new BufferedInputStream(s2.getInputStream());
                        PortalRawHttp.readHead(in);
                        s2.getOutputStream()
                            .write(
                                "HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nretried"
                                    .getBytes(StandardCharsets.ISO_8859_1));
                        s2.getOutputStream().flush();
                      }
                    } catch (IOException ignored) {
                      return;
                    }
                  });
      var poolableDialer =
          new PortalDialer() {
            @Override
            public void evict(String containerName) {
              evictions.add(containerName);
            }

            @Override
            public Connection dial(String containerName, int port) throws IOException {
              dialCount.incrementAndGet();
              var s = new Socket(InetAddress.getLoopbackAddress(), upstreamPort);
              var in = s.getInputStream();
              var out = s.getOutputStream();
              return new Connection() {
                @Override
                public InputStream input() {
                  return in;
                }

                @Override
                public OutputStream output() {
                  return out;
                }

                @Override
                public boolean isPoolable() {
                  return true;
                }

                @Override
                public void close() throws IOException {
                  s.close();
                }
              };
            }
          };
      DocumentBackend docs =
          new DocumentBackend() {
            @Override
            public List<ListeningPort> listListeningPorts(String containerName) {
              return List.of(new ListeningPort(3000, "node"));
            }

            @Override
            public List<WorkspaceFile> listWorkspaceFiles(String c, int d, int f) {
              return List.of();
            }

            @Override
            public FileRead readCurrentFile(String c, String p, int m) {
              return new FileRead.Missing();
            }

            @Override
            public FileRead readGitHeadFile(String c, String p, int m) {
              return new FileRead.Missing();
            }

            @Override
            public FileRead readSnapshotFile(String c, String s, String p, int m) {
              return new FileRead.Missing();
            }

            @Override
            public Optional<String> gitHead(String c) {
              return Optional.empty();
            }
          };
      var roles = new RoleRule(() -> "ada", stores.fdes());
      var tokens =
          PortalTokens.derivedFrom(IntegrationSecrets.at(tempDir.resolve("api.key")), clock);
      var bundle =
          PortalsAndDocs.of(
              stores,
              new RecordingTurns(),
              docs,
              poolableDialer,
              new SnapshotManager(new ScriptedShellExecutor()),
              roles,
              tokens,
              "portals.example.com");
      var auth =
          new SessionAwareAuth(
              new ai.singlr.sail.store.AuthSessionStore(db),
              roles,
              new TokenAuth(new TokenStore(db), roles));
      var connectors = SailApiServer.Connectors.open(stores);
      var artifactsService =
          new ArtifactsService(
              stores,
              MessagingRouter.Turns.none(stores),
              docs,
              new ai.singlr.sail.store.ArtifactStore(
                  db, new ai.singlr.sail.store.BlobStore(db), stores.streamLog(), stores.clock()),
              new ai.singlr.sail.connector.ConnectorRouter(
                  connectors.store(), connectors.oauthApps(), connectors.oauthClient()));
      var router =
          new PortalsAndDocsRouter(
              bundle, artifactsService, stores.fdes(), auth, new RateLimitGate(), ex -> {});
      var server =
          com.sun.net.httpserver.HttpServer.create(
              new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
      server.createContext("/", router);
      server.start();
      try {
        var port = server.getAddress().getPort();
        var listResp =
            rawExchange(
                port,
                "GET /v1/threads/"
                    + threadId
                    + "/portals HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer "
                    + adaToken
                    + "\r\nConnection: close\r\n\r\n");
        assertTrue(listResp.startsWith("HTTP/1.1 200"), listResp);
        assertTrue(listResp.contains("subdomain_url"), listResp);
        assertTrue(listResp.contains(".portals.example.com/"), listResp);

        var sessResp =
            rawExchange(
                port,
                "POST /v1/threads/"
                    + threadId
                    + "/portals/3000:session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer "
                    + adaToken
                    + "\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}");
        assertTrue(sessResp.startsWith("HTTP/1.1 200"), sessResp);
        assertTrue(sessResp.contains("subdomain_url"), sessResp);

        // First proxy call populates the keep-alive pool; second reuses stale socket and retries
        var r1 =
            rawExchange(
                port,
                "GET /v1/threads/"
                    + threadId
                    + "/portals/3000/first HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer "
                    + adaToken
                    + "\r\nConnection: close\r\n\r\n");
        assertTrue(r1.startsWith("HTTP/1.1 200") && r1.contains("first"), r1);

        var r2 =
            rawExchange(
                port,
                "GET /v1/threads/"
                    + threadId
                    + "/portals/3000/retry HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer "
                    + adaToken
                    + "\r\nConnection: close\r\n\r\n");
        assertTrue(r2.startsWith("HTTP/1.1 200") && r2.contains("retried"), r2);
        assertEquals(2, dialCount.get());
        // Emit a real MessagingObjects.computerObject payload (which omits project/workspace!)
        // and verify PortalsAndDocs.onStreamEvent resolves the container and evicts both pool &
        // dialer!
        var realComputerPayload =
            ai.singlr.sail.config.YamlUtil.dumpJson(
                ai.singlr.sail.store.MessagingObjects.computerObject(
                    new ThreadStore.Computer(
                        "acme",
                        "ws1",
                        ai.singlr.sail.store.ComputerStore.State.STOPPED,
                        null,
                        Instant.EPOCH,
                        false,
                        null,
                        null,
                        null,
                        null,
                        0,
                        false)));
        assertFalse(realComputerPayload.contains("\"project\""));
        bundle.evictContainer("acme-ws1");
        bundle.evictContainer(null);
        bundle.onStreamEvent(null);
        evictions.clear();
        bundle.onStreamEvent(
            new ai.singlr.sail.store.StreamLog.Event(
                1L,
                "ch-1",
                threadId,
                null,
                ai.singlr.sail.store.StreamLog.EventType.COMPUTER_CHANGED,
                realComputerPayload,
                Instant.EPOCH));
        assertTrue(
            evictions.contains("acme-ws1"),
            "COMPUTER_CHANGED must evict container even though payload omits project/workspace");
        // Also verify eviction after thread_computers row is deleted (via remembered mapping)
        bundle.portals().requireRunningContainer(ada.id(), threadId);
        db.execute("DELETE FROM thread_computers WHERE thread_id = ?1", threadId);
        evictions.clear();
        bundle.onStreamEvent(
            new ai.singlr.sail.store.StreamLog.Event(
                2L,
                "ch-1",
                threadId,
                null,
                ai.singlr.sail.store.StreamLog.EventType.COMPUTER_CHANGED,
                realComputerPayload,
                Instant.EPOCH));
        assertTrue(
            evictions.contains("acme-ws1"),
            "COMPUTER_CHANGED after row deletion must still evict remembered container");
        bundle.closePool();
        acceptLoop.join(2000);
      } finally {
        server.stop(0);
      }
    }
  }

  @Test
  void framingSmugglingEvictionWsAcceptAndRateLimitHardening() throws Exception {
    // 1. Bare CR rejected in PortalWire.readHeaderLine; EOF after 100 Continue throws ApiException
    assertThrows(
        ApiException.class,
        () ->
            PortalWire.readHeaderLine(
                new java.io.ByteArrayInputStream(
                    "Content-Length: 5\r0\r\n".getBytes(StandardCharsets.ISO_8859_1))));
    assertThrows(
        ApiException.class,
        () ->
            PortalWire.readRawResponseHead(
                new com.sun.net.httpserver.Headers(),
                new java.io.ByteArrayInputStream(
                    "HTTP/1.1 100 Continue\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1)),
                threadId,
                3000,
                false,
                false));
    assertThrows(
        ApiException.class,
        () -> PortalWire.rethrowOrTranslate(new PortalWire.UpstreamClosedException()));
    var ioErr = new IOException("boom");
    assertEquals(ioErr, PortalWire.rethrowOrTranslate(ioErr));
    // Chunked body truncation at empty stream and truncated trailers
    var emptyChunkHead =
        PortalRawHttp.readHead(
            new java.io.ByteArrayInputStream(
                "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"
                    .getBytes(StandardCharsets.ISO_8859_1)));
    assertThrows(
        IOException.class,
        () ->
            PortalStreams.readBoundedBody(
                new java.io.ByteArrayInputStream(new byte[0]), emptyChunkHead.headers(), 100));
    assertThrows(
        IOException.class,
        () ->
            PortalStreams.readBoundedBody(
                new java.io.ByteArrayInputStream(
                    "0\r\nX-T: 1".getBytes(StandardCharsets.ISO_8859_1)),
                emptyChunkHead.headers(),
                100));
    // Retry failure path in PortalConnectionPool.executeWithRetry
    var retryPool =
        new PortalConnectionPool(
            (c, pt) ->
                new PortalDialer.Connection() {
                  @Override
                  public InputStream input() {
                    return new java.io.ByteArrayInputStream(new byte[0]);
                  }

                  @Override
                  public OutputStream output() {
                    return new java.io.ByteArrayOutputStream();
                  }

                  @Override
                  public boolean isPoolable() {
                    return true;
                  }

                  @Override
                  public void close() {}
                },
            clock);
    retryPool.release("c1", 3000, retryPool.dialFresh("c1", 3000));
    assertThrows(
        IOException.class,
        () ->
            retryPool.executeWithRetry(
                "c1",
                3000,
                true,
                () -> false,
                p -> {
                  throw new IOException("both failed");
                }));
    retryPool.close();

    // 2. Conflicting Content-Length, truncated headers, CL+TE, non-chunked TE
    assertThrows(
        ApiException.class,
        () ->
            PortalWire.readRawResponseHead(
                new com.sun.net.httpserver.Headers(),
                new java.io.ByteArrayInputStream(
                    "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nContent-Length: 6\r\n\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1)),
                threadId,
                3000,
                false,
                false));
    assertThrows(
        ApiException.class,
        () ->
            PortalWire.readRawResponseHead(
                new com.sun.net.httpserver.Headers(),
                new java.io.ByteArrayInputStream(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1)),
                threadId,
                3000,
                false,
                false));
    assertThrows(
        ApiException.class,
        () ->
            PortalWire.readRawResponseHead(
                new com.sun.net.httpserver.Headers(),
                new java.io.ByteArrayInputStream(
                    "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                        .getBytes(StandardCharsets.ISO_8859_1)),
                threadId,
                3000,
                false,
                true));
    var clTeHead =
        PortalWire.readRawResponseHead(
            new com.sun.net.httpserver.Headers(),
            new java.io.ByteArrayInputStream(
                "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\nBad Name: 1\r\n\r\n"
                    .getBytes(StandardCharsets.ISO_8859_1)),
            threadId,
            3000,
            false,
            false);
    assertTrue(clTeHead.closeRequested());
    assertTrue(clTeHead.chunked());
    var gzipTeHead =
        PortalWire.readRawResponseHead(
            new com.sun.net.httpserver.Headers(),
            new java.io.ByteArrayInputStream(
                "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\nContent-Length: 5\r\n\r\n"
                    .getBytes(StandardCharsets.ISO_8859_1)),
            threadId,
            3000,
            false,
            false);
    assertTrue(gzipTeHead.closeRequested());
    assertEquals(-1L, gzipTeHead.contentLength());

    // 3. PortalUpgradeHeaders RFC 6455 Sec-WebSocket-Accept verification
    var okResp = new com.sun.net.httpserver.Headers();
    okResp.set("Upgrade", "websocket");
    okResp.set("Connection", "Upgrade");
    okResp.set("Sec-WebSocket-Accept", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    assertTrue(PortalUpgradeHeaders.isValidUpgradeResponse("dGhlIHNhbXBsZSBub25jZQ==", okResp));
    assertFalse(PortalUpgradeHeaders.isValidUpgradeResponse(null, okResp));
    assertFalse(PortalUpgradeHeaders.isValidUpgradeResponse("wrong-key", okResp));
    var badResp = new com.sun.net.httpserver.Headers();
    badResp.set("Upgrade", "h2c");
    assertFalse(PortalUpgradeHeaders.isValidUpgradeResponse("dGhlIHNhbXBsZSBub25jZQ==", badResp));
    var badUpgReq = new com.sun.net.httpserver.Headers();
    badUpgReq.add("Bad Key", "v");
    badUpgReq.add("Sec-WebSocket-Key", "abc");
    var sanitized = PortalUpgradeHeaders.sanitizeUpgradeRequest(badUpgReq, 3000);
    assertTrue(sanitized.keySet().stream().anyMatch(k -> k.equalsIgnoreCase("Sec-WebSocket-Key")));
    assertFalse(sanitized.containsKey("Bad Key"));

    // 4. Duplicate Authorization header rejected on raw auth & subdomain session
    var roles = new RoleRule(() -> "ada", stores.fdes());
    var tokens = PortalTokens.derivedFrom(IntegrationSecrets.at(tempDir.resolve("h.key")), clock);
    var pool =
        new PortalConnectionPool(
            (c, pt) -> {
              var out = new java.io.ByteArrayOutputStream();
              return new PortalDialer.Connection() {
                @Override
                public InputStream input() {
                  var req = out.toString(StandardCharsets.ISO_8859_1);
                  if (req.startsWith("HEAD ")) {
                    return new java.io.ByteArrayInputStream(
                        "HTTP/1.1 200 OK\r\nContent-Length: 42\r\n\r\n"
                            .getBytes(StandardCharsets.ISO_8859_1));
                  }
                  if (req.contains("/ws-closed")) {
                    return new java.io.ByteArrayInputStream(new byte[0]);
                  }
                  if (req.contains("/ws-io") || req.contains("/io-fail")) {
                    return new InputStream() {
                      @Override
                      public int read() throws IOException {
                        throw new IOException("upstream reset");
                      }
                    };
                  }
                  return new java.io.ByteArrayInputStream(
                      "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: invalid\r\n\r\n"
                          .getBytes(StandardCharsets.ISO_8859_1));
                }

                @Override
                public OutputStream output() {
                  return out;
                }

                @Override
                public void close() {}
              };
            },
            clock);
    var turns = new RecordingTurns();
    turns.stores = stores;
    var svc =
        new PortalService(
            stores,
            turns,
            new ai.singlr.sail.engine.IncusDocumentBackend(new ScriptedShellExecutor()),
            tokens,
            new PortalProxy(pool, PortalProxy.MAX_REQUEST_BODY_BYTES, Duration.ofMillis(100)),
            roles,
            "portals.example.com");
    var dupAuth = new com.sun.net.httpserver.Headers();
    dupAuth.add("Authorization", "Bearer " + adaToken);
    dupAuth.add("Authorization", "Bearer " + bobToken);
    assertThrows(
        ApiException.class,
        () -> svc.authenticateRaw(dupAuth, threadId, 3000, Gate.MEMBERSHIP_WRITES));
    assertThrows(ApiException.class, () -> svc.mintSubdomainSession(dupAuth, threadId, 3000));

    // 5. HEAD preserves Content-Length, negative CL -> 400, WS 0-byte close -> 500, WS/HTTP I/O
    // reset handled cleanly, truncated POST closes cleanly, invalid WS 101 accept -> 502,
    // RateLimitGate -> 429
    var tightGate = new RateLimitGate(RateLimiter.perMinute(7, 7));
    try (var door =
        new PortalTcpDoor(
            new InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
            svc,
            pool,
            "portals.example.com",
            List.of("https://sail.example.com"),
            tightGate,
            Duration.ofMillis(100))) {
      door.start();
      var p = door.port();
      var prefix = "/v1/threads/" + threadId + "/portals/3000";
      var negCl =
          rawExchange(
              p,
              "POST "
                  + prefix
                  + "/file HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                  + adaToken
                  + "\r\nContent-Length: -1\r\n\r\n");
      assertTrue(negCl.startsWith("HTTP/1.1 400"), negCl);
      try (var truncSock = new Socket(InetAddress.getLoopbackAddress(), p)) {
        truncSock.setSoTimeout(2000);
        truncSock
            .getOutputStream()
            .write(
                ("POST "
                        + prefix
                        + "/trunc HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                        + adaToken
                        + "\r\nContent-Length: 10\r\n\r\nabc")
                    .getBytes(StandardCharsets.ISO_8859_1));
        truncSock.shutdownOutput();
        truncSock.getInputStream().readAllBytes();
      }
      var wsClosed =
          rawExchange(
              p,
              "GET "
                  + prefix
                  + "/ws-closed HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                  + adaToken
                  + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n");
      assertTrue(wsClosed.startsWith("HTTP/1.1 500"), wsClosed);
      rawExchange(
          p,
          "GET "
              + prefix
              + "/ws-io HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
              + adaToken
              + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n");
      rawExchange(
          p,
          "GET "
              + prefix
              + "/io-fail HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
              + adaToken
              + "\r\n\r\n");
      var headResp =
          rawExchange(
              p,
              "HEAD "
                  + prefix
                  + "/file HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                  + adaToken
                  + "\r\n\r\n");
      assertTrue(headResp.startsWith("HTTP/1.1 200") && headResp.contains("Content-Length: 42"));
      var badWsResp =
          rawExchange(
              p,
              "GET "
                  + prefix
                  + "/ws HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                  + adaToken
                  + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n");
      assertTrue(badWsResp.startsWith("HTTP/1.1 502"), badWsResp);
      var rateLimited =
          rawExchange(
              p,
              "GET "
                  + prefix
                  + "/ok HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer "
                  + adaToken
                  + "\r\n\r\n");
      assertTrue(rateLimited.startsWith("HTTP/1.1 429"), rateLimited);
    } finally {
      pool.close();
    }
  }
}
