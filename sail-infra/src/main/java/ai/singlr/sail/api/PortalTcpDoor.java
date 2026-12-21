/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.TcpPortalServer;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import com.sun.net.httpserver.Headers;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Portal HTTP/1.1 + native WebSocket {@code 101} + wildcard-subdomain protocol handler backed by
 * {@link TcpPortalServer}. Charges {@link RateLimitGate} and authenticates via {@link
 * PortalService} before reading any request body, verifies RFC 6454 origin tuples and RFC 6455
 * handshake accepts on WebSocket upgrades, and reuses {@link PortalConnectionPool} keep-alive
 * sockets safely.
 */
public final class PortalTcpDoor implements AutoCloseable {

  static final String SUBDOMAIN_SESSION_PATH = "/_sail_portal/session";
  private static final int READ_HEAD_TIMEOUT_MS = 15_000;
  private static final int MAX_SESSION_BODY_BYTES = 4096;

  private final TcpPortalServer server;
  private final PortalService portals;
  private final PortalConnectionPool pool;
  private final String portalDomain;
  private final List<String> apiOrigins;
  private final RateLimitGate rateLimits;
  private final Duration headerTimeout;

  public PortalTcpDoor(
      InetSocketAddress bindAddress,
      PortalService portals,
      PortalConnectionPool pool,
      String portalDomain,
      List<String> apiOrigins,
      RateLimitGate rateLimits) {
    this(
        bindAddress,
        portals,
        pool,
        portalDomain,
        apiOrigins,
        rateLimits,
        PortalProxy.DEFAULT_HEADER_TIMEOUT);
  }

  PortalTcpDoor(
      InetSocketAddress bindAddress,
      PortalService portals,
      PortalConnectionPool pool,
      String portalDomain,
      List<String> apiOrigins,
      RateLimitGate rateLimits,
      Duration headerTimeout) {
    this.portals = Objects.requireNonNull(portals, "portals");
    this.pool = Objects.requireNonNull(pool, "pool");
    this.portalDomain = PortalSubdomain.normalizeDomain(portalDomain);
    this.apiOrigins = apiOrigins == null ? List.of() : List.copyOf(apiOrigins);
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.headerTimeout = Objects.requireNonNull(headerTimeout, "headerTimeout");
    this.server = new TcpPortalServer(bindAddress, this::handleConnection);
  }

  public void start() throws IOException {
    server.start();
  }

  public int port() {
    return server.port();
  }

  void handleConnection(Socket socket) {
    try {
      socket.setTcpNoDelay(true);
      socket.setSoTimeout(READ_HEAD_TIMEOUT_MS);
      var in = new BufferedInputStream(socket.getInputStream());
      var out = socket.getOutputStream();
      var head = PortalRawHttp.readHead(in);
      if (head != null) {
        var remote = socket.getRemoteSocketAddress() instanceof InetSocketAddress isa ? isa : null;
        rateLimits.requireByAddress(remote, head.headers());
        dispatch(socket, remote, in, out, head);
      }
    } catch (ApiException apiErr) {
      PortalRawResponses.writeErrorQuietly(
          socket, apiErr.status(), apiErr.getMessage(), apiErr.retryAfterSeconds());
    } catch (MessagingRefusedException refused) {
      PortalRawResponses.writeErrorQuietly(socket, 403, refused.getMessage());
    } catch (MessagingNotFoundException missing) {
      PortalRawResponses.writeErrorQuietly(socket, 404, missing.getMessage());
    } catch (MessagingConflictException conflict) {
      PortalRawResponses.writeErrorQuietly(socket, 409, conflict.getMessage());
    } catch (IllegalArgumentException bad) {
      PortalRawResponses.writeErrorQuietly(socket, 400, bad.getMessage());
    } catch (IOException ignored) {
      return;
    }
  }

  private void dispatch(
      Socket clientSocket,
      InetSocketAddress remote,
      InputStream clientIn,
      OutputStream clientOut,
      PortalRawHttp.RawHead head)
      throws IOException {
    var route = resolveRoute(head);
    if (route == null) {
      PortalRawResponses.writeSimpleJson(
          clientOut, 404, "{\"error\":\"Unknown portal route.\"}", null);
      return;
    }
    if (route.subdomain()
        && "POST".equalsIgnoreCase(head.method())
        && SUBDOMAIN_SESSION_PATH.equals(stripQuery(head.target()))) {
      handleSubdomainSession(remote, clientIn, clientOut, head, route);
      return;
    }
    var personId =
        portals.authenticateRaw(
            head.headers(), route.threadId(), route.port(), Gate.MEMBERSHIP_WRITES);
    var container = portals.requireRunningContainer(personId, route.threadId());
    if (head.isWebSocketUpgrade()) {
      handleWebSocketUpgrade(clientSocket, remote, clientIn, clientOut, head, route, container);
      return;
    }
    var body =
        PortalStreams.readBoundedBody(clientIn, head.headers(), PortalProxy.MAX_REQUEST_BODY_BYTES);
    handleHttpProxy(clientSocket, clientOut, head, body, route, container);
  }

  private PortalSubdomain.RouteTarget resolveRoute(PortalRawHttp.RawHead head) {
    if (portalDomain != null) {
      var byHost = PortalSubdomain.parseHost(head.headers().getFirst("Host"), portalDomain);
      if (byHost.isPresent()) {
        return byHost.get();
      }
    }
    return PortalSubdomain.parsePath(stripQuery(head.target())).orElse(null);
  }

  private void handleSubdomainSession(
      InetSocketAddress remote,
      InputStream clientIn,
      OutputStream clientOut,
      PortalRawHttp.RawHead head,
      PortalSubdomain.RouteTarget route)
      throws IOException {
    var issued = portals.mintSubdomainSession(head.headers(), route.threadId(), route.port());
    PortalStreams.readBoundedBody(clientIn, head.headers(), MAX_SESSION_BODY_BYTES);
    var secure = PortalTokens.isSecureRequest(head.headers(), remote, rateLimits.trustedProxies());
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("ok", true);
    body.put("expires_at", DateTimeUtils.format(issued.expiresAt()));
    PortalRawResponses.writeSimpleJson(
        clientOut,
        200,
        YamlUtil.dumpJson(body),
        PortalTokens.setHostCookieHeader(issued.token(), secure));
  }

  private void handleWebSocketUpgrade(
      Socket clientSocket,
      InetSocketAddress remote,
      InputStream clientIn,
      OutputStream clientOut,
      PortalRawHttp.RawHead head,
      PortalSubdomain.RouteTarget route,
      String container)
      throws IOException {
    var cookieAuth = head.headers().getFirst("Authorization") == null;
    var secure = PortalTokens.isSecureRequest(head.headers(), remote, rateLimits.trustedProxies());
    if (!PortalOrigins.isAllowedWebSocketOrigin(
        head.headers().get("Origin"),
        head.headers().getFirst("Host"),
        secure,
        apiOrigins,
        cookieAuth)) {
      PortalRawResponses.writeSimpleJson(
          clientOut, 403, "{\"error\":\"Cross-origin WebSocket upgrade refused.\"}", null);
      return;
    }
    var upstreamTarget = resolveUpstreamTarget(head.target(), route);
    var upgradeHeaders = PortalUpgradeHeaders.sanitizeUpgradeRequest(head.headers(), route.port());
    var clientKey = head.headers().getFirst("Sec-WebSocket-Key");
    var headersDone = new AtomicBoolean(false);
    var timedOut = new AtomicBoolean(false);
    try (var upstream = pool.dialFresh(container, route.port())) {
      var watchdog = startWatchdog(upstream, headersDone, timedOut);
      try {
        PortalProxy.writeRequest(
            upstream.output(), "GET", upstreamTarget, upgradeHeaders, new byte[0]);
        var upstreamIn = new BufferedInputStream(upstream.input());
        var respHeaders = new Headers();
        var respHead =
            PortalWire.readRawResponseHead(
                respHeaders, upstreamIn, route.threadId(), route.port(), route.subdomain(), true);
        headersDone.set(true);
        watchdog.interrupt();
        if (respHead.status() != 101) {
          PortalRawResponses.sendHttpResponse(
              clientOut, head.method(), upstreamIn, respHeaders, respHead, new AtomicBoolean());
          return;
        }
        if (!PortalUpgradeHeaders.isValidUpgradeResponse(clientKey, respHeaders)) {
          PortalRawResponses.writeSimpleJson(
              clientOut, 502, "{\"error\":\"Invalid WebSocket upgrade from portal.\"}", null);
          return;
        }
        PortalRawResponses.writeResponseHead(clientOut, 101, respHeaders, null, -1);
        clientSocket.setSoTimeout(0);
        TcpPortalServer.spliceBidirectional(
            clientIn, clientOut, upstreamIn, upstream.output(), upstream, clientSocket);
      } catch (IOException e) {
        throw translateUpstreamIo(
            e, timedOut, true, "Portal upstream timed out waiting for WebSocket handshake.");
      } finally {
        headersDone.set(true);
        watchdog.interrupt();
      }
    }
  }

  private void handleHttpProxy(
      Socket clientSocket,
      OutputStream clientOut,
      PortalRawHttp.RawHead head,
      byte[] body,
      PortalSubdomain.RouteTarget route,
      String container)
      throws IOException {
    var target = resolveUpstreamTarget(head.target(), route);
    var responseStarted = new AtomicBoolean(false);
    pool.executeWithRetry(
        container,
        route.port(),
        PortalProxy.isSafeToRetry(head.method()),
        responseStarted::get,
        pooled ->
            executeHttpAttempt(
                clientSocket,
                clientOut,
                head,
                body,
                route,
                container,
                target,
                pooled,
                responseStarted));
  }

  private void executeHttpAttempt(
      Socket clientSocket,
      OutputStream clientOut,
      PortalRawHttp.RawHead head,
      byte[] body,
      PortalSubdomain.RouteTarget route,
      String container,
      String target,
      PortalConnectionPool.Pooled acquired,
      AtomicBoolean responseStarted)
      throws IOException {
    var conn = acquired.connection();
    var keepAlive = conn.isPoolable();
    var reqHeaders =
        PortalHeaders.sanitizeRequest(
            head.headers(), head.method(), route.port(), body.length, keepAlive);
    var headersDone = new AtomicBoolean(false);
    var timedOut = new AtomicBoolean(false);
    var watchdog = startWatchdog(conn, headersDone, timedOut);
    var reusable = false;
    try {
      PortalProxy.writeRequest(conn.output(), head.method(), target, reqHeaders, body);
      var upstreamIn = new BufferedInputStream(conn.input());
      var respHeaders = new Headers();
      var respHead =
          PortalWire.readRawResponseHead(
              respHeaders, upstreamIn, route.threadId(), route.port(), route.subdomain(), false);
      headersDone.set(true);
      watchdog.interrupt();
      clientSocket.setSoTimeout(0);
      var framed =
          PortalRawResponses.sendHttpResponse(
              clientOut, head.method(), upstreamIn, respHeaders, respHead, responseStarted);
      reusable =
          keepAlive
              && framed
              && !respHead.closeRequested()
              && upstreamIn.available() == 0
              && conn.input().available() == 0;
    } catch (IOException e) {
      throw translateUpstreamIo(
          e, timedOut, false, "Portal upstream timed out waiting for response headers.");
    } finally {
      headersDone.set(true);
      watchdog.interrupt();
      if (reusable) {
        pool.release(container, route.port(), conn);
      } else {
        PortalProxy.closeQuietly(conn);
      }
    }
  }

  private static IOException translateUpstreamIo(
      IOException e, AtomicBoolean timedOut, boolean translateClosed, String timeoutMessage) {
    if (timedOut.get()) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, timeoutMessage);
    }
    return translateClosed ? PortalWire.rethrowOrTranslate(e) : e;
  }

  private Thread startWatchdog(
      PortalDialer.Connection conn, AtomicBoolean headersDone, AtomicBoolean timedOut) {
    return Thread.ofVirtual()
        .name("sail-portal-door-timeout")
        .start(
            () -> {
              try {
                Thread.sleep(headerTimeout);
                if (!headersDone.get()) {
                  timedOut.set(true);
                  PortalProxy.closeQuietly(conn);
                }
              } catch (InterruptedException ignored) {
                return;
              }
            });
  }

  private static String resolveUpstreamTarget(String target, PortalSubdomain.RouteTarget route) {
    return route.subdomain()
        ? target
        : PortalLocations.upstreamTarget(URI.create(target), route.threadId(), route.port());
  }

  private static String stripQuery(String target) {
    var q = target.indexOf('?');
    return q >= 0 ? target.substring(0, q) : target;
  }

  @Override
  public void close() {
    server.close();
  }
}
