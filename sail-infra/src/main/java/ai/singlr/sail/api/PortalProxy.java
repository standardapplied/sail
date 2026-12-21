/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.PortalDialer;
import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Authenticated HTTP/1.1 reverse proxy over {@link PortalConnectionPool} / {@link PortalDialer}
 * into a thread container, supporting HTTP/1.1 keep-alive pooling on direct bridge-IP sockets,
 * automatic single retry on stale pooled sockets, and unbuffered chunk/SSE flushing via {@link
 * PortalStreams}.
 */
final class PortalProxy implements AutoCloseable {

  static final int MAX_REQUEST_BODY_BYTES = 32 * 1024 * 1024;
  static final Duration DEFAULT_HEADER_TIMEOUT = Duration.ofSeconds(30);

  private final PortalConnectionPool pool;
  private final int maxRequestBodyBytes;
  private final Duration headerTimeout;

  PortalProxy(PortalDialer dialer, int maxRequestBodyBytes, Duration headerTimeout) {
    this(
        new PortalConnectionPool(Objects.requireNonNull(dialer, "dialer"), InstantSource.system()),
        maxRequestBodyBytes,
        headerTimeout);
  }

  PortalProxy(PortalConnectionPool pool, int maxRequestBodyBytes, Duration headerTimeout) {
    this.pool = Objects.requireNonNull(pool, "pool");
    this.maxRequestBodyBytes = maxRequestBodyBytes;
    this.headerTimeout = Objects.requireNonNull(headerTimeout, "headerTimeout");
  }

  PortalConnectionPool pool() {
    return pool;
  }

  void proxy(HttpExchange exchange, String threadId, int port, String containerName)
      throws IOException {
    var method = exchange.getRequestMethod();
    PortalHeaders.requireSafeMethod(method);
    var body = readBoundedBody(exchange);
    var target = PortalLocations.upstreamTarget(exchange.getRequestURI(), threadId, port);
    pool.executeWithRetry(
        containerName,
        port,
        isSafeToRetry(method),
        () -> exchange.getResponseCode() != -1,
        pooled ->
            executeAttempt(exchange, threadId, port, containerName, method, target, body, pooled));
  }

  static boolean isSafeToRetry(String method) {
    return "GET".equalsIgnoreCase(method)
        || "HEAD".equalsIgnoreCase(method)
        || "OPTIONS".equalsIgnoreCase(method);
  }

  private void executeAttempt(
      HttpExchange exchange,
      String threadId,
      int port,
      String containerName,
      String method,
      String target,
      byte[] body,
      PortalConnectionPool.Pooled acquired)
      throws IOException {
    var conn = acquired.connection();
    var keepAlive = conn.isPoolable();
    var reqHeaders =
        PortalHeaders.sanitizeRequest(
            exchange.getRequestHeaders(), method, port, body.length, keepAlive);
    var headersDone = new AtomicBoolean(false);
    var timedOut = new AtomicBoolean(false);
    var watchdog = startHeaderWatchdog(conn, headersDone, timedOut);
    var reusable = false;
    try {
      writeRequest(conn.output(), method, target, reqHeaders, body);
      var in = new BufferedInputStream(conn.input());
      var parsedHeaders = new Headers();
      var head = PortalWire.readResponseHead(parsedHeaders, in, threadId, port);
      headersDone.set(true);
      watchdog.interrupt();
      exchange.getResponseHeaders().putAll(parsedHeaders);
      var framed = sendBody(exchange, in, head);
      reusable =
          keepAlive
              && framed
              && !head.closeRequested()
              && in.available() == 0
              && conn.input().available() == 0;
    } catch (IOException | ApiException e) {
      if (timedOut.get()) {
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR, "Portal upstream timed out waiting for response headers.");
      }
      throw e;
    } finally {
      headersDone.set(true);
      watchdog.interrupt();
      if (reusable) {
        pool.release(containerName, port, conn);
      } else {
        closeQuietly(conn);
      }
    }
  }

  private Thread startHeaderWatchdog(
      PortalDialer.Connection conn, AtomicBoolean headersDone, AtomicBoolean timedOut) {
    return Thread.ofVirtual()
        .name("sail-portal-timeout")
        .start(
            () -> {
              try {
                Thread.sleep(headerTimeout);
                if (!headersDone.get()) {
                  timedOut.set(true);
                  closeQuietly(conn);
                }
              } catch (InterruptedException ignored) {
                return;
              }
            });
  }

  private byte[] readBoundedBody(HttpExchange exchange) throws IOException {
    var declared = exchange.getRequestHeaders().getFirst("Content-Length");
    if (declared != null && PortalWire.parseRequestContentLength(declared) > maxRequestBodyBytes) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE, "Portal request body exceeds the 32 MiB limit.");
    }
    var bytes = exchange.getRequestBody().readNBytes(maxRequestBodyBytes + 1);
    if (bytes.length > maxRequestBodyBytes) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE, "Portal request body exceeds the 32 MiB limit.");
    }
    return bytes;
  }

  static void writeRequest(
      OutputStream out,
      String method,
      String target,
      Map<String, List<String>> headers,
      byte[] body)
      throws IOException {
    var head = new StringBuilder();
    head.append(method).append(' ').append(target).append(" HTTP/1.1\r\n");
    for (var entry : headers.entrySet()) {
      for (var value : entry.getValue()) {
        head.append(entry.getKey()).append(": ").append(value).append("\r\n");
      }
    }
    head.append("\r\n");
    out.write(head.toString().getBytes(StandardCharsets.ISO_8859_1));
    if (body.length > 0) {
      out.write(body);
    }
    out.flush();
  }

  private static boolean sendBody(
      HttpExchange exchange, InputStream in, PortalWire.ResponseHead head) throws IOException {
    var noBody =
        "HEAD".equalsIgnoreCase(exchange.getRequestMethod())
            || head.status() == 204
            || head.status() == 304;
    if (noBody) {
      exchange.sendResponseHeaders(head.status(), -1);
      return true;
    }
    if (head.chunked()) {
      exchange.sendResponseHeaders(head.status(), 0);
      var out = exchange.getResponseBody();
      var clean = PortalStreams.copyChunked(in, out);
      out.close();
      return clean;
    }
    if (head.contentLength() == 0) {
      exchange.sendResponseHeaders(head.status(), -1);
      return true;
    }
    if (head.contentLength() > 0) {
      exchange.sendResponseHeaders(head.status(), head.contentLength());
      try (var out = exchange.getResponseBody()) {
        return PortalStreams.copyFixed(in, out, head.contentLength());
      }
    }
    exchange.sendResponseHeaders(head.status(), 0);
    try (var out = exchange.getResponseBody()) {
      PortalStreams.copyStreaming(in, out);
    }
    return false;
  }

  static void closeQuietly(PortalDialer.Connection conn) {
    try {
      conn.close();
    } catch (IOException ignored) {
      return;
    }
  }

  @Override
  public void close() {
    pool.close();
  }
}
