/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound.Notification;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound.Response;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound.ServerRequest;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.function.Consumer;

/**
 * Persistent bidirectional JSON-RPC 2.0 client over stdio for {@code codex app-server}.
 *
 * <p>Delegates request correlation and subprocess transport to {@link JsonRpcChannel} and protocol
 * encoding to {@link CodexAppServerProtocol}.
 */
public final class CodexAppServerClient implements AutoCloseable {

  /** Launch and runtime configuration for {@link CodexAppServerClient}. */
  public record Options(
      List<String> command,
      Path workingDir,
      Map<String, String> env,
      boolean subscriptionMode,
      int maxLineChars,
      Duration requestTimeout,
      Duration shutdownGrace) {

    public Options {
      command = List.copyOf(Objects.requireNonNull(command, "command"));
      if (command.isEmpty()) {
        throw new IllegalArgumentException("command must not be empty");
      }
      env = env == null ? Map.of() : Map.copyOf(env);
      if (maxLineChars <= 0) {
        throw new IllegalArgumentException("maxLineChars must be positive");
      }
      Objects.requireNonNull(requestTimeout, "requestTimeout");
      if (requestTimeout.isZero() || requestTimeout.isNegative()) {
        throw new IllegalArgumentException("requestTimeout must be positive");
      }
      Objects.requireNonNull(shutdownGrace, "shutdownGrace");
      if (shutdownGrace.isNegative()) {
        throw new IllegalArgumentException("shutdownGrace must be non-negative");
      }
    }

    /** Standard persistent {@code codex app-server} options in subscription mode. */
    public static Options defaults(Path workingDir) {
      return new Options(
          List.of("codex", "app-server"),
          workingDir,
          Map.of(),
          true,
          CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS,
          Duration.ofSeconds(30),
          Duration.ofSeconds(3));
    }
  }

  /** Callbacks for server-initiated notifications, requests, and framing errors. */
  public record Handlers(
      Consumer<Notification> onNotification,
      Consumer<ServerRequest> onServerRequest,
      Consumer<Throwable> onError) {

    public static final Handlers NOOP = new Handlers(null, null, null);
  }

  private final JsonRpcChannel channel;

  private CodexAppServerClient(JsonRpcChannel channel) {
    this.channel = channel;
  }

  /**
   * Spawns a persistent {@code codex app-server} child process with the given options and handlers.
   */
  public static CodexAppServerClient start(Options options, Handlers handlers) throws IOException {
    return startWithBaseEnv(options, handlers, null);
  }

  /** Package-private test seam injecting inherited environment variables before scrubbing. */
  static CodexAppServerClient startWithBaseEnv(
      Options options, Handlers handlers, Map<String, String> inheritedEnv) throws IOException {
    Objects.requireNonNull(options, "options");
    Objects.requireNonNull(handlers, "handlers");
    return new CodexAppServerClient(JsonRpcChannel.start(options, handlers, inheritedEnv));
  }

  /** Sends {@code initialize}, awaits the server response, then sends {@code initialized}. */
  public Response initialize(String clientName, String clientVersion)
      throws IOException, InterruptedException {
    var id = channel.allocateId();
    var response =
        channel.request(
            id, CodexAppServerProtocol.initializeRequest(id, clientName, clientVersion));
    if (!response.isError()) {
      channel.writeLine(CodexAppServerProtocol.initializedNotification());
    }
    return response;
  }

  /** Starts a new Codex thread via {@code thread/start}. */
  public Response startThread(Map<String, Object> params) throws IOException, InterruptedException {
    var id = channel.allocateId();
    return channel.request(id, CodexAppServerProtocol.threadStartRequest(id, params));
  }

  /** Resumes an existing Codex thread via {@code thread/resume}. */
  public Response resumeThread(String threadId, Map<String, Object> extraParams)
      throws IOException, InterruptedException {
    var id = channel.allocateId();
    return channel.request(
        id, CodexAppServerProtocol.threadResumeRequest(id, threadId, extraParams));
  }

  /** Starts a turn with a single text input via {@code turn/start}. */
  public Response startTurn(String threadId, String text) throws IOException, InterruptedException {
    return startTurn(threadId, CodexAppServerProtocol.textInput(text), Map.of());
  }

  /** Starts a turn with structured input and optional extra parameters via {@code turn/start}. */
  public Response startTurn(
      String threadId, List<Map<String, Object>> input, Map<String, Object> extraParams)
      throws IOException, InterruptedException {
    var id = channel.allocateId();
    return channel.request(
        id, CodexAppServerProtocol.turnStartRequest(id, threadId, input, extraParams));
  }

  /** Steers an in-flight turn via {@code turn/steer} pinned to {@code expectedTurnId}. */
  public Response steerTurn(String threadId, String expectedTurnId, String text)
      throws IOException, InterruptedException {
    return steerTurn(threadId, expectedTurnId, CodexAppServerProtocol.textInput(text));
  }

  /** Steers an in-flight turn with structured input pinned to {@code expectedTurnId}. */
  public Response steerTurn(String threadId, String expectedTurnId, List<Map<String, Object>> input)
      throws IOException, InterruptedException {
    var id = channel.allocateId();
    return channel.request(
        id, CodexAppServerProtocol.turnSteerRequest(id, threadId, expectedTurnId, input));
  }

  /** Interrupts an active turn via {@code turn/interrupt}. */
  public Response interruptTurn(String threadId, String turnId)
      throws IOException, InterruptedException {
    var id = channel.allocateId();
    return channel.request(id, CodexAppServerProtocol.turnInterruptRequest(id, threadId, turnId));
  }

  /** Replies to a server-initiated approval request with {@code decision}. */
  public void respondApproval(Object requestId, String decision) throws IOException {
    channel.writeLine(CodexAppServerProtocol.approvalResponse(requestId, decision));
  }

  /**
   * Replies to a server-initiated {@code item/tool/requestUserInput} request with {@code answers}.
   */
  public void respondUserInput(Object requestId, Map<String, Object> answers) throws IOException {
    channel.writeLine(CodexAppServerProtocol.userInputResponse(requestId, answers));
  }

  /** Replies to a server-initiated request with a JSON-RPC error. */
  public void respondError(Object requestId, int code, String message) throws IOException {
    channel.writeLine(CodexAppServerProtocol.errorResponse(requestId, code, message));
  }

  /** Whether the underlying child process is currently alive. */
  public boolean isAlive() {
    return channel.isAlive();
  }

  @Override
  public void close() {
    channel.close();
  }
}
