/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Curated static catalog of first-party and popular connector/plugin presets returned by {@code GET
 * /v1/plugins/catalog}. Requires zero external network calls or extra database tables; live caller
 * install state and box OAuth app configuration are overlaid at read time.
 */
public final class PluginCatalog {

  /** Static preset entry describing a curated connector or plugin. */
  public record Preset(
      String id,
      String name,
      String category,
      String description,
      ConnectorProviderKind provider,
      boolean oauth,
      Map<String, Object> defaultConfig,
      String credentialHint,
      List<String> scopes) {

    public Map<String, Object> toMap() {
      var m = new LinkedHashMap<String, Object>();
      m.put("id", id);
      m.put("name", name);
      m.put("category", category);
      m.put("description", description);
      m.put("provider", provider.wire());
      m.put("oauth", oauth);
      m.put("default_config", defaultConfig);
      if (credentialHint != null) {
        m.put("credential_hint", credentialHint);
      }
      m.put("supported_scopes", scopes);
      return m;
    }
  }

  private static final List<String> ALL_SCOPES = List.of("company", "channel", "person");

  private static final List<Preset> PRESETS =
      List.of(
          new Preset(
              "google-workspace",
              "Google Workspace",
              "workspace",
              "Google Docs, Drive, Sheets, Slides, Gmail, and Calendar via OAuth 2.0.",
              ConnectorProviderKind.GOOGLE_WORKSPACE,
              true,
              Map.of(),
              null,
              ALL_SCOPES),
          new Preset(
              "microsoft-365",
              "Microsoft 365",
              "workspace",
              "OneDrive, SharePoint, Excel, Outlook Mail, and Calendar via Microsoft Graph.",
              ConnectorProviderKind.MICROSOFT_365,
              true,
              Map.of(),
              null,
              ALL_SCOPES),
          new Preset(
              "github",
              "GitHub",
              "developer",
              "Issues, pull requests, repositories, releases, and Actions via GitHub REST API.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.github.com"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer",
                  "default_headers",
                  Map.of("Accept", "application/vnd.github+json")),
              "Fine-grained or classic GitHub Personal Access Token",
              ALL_SCOPES),
          new Preset(
              "slack",
              "Slack",
              "communication",
              "Read channels, search messages, post updates, and manage Slack canvases.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("slack.com"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer"),
              "Slack Bot or User OAuth Token (xoxb-... or xoxp-...)",
              ALL_SCOPES),
          new Preset(
              "linear",
              "Linear",
              "productivity",
              "Search issues, create tickets, update project status, and read roadmaps.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.linear.app"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  ""),
              "Linear Personal API Key (lin_api_...)",
              ALL_SCOPES),
          new Preset(
              "notion",
              "Notion",
              "productivity",
              "Search, read, create, and update Notion pages and databases.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.notion.com"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer",
                  "default_headers",
                  Map.of("Notion-Version", "2022-06-28")),
              "Notion Internal Integration Secret (ntn_... or secret_...)",
              ALL_SCOPES),
          new Preset(
              "figma",
              "Figma",
              "design",
              "Inspect Figma files, components, design tokens, and comments.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.figma.com"),
                  "auth_header",
                  "X-Figma-Token",
                  "auth_scheme",
                  ""),
              "Figma Personal Access Token",
              ALL_SCOPES),
          new Preset(
              "canva",
              "Canva",
              "design",
              "Search, export, and manage Canva designs and brand templates.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.canva.com"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer"),
              "Canva Connect API Access Token",
              ALL_SCOPES),
          new Preset(
              "atlassian",
              "Atlassian (Jira & Confluence)",
              "productivity",
              "Query Jira issues, update tickets, and read or publish Confluence pages.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.atlassian.com", "*.atlassian.net"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer"),
              "Atlassian API Token or OAuth Bearer Token",
              ALL_SCOPES),
          new Preset(
              "stripe",
              "Stripe",
              "business",
              "Inspect customers, subscriptions, invoices, and billing metrics.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.stripe.com"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer"),
              "Stripe Restricted API Key (rk_live_... or rk_test_...)",
              ALL_SCOPES),
          new Preset(
              "supabase",
              "Supabase",
              "developer",
              "Manage Supabase projects, branches, edge functions, and database queries.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of(
                  "allowed_hosts",
                  List.of("api.supabase.com", "*.supabase.co"),
                  "auth_header",
                  "Authorization",
                  "auth_scheme",
                  "Bearer"),
              "Supabase Personal Access Token or Service Key",
              ALL_SCOPES),
          new Preset(
              "custom-mcp",
              "Custom MCP Server",
              "custom",
              "Connect any remote Streamable HTTP MCP server with host-brokered secrets.",
              ConnectorProviderKind.CUSTOM_MCP,
              false,
              Map.of("auth_header", "Authorization", "auth_scheme", "Bearer"),
              "Optional Bearer token or API key for the MCP endpoint",
              ALL_SCOPES),
          new Preset(
              "custom-http-api",
              "Custom HTTP API",
              "custom",
              "Connect any HTTPS REST or GraphQL API with allowlisted hosts and opaque secrets.",
              ConnectorProviderKind.HTTP_API,
              false,
              Map.of("auth_header", "Authorization", "auth_scheme", "Bearer"),
              "API token or key (held host-side, never exposed to containers)",
              ALL_SCOPES));

  private PluginCatalog() {}

  public static List<Preset> all() {
    return PRESETS;
  }
}
