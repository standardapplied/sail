/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class PortalProxyTest {

  @TempDir Path tempDir;

  private HttpServer upstream;
  private int upstreamPort;
  private PortalsDocsBench bench;
  private AtomicReference<List<DocumentBackend.ListeningPort>> listeningPorts;
  private AtomicReference<Exception> portListError;
  private AtomicReference<String> lastHost;
  private AtomicReference<String> lastAuth;
  private AtomicReference<String> lastProxyAuth;
  private AtomicReference<String> lastForwarded;
  private AtomicReference<String> lastCookie;
  private AtomicReference<String> lastPathAndQuery;
  private AtomicReference<String> lastBody;
  private AtomicReference<PortalDialer> dialerOverride;

  @BeforeEach
  void setUp() throws Exception {
    listeningPorts =
        new AtomicReference<>(
            List.of(
                new DocumentBackend.ListeningPort(3000, "node"),
                new DocumentBackend.ListeningPort(8080, null)));
    portListError = new AtomicReference<>();
    lastHost = new AtomicReference<>();
    lastAuth = new AtomicReference<>();
    lastProxyAuth = new AtomicReference<>();
    lastForwarded = new AtomicReference<>();
    lastCookie = new AtomicReference<>();
    lastPathAndQuery = new AtomicReference<>();
    lastBody = new AtomicReference<>();
    dialerOverride = new AtomicReference<>();

    upstream = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    upstreamPort = upstream.getAddress().getPort();
    mountUpstreamRoutes();
    upstream.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    upstream.start();

    PortalDialer dialer =
        (container, port) -> {
          var custom = dialerOverride.get();
          if (custom != null) {
            return custom.dial(container, port);
          }
          var socket = new Socket("127.0.0.1", upstreamPort);
          return new PortalDialer.Connection() {
            @Override
            public InputStream input() {
              try {
                return socket.getInputStream();
              } catch (IOException e) {
                throw new RuntimeException(e);
              }
            }

            @Override
            public OutputStream output() {
              try {
                return socket.getOutputStream();
              } catch (IOException e) {
                throw new RuntimeException(e);
              }
            }

            @Override
            public void close() throws IOException {
              socket.close();
            }
          };
        };

    DocumentBackend backend =
        new DocumentBackend() {
          @Override
          public List<ListeningPort> listListeningPorts(String containerName)
              throws IOException, InterruptedException {
            var err = portListError.get();
            if (err instanceof IOException io) {
              throw io;
            }
            if (err instanceof InterruptedException ie) {
              throw ie;
            }
            return listeningPorts.get();
          }

          @Override
          public List<WorkspaceFile> listWorkspaceFiles(
              String containerName, int maxDepth, int maxFiles) {
            return List.of();
          }

          @Override
          public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public FileRead readSnapshotFile(
              String containerName, String snapshotName, String relativePath, int maxBytes) {
            return new FileRead.Missing();
          }

          @Override
          public Optional<String> gitHead(String containerName) {
            return Optional.empty();
          }
        };

    bench =
        new PortalsDocsBench(
            tempDir, backend, dialer, new ScriptedShellExecutor(), null, 1024, 1024);
    bench.setComputer("acme", "ws1", "running");
  }

  @AfterEach
  void tearDown() {
    if (bench != null) {
      bench.close();
    }
    if (upstream != null) {
      upstream.stop(0);
    }
  }

  private void mountUpstreamRoutes() {
    upstream.createContext(
        "/",
        exchange -> {
          var headers = exchange.getRequestHeaders();
          lastHost.set(headers.getFirst("Host"));
          lastAuth.set(headers.getFirst("Authorization"));
          lastProxyAuth.set(headers.getFirst("Proxy-Authorization"));
          lastForwarded.set(headers.getFirst("X-Forwarded-For"));
          lastCookie.set(headers.getFirst("Cookie"));
          var rawUri = exchange.getRequestURI();
          lastPathAndQuery.set(
              rawUri.getRawQuery() == null
                  ? rawUri.getRawPath()
                  : rawUri.getRawPath() + "?" + rawUri.getRawQuery());
          var reqBytes = exchange.getRequestBody().readAllBytes();
          lastBody.set(new String(reqBytes, StandardCharsets.UTF_8));
          var path = rawUri.getPath();
          if (path.equals("/redirect-abs")) {
            exchange
                .getResponseHeaders()
                .set("Location", "http://localhost:" + upstreamPort + "/welcome?ok=1");
            exchange.sendResponseHeaders(302, -1);
          } else if (path.equals("/redirect-rel")) {
            exchange.getResponseHeaders().set("Location", "/dashboard");
            exchange.sendResponseHeaders(302, -1);
          } else if (path.equals("/set-cookie")) {
            exchange
                .getResponseHeaders()
                .add(
                    "Set-Cookie",
                    "app_sid=abc; Domain=.evil.test; Path=/; HttpOnly; SameSite=Strict");
            var bytes = "cookie-set".getBytes(StandardCharsets.UTF_8);
            exchange.sendResponseHeaders(200, bytes.length);
            try (var out = exchange.getResponseBody()) {
              out.write(bytes);
            }
          } else if (path.equals("/chunked")) {
            exchange.sendResponseHeaders(200, 0);
            try (var out = exchange.getResponseBody()) {
              out.write("chunk-one-".getBytes(StandardCharsets.UTF_8));
              out.flush();
              out.write("chunk-two".getBytes(StandardCharsets.UTF_8));
            }
          } else if (path.equals("/empty")) {
            exchange.sendResponseHeaders(204, -1);
          } else if ("HEAD".equals(exchange.getRequestMethod())) {
            exchange.sendResponseHeaders(200, -1);
          } else {
            var bytes = ("ok:" + lastPathAndQuery.get()).getBytes(StandardCharsets.UTF_8);
            exchange.getResponseHeaders().set("Content-Type", "text/plain");
            exchange.sendResponseHeaders(200, bytes.length);
            try (var out = exchange.getResponseBody()) {
              out.write(bytes);
            }
          }
          exchange.close();
        });
  }

  @Test
  void listsAutoDetectedPortalsForOwnerAndRefusesNonOwnersAndStoppedComputer() throws Exception {
    var ok =
        bench.send(
            "GET", "/v1/threads/" + bench.threadId + "/portals", bench.ownerToken, null, null);
    assertEquals(200, ok.statusCode());
    assertNotNull(ok.headers().firstValue("Seq").orElse(null));
    var body = PortalsDocsBench.json(ok);
    @SuppressWarnings("unchecked")
    var portals = (List<Map<String, Object>>) body.get("portals");
    assertEquals(2, portals.size());
    assertEquals(3000, portals.getFirst().get("port"));
    assertEquals("node", portals.getFirst().get("process"));
    assertEquals("/v1/threads/" + bench.threadId + "/portals/3000/", portals.getFirst().get("url"));
    assertFalse(portals.get(1).containsKey("process"));

    assertEquals(
        403,
        bench
            .send("GET", "/v1/threads/" + bench.threadId + "/portals", bench.adminToken, null, null)
            .statusCode(),
        "admin non-owner gets zero bypass");
    assertEquals(
        403,
        bench
            .send("GET", "/v1/threads/" + bench.threadId + "/portals", bench.otherToken, null, null)
            .statusCode());
    assertEquals(
        405,
        bench
            .send(
                "DELETE",
                "/v1/threads/" + bench.threadId + "/portals",
                bench.ownerToken,
                null,
                null)
            .statusCode());

    portListError.set(new IOException("ss failed"));
    assertEquals(
        500,
        bench
            .send("GET", "/v1/threads/" + bench.threadId + "/portals", bench.ownerToken, null, null)
            .statusCode());
    portListError.set(new InterruptedException("interrupted"));
    assertEquals(
        500,
        bench
            .send("GET", "/v1/threads/" + bench.threadId + "/portals", bench.ownerToken, null, null)
            .statusCode());
    portListError.set(null);
    assertEquals(
        404,
        bench
            .send(
                "GET",
                "/v1/threads/00000000-0000-0000-0000-000000000000/portals",
                bench.ownerToken,
                null,
                null)
            .statusCode());

    bench.setComputer("acme", "ws1", "stopped");
    assertEquals(
        409,
        bench
            .send("GET", "/v1/threads/" + bench.threadId + "/portals", bench.ownerToken, null, null)
            .statusCode());

    var threadFallback =
        bench.send("GET", "/v1/threads/" + bench.threadId, bench.ownerToken, null, null);
    assertEquals(
        200, threadFallback.statusCode(), "non-portal thread paths still hit MessagingRouter");
  }

  @Test
  void proxiesAndSanitizesRequestHeadersRedirectsCookiesAndSecurityHeaders() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/portals/" + upstreamPort;
    var res =
        bench.send(
            "POST",
            base + "/api/echo?x=1",
            bench.ownerToken,
            "sail_session=secret1; __Host-sail_session=secret2; sail_portal=secret3; app_pref=dark",
            "{\"hi\":1}",
            Map.of(
                "Proxy-Authorization", "Basic abc",
                "X-Forwarded-For", "1.2.3.4",
                "X-Forwarded-Proto", "https",
                "X-Custom", "kept"));

    assertEquals(200, res.statusCode());
    assertEquals("ok:/api/echo?x=1", res.body());
    assertEquals("localhost:" + upstreamPort, lastHost.get());
    assertNull(lastAuth.get());
    assertNull(lastProxyAuth.get());
    assertNull(lastForwarded.get());
    assertEquals("app_pref=dark", lastCookie.get());
    assertEquals("{\"hi\":1}", lastBody.get());
    assertEquals("no-referrer", res.headers().firstValue("Referrer-Policy").orElse(null));
    assertEquals("nosniff", res.headers().firstValue("X-Content-Type-Options").orElse(null));
    assertEquals(
        "frame-ancestors 'self'", res.headers().firstValue("Content-Security-Policy").orElse(null));

    var rootRes = bench.send("GET", base, bench.ownerToken, null, null);
    assertEquals(200, rootRes.statusCode());
    assertEquals("ok:/", rootRes.body());

    var absRedirect = bench.send("GET", base + "/redirect-abs", bench.ownerToken, null, null);
    assertEquals(302, absRedirect.statusCode());
    assertEquals(base + "/welcome?ok=1", absRedirect.headers().firstValue("Location").orElse(null));

    var relRedirect = bench.send("GET", base + "/redirect-rel", bench.ownerToken, null, null);
    assertEquals(302, relRedirect.statusCode());
    assertEquals(base + "/dashboard", relRedirect.headers().firstValue("Location").orElse(null));

    var cookieRes = bench.send("GET", base + "/set-cookie", bench.ownerToken, null, null);
    assertEquals(200, cookieRes.statusCode());
    var setCookie = cookieRes.headers().firstValue("Set-Cookie").orElseThrow();
    assertFalse(setCookie.toLowerCase().contains("domain="));
    assertTrue(setCookie.contains("Path=" + base));
    assertFalse(setCookie.contains("Path=" + base + "/"));
    assertTrue(setCookie.contains("HttpOnly"));
    assertTrue(setCookie.contains("SameSite=Strict"));

    var chunkedRes = bench.send("GET", base + "/chunked", bench.ownerToken, null, null);
    assertEquals(200, chunkedRes.statusCode());
    assertEquals("chunk-one-chunk-two", chunkedRes.body());

    assertEquals(
        204, bench.send("GET", base + "/empty", bench.ownerToken, null, null).statusCode());
    assertEquals(
        200, bench.send("HEAD", base + "/head", bench.ownerToken, null, null).statusCode());
  }

  @Test
  void enforcesOwnerOnlyPrivilegedPortRefusalAndRequestBodyCap() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/portals/" + upstreamPort;
    assertEquals(401, bench.send("GET", base + "/a", null, null, null).statusCode());
    assertEquals(403, bench.send("GET", base + "/a", bench.adminToken, null, null).statusCode());
    assertEquals(403, bench.send("GET", base + "/a", bench.otherToken, null, null).statusCode());

    assertEquals(
        422,
        bench
            .send(
                "GET",
                "/v1/threads/" + bench.threadId + "/portals/22/a",
                bench.ownerToken,
                null,
                null)
            .statusCode());
    assertEquals(
        422,
        bench
            .send(
                "GET",
                "/v1/threads/" + bench.threadId + "/portals/53/a",
                bench.ownerToken,
                null,
                null)
            .statusCode());
    assertEquals(
        422,
        bench
            .send(
                "POST",
                "/v1/threads/" + bench.threadId + "/portals/2375:session",
                bench.ownerToken,
                null,
                "{}")
            .statusCode());

    assertEquals(
        413,
        bench
            .send("POST", base + "/upload", bench.ownerToken, null, "x".repeat(2000))
            .statusCode());
  }

  @Test
  void authenticatesViaScopedPortalCookieAndRejectsExpiryWrongScopeOrRevocation() throws Exception {
    var sessionPath = "/v1/threads/" + bench.threadId + "/portals/" + upstreamPort + ":session";
    assertEquals(403, bench.send("POST", sessionPath, bench.adminToken, null, "{}").statusCode());
    assertEquals(
        403, bench.send("POST", sessionPath, bench.ownerViewerToken, null, "{}").statusCode());

    var minted = bench.send("POST", sessionPath, bench.ownerSession, null, "{}");
    assertEquals(200, minted.statusCode());
    assertNotNull(minted.headers().firstValue("Seq").orElse(null));
    var setCookie = minted.headers().firstValue("Set-Cookie").orElseThrow();
    var body = PortalsDocsBench.json(minted);
    var cookieValue = (String) body.get("cookie_value");
    assertEquals("sail_portal", body.get("cookie_name"));
    assertEquals(
        "/v1/threads/" + bench.threadId + "/portals/" + upstreamPort + "/", body.get("url"));
    assertEquals(
        "sail_portal="
            + cookieValue
            + "; Path=/v1/threads/"
            + bench.threadId
            + "/portals/"
            + upstreamPort
            + "; HttpOnly; SameSite=Lax; Max-Age=900",
        setCookie);

    var base = "/v1/threads/" + bench.threadId + "/portals/" + upstreamPort;
    var viaCookie = bench.send("GET", base + "/hello", null, "sail_portal=" + cookieValue, null);
    assertEquals(200, viaCookie.statusCode());
    assertEquals("ok:/hello", viaCookie.body());
    assertNull(lastCookie.get(), "sail_portal cookie is stripped before upstream");

    var wrongPort =
        bench.send(
            "GET",
            "/v1/threads/"
                + bench.threadId
                + "/portals/"
                + (upstreamPort == 3000 ? 3001 : 3000)
                + "/hi",
            null,
            "sail_portal=" + cookieValue,
            null);
    assertEquals(401, wrongPort.statusCode());
    assertEquals(
        401,
        bench
            .send("GET", base + "/hello", null, "sail_portal=" + cookieValue + "x", null)
            .statusCode());

    new AuthSessionStore(bench.db).revoke(bench.ownerSession);
    assertEquals(
        401,
        bench.send("GET", base + "/hello", null, "sail_portal=" + cookieValue, null).statusCode(),
        "revoked session invalidates portal cookie immediately");

    var tokenMinted = bench.send("POST", sessionPath, bench.ownerToken, null, "{}");
    var tokenCookie = (String) PortalsDocsBench.json(tokenMinted).get("cookie_value");
    assertEquals(
        200,
        bench.send("GET", base + "/tok", null, "sail_portal=" + tokenCookie, null).statusCode());

    bench.clock.advance(Duration.ofMinutes(16));
    assertEquals(
        401,
        bench.send("GET", base + "/tok", null, "sail_portal=" + tokenCookie, null).statusCode(),
        "expired portal cookie is refused");

    var tokenMinted2 = bench.send("POST", sessionPath, bench.ownerToken, null, "{}");
    var tokenCookie2 = (String) PortalsDocsBench.json(tokenMinted2).get("cookie_value");
    bench.db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'ada'");
    assertEquals(
        401,
        bench.send("GET", base + "/tok", null, "sail_portal=" + tokenCookie2, null).statusCode(),
        "disabled FDE invalidates portal cookie immediately");
    bench.db.execute("UPDATE fdes SET status = 'active' WHERE handle = 'ada'");
    new TokenStore(bench.db).revoke("ada-tok");
    assertEquals(
        401,
        bench.send("GET", base + "/tok", null, "sail_portal=" + tokenCookie2, null).statusCode(),
        "revoked API token invalidates portal cookie immediately");
  }

  @Test
  void coversEdgeCasesInRawHttpProxyAndTokenParsing() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/portals/" + upstreamPort;
    dialerOverride.set(
        (c, p) ->
            fakeRawConnection("HTTP/1.0 200 OK\r\nX-Test: 1\r\nBadHeaderLine\r\n\r\nraw-eof"));
    var eofRes = bench.send("GET", base + "/eof", bench.ownerToken, null, null);
    assertEquals(200, eofRes.statusCode());
    assertEquals("raw-eof", eofRes.body());

    dialerOverride.set((c, p) -> fakeRawConnection(""));
    assertEquals(
        500, bench.send("GET", base + "/closed", bench.ownerToken, null, null).statusCode());

    dialerOverride.set((c, p) -> fakeRawConnection("BAD\r\n\r\n"));
    assertEquals(
        500, bench.send("GET", base + "/badstatus", bench.ownerToken, null, null).statusCode());

    dialerOverride.set((c, p) -> fakeRawConnection("HTTP/1.1 NaN OK\r\n\r\n"));
    assertEquals(
        500, bench.send("GET", base + "/nanstatus", bench.ownerToken, null, null).statusCode());

    dialerOverride.set(
        (c, p) -> fakeRawConnection("HTTP/1.1 200 OK\r\nContent-Length: nope\r\n\r\nfallback"));
    assertEquals(
        500, bench.send("GET", base + "/badcl", bench.ownerToken, null, null).statusCode());

    dialerOverride.set((c, p) -> fakeRawConnection("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"));
    assertEquals(200, bench.send("GET", base + "/zero", bench.ownerToken, null, null).statusCode());

    dialerOverride.set(
        (c, p) -> fakeRawConnection("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"));
    assertEquals(
        200, bench.send("GET", base + "/trunc-chunk", bench.ownerToken, null, null).statusCode());

    dialerOverride.set(
        (c, p) -> fakeRawConnection("HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\nshort"));
    assertThrows(
        IOException.class,
        () -> bench.send("GET", base + "/trunc-fixed", bench.ownerToken, null, null));

    var streamedBig =
        HttpRequest.newBuilder(
                URI.create("http://127.0.0.1:" + bench.server.port() + base + "/chunked-req"))
            .header("Authorization", "Bearer " + bench.ownerToken)
            .POST(
                HttpRequest.BodyPublishers.ofInputStream(
                    () ->
                        new ByteArrayInputStream(
                            "z".repeat(2000).getBytes(StandardCharsets.UTF_8))))
            .build();
    assertEquals(
        413, bench.http.send(streamedBig, HttpResponse.BodyHandlers.ofString()).statusCode());

    var key = "0123456789abcdef0123456789abcdef".getBytes(StandardCharsets.UTF_8);
    var testTokens = new PortalTokens(key, bench.clock);
    var b64 = Base64.getUrlEncoder().withoutPadding();
    var badB64Payload = "!!!";
    var badB64Sig =
        b64.encodeToString(Secrets.hmacSha256(key, badB64Payload.getBytes(StandardCharsets.UTF_8)));
    assertEquals(Optional.empty(), testTokens.verify(badB64Payload + "." + badB64Sig, "t1", 3000));
    var shortParts = b64.encodeToString("only|two".getBytes(StandardCharsets.UTF_8));
    var shortSig =
        b64.encodeToString(Secrets.hmacSha256(key, shortParts.getBytes(StandardCharsets.UTF_8)));
    assertEquals(Optional.empty(), testTokens.verify(shortParts + "." + shortSig, "t1", 3000));
    var badNum = b64.encodeToString("p|t1|notaport|h|9999999999".getBytes(StandardCharsets.UTF_8));
    var badNumSig =
        b64.encodeToString(Secrets.hmacSha256(key, badNum.getBytes(StandardCharsets.UTF_8)));
    assertEquals(Optional.empty(), testTokens.verify(badNum + "." + badNumSig, "t1", 3000));

    assertEquals(
        Optional.of("/v1/threads/t1/portals/80/"),
        PortalLocations.rewriteLocation("http://localhost", "t1", 80));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/80/?a=1"),
        PortalLocations.rewriteLocation("http://localhost?a=1", "t1", 80));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/443/app"),
        PortalLocations.rewriteLocation("https://127.0.0.1/app", "t1", 443));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/3000/already"),
        PortalLocations.rewriteLocation("/v1/threads/t1/portals/3000/already", "t1", 3000));
    assertEquals(
        Optional.of("https://external.example/ok"),
        PortalLocations.rewriteLocation("https://external.example/ok", "t1", 3000));
    assertEquals(
        Optional.empty(), PortalLocations.rewriteLocation("//external.example/ok", "t1", 3000));
    assertEquals("/other", PortalLocations.upstreamTarget(URI.create("/other"), "t1", 3000));
    assertEquals(
        "/foo",
        PortalLocations.upstreamTarget(URI.create("/v1/threads/t1/portals/3000foo"), "t1", 3000));

    var headers = new Headers();
    headers.add("Cookie", "; sail_portal=x; bare");
    headers.add("X-Safe", "ok");
    headers.add("X-Bad", "line1\r\n Evil: 1");
    var sanitized = PortalHeaders.sanitizeRequest(headers, "GET", 3000, 0);
    assertEquals(List.of("bare"), sanitized.get("Cookie"));
    assertEquals(List.of("ok"), sanitized.get("X-safe"));
    assertFalse(sanitized.containsKey("X-Bad"));

    var tokens = PortalTokens.random(bench.clock);
    assertEquals(Optional.empty(), tokens.verify("", "t1", 3000));
    assertEquals(Optional.empty(), tokens.verify("no-dot", "t1", 3000));
    assertEquals(Optional.empty(), tokens.verify("a.!!!", "t1", 3000));
    assertEquals(Optional.empty(), PortalTokens.extractCookie(null));
    assertEquals(Optional.empty(), PortalTokens.extractCookie(List.of("other=1")));
  }

  private static PortalDialer.Connection fakeRawConnection(String rawResponse) {
    var in = new ByteArrayInputStream(rawResponse.getBytes(StandardCharsets.ISO_8859_1));
    var out = new ByteArrayOutputStream();
    return new PortalDialer.Connection() {
      @Override
      public InputStream input() {
        return in;
      }

      @Override
      public OutputStream output() {
        return out;
      }

      @Override
      public void close() {}
    };
  }
}
