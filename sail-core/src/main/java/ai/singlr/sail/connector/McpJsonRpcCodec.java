/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** Parses MCP Streamable HTTP JSON-RPC / SSE responses and {@code tools/list} schemas. */
final class McpJsonRpcCodec {

  private McpJsonRpcCodec() {}

  static List<Map<String, Object>> fromDiscoveredTools(List<?> rawTools) {
    var discovered = new ArrayList<Map<String, Object>>();
    var seenNames = new HashSet<String>();
    for (var item : rawTools) {
      if (!(item instanceof Map<?, ?> map)
          || !(map.get("name") instanceof String name)
          || name.isBlank()) {
        continue;
      }
      var cleanName = name.trim();
      if (!seenNames.add(cleanName)) {
        throw new IllegalArgumentException(
            "MCP server returned duplicate tool descriptor '" + cleanName + "'.");
      }
      if (discovered.size() >= CustomMcpToolCodec.MAX_CACHED_TOOLS) {
        continue;
      }
      var cleanDesc = map.get("description") instanceof String d ? d.trim() : "";
      var readOnly =
          map.get("annotations") instanceof Map<?, ?> ann
              && Boolean.TRUE.equals(ann.get("readOnlyHint"));
      var entry = new LinkedHashMap<String, Object>();
      entry.put("name", cleanName);
      entry.put("description", cleanDesc);
      entry.put("read_only", readOnly);
      entry.put(
          CustomMcpToolGuard.SCHEMA_SHA256,
          CustomMcpToolGuard.fingerprint(cleanName, cleanDesc, map.get("inputSchema")));
      var params = extractParameterHints(map.get("inputSchema"));
      if (!params.isEmpty()) {
        entry.put("parameters", params);
      }
      discovered.add(entry);
    }
    return CustomMcpToolCodec.sanitizeCachedTools(discovered);
  }

  static Map<String, Object> parseJsonRpcPayload(String body, String contentType, int expectedId) {
    if (Strings.isBlank(body)) {
      return Map.of();
    }
    var trimmed = body.trim();
    var isSse =
        (contentType != null && contentType.toLowerCase(Locale.ROOT).contains("text/event-stream"))
            || trimmed.startsWith("data:")
            || trimmed.startsWith("event:");
    if (!isSse) {
      return parseStrictJson(trimmed);
    }
    Map<String, Object> fallback = null;
    for (var line : trimmed.split("\\R")) {
      if (!line.startsWith("data:")) {
        continue;
      }
      var candidate = line.substring(5).trim();
      if (!candidate.startsWith("{")) {
        continue;
      }
      var parsed = parseStrictJson(candidate);
      if (parsed.get("id") instanceof Number num && num.intValue() == expectedId) {
        return parsed;
      }
      fallback = parsed;
    }
    return fallback == null ? Map.of() : fallback;
  }

  private static Map<String, Object> parseStrictJson(String json) {
    try {
      return YamlUtil.parseJsonLine(json, HttpApiConnectorProvider.MAX_RESPONSE_BYTES);
    } catch (RuntimeException bad) {
      throw new IllegalStateException("MCP server returned malformed JSON-RPC payload.");
    }
  }

  private static Map<String, String> extractParameterHints(Object inputSchema) {
    if (!(inputSchema instanceof Map<?, ?> schema)
        || !(schema.get("properties") instanceof Map<?, ?> props)) {
      return Map.of();
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : props.entrySet()) {
      if (out.size() >= 24) {
        break;
      }
      var key = String.valueOf(entry.getKey());
      var desc = "";
      if (entry.getValue() instanceof Map<?, ?> prop) {
        var type = prop.get("type") instanceof String t ? t : "any";
        var d = prop.get("description") instanceof String s ? s.trim() : "";
        desc = d.isEmpty() ? type : type + " — " + d;
      }
      out.put(key, desc.length() > 160 ? desc.substring(0, 160) : desc);
    }
    return out;
  }
}
