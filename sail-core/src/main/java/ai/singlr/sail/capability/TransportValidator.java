/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.IntegrationKind;
import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Validates MCP integration transport configuration and delegates {@code mcp_http} SSRF URL checks
 * to {@link SsrfGuard}.
 */
public final class TransportValidator {

  private static final Set<String> STDIO_FIELDS = Set.of("command", "args", "env");
  private static final Set<String> HTTP_FIELDS = Set.of("url", "headers");

  /** Resolves a host name to all IP addresses; injectable so unit tests never touch DNS. */
  @FunctionalInterface
  public interface HostResolver {
    InetAddress[] resolve(String host) throws UnknownHostException;
  }

  private final HostResolver resolver;
  private final boolean allowLocalForTests;

  private TransportValidator(HostResolver resolver, boolean allowLocalForTests) {
    this.resolver = Objects.requireNonNull(resolver, "resolver");
    this.allowLocalForTests = allowLocalForTests;
  }

  /** Strict production validator blocking all private, loopback, and link-local addresses. */
  public static TransportValidator strict() {
    return new TransportValidator(InetAddress::getAllByName, false);
  }

  /** Strict validator backed by a custom {@link HostResolver} for deterministic tests. */
  public static TransportValidator strict(HostResolver resolver) {
    return new TransportValidator(resolver, false);
  }

  /** Local-test validator that explicitly permits loopback addresses. */
  public static TransportValidator forLocalTest(HostResolver resolver) {
    return new TransportValidator(resolver, true);
  }

  /** Validates and normalizes {@code transport} for {@code kind}. */
  public Map<String, Object> validate(IntegrationKind kind, Map<String, Object> transport) {
    Objects.requireNonNull(kind, "kind");
    if (transport == null || transport.isEmpty()) {
      throw new IllegalArgumentException("transport is required.");
    }
    return switch (kind) {
      case MCP_STDIO -> validateStdio(transport);
      case MCP_HTTP -> validateHttp(transport);
    };
  }

  /** Validates that {@code url} is an HTTP(S) URL whose resolved host is safe against SSRF. */
  public void validateHttpUrl(String url) {
    TransportSanitizer.requireNoControlChars(url, "transport.url");
    SsrfGuard.validateUrl(url, resolver, allowLocalForTests);
  }

  /**
   * Resolves {@code url}'s host once, validates every returned address against {@link
   * BlockedAddresses}, and returns the pinned safe addresses so callers never suffer DNS-rebinding
   * TOCTOU between validation and connect.
   */
  public InetAddress[] resolveAndValidateHttpUrl(String url) {
    TransportSanitizer.requireNoControlChars(url, "transport.url");
    return SsrfGuard.resolveAndValidate(url, resolver, allowLocalForTests);
  }

  /**
   * Validates secret keys and values against control characters and key syntax for {@code kind}.
   */
  public Map<String, String> validateSecrets(IntegrationKind kind, Map<String, String> secrets) {
    Objects.requireNonNull(kind, "kind");
    if (secrets == null || secrets.isEmpty()) {
      return Map.of();
    }
    var pattern =
        kind == IntegrationKind.MCP_STDIO
            ? TransportSanitizer.ENV_KEY
            : TransportSanitizer.HEADER_KEY;
    var out = new LinkedHashMap<String, String>();
    for (var entry : secrets.entrySet()) {
      var k = entry.getKey();
      var v = entry.getValue();
      if (k == null || v == null) {
        throw new IllegalArgumentException("secrets keys and values must be non-null strings.");
      }
      TransportSanitizer.requireKeyAndValue(k, v, "secrets", pattern);
      out.put(k, v);
    }
    return Map.copyOf(out);
  }

  private Map<String, Object> validateStdio(Map<String, Object> transport) {
    TransportSanitizer.rejectUnknown(transport, STDIO_FIELDS);
    var normalized = new LinkedHashMap<String, Object>();
    normalized.put("command", TransportSanitizer.requireString(transport, "command"));
    if (transport.containsKey("args")) {
      normalized.put("args", TransportSanitizer.stringList(transport.get("args")));
    }
    if (transport.containsKey("env")) {
      normalized.put(
          "env",
          TransportSanitizer.stringMap(
              transport.get("env"), "transport.env", TransportSanitizer.ENV_KEY));
    }
    return Map.copyOf(normalized);
  }

  private Map<String, Object> validateHttp(Map<String, Object> transport) {
    TransportSanitizer.rejectUnknown(transport, HTTP_FIELDS);
    var url = TransportSanitizer.requireString(transport, "url");
    validateHttpUrl(url);
    var normalized = new LinkedHashMap<String, Object>();
    normalized.put("url", url);
    if (transport.containsKey("headers")) {
      normalized.put(
          "headers",
          TransportSanitizer.stringMap(
              transport.get("headers"), "transport.headers", TransportSanitizer.HEADER_KEY));
    }
    return Map.copyOf(normalized);
  }
}
