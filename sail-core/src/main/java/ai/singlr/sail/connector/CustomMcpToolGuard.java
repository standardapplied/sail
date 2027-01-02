/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Guardrails for host-brokered {@code custom_mcp} tools (AP1): server-authoritative pinning of
 * approved tool hashes and live pre-call verification so no remote MCP tool can run unasked on
 * self-declared hints or silent schema changes.
 */
final class CustomMcpToolGuard {

  static final String CACHED_TOOLS = "cached_tools";
  static final String SCHEMA_SHA256 = "schema_sha256";
  static final String APPROVED_TOOL_HASHES = "approved_tool_hashes";
  static final String NEW_TOOLS = "new_tools";
  static final String CHANGED_TOOLS = "changed_tools";

  static final Set<String> SERVER_MANAGED_CONFIG_KEYS =
      Set.of(CACHED_TOOLS, APPROVED_TOOL_HASHES, NEW_TOOLS, CHANGED_TOOLS);

  private CustomMcpToolGuard() {}

  static String fingerprint(String name, String description, Object rawInputSchema) {
    return CustomMcpToolFingerprint.fingerprint(name, description, rawInputSchema);
  }

  /**
   * Preserves server-managed MCP discovery/pinning state across {@code PUT} updates when {@code
   * url} is unchanged, clears it when {@code url} changes, and surgically pins {@code
   * approved_tool_hashes} when {@code tool_policies} is saved without ever silently re-approving
   * drifted or new tools when an unrelated tool's policy is edited.
   */
  static Map<String, Object> applyOnUpdate(
      Map<String, Object> existingConfig,
      Map<String, Object> nextConfig,
      Map<String, Object> rawRequestedConfig,
      Map<String, ToolPolicy> existingPolicies,
      Map<String, ToolPolicy> nextPolicies,
      boolean policiesExplicitlySaved) {
    var merged = new LinkedHashMap<>(nextConfig);
    SERVER_MANAGED_CONFIG_KEYS.forEach(merged::remove);
    if (!Objects.equals(existingConfig.get("url"), merged.get("url"))) {
      return Map.copyOf(merged);
    }
    var cached = existingConfig.get(CACHED_TOOLS);
    if (cached instanceof List<?> list) {
      merged.put(CACHED_TOOLS, list);
    }
    if (!policiesExplicitlySaved) {
      copyIfPresent(existingConfig, merged, APPROVED_TOOL_HASHES);
      copyIfPresent(existingConfig, merged, NEW_TOOLS);
      copyIfPresent(existingConfig, merged, CHANGED_TOOLS);
      return Map.copyOf(merged);
    }
    reconcilePolicySave(
        existingConfig, rawRequestedConfig, existingPolicies, nextPolicies, cached, merged);
    return Map.copyOf(merged);
  }

  private static void reconcilePolicySave(
      Map<String, Object> existingConfig,
      Map<String, Object> rawRequestedConfig,
      Map<String, ToolPolicy> existingPolicies,
      Map<String, ToolPolicy> nextPolicies,
      Object cached,
      Map<String, Object> merged) {
    var cachedHashes = CustomMcpToolFingerprint.cachedHashesByName(cached);
    var existingApproved =
        CustomMcpToolFingerprint.stringMap(existingConfig.get(APPROVED_TOOL_HASHES));
    var clientConfirmed =
        rawRequestedConfig == null
            ? Map.<String, String>of()
            : CustomMcpToolFingerprint.stringMap(rawRequestedConfig.get(APPROVED_TOOL_HASHES));
    var remainingNew =
        new LinkedHashSet<>(CustomMcpToolFingerprint.stringList(existingConfig.get(NEW_TOOLS)));
    var remainingChanged =
        new LinkedHashSet<>(CustomMcpToolFingerprint.stringList(existingConfig.get(CHANGED_TOOLS)));
    var nextApproved = new LinkedHashMap<String, String>();
    for (var entry : cachedHashes.entrySet()) {
      var name = entry.getKey();
      var currentHash = entry.getValue();
      var nextDecision =
          ConnectorRouter.evaluatePolicy(
              ConnectorProviderKind.CUSTOM_MCP, nextPolicies, name, ToolEffect.WRITE);
      var prevDecision =
          ConnectorRouter.evaluatePolicy(
              ConnectorProviderKind.CUSTOM_MCP, existingPolicies, name, ToolEffect.WRITE);
      if (nextDecision == ToolPolicy.AUTO) {
        if (!Strings.isBlank(currentHash)
            && (Objects.equals(existingApproved.get(name), currentHash)
                || prevDecision != ToolPolicy.AUTO
                || Objects.equals(clientConfirmed.get(name), currentHash))) {
          nextApproved.put(name, currentHash);
          remainingNew.remove(name);
          remainingChanged.remove(name);
        }
      } else if (prevDecision != nextDecision
          || (nextPolicies != null && nextPolicies.containsKey(name))) {
        remainingNew.remove(name);
        remainingChanged.remove(name);
      }
    }
    remainingNew.retainAll(cachedHashes.keySet());
    remainingChanged.retainAll(cachedHashes.keySet());
    CustomMcpToolFingerprint.putOrRemove(
        merged, APPROVED_TOOL_HASHES, nextApproved.isEmpty() ? null : nextApproved);
    CustomMcpToolFingerprint.putOrRemove(
        merged, NEW_TOOLS, remainingNew.isEmpty() ? null : List.copyOf(remainingNew));
    CustomMcpToolFingerprint.putOrRemove(
        merged, CHANGED_TOOLS, remainingChanged.isEmpty() ? null : List.copyOf(remainingChanged));
  }

  /**
   * Returns {@code true} when {@code toolName} on a {@code custom_mcp} connector must escalate from
   * {@code AUTO} to {@code ASK_INBOX} because it is undiscovered, flagged new/changed, or lacks a
   * matching approved {@code schema_sha256}.
   */
  static boolean requiresReview(ConnectorSummary summary, String toolName) {
    if (summary.provider() != ConnectorProviderKind.CUSTOM_MCP) {
      return false;
    }
    var config = summary.config();
    if (CustomMcpToolFingerprint.stringList(config.get(NEW_TOOLS)).contains(toolName)
        || CustomMcpToolFingerprint.stringList(config.get(CHANGED_TOOLS)).contains(toolName)) {
      return true;
    }
    var currentHash =
        CustomMcpToolFingerprint.cachedHashesByName(config.get(CACHED_TOOLS)).get(toolName);
    if (Strings.isBlank(currentHash)) {
      return true;
    }
    var pinnedHash =
        CustomMcpToolFingerprint.stringMap(config.get(APPROVED_TOOL_HASHES)).get(toolName);
    return !Objects.equals(currentHash, pinnedHash);
  }

  /**
   * Re-discovers {@code tools/list} live before allowing an {@code AUTO} custom MCP call and
   * persists any new/drifted tool findings, failing closed on deletion, disablement, URL/policy
   * drift, or discovery error.
   */
  static boolean verifyLive(
      ConnectorStore store, ConnectorProvider provider, ConnectorRecord record, String toolName) {
    if (requiresReview(record.summary(), toolName)
        || !(provider instanceof CustomMcpConnectorProvider mcp)) {
      return false;
    }
    try {
      var latestOpt = store.findRecordById(record.summary().id());
      if (latestOpt.isEmpty()) {
        return false;
      }
      var latest = latestOpt.get();
      if (!matchesVerifiedContext(record.summary(), latest.summary(), toolName)
          || requiresReview(latest.summary(), toolName)) {
        return false;
      }
      var credentials = store.decryptCredentials(latest);
      var discovered = mcp.discoverTools(latest, credentials);
      var expectedUrl = latest.summary().config().get("url") instanceof String u ? u : null;
      var updated =
          store
              .recordCheckResult(
                  latest.summary().id(),
                  true,
                  null,
                  store.getClock().instant(),
                  expectedUrl,
                  discovered,
                  false)
              .value();
      return matchesVerifiedContext(record.summary(), updated, toolName)
          && !requiresReview(updated, toolName);
    } catch (RuntimeException unverified) {
      return false;
    }
  }

  private static boolean matchesVerifiedContext(
      ConnectorSummary original, ConnectorSummary current, String toolName) {
    return current.status() == ConnectorStatus.CONNECTED
        && Objects.equals(original.updatedAt(), current.updatedAt())
        && Objects.equals(original.config().get("url"), current.config().get("url"))
        && Objects.equals(original.toolPolicies(), current.toolPolicies())
        && ConnectorRouter.evaluatePolicy(
                ConnectorProviderKind.CUSTOM_MCP,
                current.toolPolicies(),
                toolName,
                ToolEffect.WRITE)
            == ToolPolicy.AUTO;
  }

  private static void copyIfPresent(
      Map<String, Object> source, Map<String, Object> target, String key) {
    var value = source.get(key);
    if (value != null) {
      target.put(key, value);
    }
  }
}
