/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.Strings;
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
 * Host-side opaque-secret HTTP API connector provider ({@code http_api}). Resolves DNS once,
 * validates every returned address against {@link TransportValidator}, connects directly to the
 * pinned validated IP with TLS SNI + HTTPS hostname verification (eliminating DNS-rebinding
 * TOCTOU), refuses redirects, bounds response reads to 256 KiB, and scrubs secrets before return.
 */
public final class HttpApiConnectorProvider implements ConnectorProvider {

  public static final String TOOL_REQUEST = "request";
  public static final int MAX_RESPONSE_BYTES = 256 * 1024;

  private static final ToolSpec REQUEST_SPEC =
      new ToolSpec(
          TOOL_REQUEST,
          "Perform an authenticated HTTPS request to an allowlisted host with host-injected"
              + " credentials.",
          ToolEffect.WRITE,
          Map.of(
              "method", "GET | HEAD | POST | PUT | PATCH | DELETE",
              "url", "https:// URL (port 443) whose host matches the connector's allowed_hosts",
              "headers", "Optional map of non-secret request headers",
              "body", "Optional UTF-8 request body string for write methods"));

  /** Outbound IP-pinned HTTP execution seam so unit tests never touch the network. */
  @FunctionalInterface
  public interface HttpExecutor {
    HttpResult send(
        String method,
        URI uri,
        InetAddress[] pinnedAddresses,
        Map<String, String> headers,
        String body)
        throws IOException, InterruptedException;

    record HttpResult(int status, Map<String, String> headers, byte[] body, boolean truncated) {}
  }

  private final TransportValidator ssrfValidator;
  private final HttpExecutor executor;

  public HttpApiConnectorProvider() {
    this(TransportValidator.strict(), HttpApiTransport.pinnedTlsExecutor(MAX_RESPONSE_BYTES));
  }

  public HttpApiConnectorProvider(TransportValidator ssrfValidator, HttpExecutor executor) {
    this.ssrfValidator = Objects.requireNonNull(ssrfValidator, "ssrfValidator");
    this.executor = Objects.requireNonNull(executor, "executor");
  }

  @Override
  public ConnectorProviderKind kind() {
    return ConnectorProviderKind.HTTP_API;
  }

  @Override
  public List<ToolSpec> tools(ConnectorSummary connector) {
    return List.of(REQUEST_SPEC);
  }

  @Override
  public ToolEffect classifyEffect(
      ConnectorSummary connector, String toolName, Map<String, Object> args) {
    requireTool(toolName);
    var method = HttpApiRequestParser.parseMethod(args);
    var rawUrl = HttpApiRequestParser.requireStringArg(args, "url");
    var uri = HttpApiRequestParser.parseHttpsUri(rawUrl);
    if (!HostAllowlist.matches(uri.getHost(), HostAllowlist.fromConfig(connector.config()))) {
      throw new IllegalArgumentException(
          "URL host '" + uri.getHost() + "' is not in this connector's allowed_hosts.");
    }
    HttpApiRequestParser.buildHeaders(connector.config(), args, "placeholder");
    HttpApiRequestParser.parseBody(method, args);
    return HttpApiRequestParser.isReadMethod(method) ? ToolEffect.READ : ToolEffect.WRITE;
  }

  @Override
  public Map<String, Object> execute(
      ConnectorRecord connector,
      Map<String, String> credentials,
      String toolName,
      Map<String, Object> args) {
    requireTool(toolName);
    var method = HttpApiRequestParser.parseMethod(args);
    var rawUrl = HttpApiRequestParser.requireStringArg(args, "url");
    var uri = HttpApiRequestParser.parseHttpsUri(rawUrl);
    var config = connector.summary().config();
    if (!HostAllowlist.matches(uri.getHost(), HostAllowlist.fromConfig(config))) {
      throw new IllegalArgumentException(
          "URL host '" + uri.getHost() + "' is not in this connector's allowed_hosts.");
    }
    var pinnedAddresses = ssrfValidator.resolveAndValidateHttpUrl(rawUrl);

    var token = credentials.get("token");
    if (Strings.isBlank(token)) {
      throw new IllegalStateException(
          "Connector '" + connector.summary().name() + "' has no configured token.");
    }
    var headers = HttpApiRequestParser.buildHeaders(config, args, token);
    var body = HttpApiRequestParser.parseBody(method, args);
    var secretValues = credentials.values();

    try {
      var result = executor.send(method, uri, pinnedAddresses, headers, body);
      var out = new LinkedHashMap<String, Object>();
      out.put("status", result.status());
      out.put("headers", HttpApiTransport.filterAndScrubHeaders(result.headers(), secretValues));
      out.put(
          "body",
          SecretScrubber.scrub(new String(result.body(), StandardCharsets.UTF_8), secretValues));
      if (result.truncated()) {
        out.put("truncated", true);
      }
      return out;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("Connector HTTP request interrupted.", interrupted);
    } catch (Exception e) {
      var msg = e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage();
      throw new IllegalStateException(
          "Connector HTTP request failed: " + SecretScrubber.scrub(msg, secretValues));
    }
  }

  private static void requireTool(String toolName) {
    if (!TOOL_REQUEST.equals(toolName)) {
      throw new IllegalArgumentException(
          "Unknown http_api tool '" + toolName + "'; supported tool is 'request'.");
    }
  }
}
