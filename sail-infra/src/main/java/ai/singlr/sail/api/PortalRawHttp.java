/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import com.sun.net.httpserver.Headers;
import java.io.IOException;
import java.io.InputStream;
import java.util.Locale;

/**
 * Bounded raw HTTP/1.1 request head parser for {@link PortalTcpDoor}. Parses and strictly validates
 * the request line and framing headers before authentication and body reading ({@link
 * PortalStreams#readBoundedBody}).
 */
final class PortalRawHttp {

  record RawHead(String method, String target, Headers headers) {

    boolean isWebSocketUpgrade() {
      if (!"GET".equalsIgnoreCase(method)) {
        return false;
      }
      var upgrade = headers.getFirst("Upgrade");
      var connection = headers.getFirst("Connection");
      var key = headers.getFirst("Sec-WebSocket-Key");
      var version = headers.getFirst("Sec-WebSocket-Version");
      return upgrade != null
          && "websocket".equalsIgnoreCase(upgrade.strip())
          && connection != null
          && connection.toLowerCase(Locale.ROOT).contains("upgrade")
          && !Strings.isBlank(key)
          && "13".equals(version == null ? null : version.strip());
    }
  }

  private PortalRawHttp() {}

  /** Reads one strictly validated HTTP/1.1 request head (request line + headers, no body). */
  static RawHead readHead(InputStream in) throws IOException {
    var requestLine = PortalWire.readHeaderLine(in);
    if (requestLine == null || requestLine.isEmpty()) {
      return null;
    }
    var parts = requestLine.split(" ", -1);
    if (parts.length != 3 || (!"HTTP/1.1".equals(parts[2]) && !"HTTP/1.0".equals(parts[2]))) {
      throw new ApiException(ErrorCode.BAD_REQUEST, "Malformed HTTP/1.1 request line.");
    }
    var method = parts[0];
    var target = parts[1];
    PortalHeaders.requireSafeMethod(method);
    if (!target.startsWith("/")
        || target.startsWith("//")
        || PortalHeaders.hasControlChars(target)) {
      throw new ApiException(ErrorCode.BAD_REQUEST, "Invalid HTTP request target.");
    }
    var headers = readHeaders(in, requestLine.length() + 2);
    validateFramingHeaders(headers);
    return new RawHead(method, target, headers);
  }

  private static Headers readHeaders(InputStream in, int initialBytes) throws IOException {
    var headers = new Headers();
    var totalBytes = initialBytes;
    var count = 0;
    String line;
    while ((line = PortalWire.readHeaderLine(in)) != null && !line.isEmpty()) {
      count++;
      if (count > PortalWire.MAX_HEADERS) {
        throw new ApiException(ErrorCode.BAD_REQUEST, "Too many HTTP request headers.");
      }
      totalBytes += line.length() + 2;
      if (totalBytes > PortalWire.MAX_HEADER_TOTAL_BYTES) {
        throw new ApiException(ErrorCode.BAD_REQUEST, "HTTP request headers exceed limit.");
      }
      var colon = line.indexOf(':');
      if (colon <= 0) {
        throw new ApiException(ErrorCode.BAD_REQUEST, "Malformed HTTP request header.");
      }
      var name = line.substring(0, colon);
      var value = line.substring(colon + 1).strip();
      if (!PortalHeaders.isValidHeaderToken(name) || PortalHeaders.hasControlChars(value)) {
        throw new ApiException(ErrorCode.BAD_REQUEST, "Invalid HTTP request header.");
      }
      headers.add(name, value);
    }
    if (line == null) {
      throw new ApiException(ErrorCode.BAD_REQUEST, "Truncated HTTP request headers.");
    }
    return headers;
  }

  private static void validateFramingHeaders(Headers headers) {
    var hosts = headers.get("Host");
    if (hosts != null && hosts.size() > 1) {
      throw new ApiException(ErrorCode.BAD_REQUEST, "Duplicate Host header.");
    }
    var clValues = headers.get("Content-Length");
    var teValues = headers.get("Transfer-Encoding");
    if (teValues != null && !teValues.isEmpty()) {
      if (clValues != null && !clValues.isEmpty()) {
        throw new ApiException(
            ErrorCode.BAD_REQUEST, "Both Transfer-Encoding and Content-Length specified.");
      }
      if (teValues.size() > 1 || !"chunked".equalsIgnoreCase(teValues.getFirst().strip())) {
        throw new ApiException(ErrorCode.BAD_REQUEST, "Unsupported Transfer-Encoding.");
      }
    }
    if (clValues != null && clValues.size() > 1) {
      var expected = PortalWire.parseRequestContentLength(clValues.getFirst());
      for (var i = 1; i < clValues.size(); i++) {
        if (PortalWire.parseRequestContentLength(clValues.get(i)) != expected) {
          throw new ApiException(ErrorCode.BAD_REQUEST, "Conflicting Content-Length headers.");
        }
      }
    }
  }
}
