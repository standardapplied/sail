/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.McpPolicyEvaluator;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.ConnectorTypes.OAuthAppSummary;
import ai.singlr.sail.connector.ConnectorTypes.UpdateConnector;
import ai.singlr.sail.connector.ConnectorTypes.UpsertOAuthApp;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Request parsers, JSON serializers, and strict-CSP HTML callback views for connectors. */
final class ConnectorsViews {

  private static final Set<String> OAUTH_APP_FIELDS =
      Set.of("client_id", "client_secret", "clear_client_secret", "tenant_id", "redirect_base_url");
  private static final Set<String> CREATE_ORG_FIELDS =
      Set.of(
          "slug",
          "name",
          "scope",
          "channel_id",
          "provider",
          "config",
          "credentials",
          "tool_policies");
  private static final Set<String> CREATE_PERSONAL_FIELDS =
      Set.of("slug", "name", "provider", "config", "credentials", "tool_policies");
  private static final Set<String> UPDATE_FIELDS =
      Set.of("name", "status", "config", "credentials", "tool_policies", "expected_updated_at");
  private static final Set<String> OAUTH_START_ORG_FIELDS =
      Set.of(
          "provider",
          "scope",
          "channel_id",
          "connector_id",
          "slug",
          "name",
          "scopes",
          "native_callback");
  private static final Set<String> OAUTH_START_PERSONAL_FIELDS =
      Set.of("provider", "connector_id", "slug", "name", "scopes", "native_callback");
  private static final Set<String> OAUTH_COMPLETE_FIELDS = Set.of("state", "code");

  /** Parsed request body for starting an OAuth 2.0 PKCE connector authorization flow. */
  record OAuthStartInput(
      ConnectorProviderKind provider,
      ConnectorScope scope,
      String channelId,
      String personId,
      String connectorId,
      String slug,
      String name,
      List<String> scopes,
      boolean nativeCallback) {}

  /** Parsed request body for authenticated native-app OAuth completion. */
  record OAuthCompleteInput(String state, String code) {}

  private ConnectorsViews() {}

  static ConnectorProviderKind parseProviderParam(String raw) {
    return ConnectorProviderKind.of(Strings.requireNonBlank(raw, "provider"))
        .orElseThrow(
            () ->
                FieldsRefused.of(
                    "provider",
                    "Unknown connector provider: " + raw,
                    "Choose 'google_workspace', 'microsoft_365', 'http_api', or 'custom_mcp'."));
  }

  static UpsertOAuthApp parseUpsertOAuthApp(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, OAUTH_APP_FIELDS);
    return new UpsertOAuthApp(
        MessagingRequest.requireString(body, "client_id"),
        MessagingRequest.optionalString(body, "client_secret"),
        optionalBool(body, "clear_client_secret"),
        MessagingRequest.optionalString(body, "tenant_id"),
        MessagingRequest.optionalString(body, "redirect_base_url"));
  }

  private static final String POLICY_REMEDY =
      "Map each tool name or prefix* pattern to 'auto', 'ask_inbox', or 'deny' (pass {} to clear).";

  static CreateConnector parseCreate(
      Map<String, Object> body, boolean personal, String callerPersonId) {
    MessagingRequest.rejectUnknown(body, personal ? CREATE_PERSONAL_FIELDS : CREATE_ORG_FIELDS);
    var provider = parseProviderParam(MessagingRequest.requireString(body, "provider"));
    if (provider.isOAuth()) {
      throw FieldsRefused.of(
          "provider",
          "Provider '"
              + provider.wire()
              + "' must be connected via the OAuth start endpoint, not direct POST.",
          "Use OAuth sign-in for google_workspace and microsoft_365, or choose http_api or"
              + " custom_mcp.");
    }
    var scope = personal ? ConnectorScope.PERSON : parseOrgOrChannelScope(body.get("scope"));
    var channelId =
        scope == ConnectorScope.CHANNEL ? MessagingRequest.requireString(body, "channel_id") : null;
    if (scope == ConnectorScope.COMPANY && body.get("channel_id") != null) {
      throw FieldsRefused.of(
          "channel_id",
          "company connectors must not include channel_id.",
          "Remove channel_id or set scope to 'channel'.");
    }
    var personId = personal ? callerPersonId : null;
    return new CreateConnector(
        MessagingRequest.requireString(body, "slug"),
        MessagingRequest.requireString(body, "name"),
        scope,
        channelId,
        personId,
        provider,
        null,
        ConnectorStatus.CONNECTED,
        optionalObjectMap(body, "config"),
        optionalStringMap(body, "credentials"),
        List.of(),
        FieldsRefused.naming(
            "tool_policies",
            POLICY_REMEDY,
            () -> McpPolicyEvaluator.parsePolicyMap(body.get("tool_policies"))));
  }

  static UpdateConnector parseUpdate(Map<String, Object> body, Instant expectedUpdatedAt) {
    MessagingRequest.rejectUnknown(body, UPDATE_FIELDS);
    var rawStatus = MessagingRequest.optionalString(body, "status");
    var status =
        rawStatus == null
            ? null
            : ConnectorStatus.of(rawStatus)
                .orElseThrow(
                    () ->
                        FieldsRefused.of(
                            "status",
                            "status must be 'connected', 'needs_reauth', or 'disabled'.",
                            "Choose 'connected', 'needs_reauth', or 'disabled'."));
    if (body.containsKey("tool_policies") && body.get("tool_policies") == null) {
      throw FieldsRefused.of(
          "tool_policies",
          "tool_policies must be a map of pattern to policy (pass {} to clear).",
          POLICY_REMEDY);
    }
    return new UpdateConnector(
        MessagingRequest.optionalString(body, "name"),
        status,
        body.containsKey("config") ? optionalObjectMap(body, "config") : null,
        body.containsKey("credentials") ? optionalStringMap(body, "credentials") : null,
        body.containsKey("tool_policies")
            ? FieldsRefused.naming(
                "tool_policies",
                POLICY_REMEDY,
                () -> McpPolicyEvaluator.parsePolicyMap(body.get("tool_policies")))
            : null,
        expectedUpdatedAt);
  }

  static OAuthStartInput parseOAuthStart(
      Map<String, Object> body, boolean personal, String callerPersonId) {
    MessagingRequest.rejectUnknown(
        body, personal ? OAUTH_START_PERSONAL_FIELDS : OAUTH_START_ORG_FIELDS);
    var provider = parseProviderParam(MessagingRequest.requireString(body, "provider"));
    if (!provider.isOAuth()) {
      throw new IllegalArgumentException("Provider '" + provider.wire() + "' does not use OAuth.");
    }
    var scope = personal ? ConnectorScope.PERSON : parseOrgOrChannelScope(body.get("scope"));
    var channelId =
        scope == ConnectorScope.CHANNEL ? MessagingRequest.requireString(body, "channel_id") : null;
    if (scope == ConnectorScope.COMPANY && body.get("channel_id") != null) {
      throw new IllegalArgumentException("company OAuth start must not include channel_id.");
    }
    var personId = personal ? callerPersonId : null;
    var defaultSlug = provider.wire().replace('_', '-');
    var defaultName =
        provider == ConnectorProviderKind.GOOGLE_WORKSPACE ? "Google Workspace" : "Microsoft 365";
    var slug = MessagingRequest.optionalString(body, "slug");
    var name = MessagingRequest.optionalString(body, "name");
    return new OAuthStartInput(
        provider,
        scope,
        channelId,
        personId,
        MessagingRequest.optionalString(body, "connector_id"),
        slug == null ? defaultSlug : slug,
        name == null ? defaultName : name,
        optionalStringList(body, "scopes"),
        optionalBool(body, "native_callback"));
  }

  static OAuthCompleteInput parseOAuthComplete(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, OAUTH_COMPLETE_FIELDS);
    return new OAuthCompleteInput(
        MessagingRequest.requireString(body, "state"),
        MessagingRequest.requireString(body, "code"));
  }

  static ApiResponse oauthAppsResponse(List<OAuthAppSummary> apps) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("oauth_apps", apps.stream().map(ConnectorsViews::oauthAppMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse oauthAppResponse(int status, OAuthAppSummary app) {
    var body = oauthAppMap(app);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return new ApiResponse(status, body);
  }

  static ApiResponse connectorsResponse(List<ConnectorSummary> items) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("connectors", items.stream().map(ConnectorsViews::connectorMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse connectorResponse(int status, ConnectorSummary item) {
    var body = connectorMap(item);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return new ApiResponse(status, body);
  }

  static ApiResponse healthCheckResponse(
      ai.singlr.sail.connector.ConnectorHealthChecker.CheckOutcome outcome,
      ConnectorSummary connector) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("ok", outcome.ok());
    if (outcome.error() != null) {
      body.put("error", outcome.error());
    }
    body.put("tools_discovered", outcome.toolsDiscovered());
    body.put("checked_at", DateTimeUtils.format(outcome.checkedAt()));
    body.put("connector", connectorMap(connector));
    return ApiResponse.ok(body);
  }

  static ApiResponse pluginCatalogResponse(
      List<ConnectorSummary> orgAndChannel,
      List<ConnectorSummary> personal,
      List<OAuthAppSummary> configuredOAuth) {
    var allInstalled =
        new java.util.ArrayList<ConnectorSummary>(orgAndChannel.size() + personal.size());
    allInstalled.addAll(orgAndChannel);
    allInstalled.addAll(personal);
    var oauthProviders =
        configuredOAuth.stream()
            .map(a -> a.provider().wire())
            .collect(java.util.stream.Collectors.toSet());
    var plugins =
        ai.singlr.sail.connector.PluginCatalog.all().stream()
            .map(
                preset -> {
                  var m = preset.toMap();
                  if (preset.oauth()) {
                    m.put("oauth_configured", oauthProviders.contains(preset.provider().wire()));
                  }
                  var matches =
                      allInstalled.stream()
                          .filter(c -> matchesPreset(c, preset))
                          .map(ConnectorsViews::connectorMap)
                          .toList();
                  m.put("installed_connectors", matches);
                  return (Map<String, Object>) m;
                })
            .toList();
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("oauth_apps_configured", List.copyOf(oauthProviders));
    body.put("plugins", plugins);
    return ApiResponse.ok(body);
  }

  private static boolean matchesPreset(
      ConnectorSummary connector, ai.singlr.sail.connector.PluginCatalog.Preset preset) {
    if (connector.provider() != preset.provider()) {
      return false;
    }
    if (preset.oauth()) {
      return true;
    }
    if (preset.id().startsWith("custom-")) {
      return false;
    }
    return connector.slug().equals(preset.id()) || connector.slug().startsWith(preset.id() + "-");
  }

  static ApiResponse oauthStartResponse(
      String authorizeUrl, String state, Instant expiresAt, long expiresInSeconds) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("authorize_url", authorizeUrl);
    body.put("state", state);
    body.put("expires_at", DateTimeUtils.format(expiresAt));
    body.put("expires_in", expiresInSeconds);
    return ApiResponse.ok(body);
  }

  static ApiResponse callbackHtml(int status, String title, String message) {
    var html =
        """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>%s</title>
        <style>body{font-family:system-ui,sans-serif;max-width:480px;margin:64px auto;padding:0 20px;color:#111}h1{font-size:20px}p{color:#444;line-height:1.5}</style>
        </head>
        <body><h1>%s</h1><p>%s</p></body>
        </html>
        """
            .formatted(escapeHtml(title), escapeHtml(title), escapeHtml(message));
    var bytes = html.getBytes(StandardCharsets.UTF_8);
    var headers = new LinkedHashMap<String, String>();
    headers.put("Content-Type", "text/html; charset=utf-8");
    headers.put("Content-Length", Long.toString(bytes.length));
    headers.put("Cache-Control", "no-store");
    headers.put("X-Content-Type-Options", "nosniff");
    headers.put("Referrer-Policy", "no-referrer");
    headers.put(
        "Content-Security-Policy",
        "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'");
    return new ApiResponse(status, Map.of(), headers, new ByteArrayInputStream(bytes));
  }

  static ApiResponse nativeRedirect(String location) {
    var bytes = new byte[0];
    var headers = new LinkedHashMap<String, String>();
    headers.put("Location", location);
    headers.put("Content-Type", "text/plain; charset=utf-8");
    headers.put("Content-Length", "0");
    headers.put("Cache-Control", "no-store");
    headers.put("Referrer-Policy", "no-referrer");
    return new ApiResponse(302, Map.of(), headers, new ByteArrayInputStream(bytes));
  }

  private static LinkedHashMap<String, Object> oauthAppMap(OAuthAppSummary app) {
    var m = new LinkedHashMap<String, Object>();
    m.put("provider", app.provider().wire());
    m.put("client_id", app.clientId());
    m.put("has_client_secret", app.hasClientSecret());
    if (app.tenantId() != null) {
      m.put("tenant_id", app.tenantId());
    }
    if (app.redirectBaseUrl() != null) {
      m.put("redirect_base_url", app.redirectBaseUrl());
    }
    m.put("updated_by", app.updatedBy());
    if (app.updatedByName() != null) {
      m.put("updated_by_name", app.updatedByName());
    }
    m.put("updated_at", DateTimeUtils.format(app.updatedAt()));
    return m;
  }

  static LinkedHashMap<String, Object> connectorMap(ConnectorSummary c) {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", c.id());
    m.put("slug", c.slug());
    m.put("name", c.name());
    m.put("scope", c.scope().wire());
    if (c.channelId() != null) {
      m.put("channel_id", c.channelId());
    }
    if (c.personId() != null) {
      m.put("person_id", c.personId());
    }
    m.put("provider", c.provider().wire());
    if (c.accountEmail() != null) {
      m.put("account_email", c.accountEmail());
    }
    m.put("status", c.status().wire());
    m.put("config", c.config());
    m.put("credential_keys", c.credentialKeys());
    m.put("scopes", c.scopes());
    var policies = new LinkedHashMap<String, String>();
    c.toolPolicies().forEach((k, v) -> policies.put(k, v.wire()));
    m.put("tool_policies", policies);
    m.put("created_by", c.createdBy());
    m.put("updated_by", c.updatedBy());
    if (c.updatedByName() != null) {
      m.put("updated_by_name", c.updatedByName());
    }
    m.put("created_at", DateTimeUtils.format(c.createdAt()));
    m.put("updated_at", DateTimeUtils.format(c.updatedAt()));
    if (c.lastUsedAt() != null) {
      m.put("last_used_at", DateTimeUtils.format(c.lastUsedAt()));
    }
    if (c.lastCheckedAt() != null) {
      m.put("last_checked_at", DateTimeUtils.format(c.lastCheckedAt()));
    }
    if (c.lastError() != null) {
      m.put("last_error", c.lastError());
    }
    if (c.reauthSince() != null) {
      m.put("reauth_since", DateTimeUtils.format(c.reauthSince()));
    }
    return m;
  }

  private static ConnectorScope parseOrgOrChannelScope(Object raw) {
    if (raw == null) {
      return ConnectorScope.COMPANY;
    }
    if (!(raw instanceof String text)) {
      throw new IllegalArgumentException("scope must be 'company' or 'channel'.");
    }
    var scope =
        ConnectorScope.of(text.trim())
            .orElseThrow(
                () -> new IllegalArgumentException("scope must be 'company' or 'channel'."));
    if (scope == ConnectorScope.PERSON) {
      throw new IllegalArgumentException(
          "Personal connectors must be managed in personal connector settings.");
    }
    return scope;
  }

  private static boolean optionalBool(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return false;
    }
    if (!(raw instanceof Boolean b)) {
      throw new IllegalArgumentException(field + " must be a boolean.");
    }
    return b;
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> optionalObjectMap(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return Map.of();
    }
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException(field + " must be an object.");
    }
    return (Map<String, Object>) map;
  }

  private static Map<String, String> optionalStringMap(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return Map.of();
    }
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException(field + " must be an object of string values.");
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : map.entrySet()) {
      if (!(entry.getKey() instanceof String k) || !(entry.getValue() instanceof String v)) {
        throw new IllegalArgumentException(field + " keys and values must be strings.");
      }
      out.put(k, v);
    }
    return out;
  }

  private static List<String> optionalStringList(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return List.of();
    }
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException(field + " must be an array of strings.");
    }
    return list.stream()
        .map(
            item -> {
              if (!(item instanceof String text)) {
                throw new IllegalArgumentException(field + " entries must be strings.");
              }
              return text;
            })
        .toList();
  }

  private static String escapeHtml(String text) {
    return text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&#39;");
  }
}
