/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import com.sun.net.httpserver.Headers;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class PortalSecurityRegressionTest {

  @TempDir Path tempDir;

  private PortalsDocsBench bench;
  private AtomicReference<PortalDialer> dialer;
  private AtomicReference<String> lastRawRequest;

  @BeforeEach
  void setUp() throws Exception {
    lastRawRequest = new AtomicReference<>();
    dialer =
        new AtomicReference<>(
            (container, port) -> rawConn("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"));
    bench =
        new PortalsDocsBench(
            tempDir,
            RecordingTurns.emptyBackend(Optional.empty()),
            (container, port) -> dialer.get().dial(container, port),
            new ScriptedShellExecutor(),
            null,
            1024,
            1024,
            Duration.ofMillis(150),
            Duration.ofMillis(200),
            Duration.ofMillis(10),
            new RateLimitGate());
    bench.setComputer("acme", "ws1", "running");
  }

  @AfterEach
  void tearDown() {
    if (bench != null) {
      bench.close();
    }
  }

  @Test
  void rejectsViewerCredentialsDowngradedCookiesAndUnheldComputers() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/portals/3000";
    var sessionPath = base + ":session";

    assertEquals(
        403, bench.send("GET", base + "/a", bench.ownerViewerToken, null, null).statusCode());

    var minted = bench.send("POST", sessionPath, bench.ownerToken, null, "{}");
    var cookie = (String) PortalsDocsBench.json(minted).get("cookie_value");
    assertEquals(
        200, bench.send("GET", base + "/a", null, "sail_portal=" + cookie, null).statusCode());

    bench.db.execute("UPDATE fdes SET role = 'viewer' WHERE handle = 'ada'");
    assertEquals(
        403,
        bench.send("GET", base + "/a", null, "sail_portal=" + cookie, null).statusCode(),
        "downgraded-to-viewer FDE invalidates write-gated portal cookie");
    bench.db.execute("UPDATE fdes SET role = 'member' WHERE handle = 'ada'");

    bench.turns.holds = false;
    assertEquals(409, bench.send("GET", base + "/a", bench.ownerToken, null, null).statusCode());
    assertEquals(
        409,
        bench
            .send("GET", "/v1/threads/" + bench.threadId + "/portals", bench.ownerToken, null, null)
            .statusCode());
    bench.turns.holds = true;

    bench.setComputer(bench.adminThreadId, "acme", "ws-admin", "running");
    var adminBase = "/v1/threads/" + bench.adminThreadId + "/portals/3000";
    var cliSession = bench.send("POST", adminBase + ":session", bench.hostCliToken, null, "{}");
    assertEquals(200, cliSession.statusCode());
    var cliCookie = (String) PortalsDocsBench.json(cliSession).get("cookie_value");
    assertEquals(
        200,
        bench.send("GET", adminBase + "/cli", null, "sail_portal=" + cliCookie, null).statusCode(),
        "host CLI token works with portal session cookies");

    var sessMinted = bench.send("POST", sessionPath, bench.ownerSession, null, "{}");
    var sessCookie = (String) PortalsDocsBench.json(sessMinted).get("cookie_value");
    bench.db.execute("UPDATE sessions SET fde_id = (SELECT id FROM fdes WHERE handle = 'bob')");
    assertEquals(
        401,
        bench.send("GET", base + "/a", null, "sail_portal=" + sessCookie, null).statusCode(),
        "session reassigned to different person is rejected");
  }

  @Test
  void blocksSetCookieOverwriteAndLocationEscapesAndEmitsSecureCookieOverHttps() throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/portals/3000";
    var sessionPath = base + ":session";

    var httpsSession =
        bench.send(
            "POST",
            sessionPath,
            bench.ownerToken,
            null,
            "{}",
            Map.of("X-Forwarded-Proto", "https"));
    assertEquals(200, httpsSession.statusCode());
    var httpsCookie = httpsSession.headers().firstValue("Set-Cookie").orElseThrow();
    assertTrue(httpsCookie.endsWith("; Secure"), httpsCookie);
    assertTrue(httpsCookie.contains("; Path=" + base + "; HttpOnly"), httpsCookie);

    var plainHeaders = new Headers();
    plainHeaders.add("X-Forwarded-Proto", "http");
    assertFalse(PortalTokens.isSecureRequest(plainHeaders));
    var remoteHeaders = new Headers();
    remoteHeaders.add("Host", "box.acme.ts.net");
    assertTrue(PortalTokens.isSecureRequest(remoteHeaders));
    var ipv6Local = new Headers();
    ipv6Local.add("Host", "[::1]:8080");
    assertFalse(PortalTokens.isSecureRequest(ipv6Local));
    assertFalse(PortalTokens.isSecureRequest(new Headers()));

    dialer.set(
        (c, p) ->
            rawConn(
                "HTTP/1.1 200 OK\r\n"
                    + "Set-Cookie: sail_portal=forged; Path=/\r\n"
                    + "Set-Cookie: __Host-sail_session=forged; Path=/\r\n"
                    + "Set-Cookie: __Host-sail_extra=forged\r\n"
                    + "Set-Cookie: malformed-cookie\r\n"
                    + "Set-Cookie: app=1; Domain = evil.com; Path = /; HttpOnly\r\n"
                    + "Content-Length: 2\r\n\r\nok"));
    var res = bench.send("GET", base + "/cookies", bench.ownerToken, null, null);
    assertEquals(200, res.statusCode());
    var cookies = res.headers().allValues("Set-Cookie");
    assertEquals(1, cookies.size(), "all Sail cookies and malformed Set-Cookie headers dropped");
    assertEquals("app=1; HttpOnly; Path=" + base, cookies.getFirst());

    assertEquals(
        Optional.of("/v1/threads/t1/portals/3000/#frag"),
        PortalLocations.rewriteLocation("HTTP://LOCALHOST:3000#frag", "t1", 3000));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/3000/v1/projects"),
        PortalLocations.rewriteLocation("/../../v1/projects", "t1", 3000));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/3000/v1/threads/t1/projects"),
        PortalLocations.rewriteLocation("/v1/threads/t1/portals/3000/../../projects", "t1", 3000));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/3000/"),
        PortalLocations.rewriteLocation("/v1/threads/t1/portals/3000", "t1", 3000));
    assertEquals(
        Optional.of("/v1/threads/t1/portals/3000/dir/"),
        PortalLocations.rewriteLocation("/dir/", "t1", 3000));
    assertEquals(
        Optional.empty(), PortalLocations.rewriteLocation("http://localhost:9999/x", "t1", 3000));
    assertEquals(Optional.empty(), PortalLocations.rewriteLocation("//evil.com/x", "t1", 3000));
    assertEquals(
        Optional.empty(), PortalLocations.rewriteLocation("javascript:alert(1)", "t1", 3000));
    assertEquals(Optional.empty(), PortalLocations.rewriteLocation("a/../../escape", "t1", 3000));
    assertEquals(
        Optional.of("sub/page?q=1#h"),
        PortalLocations.rewriteLocation("sub/page?q=1#h", "t1", 3000));
    assertEquals(Optional.empty(), PortalLocations.rewriteLocation("bad\r\nval", "t1", 3000));
    assertEquals(Optional.empty(), PortalLocations.rewriteLocation("http://[bad", "t1", 3000));
    assertEquals(Optional.empty(), PortalLocations.rewriteLocation(null, "t1", 3000));
    assertEquals(Optional.empty(), PortalHeaders.rewriteSetCookie("a=1\r\n", "t1", 3000));
    assertEquals(
        Optional.of("app=1; HttpOnly; Path=/v1/threads/t1/portals/3000"),
        PortalHeaders.rewriteSetCookie("app=1; ; HttpOnly", "t1", 3000));
    assertFalse(PortalHeaders.isValidHeaderToken(""));
    assertFalse(PortalHeaders.isValidHeaderToken("Bad:Name"));
    var badNameHeaders = new Headers();
    badNameHeaders.add("Bad Name", "val");
    assertFalse(
        PortalHeaders.sanitizeRequest(badNameHeaders, "GET", 3000, 0).containsKey("Bad Name"));
    assertEquals(
        "/sub/page",
        PortalLocations.upstreamTarget(
            URI.create("/v1//threads//t1/portals/3000//sub/page"), "t1", 3000));
    assertThrows(IllegalArgumentException.class, () -> PortalHeaders.requireSafeMethod("GET\r\n"));
    assertThrows(IllegalArgumentException.class, () -> PortalWire.parseRequestContentLength("-1"));
    assertThrows(IllegalArgumentException.class, () -> PortalWire.parseRequestContentLength("abc"));
    assertThrows(IOException.class, () -> PortalWire.parseChunkSize("zzz"));
    PortalProxy.closeQuietly(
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
          public void close() throws IOException {
            throw new IOException("close-err");
          }
        });
  }

  @Test
  void enforcesWireLimitsInterimResponsesChunkPrecedenceNegativeChunksAndTimeouts()
      throws Exception {
    var base = "/v1/threads/" + bench.threadId + "/portals/3000";

    var postEmpty = bench.send("POST", base + "/submit", bench.ownerToken, null, "");
    assertEquals(200, postEmpty.statusCode());
    assertTrue(lastRawRequest.get().contains("Content-Length: 0\r\n"));
    var expectHeaders = new Headers();
    expectHeaders.add("Expect", "100-continue");
    var sanitizedExpect = PortalHeaders.sanitizeRequest(expectHeaders, "POST", 3000, 0);
    assertFalse(sanitizedExpect.containsKey("Expect"));
    assertEquals(List.of("0"), sanitizedExpect.get("Content-Length"));

    dialer.set(
        (c, p) ->
            rawConn(
                "HTTP/1.1 100 Continue\r\nX-Interim: 1\r\n\r\n"
                    + "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndone"));
    var interim = bench.send("GET", base + "/100", bench.ownerToken, null, null);
    assertEquals(200, interim.statusCode());
    assertEquals("done", interim.body());

    dialer.set(
        (c, p) ->
            rawConn(
                "HTTP/1.1 200 OK\r\n"
                    + "Content-Length: 0\r\n"
                    + "Transfer-Encoding: chunked\r\n\r\n"
                    + "5\r\nhello\r\n0\r\n\r\n"));
    var chunkedWins = bench.send("GET", base + "/chunk-wins", bench.ownerToken, null, null);
    assertEquals(200, chunkedWins.statusCode());
    assertEquals("hello", chunkedWins.body());

    dialer.set(
        (c, p) ->
            rawConn(
                "HTTP/1.1 200 OK\r\nX-Huge: "
                    + "a".repeat(PortalWire.MAX_HEADER_LINE_BYTES)
                    + "\r\n\r\n"));
    assertEquals(
        500, bench.send("GET", base + "/huge-line", bench.ownerToken, null, null).statusCode());

    var manyHeaders = new StringBuilder("HTTP/1.1 200 OK\r\n");
    for (var i = 0; i <= PortalWire.MAX_HEADERS; i++) {
      manyHeaders.append("X-H").append(i).append(": 1\r\n");
    }
    manyHeaders.append("\r\n");
    dialer.set((c, p) -> rawConn(manyHeaders.toString()));
    assertEquals(
        500, bench.send("GET", base + "/many-hdr", bench.ownerToken, null, null).statusCode());

    var hugeTotal = new StringBuilder("HTTP/1.1 200 OK\r\n");
    for (var i = 0; i < 10; i++) {
      hugeTotal.append("X-Big").append(i).append(": ").append("b".repeat(8000)).append("\r\n");
    }
    hugeTotal.append("\r\n");
    dialer.set((c, p) -> rawConn(hugeTotal.toString()));
    assertEquals(
        500, bench.send("GET", base + "/huge-total", bench.ownerToken, null, null).statusCode());

    dialer.set((c, p) -> rawConn("HTTP/1.1 999 Weird\r\n\r\n"));
    assertEquals(
        500, bench.send("GET", base + "/range", bench.ownerToken, null, null).statusCode());

    dialer.set((c, p) -> rawConn("HTTP/1.1 200 OK\r\nContent-Length: -5\r\n\r\n"));
    assertEquals(
        500, bench.send("GET", base + "/negcl", bench.ownerToken, null, null).statusCode());

    var manyInterim = "HTTP/1.1 100 Continue\r\n\r\n".repeat(PortalWire.MAX_INTERIM_RESPONSES + 1);
    dialer.set((c, p) -> rawConn(manyInterim));
    assertEquals(
        500, bench.send("GET", base + "/interim-flood", bench.ownerToken, null, null).statusCode());

    dialer.set(
        (c, p) -> rawConn("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-5\r\nhello\r\n"));
    assertThrows(
        IOException.class,
        () -> bench.send("GET", base + "/neg-chunk", bench.ownerToken, null, null));

    var closed = new CountDownLatch(1);
    dialer.set((c, p) -> hangingConn(closed));
    assertEquals(500, bench.send("GET", base + "/hang", bench.ownerToken, null, null).statusCode());
  }

  @Test
  void chargesAuthenticatedProxyRequestsUnderCredentialRateLimitBucket() throws Exception {
    var limiter = new RateLimitGate(RateLimiter.perMinute(2, 2));
    var rlDir = Files.createDirectories(tempDir.resolve("rl"));
    try (var limited =
        new PortalsDocsBench(
            rlDir,
            RecordingTurns.emptyBackend(Optional.empty()),
            (c, p) -> rawConn("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"),
            new ScriptedShellExecutor(),
            null,
            1024,
            1024,
            Duration.ofSeconds(5),
            Duration.ofMillis(200),
            Duration.ofMillis(10),
            limiter)) {
      limited.setComputer("acme", "ws1", "running");
      var base = "/v1/threads/" + limited.threadId + "/portals/3000";
      var minted = limited.send("POST", base + ":session", limited.ownerToken, null, "{}");
      var cookie = (String) PortalsDocsBench.json(minted).get("cookie_value");
      assertEquals(
          200, limited.send("GET", base + "/1", null, "sail_portal=" + cookie, null).statusCode());
      assertEquals(
          200, limited.send("GET", base + "/2", null, "sail_portal=" + cookie, null).statusCode());
      assertEquals(
          429,
          limited.send("GET", base + "/3", null, "sail_portal=" + cookie, null).statusCode(),
          "third request under credential:ada exhausts ada's 2-permit bucket");
      assertEquals(
          403,
          limited.send("GET", base + "/1", limited.otherToken, null, null).statusCode(),
          "other credential has its own bucket and is not rate-limited by ada");
    }
  }

  private PortalDialer.Connection rawConn(String rawResponse) {
    var in = new ByteArrayInputStream(rawResponse.getBytes(StandardCharsets.ISO_8859_1));
    var out =
        new ByteArrayOutputStream() {
          @Override
          public void flush() {
            lastRawRequest.set(toString(StandardCharsets.ISO_8859_1));
          }
        };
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

  private static PortalDialer.Connection hangingConn(CountDownLatch closed) {
    var in =
        new InputStream() {
          @Override
          public int read() throws IOException {
            try {
              closed.await();
            } catch (InterruptedException ignored) {
              Thread.currentThread().interrupt();
            }
            throw new IOException("closed");
          }
        };
    return new PortalDialer.Connection() {
      @Override
      public InputStream input() {
        return in;
      }

      @Override
      public OutputStream output() {
        return OutputStream.nullOutputStream();
      }

      @Override
      public void close() {
        closed.countDown();
      }
    };
  }
}
