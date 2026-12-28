/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Shared domain types for Sail connectors across org ({@code company}), channel ({@code channel}),
 * and personal ({@code person}) scopes. Credentials are encrypted at rest and never exposed in
 * {@link ConnectorSummary} or {@link OAuthAppSummary}.
 */
public final class ConnectorTypes {

  private ConnectorTypes() {}

  /** Visibility and ownership scope of a connector. */
  public enum ConnectorScope {
    COMPANY("company"),
    CHANNEL("channel"),
    PERSON("person");

    private final String wire;

    ConnectorScope(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<ConnectorScope> of(String wire) {
      for (var value : values()) {
        if (value.wire.equals(wire)) {
          return Optional.of(value);
        }
      }
      return Optional.empty();
    }
  }

  /** External provider kind backed by a host-side {@link ConnectorProvider}. */
  public enum ConnectorProviderKind {
    GOOGLE_WORKSPACE("google_workspace", true),
    MICROSOFT_365("microsoft_365", true),
    HTTP_API("http_api", false),
    CUSTOM_MCP("custom_mcp", false);

    private final String wire;
    private final boolean oauth;

    ConnectorProviderKind(String wire, boolean oauth) {
      this.wire = wire;
      this.oauth = oauth;
    }

    public String wire() {
      return wire;
    }

    public boolean isOAuth() {
      return oauth;
    }

    public static Optional<ConnectorProviderKind> of(String wire) {
      for (var value : values()) {
        if (value.wire.equals(wire)) {
          return Optional.of(value);
        }
      }
      return Optional.empty();
    }
  }

  /** Connection health and activation state of a connector. */
  public enum ConnectorStatus {
    CONNECTED("connected"),
    NEEDS_REAUTH("needs_reauth"),
    DISABLED("disabled");

    private final String wire;

    ConnectorStatus(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<ConnectorStatus> of(String wire) {
      for (var value : values()) {
        if (value.wire.equals(wire)) {
          return Optional.of(value);
        }
      }
      return Optional.empty();
    }
  }

  /** Whether a connector tool call is read-only or has external side effects. */
  public enum ToolEffect {
    READ("read"),
    WRITE("write");

    private final String wire;

    ToolEffect(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }
  }

  /** Describes one callable host-side tool exposed by a {@link ConnectorProvider}. */
  public record ToolSpec(
      String name,
      String description,
      ToolEffect defaultEffect,
      Map<String, String> parameters,
      boolean alwaysGate) {

    public ToolSpec(
        String name, String description, ToolEffect defaultEffect, Map<String, String> parameters) {
      this(name, description, defaultEffect, parameters, false);
    }

    public ToolSpec {
      Objects.requireNonNull(name, "name");
      description = description == null ? "" : description;
      Objects.requireNonNull(defaultEffect, "defaultEffect");
      parameters = parameters == null ? Map.of() : Map.copyOf(parameters);
    }
  }

  /** Safe public metadata view of a connector; never contains credentials or tokens. */
  public record ConnectorSummary(
      String id,
      String slug,
      String name,
      ConnectorScope scope,
      String channelId,
      String personId,
      ConnectorProviderKind provider,
      String accountEmail,
      ConnectorStatus status,
      Map<String, Object> config,
      List<String> credentialKeys,
      List<String> scopes,
      Map<String, ToolPolicy> toolPolicies,
      String createdBy,
      String updatedBy,
      Instant createdAt,
      Instant updatedAt,
      Instant lastUsedAt,
      Instant lastCheckedAt,
      String lastError,
      Instant reauthSince) {

    public ConnectorSummary {
      config = config == null ? Map.of() : Map.copyOf(config);
      credentialKeys = credentialKeys == null ? List.of() : List.copyOf(credentialKeys);
      scopes = scopes == null ? List.of() : List.copyOf(scopes);
      toolPolicies = toolPolicies == null ? Map.of() : Map.copyOf(toolPolicies);
    }

    /** Backwards-compatible constructor without {@code reauthSince}. */
    public ConnectorSummary(
        String id,
        String slug,
        String name,
        ConnectorScope scope,
        String channelId,
        String personId,
        ConnectorProviderKind provider,
        String accountEmail,
        ConnectorStatus status,
        Map<String, Object> config,
        List<String> credentialKeys,
        List<String> scopes,
        Map<String, ToolPolicy> toolPolicies,
        String createdBy,
        String updatedBy,
        Instant createdAt,
        Instant updatedAt,
        Instant lastUsedAt,
        Instant lastCheckedAt,
        String lastError) {
      this(
          id,
          slug,
          name,
          scope,
          channelId,
          personId,
          provider,
          accountEmail,
          status,
          config,
          credentialKeys,
          scopes,
          toolPolicies,
          createdBy,
          updatedBy,
          createdAt,
          updatedAt,
          lastUsedAt,
          lastCheckedAt,
          lastError,
          null);
    }

    /** Backwards-compatible constructor without health/telemetry fields. */
    public ConnectorSummary(
        String id,
        String slug,
        String name,
        ConnectorScope scope,
        String channelId,
        String personId,
        ConnectorProviderKind provider,
        String accountEmail,
        ConnectorStatus status,
        Map<String, Object> config,
        List<String> credentialKeys,
        List<String> scopes,
        Map<String, ToolPolicy> toolPolicies,
        String createdBy,
        String updatedBy,
        Instant createdAt,
        Instant updatedAt) {
      this(
          id,
          slug,
          name,
          scope,
          channelId,
          personId,
          provider,
          accountEmail,
          status,
          config,
          credentialKeys,
          scopes,
          toolPolicies,
          createdBy,
          updatedBy,
          createdAt,
          updatedAt,
          null,
          null,
          null);
    }

    /** Returns the unambiguous scope-qualified reference {@code <scope>:<slug>}. */
    public String qualifiedSlug() {
      return scope.wire() + ":" + slug;
    }
  }

  /** Internal host-only connector record holding encrypted credentials beside safe metadata. */
  public record ConnectorRecord(ConnectorSummary summary, byte[] credentialsEnc) {
    public ConnectorRecord {
      Objects.requireNonNull(summary, "summary");
      credentialsEnc = credentialsEnc == null ? null : credentialsEnc.clone();
    }

    @Override
    public byte[] credentialsEnc() {
      return credentialsEnc == null ? null : credentialsEnc.clone();
    }
  }

  /** Admin-configured OAuth application safe view (never exposes {@code client_secret}). */
  public record OAuthAppSummary(
      ConnectorProviderKind provider,
      String clientId,
      boolean hasClientSecret,
      String tenantId,
      String redirectBaseUrl,
      String updatedBy,
      Instant updatedAt) {}

  /** Internal host-only OAuth application config including decrypted optional client secret. */
  public record OAuthAppConfig(
      ConnectorProviderKind provider,
      String clientId,
      String clientSecret,
      String tenantId,
      String redirectBaseUrl) {

    public String effectiveTenantId() {
      return tenantId == null || tenantId.isBlank() ? "common" : tenantId;
    }
  }

  /** Input for registering or updating an admin OAuth app config. */
  public record UpsertOAuthApp(
      String clientId,
      String clientSecret,
      boolean clearClientSecret,
      String tenantId,
      String redirectBaseUrl) {}

  /** Input for creating a non-OAuth (or pre-authorized) connector. */
  public record CreateConnector(
      String slug,
      String name,
      ConnectorScope scope,
      String channelId,
      String personId,
      ConnectorProviderKind provider,
      String accountEmail,
      ConnectorStatus status,
      Map<String, Object> config,
      Map<String, String> credentials,
      List<String> scopes,
      Map<String, ToolPolicy> toolPolicies) {}

  /** Input for updating an existing connector's metadata, status, config, credentials or policy. */
  public record UpdateConnector(
      String name,
      ConnectorStatus status,
      Map<String, Object> config,
      Map<String, String> credentials,
      Map<String, ToolPolicy> toolPolicies,
      Instant expectedUpdatedAt) {

    public UpdateConnector(
        String name,
        ConnectorStatus status,
        Map<String, Object> config,
        Map<String, String> credentials,
        Map<String, ToolPolicy> toolPolicies) {
      this(name, status, config, credentials, toolPolicies, null);
    }
  }

  /** Result of executing one host-side connector tool call. */
  public record CallResult(
      ConnectorSummary connector, String tool, ToolEffect effect, Map<String, Object> output) {
    public CallResult {
      Objects.requireNonNull(connector, "connector");
      Objects.requireNonNull(tool, "tool");
      Objects.requireNonNull(effect, "effect");
      output = output == null ? Map.of() : Map.copyOf(output);
    }
  }
}
