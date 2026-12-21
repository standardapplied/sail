/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.SelectionKey;
import java.nio.channels.Selector;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.function.Function;

/**
 * Bounded {@code AF_UNIX} JSON client for {@link SailCompanySocket}. Sends one newline-delimited
 * JSON request and reads one bounded response line with a hard wall-clock timeout and byte ceiling.
 */
public final class CompanySocketClient {

  /** Default mounted socket path inside Sail agent containers. */
  public static final Path DEFAULT_SOCKET = Path.of("/run/sail/company.sock");

  /** Environment variable overriding the default company socket path. */
  public static final String SOCKET_ENV = "SAIL_COMPANY_SOCKET";

  /** Default end-to-end call timeout. */
  public static final Duration DEFAULT_TIMEOUT = Duration.ofSeconds(30);

  /** Extended timeout for 50 MiB workspace artifact publish and resumable cloud uploads. */
  public static final Duration UPLOAD_TIMEOUT = Duration.ofSeconds(135);

  /** Maximum accepted response line size (4 MiB). */
  public static final int MAX_RESPONSE_BYTES = 4 * 1024 * 1024;

  /** Exit code returned when the host responded {@code ok: true}. */
  public static final int EXIT_OK = 0;

  /** Exit code returned on host error, refusal, invalid CLI input, or transport failure. */
  public static final int EXIT_ERROR = 1;

  /** Exit code returned when the action suspended awaiting Sail Inbox approval or answer. */
  public static final int EXIT_APPROVAL_REQUIRED = 2;

  /** Structured result of one company socket call. */
  public record CallResult(String rawJson, boolean ok, String status, int exitCode) {}

  private CompanySocketClient() {}

  /**
   * Returns {@code true} when a company socket JSON request line invokes a potentially long-running
   * host-streamed file publish or streamed connector upload (requiring the 135 s upload timeout).
   */
  public static boolean isLongRunningRequest(String rawLine) {
    if (rawLine == null || rawLine.isBlank()) {
      return false;
    }
    try {
      var parsed = YamlUtil.parseJsonLine(rawLine, SailCompanySocket.MAX_REQUEST_BYTES);
      var action = parsed.get("action") instanceof String s ? s : "";
      if ("artifact_publish".equals(action)) {
        return true;
      }
      if ("connector_call".equals(action) && parsed.get("args") instanceof Map<?, ?> args) {
        return args.get("file_path") != null || args.get("artifact_id") != null;
      }
      return false;
    } catch (RuntimeException ignored) {
      return false;
    }
  }

  /**
   * Resolves the socket path: explicit {@code --socket} wins, then {@code SAIL_COMPANY_SOCKET},
   * then {@link #DEFAULT_SOCKET}.
   */
  public static Path resolveSocketPath(Path explicit, Function<String, String> env) {
    if (explicit != null) {
      return explicit;
    }
    var fromEnv = env == null ? null : env.apply(SOCKET_ENV);
    if (fromEnv != null && !fromEnv.isBlank()) {
      return Path.of(fromEnv.strip());
    }
    return DEFAULT_SOCKET;
  }

  /** Sends one company action using {@link #DEFAULT_TIMEOUT}. */
  public static CallResult call(Path socketPath, String action, Map<String, Object> args) {
    return call(socketPath, action, args, DEFAULT_TIMEOUT);
  }

  /**
   * Sends {@code action} and {@code args} over {@code socketPath}, returning a JSON-ready {@link
   * CallResult} even on connection failure or timeout so callers always receive valid JSON.
   */
  public static CallResult call(
      Path socketPath, String action, Map<String, Object> args, Duration timeout) {
    Objects.requireNonNull(socketPath, "socketPath");
    Objects.requireNonNull(action, "action");
    Objects.requireNonNull(timeout, "timeout");
    var payload = new LinkedHashMap<String, Object>();
    payload.put("action", action);
    payload.put("args", args == null ? Map.of() : args);
    var requestLine = YamlUtil.dumpJson(payload) + "\n";
    try {
      var raw = exchange(socketPath, requestLine, timeout);
      return classify(raw);
    } catch (IOException | IllegalArgumentException e) {
      var msg = e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage();
      var errJson = YamlUtil.dumpJson(CompanyReadActions.error(msg));
      return new CallResult(errJson, false, "error", EXIT_ERROR);
    }
  }

  private static CallResult classify(String rawJson) {
    if (rawJson.isBlank()) {
      var errJson =
          YamlUtil.dumpJson(CompanyReadActions.error("Empty response from company socket"));
      return new CallResult(errJson, false, "error", EXIT_ERROR);
    }
    var parsed = YamlUtil.parseJsonLine(rawJson, MAX_RESPONSE_BYTES);
    var ok = Boolean.TRUE.equals(parsed.get("ok"));
    var status = parsed.get("status") == null ? "" : String.valueOf(parsed.get("status"));
    int exitCode;
    if (ok) {
      exitCode = EXIT_OK;
    } else if ("approval_required".equals(status) || "awaiting_answer".equals(status)) {
      exitCode = EXIT_APPROVAL_REQUIRED;
    } else {
      exitCode = EXIT_ERROR;
    }
    return new CallResult(rawJson, ok, status, exitCode);
  }

  private static String exchange(Path socketPath, String requestLine, Duration timeout)
      throws IOException {
    var deadlineNanos = System.nanoTime() + timeout.toNanos();
    try (var channel = SocketChannel.open(StandardProtocolFamily.UNIX);
        var selector = Selector.open()) {
      channel.configureBlocking(false);
      var key = channel.register(selector, 0);
      connect(channel, selector, key, UnixDomainSocketAddress.of(socketPath), deadlineNanos);
      CompanyWire.writeAll(
          channel,
          selector,
          key,
          ByteBuffer.wrap(requestLine.getBytes(StandardCharsets.UTF_8)),
          deadlineNanos,
          "Timed out writing request to company socket");
      var read =
          CompanyWire.readBoundedLine(
              channel,
              selector,
              key,
              MAX_RESPONSE_BYTES,
              deadlineNanos,
              "Timed out waiting for company socket response");
      if (read == null) {
        return "";
      }
      if (read.oversized()) {
        throw new IOException("Response exceeded maximum size of " + MAX_RESPONSE_BYTES + " bytes");
      }
      return read.line();
    }
  }

  private static void connect(
      SocketChannel channel,
      Selector selector,
      SelectionKey key,
      UnixDomainSocketAddress address,
      long deadlineNanos)
      throws IOException {
    if (channel.connect(address)) {
      return;
    }
    key.interestOps(SelectionKey.OP_CONNECT);
    while (!channel.finishConnect()) {
      CompanyWire.awaitReady(selector, deadlineNanos, "Timed out connecting to company socket");
    }
  }
}
