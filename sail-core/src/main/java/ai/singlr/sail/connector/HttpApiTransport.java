/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.io.BufferedInputStream;
import java.io.FilterInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.SNIHostName;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.SSLSocketFactory;

/**
 * IP-pinned TLS/HTTP/1.1 transport shared by {@code http_api} and OAuth connector providers.
 * Connects a plain TCP {@link Socket} directly to a pre-validated {@link InetAddress} (with
 * connect-only fallback across up to two validated addresses for dual-stack hosts), wraps it with
 * explicit {@code peerHost} via {@link SSLSocketFactory#createSocket(Socket, String, int, boolean)}
 * for TLS SNI and RFC 2818 HTTPS hostname verification, enforces a single end-to-end wall-clock
 * deadline (&lt; host socket timeout) across connect, handshake, headers, and body reads, refuses
 * redirects, and bounds response reads via {@link PinnedHttp1Reader}.
 */
final class HttpApiTransport {

  static final int CONNECT_TIMEOUT_MS = 5_000;
  static final int TOTAL_DEADLINE_MS = 25_000;
  private static final int HTTPS_PORT = 443;
  private static final int MAX_ADDRESS_ATTEMPTS = 2;
  private static final Set<String> SAFE_RESPONSE_HEADERS =
      Set.of(
          "content-type",
          "etag",
          "location",
          "range",
          "retry-after",
          "x-request-id",
          "x-ratelimit-remaining");

  private HttpApiTransport() {}

  static HttpApiConnectorProvider.HttpExecutor pinnedTlsExecutor(int maxResponseBytes) {
    return pinnedTlsExecutor(
        maxResponseBytes,
        (SSLSocketFactory) SSLSocketFactory.getDefault(),
        HTTPS_PORT,
        CONNECT_TIMEOUT_MS,
        TOTAL_DEADLINE_MS);
  }

  static HttpApiConnectorProvider.HttpExecutor pinnedTlsExecutor(
      int maxResponseBytes,
      SSLSocketFactory sslFactory,
      int port,
      int connectTimeoutMs,
      int totalDeadlineMs) {
    return (method, uri, pinnedAddresses, headers, body) -> {
      var deadlineNanos = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(totalDeadlineMs);
      var bodyBytes = body == null ? null : body.getBytes(StandardCharsets.UTF_8);
      return sendPinnedBytes(
          method,
          uri,
          pinnedAddresses,
          headers,
          bodyBytes,
          maxResponseBytes,
          sslFactory,
          port,
          connectTimeoutMs,
          deadlineNanos);
    };
  }

  static HttpApiConnectorProvider.HttpExecutor.HttpResult sendPinnedBytes(
      String method,
      URI uri,
      InetAddress[] pinnedAddresses,
      Map<String, String> headers,
      byte[] bodyBytes,
      int maxResponseBytes,
      long deadlineNanos)
      throws IOException {
    return sendPinnedBytes(
        method,
        uri,
        pinnedAddresses,
        headers,
        bodyBytes,
        maxResponseBytes,
        (SSLSocketFactory) SSLSocketFactory.getDefault(),
        HTTPS_PORT,
        CONNECT_TIMEOUT_MS,
        deadlineNanos);
  }

  private static HttpApiConnectorProvider.HttpExecutor.HttpResult sendPinnedBytes(
      String method,
      URI uri,
      InetAddress[] pinnedAddresses,
      Map<String, String> headers,
      byte[] bodyBytes,
      int maxResponseBytes,
      SSLSocketFactory sslFactory,
      int port,
      int connectTimeoutMs,
      long deadlineNanos)
      throws IOException {
    var host = stripTrailingDots(uri.getHost());
    var raw = connectRaw(pinnedAddresses, port, connectTimeoutMs, deadlineNanos);
    SSLSocket socket;
    try {
      socket = (SSLSocket) sslFactory.createSocket(raw, host, port, true);
    } catch (IOException | RuntimeException wrapFailed) {
      closeQuietly(raw);
      throw wrapFailed;
    }
    try (var tls = socket) {
      tls.setSoTimeout(remainingMillis(deadlineNanos));
      var sslParams = tls.getSSLParameters();
      sslParams.setEndpointIdentificationAlgorithm("HTTPS");
      sslParams.setServerNames(List.of(new SNIHostName(host)));
      tls.setSSLParameters(sslParams);
      tls.startHandshake();

      tls.setSoTimeout(remainingMillis(deadlineNanos));
      writeRequest(tls, method, uri, host, headers, bodyBytes);
      var in = new BufferedInputStream(new DeadlineInputStream(tls, deadlineNanos));
      return PinnedHttp1Reader.readResponse(in, method, maxResponseBytes);
    }
  }

  static Map<String, String> filterAndScrubHeaders(
      Map<String, String> rawHeaders, Collection<String> secrets) {
    var out = new LinkedHashMap<String, String>();
    if (rawHeaders == null) {
      return out;
    }
    for (var entry : rawHeaders.entrySet()) {
      var lower = entry.getKey().toLowerCase(Locale.ROOT);
      if (SAFE_RESPONSE_HEADERS.contains(lower)) {
        out.put(lower, SecretScrubber.scrub(entry.getValue(), secrets));
      }
    }
    return out;
  }

  private static Socket connectRaw(
      InetAddress[] pinnedAddresses, int port, int connectTimeoutMs, long deadlineNanos)
      throws IOException {
    var attempts = Math.min(MAX_ADDRESS_ATTEMPTS, pinnedAddresses.length);
    IOException lastFailure = null;
    for (var i = 0; i < attempts; i++) {
      var budget = Math.min(connectTimeoutMs, remainingMillis(deadlineNanos));
      var raw = new Socket();
      try {
        raw.connect(new InetSocketAddress(pinnedAddresses[i], port), budget);
        return raw;
      } catch (IOException failed) {
        closeQuietly(raw);
        lastFailure = failed;
      }
    }
    throw lastFailure != null
        ? lastFailure
        : new IOException("No validated addresses available to connect.");
  }

  static int remainingMillis(long deadlineNanos) throws SocketTimeoutException {
    var remainingNanos = deadlineNanos - System.nanoTime();
    if (remainingNanos <= 0L) {
      throw new SocketTimeoutException("Connector HTTP request exceeded total deadline.");
    }
    var ms = TimeUnit.NANOSECONDS.toMillis(remainingNanos);
    return (int) Math.max(1L, Math.min(Integer.MAX_VALUE, ms));
  }

  private static void closeQuietly(Socket socket) {
    try {
      socket.close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static void writeRequest(
      SSLSocket socket,
      String method,
      URI uri,
      String host,
      Map<String, String> headers,
      byte[] bodyBytes)
      throws IOException {
    var rawPath = uri.getRawPath();
    var target =
        (rawPath == null || rawPath.isEmpty() ? "/" : rawPath)
            + (uri.getRawQuery() == null ? "" : "?" + uri.getRawQuery());
    var req = new StringBuilder();
    req.append(method).append(' ').append(target).append(" HTTP/1.1\r\n");
    req.append("Host: ").append(host).append("\r\n");
    req.append("Connection: close\r\n");
    req.append("Accept-Encoding: identity\r\n");
    for (var entry : headers.entrySet()) {
      req.append(entry.getKey()).append(": ").append(entry.getValue()).append("\r\n");
    }
    if (bodyBytes != null) {
      req.append("Content-Length: ").append(bodyBytes.length).append("\r\n");
    }
    req.append("\r\n");
    var out = socket.getOutputStream();
    out.write(req.toString().getBytes(StandardCharsets.ISO_8859_1));
    if (bodyBytes != null && bodyBytes.length > 0) {
      out.write(bodyBytes);
    }
    out.flush();
  }

  private static String stripTrailingDots(String host) {
    var end = host.length();
    while (end > 0 && host.charAt(end - 1) == '.') {
      end--;
    }
    return host.substring(0, end);
  }

  /** Refreshes {@code SO_TIMEOUT} before every socket read so slow-loris drips cannot overrun. */
  private static final class DeadlineInputStream extends FilterInputStream {
    private final Socket socket;
    private final long deadlineNanos;

    private DeadlineInputStream(Socket socket, long deadlineNanos) throws IOException {
      super(socket.getInputStream());
      this.socket = socket;
      this.deadlineNanos = deadlineNanos;
    }

    @Override
    public int read() throws IOException {
      socket.setSoTimeout(remainingMillis(deadlineNanos));
      return in.read();
    }

    @Override
    public int read(byte[] b, int off, int len) throws IOException {
      socket.setSoTimeout(remainingMillis(deadlineNanos));
      return in.read(b, off, len);
    }
  }
}
