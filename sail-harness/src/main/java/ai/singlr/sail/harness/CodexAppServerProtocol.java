/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Pure newline-delimited JSON-RPC 2.0 protocol codec for persistent {@code codex app-server}
 * sessions: outbound request/notification/response encoders and inbound frame/event classification.
 */
public final class CodexAppServerProtocol {

  /** Default per-line character ceiling (1 MiB) for inbound JSON-RPC frames. */
  public static final int DEFAULT_MAX_LINE_CHARS = 1 << 20;

  /** Standard JSON-RPC 2.0 error code for an unsupported method. */
  public static final int METHOD_NOT_FOUND = -32601;

  private CodexAppServerProtocol() {}

  /** Structured item categories emitted by {@code codex app-server}. */
  public enum ItemKind {
    AGENT_MESSAGE("agentMessage"),
    REASONING("reasoning"),
    COMMAND_EXECUTION("commandExecution"),
    FILE_CHANGE("fileChange"),
    MCP_TOOL_CALL("mcpToolCall");

    private final String wireName;

    ItemKind(String wireName) {
      this.wireName = wireName;
    }

    public String wireName() {
      return wireName;
    }

    /** Resolves an item kind from its wire name, or {@code null} for unrecognized kinds. */
    public static ItemKind fromWire(String wireName) {
      if (wireName == null) {
        return null;
      }
      return switch (wireName) {
        case "agentMessage" -> AGENT_MESSAGE;
        case "reasoning" -> REASONING;
        case "commandExecution" -> COMMAND_EXECUTION;
        case "fileChange" -> FILE_CHANGE;
        case "mcpToolCall" -> MCP_TOOL_CALL;
        default -> null;
      };
    }
  }

  /** JSON-RPC 2.0 error payload. */
  public record RpcError(int code, String message, Object data) {}

  /** Top-level inbound frame from {@code codex app-server}. */
  public sealed interface Inbound {
    /** Response to a client-initiated JSON-RPC request ({@code id} is null on id-less errors). */
    record Response(String id, Map<String, Object> result, RpcError error) implements Inbound {
      public boolean isError() {
        return error != null;
      }
    }

    /** Server-to-client notification carrying a classified {@link Event}. */
    record Notification(String method, Map<String, Object> params, Event event)
        implements Inbound {}

    /** Server-initiated bidirectional request requiring a client response with {@code rawId}. */
    record ServerRequest(
        Object rawId,
        String id,
        String method,
        Map<String, Object> params,
        ApprovalRequest approval)
        implements Inbound {}
  }

  /** Classified notification events from {@code codex app-server}. */
  public sealed interface Event {
    record TurnStarted(String threadId, String turnId) implements Event {}

    record TurnCompleted(
        String threadId,
        String turnId,
        String status,
        String errorMessage,
        Map<String, Object> rawTurn)
        implements Event {}

    record ItemDelta(ItemKind kind, String itemId, String delta, Map<String, Object> params)
        implements Event {}

    record ItemLifecycle(String phase, ItemKind kind, String itemId, Map<String, Object> item)
        implements Event {}

    record UnknownNotification(String method, Map<String, Object> params) implements Event {}
  }

  /** Classified server-initiated approval or user-input requests. */
  public sealed interface ApprovalRequest {
    Object requestId();

    record CommandExecution(
        Object requestId, String itemId, String command, String cwd, Map<String, Object> params)
        implements ApprovalRequest {}

    record FileChange(
        Object requestId,
        String itemId,
        List<Map<String, Object>> changes,
        Map<String, Object> params)
        implements ApprovalRequest {}

    record UserInput(
        Object requestId,
        String itemId,
        String prompt,
        List<Map<String, Object>> questions,
        Map<String, Object> params)
        implements ApprovalRequest {}

    record Other(Object requestId, String method, Map<String, Object> params)
        implements ApprovalRequest {}
  }

  /** Builds a JSON-RPC 2.0 {@code initialize} request. */
  public static String initializeRequest(String id, String clientName, String clientVersion) {
    var clientInfo =
        object(
            "name",
            Strings.requireNonBlank(clientName, "clientName"),
            "title",
            clientName,
            "version",
            Strings.requireNonBlank(clientVersion, "clientVersion"));
    return request(id, "initialize", object("clientInfo", clientInfo));
  }

  /** Builds the JSON-RPC 2.0 {@code initialized} notification sent after {@code initialize}. */
  public static String initializedNotification() {
    return YamlUtil.dumpJson(object("jsonrpc", "2.0", "method", "initialized", "params", object()));
  }

  /** Builds a JSON-RPC 2.0 {@code thread/start} request. */
  public static String threadStartRequest(String id, Map<String, Object> params) {
    return request(id, "thread/start", params == null ? object() : new LinkedHashMap<>(params));
  }

  /** Builds a JSON-RPC 2.0 {@code thread/resume} request. */
  public static String threadResumeRequest(
      String id, String threadId, Map<String, Object> extraParams) {
    var params =
        extraParams == null
            ? new LinkedHashMap<String, Object>()
            : new LinkedHashMap<>(extraParams);
    params.put("threadId", Strings.requireNonBlank(threadId, "threadId"));
    return request(id, "thread/resume", params);
  }

  /** Builds a JSON-RPC 2.0 {@code turn/start} request. */
  public static String turnStartRequest(
      String id,
      String threadId,
      List<Map<String, Object>> input,
      Map<String, Object> extraParams) {
    var params =
        extraParams == null
            ? new LinkedHashMap<String, Object>()
            : new LinkedHashMap<>(extraParams);
    params.put("threadId", Strings.requireNonBlank(threadId, "threadId"));
    params.put("input", Objects.requireNonNull(input, "input"));
    return request(id, "turn/start", params);
  }

  /** Builds a JSON-RPC 2.0 {@code turn/steer} request carrying {@code expectedTurnId}. */
  public static String turnSteerRequest(
      String id, String threadId, String expectedTurnId, List<Map<String, Object>> input) {
    var params =
        object(
            "threadId",
            Strings.requireNonBlank(threadId, "threadId"),
            "expectedTurnId",
            Strings.requireNonBlank(expectedTurnId, "expectedTurnId"),
            "input",
            Objects.requireNonNull(input, "input"));
    return request(id, "turn/steer", params);
  }

  /** Builds a JSON-RPC 2.0 {@code turn/interrupt} request. */
  public static String turnInterruptRequest(String id, String threadId, String turnId) {
    var params =
        object(
            "threadId",
            Strings.requireNonBlank(threadId, "threadId"),
            "turnId",
            Strings.requireNonBlank(turnId, "turnId"));
    return request(id, "turn/interrupt", params);
  }

  /** Builds a single-element text input list for {@code turn/start} and {@code turn/steer}. */
  public static List<Map<String, Object>> textInput(String text) {
    return List.of(object("type", "text", "text", Objects.requireNonNull(text, "text")));
  }

  /** Builds a JSON-RPC 2.0 response answering an approval request with {@code decision}. */
  public static String approvalResponse(Object requestId, String decision) {
    Objects.requireNonNull(requestId, "requestId");
    return YamlUtil.dumpJson(
        object(
            "jsonrpc",
            "2.0",
            "id",
            requestId,
            "result",
            object("decision", Strings.requireNonBlank(decision, "decision"))));
  }

  /** Builds a JSON-RPC 2.0 response answering a {@code item/tool/requestUserInput} request. */
  public static String userInputResponse(Object requestId, Map<String, Object> answers) {
    Objects.requireNonNull(requestId, "requestId");
    return YamlUtil.dumpJson(
        object(
            "jsonrpc",
            "2.0",
            "id",
            requestId,
            "result",
            object("answers", Objects.requireNonNull(answers, "answers"))));
  }

  /** Builds a JSON-RPC 2.0 error response to a server-initiated request. */
  public static String errorResponse(Object requestId, int code, String message) {
    Objects.requireNonNull(requestId, "requestId");
    return YamlUtil.dumpJson(
        object(
            "jsonrpc",
            "2.0",
            "id",
            requestId,
            "error",
            object("code", code, "message", Objects.requireNonNullElse(message, ""))));
  }

  /**
   * Parses and classifies one inbound JSON-RPC 2.0 line subject to {@code maxLineChars}.
   *
   * @throws IllegalArgumentException if the line exceeds {@code maxLineChars}, is malformed JSON,
   *     or lacks {@code method}, {@code result}, and {@code error}
   */
  public static Inbound parseLine(String line, int maxLineChars) {
    var message = YamlUtil.parseJsonLine(line, maxLineChars);
    var rawId = message.get("id");
    var method = text(message, "method");
    if (method == null) {
      return parseResponse(rawId, message);
    }
    var params = map(message.get("params"));
    if (rawId != null) {
      return new Inbound.ServerRequest(
          rawId, String.valueOf(rawId), method, params, classifyApproval(rawId, method, params));
    }
    return new Inbound.Notification(method, params, classifyNotification(method, params));
  }

  private static Inbound.Response parseResponse(Object rawId, Map<String, Object> message) {
    var hasResult = message.containsKey("result");
    var hasError = message.containsKey("error") && message.get("error") != null;
    if (!hasResult && !hasError) {
      throw new IllegalArgumentException(
          "Invalid JSON-RPC frame: missing method, result, and error");
    }
    var id = rawId == null ? null : String.valueOf(rawId);
    if (hasError) {
      var rawError = message.get("error");
      if (rawError instanceof Map<?, ?>) {
        var err = map(rawError);
        var code = err.get("code") instanceof Number n ? n.intValue() : -32000;
        var msg = Objects.requireNonNullElse(text(err, "message"), "Unknown JSON-RPC error");
        return new Inbound.Response(id, Map.of(), new RpcError(code, msg, err.get("data")));
      }
      return new Inbound.Response(
          id, Map.of(), new RpcError(-32000, String.valueOf(rawError), null));
    }
    return new Inbound.Response(id, map(message.get("result")), null);
  }

  private static Event classifyNotification(String method, Map<String, Object> params) {
    var deltaKind = deltaKindOf(method);
    if (deltaKind != null) {
      return new Event.ItemDelta(deltaKind, text(params, "itemId"), deltaText(params), params);
    }
    return switch (method) {
      case "turn/started" -> {
        var turn = map(params.get("turn"));
        yield new Event.TurnStarted(text(params, "threadId"), text(turn, "id"));
      }
      case "turn/completed" -> {
        var turn = map(params.get("turn"));
        var error = map(turn.get("error"));
        yield new Event.TurnCompleted(
            text(params, "threadId"),
            text(turn, "id"),
            text(turn, "status"),
            text(error, "message"),
            turn);
      }
      case "item/started", "item/completed" -> {
        var item = map(params.get("item"));
        yield new Event.ItemLifecycle(
            method, ItemKind.fromWire(text(item, "type")), text(item, "id"), item);
      }
      default -> new Event.UnknownNotification(method, params);
    };
  }

  private static ItemKind deltaKindOf(String method) {
    return switch (method) {
      case "item/agentMessage/delta" -> ItemKind.AGENT_MESSAGE;
      case "item/reasoning/delta", "item/reasoning/textDelta", "item/reasoning/summaryTextDelta" ->
          ItemKind.REASONING;
      case "item/commandExecution/delta", "item/commandExecution/outputDelta" ->
          ItemKind.COMMAND_EXECUTION;
      case "item/fileChange/delta", "item/fileChange/outputDelta" -> ItemKind.FILE_CHANGE;
      case "item/mcpToolCall/delta", "item/mcpToolCall/progress" -> ItemKind.MCP_TOOL_CALL;
      default -> null;
    };
  }

  private static String deltaText(Map<String, Object> params) {
    var delta = text(params, "delta");
    if (delta != null) {
      return delta;
    }
    var message = text(params, "message");
    return message != null ? message : "";
  }

  private static ApprovalRequest classifyApproval(
      Object rawId, String method, Map<String, Object> params) {
    var itemId = text(params, "itemId");
    return switch (method) {
      case "item/commandExecution/requestApproval" ->
          new ApprovalRequest.CommandExecution(
              rawId, itemId, text(params, "command"), text(params, "cwd"), params);
      case "item/fileChange/requestApproval" ->
          new ApprovalRequest.FileChange(rawId, itemId, maps(params.get("changes")), params);
      case "item/tool/requestUserInput" ->
          new ApprovalRequest.UserInput(
              rawId, itemId, text(params, "prompt"), maps(params.get("questions")), params);
      default -> new ApprovalRequest.Other(rawId, method, params);
    };
  }

  private static String request(String id, String method, Map<String, Object> params) {
    return YamlUtil.dumpJson(
        object(
            "jsonrpc",
            "2.0",
            "id",
            Strings.requireNonBlank(id, "id"),
            "method",
            method,
            "params",
            params));
  }

  private static Map<String, Object> object(Object... pairs) {
    var map = new LinkedHashMap<String, Object>();
    for (var i = 0; i < pairs.length; i += 2) {
      map.put((String) pairs[i], pairs[i + 1]);
    }
    return map;
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> map(Object value) {
    return value instanceof Map<?, ?> m ? (Map<String, Object>) m : Map.of();
  }

  static List<Map<String, Object>> maps(Object value) {
    return value instanceof List<?> list
        ? list.stream().map(CodexAppServerProtocol::map).toList()
        : List.of();
  }

  static String text(Map<String, Object> from, String key) {
    return from.get(key) instanceof String s ? s : null;
  }
}
