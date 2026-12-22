/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TrustedProxies;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.Sqlite;
import com.sun.net.httpserver.Headers;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicLong;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Verifies M1 public HTTPS hardening: native AASA serving ({@code GET} and {@code HEAD}), tiered
 * rate limiting with RFC 9110 {@code Retry-After}, trusted-proxy client IP and scheme extraction
 * (including multi-line headers), and {@code TicketResponse} {@code ws_url}.
 */
class PublicHttpsHardeningTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  @Test
  void servesAppleAppSiteAssociationWithJsonContentTypeAndNoRedirect(@TempDir Path tmp)
      throws Exception {
    try (var db = Sqlite.open(tmp.resolve("sail.db"));
        var server =
            new SailApiServer(
                "127.0.0.1",
                0,
                new TestOperations(),
                TestAuth.sessions(db),
                null,
                null,
                new RateLimitGate(),
                SailApiServer.PrivateNetwork.NONE,
                Optional.empty(),
                List.of("5PBCN46VSQ.sh.standardapplied.sail"))) {
      server.start();

      var res = get(server, "/.well-known/apple-app-site-association", Map.of());
      assertEquals(200, res.statusCode());
      assertEquals("application/json", res.headers().firstValue("Content-Type").orElseThrow());
      assertEquals("public, max-age=3600", res.headers().firstValue("Cache-Control").orElseThrow());
      var parsed = YamlUtil.parseMap(res.body());
      assertNull(parsed.get("schema_version"));
      var webcreds = (Map<?, ?>) parsed.get("webcredentials");
      assertEquals(List.of("5PBCN46VSQ.sh.standardapplied.sail"), webcreds.get("apps"));

      var headRes =
          CLIENT.send(
              HttpRequest.newBuilder(uri(server, "/.well-known/apple-app-site-association"))
                  .method("HEAD", HttpRequest.BodyPublishers.noBody())
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(200, headRes.statusCode());
      assertEquals("application/json", headRes.headers().firstValue("Content-Type").orElseThrow());
      assertEquals("", headRes.body());
      assertEquals(
          Integer.toString(res.body().length()),
          headRes.headers().firstValue("Content-Length").orElseThrow());

      assertEquals(405, post(server, "/.well-known/apple-app-site-association").statusCode());
      assertEquals(
          404, get(server, "/.well-known/apple-app-site-association/extra", Map.of()).statusCode());
      assertEquals(
          404,
          CLIENT
              .send(
                  HttpRequest.newBuilder(
                          uri(server, "/.well-known/apple-app-site-association/extra"))
                      .method("HEAD", HttpRequest.BodyPublishers.noBody())
                      .build(),
                  HttpResponse.BodyHandlers.ofString())
              .statusCode());
    }
  }

  @Test
  void emitsRetryAfterHeaderAndExtractsTrustedProxyClientIps(@TempDir Path tmp) throws Exception {
    var clockNanos = new AtomicLong(0L);
    var authLimiter = new RateLimiter(1, 30d / (60d * 1_000_000_000d), clockNanos::get);
    var publicLimiter = new RateLimiter(1, 120d / (60d * 1_000_000_000d), clockNanos::get);
    var defaultLimiter = new RateLimiter(10, 600d / (60d * 1_000_000_000d), clockNanos::get);
    var gate =
        new RateLimitGate(defaultLimiter, authLimiter, publicLimiter, TrustedProxies.loopback());

    try (var db = Sqlite.open(tmp.resolve("sail.db"));
        var server =
            new SailApiServer(
                "127.0.0.1",
                0,
                new TestOperations(),
                TestAuth.sessions(db),
                null,
                new WebauthnAuthHandler(null, null, TestAuth.sessions(db), null),
                gate,
                SailApiServer.PrivateNetwork.NONE,
                Optional.empty())) {
      server.start();

      // Client A behind trusted loopback proxy (spoofed left IP ignored; real rightmost IP used).
      var aHeaders = Map.of("X-Forwarded-For", "1.2.3.4, 203.0.113.10, 127.0.0.1");
      assertEquals(503, post(server, "/v1/auth/login/start", aHeaders).statusCode());
      var limitedA = post(server, "/v1/auth/login/start", aHeaders);
      assertEquals(429, limitedA.statusCode());
      assertEquals("2", limitedA.headers().firstValue("Retry-After").orElseThrow());

      // Client B behind the same loopback proxy gets an independent bucket.
      var bHeaders = Map.of("CF-Connecting-IP", "203.0.113.20");
      assertEquals(503, post(server, "/v1/auth/login/start", bHeaders).statusCode());

      // Public probes (/v1/health and AASA) share an isolated public bucket with Retry-After.
      var healthOk = get(server, "/v1/health", aHeaders);
      assertEquals(200, healthOk.statusCode());
      var healthLimited = get(server, "/v1/health", aHeaders);
      assertEquals(429, healthLimited.statusCode());
      assertNotNull(healthLimited.headers().firstValue("Retry-After").orElse(null));
      var aasaLimited = get(server, "/.well-known/apple-app-site-association", aHeaders);
      assertEquals(429, aasaLimited.statusCode());
      assertNotNull(aasaLimited.headers().firstValue("Retry-After").orElse(null));
    }

    // Raw-TCP pre-auth helper honors trusted proxy headers and returns positive retry-after.
    var loopback = new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 12345);
    assertEquals(0L, gate.tryAcquireAuthByAddress(loopback, "203.0.113.30", null));
    assertTrue(gate.tryAcquireAuthByAddress(loopback, "203.0.113.30", null) >= 1L);
    assertEquals(0L, gate.tryAcquireAuthByAddress(loopback, null, "203.0.113.31"));

    // Generic Result.Failure with RATE_LIMITED also carries Retry-After.
    var fallback =
        ApiResponse.error(
            new Result.Failure<>(ErrorCode.RATE_LIMITED, "limited", null, null, null));
    assertEquals("60", fallback.headers().get("Retry-After"));
  }

  @Test
  void portalTokensOnlyTrustForwardedProtoFromTrustedPeers() {
    var headers = new Headers();
    headers.add("Host", "sa.sail.standardapplied.com");
    headers.add("X-Forwarded-Proto", "http");

    var trustedLoopback = new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 44321);
    var untrustedPublic = new InetSocketAddress(InetAddress.ofLiteral("198.51.100.44"), 44321);

    // Trusted proxy saying http is respected.
    assertFalse(PortalTokens.isSecureRequest(headers, trustedLoopback, TrustedProxies.loopback()));
    // Untrusted external peer cannot spoof X-Forwarded-Proto: http to strip Secure cookie flag.
    assertTrue(PortalTokens.isSecureRequest(headers, untrustedPublic, TrustedProxies.loopback()));
    assertTrue(PortalTokens.isSecureRequest(headers, untrustedPublic, TrustedProxies.none()));

    // Multi-line / comma-separated X-Forwarded-Proto honors the rightmost proxy-appended value.
    var multiProto = new Headers();
    multiProto.add("Host", "localhost");
    multiProto.add("X-Forwarded-Proto", "http");
    multiProto.add("X-Forwarded-Proto", "https");
    assertTrue(
        PortalTokens.isSecureRequest(multiProto, trustedLoopback, TrustedProxies.loopback()));

    // Duplicate X-Forwarded-For / CF-Connecting-IP headers in RateLimitGate use rightmost XFF and
    // fail closed on duplicate CF-Connecting-IP.
    var dupGate =
        new RateLimitGate(
            new RateLimiter(1, 0d, () -> 0L),
            new RateLimiter(1, 0d, () -> 0L),
            new RateLimiter(1, 0d, () -> 0L),
            TrustedProxies.loopback());
    var dupXff1 = new Headers();
    dupXff1.add("X-Forwarded-For", "198.51.100.1");
    dupXff1.add("X-Forwarded-For", "203.0.113.77");
    var dupXff2 = new Headers();
    dupXff2.add("X-Forwarded-For", "198.51.100.2");
    dupXff2.add("X-Forwarded-For", "203.0.113.77");
    dupGate.requireByAddress(trustedLoopback, dupXff1);
    var rateErr =
        org.junit.jupiter.api.Assertions.assertThrows(
            ApiException.class, () -> dupGate.requireByAddress(trustedLoopback, dupXff2));
    assertEquals(429, rateErr.status());

    var dupCf = new Headers();
    dupCf.add("CF-Connecting-IP", "203.0.113.88");
    dupCf.add("CF-Connecting-IP", "203.0.113.89");
    dupGate.requireByAddress(trustedLoopback, dupCf);
    org.junit.jupiter.api.Assertions.assertThrows(
        ApiException.class, () -> dupGate.requireByAddress(trustedLoopback, dupCf));
  }

  @Test
  void terminalTicketsIncludeOptionalWsUrlWithoutBreakingDefaultShape() {
    var addr = new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 7444);
    TerminalTickets.Host fakeHost =
        (cred, action, target, workspace) -> new PtyMessage.Ticket("tok-123");

    var withoutWs = new TerminalTickets(fakeHost, addr);
    var plainMap = withoutWs.issue("c", Map.of("action", "open", "project", "demo")).toMap();
    assertEquals("tok-123", plainMap.get("ticket"));
    assertEquals("127.0.0.1:7444", plainMap.get("address"));
    assertFalse(plainMap.containsKey("ws_url"));

    var withWs =
        new TerminalTickets(fakeHost, addr, "wss://sa.sail.standardapplied.com/v1/terminal/ws");
    var issuedWs = withWs.issue("c", Map.of("action", "open", "project", "demo"));
    assertEquals("wss://sa.sail.standardapplied.com/v1/terminal/ws", issuedWs.wsUrl());
    var wsMap = issuedWs.toMap();
    assertEquals("wss://sa.sail.standardapplied.com/v1/terminal/ws", wsMap.get("ws_url"));

    var proxyGate = RateLimitGate.withTrustedProxies(TrustedProxies.loopback());
    assertEquals(TrustedProxies.loopback(), proxyGate.trustedProxies());
    var loopback = new InetSocketAddress(InetAddress.ofLiteral("127.0.0.1"), 12345);
    assertEquals(0L, proxyGate.tryAcquireTerminalWsByAddress(loopback, "203.0.113.99", null));
  }

  private static HttpResponse<String> get(
      SailApiServer server, String path, Map<String, String> headers) throws Exception {
    var builder = HttpRequest.newBuilder(uri(server, path)).GET();
    headers.forEach(builder::header);
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> post(SailApiServer server, String path) throws Exception {
    return post(server, path, Map.of());
  }

  private static HttpResponse<String> post(
      SailApiServer server, String path, Map<String, String> headers) throws Exception {
    var builder =
        HttpRequest.newBuilder(uri(server, path))
            .header("Content-Type", "application/json")
            .POST(HttpRequest.BodyPublishers.ofString("{}"));
    headers.forEach(builder::header);
    return CLIENT.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }

  private static URI uri(SailApiServer server, String path) {
    return URI.create("http://127.0.0.1:" + server.port() + path);
  }
}
