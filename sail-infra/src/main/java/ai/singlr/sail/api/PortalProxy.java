/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.PortalDialer;
import com.sun.net.httpserver.HttpExchange;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Authenticated HTTP/1.1 reverse proxy over {@link PortalDialer} into a thread container's loopback
 * port, delegating header sanitization to {@link PortalHeaders}, URL rewriting to {@link
 * PortalLocations}, and bounded HTTP/1.1 wire parsing to {@link PortalWire}.
 */
final class PortalProxy {

  static final int MAX_REQUEST_BODY_BYTES = 32 * 1024 * 1024;
  static final Duration DEFAULT_HEADER_TIMEOUT = Duration.ofSeconds(30);

  private final PortalDialer dialer;
  private final int maxRequestBodyBytes;
  private final Duration headerTimeout;

  PortalProxy(PortalDialer dialer) {
    this(dialer, MAX_REQUEST_BODY_BYTES, DEFAULT_HEADER_TIMEOUT);
  }

  PortalProxy(PortalDialer dialer, int maxRequestBodyBytes, Duration headerTimeout) {
    this.dialer = Objects.requireNonNull(dialer, "dialer");
    this.maxRequestBodyBytes = maxRequestBodyBytes;
    this.headerTimeout = Objects.requireNonNull(headerTimeout, "headerTimeout");
  }

  void proxy(HttpExchange exchange, String threadId, int port, String containerName)
      throws IOException {
    var method = exchange.getRequestMethod();
    PortalHeaders.requireSafeMethod(method);
    var body = readBoundedBody(exchange);
    var target = PortalLocations.upstreamTarget(exchange.getRequestURI(), threadId, port);
    var reqHeaders =
        PortalHeaders.sanitizeRequest(exchange.getRequestHeaders(), method, port, body.length);
    try (var conn = dialer.dial(containerName, port)) {
      var headersDone = new AtomicBoolean(false);
      var timedOut = new AtomicBoolean(false);
      var watchdog = startHeaderWatchdog(conn, headersDone, timedOut);
      try {
        writeRequest(conn.output(), method, target, reqHeaders, body);
        var in = new BufferedInputStream(conn.input());
        var head = PortalWire.readResponseHead(exchange.getResponseHeaders(), in, threadId, port);
        headersDone.set(true);
        watchdog.interrupt();
        sendBody(exchange, in, head);
      } catch (IOException | ApiException e) {
        if (timedOut.get()) {
          throw new ApiException(
              ErrorCode.CONTAINER_ERROR, "Portal upstream timed out waiting for response headers.");
        }
        throw e;
      } finally {
        headersDone.set(true);
        watchdog.interrupt();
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

  private static void writeRequest(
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

  private static void sendBody(HttpExchange exchange, InputStream in, PortalWire.ResponseHead head)
      throws IOException {
    var noBody =
        "HEAD".equalsIgnoreCase(exchange.getRequestMethod())
            || head.status() == 204
            || head.status() == 304;
    if (noBody) {
      exchange.sendResponseHeaders(head.status(), -1);
      return;
    }
    if (head.chunked()) {
      exchange.sendResponseHeaders(head.status(), 0);
      var out = exchange.getResponseBody();
      copyChunked(in, out);
      out.close();
      return;
    }
    if (head.contentLength() == 0) {
      exchange.sendResponseHeaders(head.status(), -1);
      return;
    }
    if (head.contentLength() > 0) {
      exchange.sendResponseHeaders(head.status(), head.contentLength());
      try (var out = exchange.getResponseBody()) {
        copyFixed(in, out, head.contentLength());
      }
      return;
    }
    exchange.sendResponseHeaders(head.status(), 0);
    try (var out = exchange.getResponseBody()) {
      in.transferTo(out);
    }
  }

  private static void copyChunked(InputStream in, OutputStream out) throws IOException {
    while (true) {
      var sizeLine = PortalWire.readHeaderLine(in);
      if (sizeLine == null) {
        return;
      }
      var chunkSize = PortalWire.parseChunkSize(sizeLine);
      if (chunkSize == 0) {
        return;
      }
      copyFixed(in, out, chunkSize);
      PortalWire.readHeaderLine(in);
    }
  }

  private static void copyFixed(InputStream in, OutputStream out, long remaining)
      throws IOException {
    var buffer = new byte[8192];
    var left = remaining;
    while (left > 0) {
      var read = in.read(buffer, 0, (int) Math.min(buffer.length, left));
      if (read < 0) {
        return;
      }
      out.write(buffer, 0, read);
      left -= read;
    }
  }

  static void closeQuietly(PortalDialer.Connection conn) {
    try {
      conn.close();
    } catch (IOException ignored) {
      return;
    }
  }
}
