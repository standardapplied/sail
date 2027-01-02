/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.store.Positioned;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Runs on-demand health checks ({@code :test}) for all connector providers: live MCP handshake &
 * tool discovery for {@code custom_mcp}, OAuth token freshness verification for {@code
 * google_workspace}/{@code microsoft_365}, and credential/DNS validation for {@code http_api}.
 * Records {@code last_checked_at}, {@code last_error}, and (for {@code custom_mcp}) refreshed tool
 * metadata.
 */
public final class ConnectorHealthChecker {

  /** Outcome of testing a connector alongside the persisted updated summary and stream cursor. */
  public record CheckOutcome(
      boolean ok,
      String error,
      int toolsDiscovered,
      Instant checkedAt,
      Positioned<ConnectorSummary> updated) {}

  private final ConnectorStore store;
  private final OAuthAppStore oauthApps;
  private final OAuthTokenClient oauthClient;
  private final CustomMcpConnectorProvider customMcp;
  private final TransportValidator ssrfValidator;
  private final InstantSource clock;

  public ConnectorHealthChecker(
      ConnectorStore store,
      OAuthAppStore oauthApps,
      OAuthTokenClient oauthClient,
      CustomMcpConnectorProvider customMcp,
      InstantSource clock) {
    this(store, oauthApps, oauthClient, customMcp, TransportValidator.strict(), clock);
  }

  public ConnectorHealthChecker(
      ConnectorStore store,
      OAuthAppStore oauthApps,
      OAuthTokenClient oauthClient,
      CustomMcpConnectorProvider customMcp,
      TransportValidator ssrfValidator,
      InstantSource clock) {
    this.store = Objects.requireNonNull(store, "store");
    this.oauthApps = oauthApps;
    this.oauthClient = oauthClient;
    this.customMcp = customMcp;
    this.ssrfValidator = Objects.requireNonNull(ssrfValidator, "ssrfValidator");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Tests {@code record}, persists health metadata, and returns the scrubbed outcome. */
  public CheckOutcome check(ConnectorRecord record) {
    var now = clock.instant();
    var summary = record.summary();
    var credentials = store.decryptCredentials(record);
    var secrets = ConcurrentHashMap.<String>newKeySet();
    secrets.addAll(credentials.values());
    if (summary.status() == ConnectorStatus.DISABLED) {
      var msg = "Connector is disabled.";
      var updated = store.recordCheckResult(summary.id(), false, msg, now, null, null, true);
      return new CheckOutcome(false, msg, 0, now, updated);
    }
    if (oauthApps != null && summary.provider().isOAuth()) {
      oauthApps
          .findConfig(summary.provider())
          .map(ConnectorTypes.OAuthAppConfig::clientSecret)
          .filter(s -> !Strings.isBlank(s))
          .ifPresent(secrets::add);
    }
    OAuthApiSupport.beginCallContext(secrets);
    try {
      return switch (summary.provider()) {
        case CUSTOM_MCP -> checkCustomMcp(record, credentials, now);
        case HTTP_API -> checkHttpApi(record, credentials, now);
        case GOOGLE_WORKSPACE, MICROSOFT_365 -> checkOAuth(record, credentials, now, secrets);
      };
    } catch (RuntimeException e) {
      store
          .findRecordById(summary.id())
          .ifPresent(latest -> secrets.addAll(store.decryptCredentials(latest).values()));
      var safeError = SecretScrubber.scrub(e.getMessage(), secrets);
      if (Strings.isBlank(safeError)) {
        safeError = "Connector health check failed.";
      }
      var updated = store.recordCheckResult(summary.id(), false, safeError, now, null, null, true);
      return new CheckOutcome(false, safeError, 0, now, updated);
    } finally {
      OAuthApiSupport.endCallContext();
    }
  }

  private CheckOutcome checkCustomMcp(
      ConnectorRecord record, Map<String, String> credentials, Instant now) {
    if (customMcp == null) {
      throw new IllegalStateException("Custom MCP provider is not configured.");
    }
    var expectedUrl = record.summary().config().get("url") instanceof String u ? u : null;
    var discovered = customMcp.discoverTools(record, credentials);
    var updated =
        store.recordCheckResult(
            record.summary().id(), true, null, now, expectedUrl, discovered, true);
    return new CheckOutcome(true, null, discovered.size(), now, updated);
  }

  private CheckOutcome checkHttpApi(
      ConnectorRecord record, Map<String, String> credentials, Instant now) {
    var token = credentials.get("token");
    if (Strings.isBlank(token)) {
      throw new IllegalStateException("Missing opaque token credential.");
    }
    if (record.summary().config().get("allowed_hosts") instanceof List<?> hosts
        && !hosts.isEmpty()) {
      var checkedAny = false;
      for (var raw : hosts) {
        if (raw instanceof String host && !host.startsWith("*.")) {
          var addrs = ssrfValidator.resolveAndValidateHttpUrl("https://" + host + "/");
          if (addrs == null || addrs.length == 0) {
            throw new IllegalStateException("Allowed host resolved to no addresses: " + host);
          }
          checkedAny = true;
          break;
        }
      }
      if (!checkedAny) {
        HostAllowlist.validate(List.of(String.valueOf(hosts.getFirst())));
      }
    }
    var updated = store.recordCheckResult(record.summary().id(), true, null, now, null, null, true);
    return new CheckOutcome(true, null, 1, now, updated);
  }

  private CheckOutcome checkOAuth(
      ConnectorRecord record, Map<String, String> credentials, Instant now, Set<String> secrets) {
    if (oauthApps == null || oauthClient == null) {
      throw new IllegalStateException("OAuth client is not configured.");
    }
    var accessToken = credentials.get("access_token");
    var refreshToken = credentials.get("refresh_token");
    if (Strings.isBlank(accessToken) && Strings.isBlank(refreshToken)) {
      store.markNeedsReauth(record.summary().id());
      throw new OAuthTokenClient.ReauthRequiredException(
          "Connector has no stored OAuth tokens and must be reconnected.");
    }
    var token = oauthClient.freshAccessToken(store, oauthApps, record);
    if (!Strings.isBlank(token)) {
      secrets.add(token);
    }
    var updated = store.recordCheckResult(record.summary().id(), true, null, now, null, null, true);
    return new CheckOutcome(true, null, 0, now, updated);
  }
}
