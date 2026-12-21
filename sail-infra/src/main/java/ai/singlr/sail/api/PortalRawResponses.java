/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import com.sun.net.httpserver.Headers;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Raw HTTP/1.1 response serialization and streaming helpers for {@link PortalTcpDoor}. Keeps RFC
 * 9110 framing (no {@code Content-Length} on {@code 204}, representation length preserved on {@code
 * HEAD}/{@code 304}, unbuffered chunked/EOF SSE flushing) cleanly separated from request parsing.
 */
final class PortalRawResponses {

  private static final Map<Integer, String> REASONS =
      Map.ofEntries(
          Map.entry(101, "Switching Protocols"),
          Map.entry(200, "OK"),
          Map.entry(201, "Created"),
          Map.entry(204, "No Content"),
          Map.entry(301, "Moved Permanently"),
          Map.entry(302, "Found"),
          Map.entry(304, "Not Modified"),
          Map.entry(400, "Bad Request"),
          Map.entry(401, "Unauthorized"),
          Map.entry(403, "Forbidden"),
          Map.entry(404, "Not Found"),
          Map.entry(405, "Method Not Allowed"),
          Map.entry(409, "Conflict"),
          Map.entry(413, "Payload Too Large"),
          Map.entry(429, "Too Many Requests"),
          Map.entry(500, "Internal Server Error"),
          Map.entry(502, "Bad Gateway"));

  private PortalRawResponses() {}

  static void writeResponseHead(
      OutputStream out, int status, Headers headers, String extraConnection, long contentLength)
      throws IOException {
    var head = new StringBuilder();
    head.append("HTTP/1.1 ")
        .append(status)
        .append(' ')
        .append(REASONS.getOrDefault(status, "Status"))
        .append("\r\n");
    for (var entry : headers.entrySet()) {
      for (var value : entry.getValue()) {
        head.append(entry.getKey()).append(": ").append(value).append("\r\n");
      }
    }
    if (contentLength >= 0) {
      head.append("Content-Length: ").append(contentLength).append("\r\n");
    }
    if (extraConnection != null) {
      head.append("Connection: ").append(extraConnection).append("\r\n");
    }
    head.append("\r\n");
    out.write(head.toString().getBytes(StandardCharsets.ISO_8859_1));
    out.flush();
  }

  static void writeSimpleJson(OutputStream out, int status, String json, String setCookie)
      throws IOException {
    writeSimpleJson(out, status, json, setCookie, null);
  }

  static void writeSimpleJson(
      OutputStream out, int status, String json, String setCookie, Long retryAfterSeconds)
      throws IOException {
    var bytes = json.getBytes(StandardCharsets.UTF_8);
    var headers = new Headers();
    headers.set("Content-Type", "application/json; charset=utf-8");
    PortalHeaders.applySecurityHeaders(headers);
    if (setCookie != null) {
      headers.add("Set-Cookie", setCookie);
    }
    if (retryAfterSeconds != null) {
      headers.set("Retry-After", Long.toString(retryAfterSeconds));
    }
    writeResponseHead(out, status, headers, "close", bytes.length);
    out.write(bytes);
    out.flush();
  }

  static void writeErrorQuietly(Socket socket, int status, String message) {
    writeErrorQuietly(socket, status, message, null);
  }

  static void writeErrorQuietly(Socket socket, int status, String message, Long retryAfterSeconds) {
    try {
      var body =
          ai.singlr.sail.config.YamlUtil.dumpJson(
              Map.of("error", message == null ? "Portal error." : message));
      writeSimpleJson(socket.getOutputStream(), status, body, null, retryAfterSeconds);
    } catch (IOException ignored) {
      return;
    }
  }

  static boolean sendHttpResponse(
      OutputStream clientOut,
      String method,
      InputStream upstreamIn,
      Headers respHeaders,
      PortalWire.ResponseHead head,
      AtomicBoolean responseStarted)
      throws IOException {
    responseStarted.set(true);
    if (head.status() == 204) {
      writeResponseHead(clientOut, head.status(), respHeaders, "close", -1);
      return true;
    }
    if ("HEAD".equalsIgnoreCase(method) || head.status() == 304) {
      writeResponseHead(clientOut, head.status(), respHeaders, "close", head.contentLength());
      return true;
    }
    if (head.chunked()) {
      respHeaders.set("Transfer-Encoding", "chunked");
      writeResponseHead(clientOut, head.status(), respHeaders, "close", -1);
      return PortalStreams.writeChunkedStream(upstreamIn, clientOut);
    }
    if (head.contentLength() >= 0) {
      writeResponseHead(clientOut, head.status(), respHeaders, "close", head.contentLength());
      return head.contentLength() == 0
          || PortalStreams.copyFixed(upstreamIn, clientOut, head.contentLength());
    }
    writeResponseHead(clientOut, head.status(), respHeaders, "close", -1);
    PortalStreams.copyStreaming(upstreamIn, clientOut);
    return false;
  }
}
