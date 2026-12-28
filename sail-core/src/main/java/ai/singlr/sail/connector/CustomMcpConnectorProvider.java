/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.ToolSpec;
import java.io.IOException;
import java.net.InetAddress;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Host-brokered Streamable HTTP MCP connector provider ({@code custom_mcp}). Speaks JSON-RPC 2.0
 * over HTTPS ({@code initialize}, {@code tools/list}, {@code tools/call}) directly from the Sail
 * host so container agents never receive MCP bearer tokens or API keys, while every tool call
 * passes through Sail's policy engine, approval inbox, and response secret scrubber.
 */
public final class CustomMcpConnectorProvider implements ConnectorProvider {

  private static final String PROTOCOL_VERSION = "2025-03-26";
  private static final int MAX_SESSION_ID_CHARS = 256;

  private final HttpApiConnectorProvider.HttpExecutor executor;
  private final TransportValidator ssrfValidator;

  public CustomMcpConnectorProvider() {
    this(
        HttpApiTransport.pinnedTlsExecutor(HttpApiConnectorProvider.MAX_RESPONSE_BYTES),
        TransportValidator.strict());
  }

  public CustomMcpConnectorProvider(
      HttpApiConnectorProvider.HttpExecutor executor, TransportValidator ssrfValidator) {
    this.executor = Objects.requireNonNull(executor, "executor");
    this.ssrfValidator = Objects.requireNonNull(ssrfValidator, "ssrfValidator");
  }

  @Override
  public ConnectorProviderKind kind() {
    return ConnectorProviderKind.CUSTOM_MCP;
  }

  @Override
  public List<ToolSpec> tools(ConnectorSummary summary) {
    return CustomMcpToolCodec.toolsFromSummary(summary);
  }

  @Override
  public ToolEffect classifyEffect(
      ConnectorSummary summary, String toolName, Map<String, Object> args) {
    Strings.requireNonBlank(toolName, "tool");
    for (var tool : tools(summary)) {
      if (tool.name().equals(toolName)) {
        return tool.defaultEffect();
      }
    }
    return ToolEffect.WRITE;
  }

  /**
   * Connects to the remote MCP endpoint ({@code initialize} + {@code tools/list}) and returns a
   * sanitized cached-tools list ready to persist in {@code config.cached_tools}.
   */
  public List<Map<String, Object>> discoverTools(
      ConnectorRecord connector, Map<String, String> credentials) {
    var endpoint = resolveEndpoint(connector.summary());
    var sessionId = initializeSession(endpoint, connector.summary(), credentials);
    var result =
        rpcCall(endpoint, connector.summary(), credentials, sessionId, 2, "tools/list", Map.of());
    if (!(result.get("tools") instanceof List<?> rawTools)) {
      return List.of();
    }
    return McpJsonRpcCodec.fromDiscoveredTools(rawTools);
  }

  @Override
  public Map<String, Object> execute(
      ConnectorRecord connector,
      Map<String, String> credentials,
      String toolName,
      Map<String, Object> args) {
    var safeTool = Strings.requireNonBlank(toolName, "tool").trim();
    var endpoint = resolveEndpoint(connector.summary());
    var sessionId = initializeSession(endpoint, connector.summary(), credentials);
    var callParams = new LinkedHashMap<String, Object>();
    callParams.put("name", safeTool);
    callParams.put("arguments", args == null ? Map.of() : args);
    var result =
        rpcCall(endpoint, connector.summary(), credentials, sessionId, 2, "tools/call", callParams);
    var out = new LinkedHashMap<String, Object>();
    out.put("content", result.getOrDefault("content", List.of()));
    out.put("is_error", Boolean.TRUE.equals(result.get("isError")));
    if (result.containsKey("structuredContent")) {
      out.put("structured_content", result.get("structuredContent"));
    }
    return out;
  }

  private record ResolvedEndpoint(URI uri, InetAddress[] addresses) {}

  private ResolvedEndpoint resolveEndpoint(ConnectorSummary summary) {
    var validUrl = CustomMcpConfigValidator.validateUrl(summary.config().get("url"));
    var uri = URI.create(validUrl);
    var addresses = ssrfValidator.resolveAndValidateHttpUrl(validUrl);
    if (addresses == null || addresses.length == 0) {
      throw new IllegalStateException("MCP host resolved to no addresses: " + uri.getHost());
    }
    return new ResolvedEndpoint(uri, addresses);
  }

  private String initializeSession(
      ResolvedEndpoint endpoint, ConnectorSummary summary, Map<String, String> credentials) {
    var params =
        Map.<String, Object>of(
            "protocolVersion", PROTOCOL_VERSION,
            "capabilities", Map.of(),
            "clientInfo", Map.of("name", "sail", "version", "1"));
    var response = sendJsonRpc(endpoint, summary, credentials, null, 1, "initialize", params);
    decodeRpcResponse("initialize", 1, response);
    var rawSessionId = response.headers().get("mcp-session-id");
    if (Strings.isBlank(rawSessionId)) {
      return null;
    }
    var trimmed = rawSessionId.trim();
    if (trimmed.length() > MAX_SESSION_ID_CHARS) {
      throw new IllegalStateException("MCP server returned an oversized Mcp-Session-Id header.");
    }
    ConnectorValidator.requireNoControlChars(trimmed, "mcp-session-id");
    return trimmed;
  }

  private Map<String, Object> rpcCall(
      ResolvedEndpoint endpoint,
      ConnectorSummary summary,
      Map<String, String> credentials,
      String sessionId,
      int id,
      String method,
      Map<String, Object> params) {
    var response = sendJsonRpc(endpoint, summary, credentials, sessionId, id, method, params);
    return decodeRpcResponse(method, id, response);
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> decodeRpcResponse(
      String method, int id, HttpApiConnectorProvider.HttpExecutor.HttpResult response) {
    if (response.truncated()) {
      throw new IllegalStateException("MCP response exceeded 256 KiB limit.");
    }
    var bodyText = new String(response.body(), StandardCharsets.UTF_8);
    var parsed =
        McpJsonRpcCodec.parseJsonRpcPayload(bodyText, response.headers().get("content-type"), id);
    if (parsed.get("error") instanceof Map<?, ?> err) {
      var msg = err.get("message") instanceof String s ? s : "MCP JSON-RPC error";
      throw new IllegalStateException("MCP " + method + " failed: " + msg);
    }
    return parsed.get("result") instanceof Map<?, ?> res ? (Map<String, Object>) res : Map.of();
  }

  private HttpApiConnectorProvider.HttpExecutor.HttpResult sendJsonRpc(
      ResolvedEndpoint endpoint,
      ConnectorSummary summary,
      Map<String, String> credentials,
      String sessionId,
      int id,
      String method,
      Map<String, Object> params) {
    var payload = new LinkedHashMap<String, Object>();
    payload.put("jsonrpc", "2.0");
    payload.put("id", id);
    payload.put("method", method);
    payload.put("params", params);
    try {
      var res =
          executor.send(
              "POST",
              endpoint.uri(),
              endpoint.addresses(),
              buildHeaders(summary, credentials, sessionId),
              YamlUtil.dumpJson(payload));
      if (res.status() == 401 || res.status() == 403) {
        throw new IllegalStateException(
            "MCP server rejected credentials (HTTP " + res.status() + ").");
      }
      if (res.status() < 200 || res.status() >= 300) {
        throw new IllegalStateException("MCP server returned HTTP " + res.status() + ".");
      }
      return res;
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("MCP request interrupted.", e);
    } catch (IOException e) {
      throw new IllegalStateException("MCP request failed: " + e.getMessage(), e);
    }
  }

  private static Map<String, String> buildHeaders(
      ConnectorSummary summary, Map<String, String> credentials, String sessionId) {
    var headers = new LinkedHashMap<String, String>();
    headers.put("Content-Type", "application/json");
    headers.put("Accept", "application/json, text/event-stream");
    if (summary.config().get("default_headers") instanceof Map<?, ?> defaults) {
      defaults.forEach((k, v) -> headers.put(String.valueOf(k), String.valueOf(v)));
    }
    var token = credentials == null ? null : credentials.get("token");
    if (Strings.isNotBlank(token)) {
      var authHeader =
          summary.config().get("auth_header") instanceof String h && !h.isBlank()
              ? h
              : "Authorization";
      var authScheme = summary.config().get("auth_scheme") instanceof String s ? s : "Bearer";
      headers.put(authHeader, authScheme.isEmpty() ? token : authScheme + " " + token);
    }
    if (Strings.isNotBlank(sessionId)) {
      headers.put("Mcp-Session-Id", sessionId.trim());
    }
    return headers;
  }
}
