/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import com.sun.net.httpserver.Headers;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

/**
 * Low-level bounded HTTP/1.x status, response-head, header-line and chunk-size parser for {@link
 * PortalProxy}.
 */
final class PortalWire {

  static final int MAX_HEADER_LINE_BYTES = 16 * 1024;
  static final int MAX_HEADERS = 200;
  static final int MAX_HEADER_TOTAL_BYTES = 64 * 1024;
  static final int MAX_INTERIM_RESPONSES = 8;

  record ResponseHead(int status, boolean chunked, long contentLength, boolean closeRequested) {}

  /** Thrown when an upstream socket closes before sending a single response byte (stale pool). */
  static final class UpstreamClosedException extends IOException {
    UpstreamClosedException() {
      super("Portal upstream closed without response.");
    }

    ApiException asApiException() {
      return new ApiException(ErrorCode.CONTAINER_ERROR, getMessage());
    }
  }

  /** Translates an unretried 0-byte upstream close into {@link ApiException}; returns other I/O. */
  static IOException rethrowOrTranslate(IOException e) {
    if (e instanceof UpstreamClosedException closed) {
      throw closed.asApiException();
    }
    return e;
  }

  private PortalWire() {}

  static ResponseHead readResponseHead(
      Headers responseHeaders, InputStream in, String threadId, int port) throws IOException {
    return readRawResponseHead(responseHeaders, in, threadId, port, false, false);
  }

  /**
   * Reads a raw upstream response head for {@link PortalTcpDoor} (preserving {@code 101 Switching
   * Protocols} handshake headers when {@code allowUpgrade} is true, and skipping path-prefix
   * rewriting when {@code subdomain} is true).
   */
  static ResponseHead readRawResponseHead(
      Headers responseHeaders,
      InputStream in,
      String threadId,
      int port,
      boolean subdomain,
      boolean allowUpgrade)
      throws IOException {
    var totalBytes = 0;
    var headerCount = 0;
    var interimCount = 0;
    while (true) {
      var statusLine = readHeaderLine(in);
      if (statusLine == null) {
        if (interimCount == 0) {
          throw new UpstreamClosedException();
        }
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR, "Portal upstream closed without response.");
      }
      totalBytes = addHeaderBytes(totalBytes, statusLine.length());
      var status = parseStatusCode(statusLine);
      if (status == 101 && allowUpgrade) {
        return parseUpgradeHeaders(responseHeaders, in, totalBytes, headerCount);
      }
      if (status < 200) {
        interimCount++;
        if (interimCount > MAX_INTERIM_RESPONSES) {
          throw new ApiException(
              ErrorCode.CONTAINER_ERROR, "Portal upstream sent too many interim responses.");
        }
        var consumed = skipInterimHeaders(in, totalBytes, headerCount);
        totalBytes = consumed[0];
        headerCount = consumed[1];
        continue;
      }
      var http10 = statusLine.startsWith("HTTP/1.0");
      return parseFinalHeaders(
          responseHeaders, in, threadId, port, status, http10, subdomain, totalBytes, headerCount);
    }
  }

  static String readHeaderLine(InputStream in) throws IOException {
    return readHeaderLine(in, MAX_HEADER_LINE_BYTES);
  }

  static String readHeaderLine(InputStream in, int maxBytes) throws IOException {
    var buf = new ByteArrayOutputStream(128);
    var b = in.read();
    if (b < 0) {
      return null;
    }
    var seen = 0;
    while (b >= 0 && b != '\n') {
      seen++;
      if (seen > maxBytes) {
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR, "Portal upstream header line exceeds size limit.");
      }
      if (b == '\r') {
        var next = in.read();
        if (next == '\n') {
          break;
        }
        throw new ApiException(ErrorCode.CONTAINER_ERROR, "Malformed CR in HTTP header line.");
      }
      buf.write(b);
      b = in.read();
    }
    return buf.toString(StandardCharsets.ISO_8859_1);
  }

  static int parseStatusCode(String statusLine) {
    var parts = statusLine.split(" ");
    if (parts.length < 2) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Malformed response from portal upstream.");
    }
    int status;
    try {
      status = Integer.parseInt(parts[1]);
    } catch (NumberFormatException e) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Malformed status from portal upstream.");
    }
    if (status < 100 || status > 599) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Out-of-range status from portal upstream.");
    }
    return status;
  }

  static long parseRequestContentLength(String value) {
    try {
      var parsed = Long.parseLong(value.strip());
      if (parsed < 0) {
        throw new IllegalArgumentException("Content-Length must not be negative.");
      }
      return parsed;
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException("Invalid Content-Length header.");
    }
  }

  static long parseResponseContentLength(String value) {
    try {
      var parsed = Long.parseLong(value.strip());
      if (parsed < 0) {
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR, "Negative Content-Length from portal upstream.");
      }
      return parsed;
    } catch (NumberFormatException e) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Invalid Content-Length from portal upstream.");
    }
  }

  static long parseChunkSize(String sizeLine) throws IOException {
    var semi = sizeLine.indexOf(';');
    var hex = (semi >= 0 ? sizeLine.substring(0, semi) : sizeLine).strip();
    if (hex.isEmpty() || hex.charAt(0) == '+' || hex.charAt(0) == '-') {
      throw new IOException("Invalid chunk size from portal upstream.");
    }
    try {
      return Long.parseLong(hex, 16);
    } catch (NumberFormatException e) {
      throw new IOException("Invalid chunk size from portal upstream.", e);
    }
  }

  private static int[] skipInterimHeaders(InputStream in, int totalBytes, int headerCount)
      throws IOException {
    var bytes = totalBytes;
    var count = headerCount;
    String line;
    while ((line = readHeaderLine(in)) != null && !line.isEmpty()) {
      count = incrementHeaderCount(count);
      bytes = addHeaderBytes(bytes, line.length());
    }
    return new int[] {bytes, count};
  }

  private static ResponseHead parseFinalHeaders(
      Headers responseHeaders,
      InputStream in,
      String threadId,
      int port,
      int status,
      boolean http10,
      boolean subdomain,
      int totalBytes,
      int headerCount)
      throws IOException {
    var chunked = false;
    var sawTransferEncoding = false;
    var contentLength = -1L;
    var closeRequested = http10;
    var bytes = totalBytes;
    var count = headerCount;
    String line;
    while ((line = readHeaderLine(in)) != null && !line.isEmpty()) {
      count = incrementHeaderCount(count);
      bytes = addHeaderBytes(bytes, line.length());
      var colon = line.indexOf(':');
      if (colon <= 0) {
        continue;
      }
      var name = line.substring(0, colon);
      if (!PortalHeaders.isValidHeaderToken(name)) {
        continue;
      }
      var value = line.substring(colon + 1).strip();
      var lower = name.toLowerCase(Locale.ROOT);
      if (lower.equals("transfer-encoding")) {
        sawTransferEncoding = true;
        if (value.toLowerCase(Locale.ROOT).contains("chunked")) {
          chunked = true;
        } else {
          closeRequested = true;
        }
      } else if (lower.equals("content-length")) {
        var parsedCl = parseResponseContentLength(value);
        if (contentLength >= 0 && contentLength != parsedCl) {
          throw new ApiException(
              ErrorCode.CONTAINER_ERROR,
              "Conflicting Content-Length headers from portal upstream.");
        }
        contentLength = parsedCl;
      } else if (lower.equals("connection") && value.toLowerCase(Locale.ROOT).contains("close")) {
        closeRequested = true;
      }
      if (!PortalHeaders.isStrippedResponse(lower)) {
        applyResponseHeader(responseHeaders, name, lower, value, threadId, port, subdomain);
      }
    }
    if (line == null) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Truncated response headers from portal upstream.");
    }
    if (sawTransferEncoding && contentLength >= 0) {
      closeRequested = true;
    }
    if (sawTransferEncoding && !chunked) {
      contentLength = -1L;
    }
    PortalHeaders.applySecurityHeaders(responseHeaders);
    return new ResponseHead(status, chunked, contentLength, closeRequested);
  }

  private static ResponseHead parseUpgradeHeaders(
      Headers responseHeaders, InputStream in, int totalBytes, int headerCount) throws IOException {
    var bytes = totalBytes;
    var count = headerCount;
    String line;
    while ((line = readHeaderLine(in)) != null && !line.isEmpty()) {
      count = incrementHeaderCount(count);
      bytes = addHeaderBytes(bytes, line.length());
      var colon = line.indexOf(':');
      if (colon <= 0) {
        continue;
      }
      var name = line.substring(0, colon);
      var value = line.substring(colon + 1).strip();
      var lower = name.toLowerCase(Locale.ROOT);
      if (PortalUpgradeHeaders.isAllowedResponseHeader(lower)
          && PortalHeaders.isValidHeaderToken(name)
          && !PortalHeaders.hasControlChars(value)) {
        responseHeaders.add(name, value);
      }
    }
    if (line == null) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Truncated upgrade response headers from portal upstream.");
    }
    return new ResponseHead(101, false, -1L, true);
  }

  private static void applyResponseHeader(
      Headers responseHeaders,
      String name,
      String lower,
      String value,
      String threadId,
      int port,
      boolean subdomain) {
    if (lower.equals("location")) {
      if (subdomain) {
        if (!PortalHeaders.hasControlChars(value)) {
          responseHeaders.add("Location", value);
        }
      } else {
        PortalLocations.rewriteLocation(value, threadId, port)
            .ifPresent(rewritten -> responseHeaders.add("Location", rewritten));
      }
    } else if (lower.equals("set-cookie")) {
      var rewritten =
          subdomain
              ? PortalHeaders.rewriteSetCookieWithPath(value, "/")
              : PortalHeaders.rewriteSetCookie(value, threadId, port);
      rewritten.ifPresent(cookie -> responseHeaders.add("Set-Cookie", cookie));
    } else if (PortalHeaders.isValidHeaderToken(name) && !PortalHeaders.hasControlChars(value)) {
      responseHeaders.add(name, value);
    }
  }

  private static int incrementHeaderCount(int current) {
    var next = current + 1;
    if (next > MAX_HEADERS) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Portal upstream sent too many headers.");
    }
    return next;
  }

  private static int addHeaderBytes(int current, int lineLength) {
    var next = current + lineLength + 2;
    if (next > MAX_HEADER_TOTAL_BYTES) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Portal upstream headers exceed total size limit.");
    }
    return next;
  }
}
