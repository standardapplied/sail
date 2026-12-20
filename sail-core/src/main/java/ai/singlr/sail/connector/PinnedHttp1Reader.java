/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.io.IOException;
import java.io.InputStream;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/**
 * Bounded HTTP/1.1 response status and header parser delegating body framing to {@link
 * Http1BodyReader}.
 */
final class PinnedHttp1Reader {

  private static final int MAX_HEADER_COUNT = 128;
  private static final int MAX_INTERIM_RESPONSES = 5;

  private PinnedHttp1Reader() {}

  static HttpApiConnectorProvider.HttpExecutor.HttpResult readResponse(
      InputStream in, String method, int maxResponseBytes) throws IOException {
    var status = 0;
    Map<String, String> headers = Map.of();
    var interimCount = 0;
    while (true) {
      var statusLine = Http1BodyReader.readLine(in);
      if (statusLine == null) {
        throw new IOException("Upstream closed connection before HTTP status line.");
      }
      status = parseStatusCode(statusLine);
      headers = readHeaders(in);
      if (status >= 100 && status < 200 && status != 101) {
        if (++interimCount > MAX_INTERIM_RESPONSES) {
          throw new IOException("Upstream sent too many interim 1xx HTTP responses.");
        }
        continue;
      }
      break;
    }
    if ("HEAD".equals(method)
        || status == 204
        || status == 304
        || (status >= 100 && status < 200)) {
      return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
          status, headers, new byte[0], false);
    }
    var te = headers.getOrDefault("transfer-encoding", "").toLowerCase(Locale.ROOT);
    var body =
        te.contains("chunked")
            ? Http1BodyReader.readChunked(in, maxResponseBytes)
            : Http1BodyReader.readPlain(
                in, parseContentLength(headers.get("content-length")), maxResponseBytes);
    return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
        status, headers, body.bytes(), body.truncated());
  }

  private static Map<String, String> readHeaders(InputStream in) throws IOException {
    var headers = new LinkedHashMap<String, String>();
    var count = 0;
    while (true) {
      var line = Http1BodyReader.readLine(in);
      if (line == null || line.isEmpty()) {
        return headers;
      }
      if (++count > MAX_HEADER_COUNT) {
        throw new IOException("Upstream sent too many HTTP response headers.");
      }
      var colon = line.indexOf(':');
      if (colon > 0) {
        var name = line.substring(0, colon).trim().toLowerCase(Locale.ROOT);
        var val = line.substring(colon + 1).trim();
        headers.merge(name, val, (prev, next) -> prev + ", " + next);
      }
    }
  }

  private static int parseStatusCode(String statusLine) throws IOException {
    var parts = statusLine.split(" ", 3);
    if (parts.length < 2 || !parts[0].startsWith("HTTP/1.")) {
      throw new IOException("Invalid HTTP response status line.");
    }
    try {
      return Integer.parseInt(parts[1]);
    } catch (NumberFormatException e) {
      throw new IOException("Invalid HTTP status code.", e);
    }
  }

  private static long parseContentLength(String raw) {
    if (raw == null || raw.isBlank()) {
      return -1L;
    }
    try {
      return Math.max(0L, Long.parseLong(raw.trim()));
    } catch (NumberFormatException e) {
      return -1L;
    }
  }
}
