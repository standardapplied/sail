/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import com.sun.net.httpserver.Headers;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/**
 * Shared HTTP/1.1 body-streaming helpers for {@link PortalProxy} and {@link PortalTcpDoor} with
 * immediate flushing per chunk/read for unbuffered SSE delivery and strict chunk/trailer framing so
 * misaligned or truncated sockets are never returned to {@link PortalConnectionPool}.
 */
final class PortalStreams {

  private PortalStreams() {}

  /** Reads a bounded HTTP/1.1 request body (fixed Content-Length or Transfer-Encoding: chunked). */
  static byte[] readBoundedBody(InputStream in, Headers headers, int maxBodyBytes)
      throws IOException {
    if (headers.getFirst("Transfer-Encoding") != null) {
      return readChunkedBody(in, maxBodyBytes);
    }
    var declared = headers.getFirst("Content-Length");
    if (declared == null) {
      return new byte[0];
    }
    var length = PortalWire.parseRequestContentLength(declared);
    if (length > maxBodyBytes) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE, "Portal request body exceeds the configured limit.");
    }
    if (length == 0) {
      return new byte[0];
    }
    var body = in.readNBytes((int) length);
    if (body.length < length) {
      throw new IOException("Truncated HTTP request body.");
    }
    return body;
  }

  private static byte[] readChunkedBody(InputStream in, int maxBodyBytes) throws IOException {
    var out = new ByteArrayOutputStream();
    var remainingBudget = maxBodyBytes;
    while (true) {
      var sizeLine = PortalWire.readHeaderLine(in);
      if (sizeLine == null) {
        throw new IOException("Truncated chunked HTTP request body.");
      }
      var chunkSize = PortalWire.parseChunkSize(sizeLine);
      if (chunkSize == 0) {
        if (!drainTrailers(in)) {
          throw new IOException("Truncated chunked HTTP request trailers.");
        }
        return out.toByteArray();
      }
      if (chunkSize > remainingBudget) {
        throw new ApiException(
            ErrorCode.REQUEST_TOO_LARGE, "Portal request body exceeds the configured limit.");
      }
      if (!copyFixed(in, out, chunkSize) || !"".equals(PortalWire.readHeaderLine(in))) {
        throw new IOException("Truncated chunked HTTP request body.");
      }
      remainingBudget -= (int) chunkSize;
    }
  }

  /** Copies an HTTP/1.1 chunked body to a de-chunked sink; returns {@code true} on clean EOF. */
  static boolean copyChunked(InputStream in, OutputStream out) throws IOException {
    while (true) {
      var sizeLine = PortalWire.readHeaderLine(in);
      if (sizeLine == null) {
        return false;
      }
      var chunkSize = PortalWire.parseChunkSize(sizeLine);
      if (chunkSize == 0) {
        if (!drainTrailers(in)) {
          return false;
        }
        out.flush();
        return true;
      }
      if (!copyFixed(in, out, chunkSize)) {
        return false;
      }
      out.flush();
      if (!"".equals(PortalWire.readHeaderLine(in))) {
        return false;
      }
    }
  }

  /**
   * Re-frames an HTTP/1.1 chunked upstream stream directly to a raw TCP client with per-chunk
   * flush.
   */
  static boolean writeChunkedStream(InputStream upstream, OutputStream client) throws IOException {
    while (true) {
      var sizeLine = PortalWire.readHeaderLine(upstream);
      if (sizeLine == null) {
        return false;
      }
      var chunkSize = PortalWire.parseChunkSize(sizeLine);
      if (chunkSize == 0) {
        if (!drainTrailers(upstream)) {
          return false;
        }
        client.write("0\r\n\r\n".getBytes(StandardCharsets.ISO_8859_1));
        client.flush();
        return true;
      }
      client.write((Long.toHexString(chunkSize) + "\r\n").getBytes(StandardCharsets.ISO_8859_1));
      if (!copyFixed(upstream, client, chunkSize)) {
        return false;
      }
      client.write("\r\n".getBytes(StandardCharsets.ISO_8859_1));
      client.flush();
      if (!"".equals(PortalWire.readHeaderLine(upstream))) {
        return false;
      }
    }
  }

  /** Copies exactly {@code remaining} bytes; returns {@code false} if upstream truncated early. */
  static boolean copyFixed(InputStream in, OutputStream out, long remaining) throws IOException {
    var buffer = new byte[8192];
    var left = remaining;
    while (left > 0) {
      var read = in.read(buffer, 0, (int) Math.min(buffer.length, left));
      if (read < 0) {
        return false;
      }
      out.write(buffer, 0, read);
      left -= read;
    }
    return true;
  }

  /**
   * Copies an unframed EOF-delimited stream flushing every read for live SSE/streaming responses.
   */
  static void copyStreaming(InputStream in, OutputStream out) throws IOException {
    var buffer = new byte[8192];
    int read;
    while ((read = in.read(buffer)) >= 0) {
      out.write(buffer, 0, read);
      out.flush();
    }
  }

  /**
   * Consumes optional HTTP chunk trailers up to the terminating empty line with strict header count
   * and byte bounds; returns {@code false} on premature EOF.
   */
  static boolean drainTrailers(InputStream in) throws IOException {
    var count = 0;
    var totalBytes = 0;
    while (true) {
      var trailer = PortalWire.readHeaderLine(in);
      if (trailer == null) {
        return false;
      }
      if (trailer.isEmpty()) {
        return true;
      }
      count++;
      totalBytes += trailer.length() + 2;
      if (count > PortalWire.MAX_HEADERS || totalBytes > PortalWire.MAX_HEADER_TOTAL_BYTES) {
        throw new IOException("Chunked response trailers exceed limit.");
      }
    }
  }
}
