/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Optional;

/**
 * Pure fail-closed MCP tool policy resolver: checks exact tool match, then longest {@code prefix*}
 * match, then {@code "default"}, and falls back to {@link ToolPolicy#ASK_INBOX}.
 */
public final class McpPolicyEvaluator {

  public static final String DEFAULT_KEY = "default";

  /** Parsed MCP server slug and tool name extracted from a harness tool call name. */
  public record McpToolRef(String integrationSlug, String toolName) {}

  private McpPolicyEvaluator() {}

  /** Evaluates {@code toolName} against {@code policies}, failing closed to {@code ASK_INBOX}. */
  public static ToolPolicy evaluate(Map<String, ToolPolicy> policies, String toolName) {
    if (policies == null || policies.isEmpty()) {
      return ToolPolicy.ASK_INBOX;
    }
    if (toolName != null && !toolName.isEmpty()) {
      var exact = policies.get(toolName);
      if (exact != null) {
        return exact;
      }
      var prefixMatch = longestPrefix(policies, toolName);
      if (prefixMatch != null) {
        return prefixMatch;
      }
    }
    return policies.getOrDefault(DEFAULT_KEY, ToolPolicy.ASK_INBOX);
  }

  /** Merges {@code override} entries over {@code base}. */
  public static Map<String, ToolPolicy> merge(
      Map<String, ToolPolicy> base, Map<String, ToolPolicy> override) {
    var merged = new LinkedHashMap<String, ToolPolicy>();
    if (base != null) {
      merged.putAll(base);
    }
    if (override != null) {
      merged.putAll(override);
    }
    return Map.copyOf(merged);
  }

  /**
   * Returns {@code true} if any entry in {@code override} loosens the effective policy established
   * by {@code base} (for example, {@code ask_inbox -> auto} or {@code deny -> ask_inbox}).
   */
  public static boolean loosens(Map<String, ToolPolicy> base, Map<String, ToolPolicy> override) {
    var effectiveBase = base == null ? Map.<String, ToolPolicy>of() : base;
    return loosensEffective(effectiveBase, merge(effectiveBase, override));
  }

  /**
   * Returns {@code true} if replacing {@code effectiveCurrent} with {@code effectiveNext} lowers
   * the effective policy rank for any pattern in {@code effectiveCurrent ∪ effectiveNext} or the
   * fallback {@code default} rule (including keys dropped from {@code effectiveCurrent}).
   */
  public static boolean loosensEffective(
      Map<String, ToolPolicy> effectiveCurrent, Map<String, ToolPolicy> effectiveNext) {
    var current = effectiveCurrent == null ? Map.<String, ToolPolicy>of() : effectiveCurrent;
    var next = effectiveNext == null ? Map.<String, ToolPolicy>of() : effectiveNext;
    var patterns = new LinkedHashSet<String>(current.keySet());
    patterns.addAll(next.keySet());
    patterns.add(DEFAULT_KEY);
    for (var pattern : patterns) {
      if (baselineForPattern(next, pattern).rank() < baselineForPattern(current, pattern).rank()) {
        return true;
      }
    }
    return false;
  }

  /**
   * Parses a harness-qualified MCP tool identifier (such as {@code mcp__github__list_issues},
   * {@code github:list_issues}, or {@code github/list_issues}) into its integration slug and bare
   * tool name.
   */
  public static Optional<McpToolRef> parseMcpTool(String rawToolName) {
    if (rawToolName == null || rawToolName.isBlank()) {
      return Optional.empty();
    }
    if (rawToolName.startsWith("mcp__")) {
      return splitOn(rawToolName.substring("mcp__".length()), "__");
    }
    return splitOn(rawToolName, ":").or(() -> splitOn(rawToolName, "/"));
  }

  /** Parses a raw map of string -> policy wire string, refusing unknown policy values. */
  public static Map<String, ToolPolicy> parsePolicyMap(Object raw) {
    if (raw == null) {
      return Map.of();
    }
    if (!(raw instanceof Map<?, ?> entries)) {
      throw new IllegalArgumentException("tool_policies must be a map of pattern to policy.");
    }
    var parsed = new LinkedHashMap<String, ToolPolicy>();
    entries.forEach((k, v) -> parsed.put(requirePattern(k), requirePolicy(k, v)));
    return Map.copyOf(parsed);
  }

  private static ToolPolicy longestPrefix(Map<String, ToolPolicy> policies, String toolName) {
    ToolPolicy best = null;
    var bestLength = -1;
    for (var entry : policies.entrySet()) {
      var key = entry.getKey();
      if (key != null && key.endsWith("*")) {
        var prefix = key.substring(0, key.length() - 1);
        if (toolName.startsWith(prefix) && prefix.length() > bestLength) {
          bestLength = prefix.length();
          best = entry.getValue();
        }
      }
    }
    return best;
  }

  private static ToolPolicy baselineForPattern(Map<String, ToolPolicy> base, String pattern) {
    if (DEFAULT_KEY.equals(pattern)) {
      return base.getOrDefault(DEFAULT_KEY, ToolPolicy.ASK_INBOX);
    }
    if (pattern.endsWith("*")) {
      var direct = base.get(pattern);
      return direct != null ? direct : evaluate(base, pattern.substring(0, pattern.length() - 1));
    }
    return evaluate(base, pattern);
  }

  private static Optional<McpToolRef> splitOn(String text, String delimiter) {
    var sep = text.indexOf(delimiter);
    if (sep > 0 && sep + delimiter.length() < text.length()) {
      return Optional.of(
          new McpToolRef(text.substring(0, sep), text.substring(sep + delimiter.length())));
    }
    return Optional.empty();
  }

  private static String requirePattern(Object key) {
    if (!(key instanceof String text) || text.isBlank()) {
      throw new IllegalArgumentException("tool_policies keys must be non-blank strings.");
    }
    return text.trim();
  }

  private static ToolPolicy requirePolicy(Object key, Object value) {
    if (!(value instanceof String wire)) {
      throw new IllegalArgumentException(
          "tool_policies['" + key + "'] must be \"auto\", \"ask_inbox\", or \"deny\".");
    }
    return ToolPolicy.of(wire)
        .orElseThrow(
            () ->
                new IllegalArgumentException(
                    "tool_policies['" + key + "'] must be \"auto\", \"ask_inbox\", or \"deny\"."));
  }
}
