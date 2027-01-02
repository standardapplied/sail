/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.McpPolicyEvaluator;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.CallResult;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.ToolSpec;
import java.io.InputStream;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/**
 * Host-side connector resolver, policy evaluator, and tool dispatcher. Enforces org/channel/person
 * visibility, refuses ambiguous cross-scope bare slugs, evaluates read/write tool policies, and
 * scrubs provider responses before returning to any sandbox.
 */
public final class ConnectorRouter {

  /** Maximum binary upload size supported by host-side resumable connector uploads (50 MiB). */
  public static final long MAX_UPLOAD_BYTES = 50L * 1024 * 1024;

  /** Host-side binary stream attached to a {@code drive.upload} connector invocation. */
  public record UploadSource(InputStream stream, long sizeBytes, String mimeType) {
    public UploadSource {
      Objects.requireNonNull(stream, "stream");
      if (sizeBytes < 0 || sizeBytes > MAX_UPLOAD_BYTES) {
        throw new IllegalArgumentException(
            "Upload size must be between 0 and " + MAX_UPLOAD_BYTES + " bytes.");
      }
      mimeType =
          Strings.isBlank(mimeType)
              ? "application/octet-stream"
              : ai.singlr.sail.store.ArtifactKinds.sanitizeMimeType(mimeType, "");
    }
  }

  /** Connector view paired with the callable tools its provider exposes. */
  public record VisibleConnector(ConnectorSummary summary, List<ToolSpec> tools) {}

  /** Policy evaluation outcome before invoking a connector tool. */
  public record CallDecision(ToolEffect effect, ToolPolicy policy) {}

  private final ConnectorStore store;
  private final Map<ConnectorProviderKind, ConnectorProvider> providers;

  public ConnectorRouter(ConnectorStore store) {
    this(store, List.of(new HttpApiConnectorProvider(), new CustomMcpConnectorProvider()));
  }

  /**
   * Creates a router wired with all built-in host providers ({@code http_api}, {@code custom_mcp},
   * Google Workspace, Microsoft 365).
   */
  public ConnectorRouter(
      ConnectorStore store, OAuthAppStore oauthApps, OAuthTokenClient oauthClient) {
    this(
        store,
        List.of(
            new HttpApiConnectorProvider(),
            new CustomMcpConnectorProvider(),
            new GoogleWorkspaceProvider(store, oauthApps, oauthClient),
            new Microsoft365Provider(store, oauthApps, oauthClient)));
  }

  public ConnectorRouter(ConnectorStore store, List<ConnectorProvider> providers) {
    this.store = Objects.requireNonNull(store, "store");
    var map = new EnumMap<ConnectorProviderKind, ConnectorProvider>(ConnectorProviderKind.class);
    if (providers != null) {
      for (var provider : providers) {
        map.put(provider.kind(), provider);
      }
    }
    this.providers = Map.copyOf(map);
  }

  /** Lists connectors visible in the active turn along with their callable tools. */
  public List<VisibleConnector> listVisible(
      String personId, String channelId, boolean personalAllowed) {
    return store.visibleForTurn(personId, channelId, personalAllowed).stream()
        .map(
            record -> {
              var summary = record.summary();
              var provider = providers.get(summary.provider());
              var tools = provider == null ? List.<ToolSpec>of() : provider.tools(summary);
              return new VisibleConnector(summary, tools);
            })
        .toList();
  }

  /**
   * Resolves {@code ref} (by {@code id}, {@code scope:slug}, or unambiguous bare {@code slug})
   * strictly within the connectors visible to this turn. Fails closed on ambiguous bare slugs or
   * connectors needing re-authorization.
   */
  public ConnectorRecord resolveVisible(
      String personId, String channelId, boolean personalAllowed, String ref) {
    var trimmed = Strings.requireNonBlank(ref, "connector");
    var visible = store.visibleForTurn(personId, channelId, personalAllowed);
    var resolved = matchRef(visible, trimmed);
    if (resolved.summary().status() == ConnectorStatus.NEEDS_REAUTH) {
      throw new IllegalStateException(
          "Connector '"
              + resolved.summary().name()
              + "' ("
              + resolved.summary().qualifiedSlug()
              + ") needs reconnection in Sail Settings.");
    }
    return resolved;
  }

  /**
   * Evaluates the effective {@link ToolPolicy} for calling {@code toolName} on {@code record}.
   * Explicit {@code tool_policies} override defaults; otherwise reads default to {@code AUTO} and
   * writes default to {@code ASK_INBOX}. When {@code askAll} is {@code true}, {@code AUTO}
   * escalates to {@code ASK_INBOX}.
   */
  public CallDecision evaluateCall(
      ConnectorRecord record, String toolName, Map<String, Object> args, boolean askAll) {
    return evaluateCall(record, toolName, args, askAll, false);
  }

  /**
   * Evaluates the effective {@link ToolPolicy}, optionally indicating that a host-side binary
   * {@link UploadSource} will be supplied at execution time.
   */
  public CallDecision evaluateCall(
      ConnectorRecord record,
      String toolName,
      Map<String, Object> args,
      boolean askAll,
      boolean hasUploadSource) {
    var provider = requireProvider(record.summary().provider());
    if (hasUploadSource) {
      requireUploadSupported(record.summary().provider(), toolName);
      OAuthCallContext.beginUploadValidation();
    }
    ToolEffect effect;
    try {
      effect = provider.classifyEffect(record.summary(), toolName, args);
    } finally {
      if (hasUploadSource) {
        OAuthCallContext.endUploadValidation();
      }
    }
    var policy =
        evaluatePolicy(
            record.summary().provider(), record.summary().toolPolicies(), toolName, effect);
    if (isAlwaysGated(provider, record.summary(), toolName) && policy != ToolPolicy.DENY) {
      policy = ToolPolicy.ASK_INBOX;
    }
    if (policy == ToolPolicy.AUTO
        && record.summary().provider() == ConnectorProviderKind.CUSTOM_MCP
        && !CustomMcpToolGuard.verifyLive(store, provider, record, toolName)) {
      policy = ToolPolicy.ASK_INBOX;
    }
    if (askAll && policy == ToolPolicy.AUTO) {
      policy = ToolPolicy.ASK_INBOX;
    }
    return new CallDecision(effect, policy);
  }

  private static boolean isAlwaysGated(
      ConnectorProvider provider, ConnectorSummary summary, String toolName) {
    for (var spec : provider.tools(summary)) {
      if (spec.name().equals(toolName)) {
        return spec.alwaysGate();
      }
    }
    return false;
  }

  /** Executes {@code toolName} strictly on the host and scrubs any secret from the result. */
  public CallResult call(ConnectorRecord record, String toolName, Map<String, Object> args) {
    return call(record, toolName, args, null);
  }

  /**
   * Executes {@code toolName} strictly on the host with an optional bounded binary {@link
   * UploadSource} (up to 50 MiB) and scrubs any secret from the result.
   */
  @SuppressWarnings("unchecked")
  public CallResult call(
      ConnectorRecord record,
      String toolName,
      Map<String, Object> args,
      UploadSource uploadSource) {
    var provider = requireProvider(record.summary().provider());
    if (uploadSource != null) {
      requireUploadSupported(record.summary().provider(), toolName);
    }
    var latestBefore = store.findRecordById(record.summary().id()).orElse(record);
    var credentials = store.decryptCredentials(latestBefore);
    var secretValues = java.util.concurrent.ConcurrentHashMap.<String>newKeySet();
    secretValues.addAll(credentials.values());
    OAuthApiSupport.beginCallContext(secretValues, uploadSource);
    try {
      var safeArgs = args == null ? Map.<String, Object>of() : args;
      var effect = provider.classifyEffect(record.summary(), toolName, safeArgs);
      var rawOutput = provider.execute(latestBefore, credentials, toolName, safeArgs);
      collectCurrentSecrets(record.summary().id(), secretValues);
      var scrubbed =
          (Map<String, Object>)
              SecretScrubber.scrubObject(new LinkedHashMap<>(rawOutput), secretValues);
      store.recordUsed(record.summary().id(), java.time.Instant.now(), null);
      return new CallResult(record.summary(), toolName, effect, scrubbed);
    } catch (RuntimeException e) {
      collectCurrentSecrets(record.summary().id(), secretValues);
      var safeMessage = SecretScrubber.scrub(e.getMessage(), secretValues);
      var recordedError =
          Strings.isBlank(safeMessage) ? "Connector tool call failed." : safeMessage;
      try {
        store.recordUsed(record.summary().id(), java.time.Instant.now(), recordedError);
      } catch (RuntimeException ignored) {
        e.addSuppressed(ignored);
      }
      if (e instanceof IllegalArgumentException) {
        throw new IllegalArgumentException(safeMessage);
      }
      if (e instanceof OAuthTokenClient.ReauthRequiredException) {
        throw new OAuthTokenClient.ReauthRequiredException(safeMessage);
      }
      throw new IllegalStateException(safeMessage);
    } finally {
      OAuthApiSupport.endCallContext();
    }
  }

  private static void requireUploadSupported(ConnectorProviderKind provider, String toolName) {
    var supported =
        "drive.upload".equals(toolName)
            && (provider == ConnectorProviderKind.GOOGLE_WORKSPACE
                || provider == ConnectorProviderKind.MICROSOFT_365);
    if (!supported) {
      throw new IllegalArgumentException(
          "Tool '" + toolName + "' on '" + provider.wire() + "' does not accept a file upload.");
    }
  }

  private void collectCurrentSecrets(String id, java.util.Set<String> sink) {
    store
        .findRecordById(id)
        .ifPresent(latest -> sink.addAll(store.decryptCredentials(latest).values()));
  }

  private ConnectorProvider requireProvider(ConnectorProviderKind kind) {
    var provider = providers.get(kind);
    if (provider == null) {
      throw new IllegalStateException(
          "No host-side tool provider is registered yet for '" + kind.wire() + "'.");
    }
    return provider;
  }

  private static ConnectorRecord matchRef(List<ConnectorRecord> visible, String ref) {
    for (var record : visible) {
      if (record.summary().id().equals(ref)) {
        return record;
      }
    }
    var colon = ref.indexOf(':');
    if (colon > 0 && colon < ref.length() - 1) {
      var scopeOpt = ConnectorScope.of(ref.substring(0, colon));
      var slug = ref.substring(colon + 1);
      if (scopeOpt.isPresent()) {
        for (var record : visible) {
          if (record.summary().scope() == scopeOpt.get() && record.summary().slug().equals(slug)) {
            return record;
          }
        }
        throw new IllegalArgumentException("Connector not found or not accessible: " + ref);
      }
    }
    var matches = visible.stream().filter(r -> r.summary().slug().equals(ref)).toList();
    if (matches.isEmpty()) {
      throw new IllegalArgumentException("Connector not found or not accessible: " + ref);
    }
    if (matches.size() > 1) {
      var choices =
          matches.stream()
              .map(r -> r.summary().qualifiedSlug() + " (id=" + r.summary().id() + ")")
              .collect(Collectors.joining(", "));
      throw new IllegalArgumentException(
          "Connector slug '" + ref + "' is ambiguous across scopes; specify one of: " + choices);
    }
    return matches.getFirst();
  }

  static ToolPolicy evaluatePolicy(
      ConnectorProviderKind provider,
      Map<String, ToolPolicy> policies,
      String toolName,
      ToolEffect effect) {
    if (policies != null && !policies.isEmpty()) {
      var effectQualified = toolName + ":" + effect.wire();
      if (policies.containsKey(effectQualified)) {
        return policies.get(effectQualified);
      }
      if (hasMatchingPolicy(policies, toolName)) {
        return McpPolicyEvaluator.evaluate(policies, toolName);
      }
    }
    if (provider == ConnectorProviderKind.CUSTOM_MCP) {
      return ToolPolicy.ASK_INBOX;
    }
    return effect == ToolEffect.READ ? ToolPolicy.AUTO : ToolPolicy.ASK_INBOX;
  }

  private static boolean hasMatchingPolicy(Map<String, ToolPolicy> policies, String toolName) {
    if (policies.containsKey(toolName) || policies.containsKey(McpPolicyEvaluator.DEFAULT_KEY)) {
      return true;
    }
    for (var key : policies.keySet()) {
      if (key.endsWith("*") && toolName.startsWith(key.substring(0, key.length() - 1))) {
        return true;
      }
    }
    return false;
  }
}
