/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/**
 * Pure-JDK RFC 6455 HTTP upgrade handshake for {@value #CONNECT_PATH}. Accepts bearer credentials
 * exclusively from the {@code Authorization} header and rejects query-string parameters.
 */
public final class WebSocketHandshake {

  public static final String CONNECT_PATH = "/v1/runner/connect";

  private static final String WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
  private static final int MAX_HEADER_BYTES = 16 * 1024;

  public record Request(String method, String rawTarget, String wsKey, String bearerToken) {}

  public static final class Rejected extends IOException {
    private final int status;
    private final String reason;

    public Rejected(int status, String reason) {
      super(status + " " + reason);
      this.status = status;
      this.reason = reason;
    }

    public int status() {
      return status;
    }

    public String reason() {
      return reason;
    }
  }

  private WebSocketHandshake() {}

  public static Request read(InputStream in) throws IOException {
    var lines = readHeaderBlock(in).split("\r\n");
    if (lines.length == 0 || lines[0].isBlank()) {
      throw new Rejected(400, "Bad Request");
    }
    var parts = lines[0].split(" ");
    if (parts.length != 3 || !"HTTP/1.1".equals(parts[2])) {
      throw new Rejected(400, "Bad Request");
    }
    validateTarget(parts[0], parts[1]);
    var headers = parseHeaders(lines);
    validateUpgradeHeaders(headers);
    return new Request(
        parts[0], parts[1], headers.get("sec-websocket-key"), requireBearer(headers));
  }

  public static void writeSwitchingProtocols(OutputStream out, String wsKey) throws IOException {
    var response =
        "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Accept: "
            + computeAccept(wsKey)
            + "\r\n\r\n";
    out.write(response.getBytes(StandardCharsets.US_ASCII));
    out.flush();
  }

  public static void writeHttpError(OutputStream out, int status, String reason)
      throws IOException {
    var body = (status + " " + reason + "\n").getBytes(StandardCharsets.UTF_8);
    var response =
        "HTTP/1.1 "
            + status
            + " "
            + reason
            + "\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: "
            + body.length
            + "\r\nConnection: close\r\n\r\n";
    out.write(response.getBytes(StandardCharsets.US_ASCII));
    out.write(body);
    out.flush();
  }

  private static void validateTarget(String method, String target) throws Rejected {
    if (!"GET".equals(method)) {
      throw new Rejected(405, "Method Not Allowed");
    }
    if (target.contains("?")) {
      throw new Rejected(400, "Query Parameters Forbidden");
    }
    if (!CONNECT_PATH.equals(target)) {
      throw new Rejected(404, "Not Found");
    }
  }

  private static String requireBearer(Map<String, String> headers) throws Rejected {
    var auth = headers.get("authorization");
    if (auth == null || !auth.regionMatches(true, 0, "Bearer ", 0, 7)) {
      throw new Rejected(401, "Unauthorized");
    }
    var token = auth.substring(7).strip();
    if (token.isEmpty()) {
      throw new Rejected(401, "Unauthorized");
    }
    return token;
  }

  private static void validateUpgradeHeaders(Map<String, String> headers) throws Rejected {
    var upgrade = headers.getOrDefault("upgrade", "");
    var connection = headers.getOrDefault("connection", "").toLowerCase(Locale.ROOT);
    var version = headers.getOrDefault("sec-websocket-version", "");
    var key = headers.get("sec-websocket-key");
    if (!"websocket".equalsIgnoreCase(upgrade)
        || !connection.contains("upgrade")
        || !"13".equals(version)
        || key == null
        || key.isBlank()) {
      throw new Rejected(400, "Bad WebSocket Upgrade");
    }
  }

  private static String computeAccept(String key) {
    try {
      var digest = MessageDigest.getInstance("SHA-1");
      var hash = digest.digest((key + WS_GUID).getBytes(StandardCharsets.US_ASCII));
      return Base64.getEncoder().encodeToString(hash);
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("SHA-1 unavailable", e);
    }
  }

  private static String readHeaderBlock(InputStream in) throws IOException {
    var out = new ByteArrayOutputStream();
    var delim = new byte[] {'\r', '\n', '\r', '\n'};
    var matched = 0;
    while (out.size() < MAX_HEADER_BYTES) {
      var b = in.read();
      if (b < 0) {
        throw new EOFException("EOF during WebSocket handshake.");
      }
      out.write(b);
      matched = b == delim[matched] ? matched + 1 : (b == '\r' ? 1 : 0);
      if (matched == delim.length) {
        return out.toString(StandardCharsets.ISO_8859_1);
      }
    }
    throw new Rejected(431, "Request Header Fields Too Large");
  }

  private static Map<String, String> parseHeaders(String[] lines) {
    var headers = new LinkedHashMap<String, String>();
    for (var i = 1; i < lines.length; i++) {
      var colon = lines[i].indexOf(':');
      if (colon > 0) {
        var name = lines[i].substring(0, colon).strip().toLowerCase(Locale.ROOT);
        var value = lines[i].substring(colon + 1).strip();
        headers.merge(name, value, (prev, next) -> prev + ", " + next);
      }
    }
    return headers;
  }
}
