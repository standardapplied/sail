/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.ToolSpec;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Sanitizes and deserializes cached tool metadata stored in {@code custom_mcp} configs. */
final class CustomMcpToolCodec {

  static final int MAX_CACHED_TOOLS = 64;
  private static final int MAX_TOOL_NAME_CHARS = 128;
  private static final int MAX_TOOL_DESC_CHARS = 512;

  private CustomMcpToolCodec() {}

  static List<Map<String, Object>> sanitizeCachedTools(Object raw) {
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException("config.cached_tools must be a list of tool objects.");
    }
    var out = new ArrayList<Map<String, Object>>(Math.min(list.size(), MAX_CACHED_TOOLS));
    for (var item : list) {
      if (out.size() >= MAX_CACHED_TOOLS) {
        break;
      }
      if (item instanceof Map<?, ?> map) {
        var sanitized = sanitizeSingleTool(map);
        if (sanitized != null) {
          out.add(sanitized);
        }
      }
    }
    return List.copyOf(out);
  }

  static List<ToolSpec> toolsFromSummary(ConnectorSummary summary) {
    if (!(summary.config().get("cached_tools") instanceof List<?> cached) || cached.isEmpty()) {
      return List.of();
    }
    var out = new ArrayList<ToolSpec>(cached.size());
    for (var raw : cached) {
      if (!(raw instanceof Map<?, ?> map) || !(map.get("name") instanceof String name)) {
        continue;
      }
      var desc = map.get("description") instanceof String d ? d : "";
      var params = new LinkedHashMap<String, String>();
      if (map.get("parameters") instanceof Map<?, ?> p) {
        p.forEach((k, v) -> params.put(String.valueOf(k), String.valueOf(v)));
      }
      out.add(new ToolSpec(name, desc, ToolEffect.WRITE, Map.copyOf(params)));
    }
    return List.copyOf(out);
  }

  private static Map<String, Object> sanitizeSingleTool(Map<?, ?> map) {
    if (!(map.get("name") instanceof String rawName) || rawName.isBlank()) {
      return null;
    }
    var name = rawName.trim();
    if (name.length() > MAX_TOOL_NAME_CHARS) {
      name = name.substring(0, MAX_TOOL_NAME_CHARS);
    }
    ConnectorValidator.requireNoControlChars(name, "cached_tools.name");
    var desc = map.get("description") instanceof String d ? d.trim() : "";
    if (desc.length() > MAX_TOOL_DESC_CHARS) {
      desc = desc.substring(0, MAX_TOOL_DESC_CHARS);
    }
    var tool = new LinkedHashMap<String, Object>();
    tool.put("name", name);
    tool.put("description", desc);
    tool.put("read_only", Boolean.TRUE.equals(map.get("read_only")));
    if (map.get(CustomMcpToolGuard.SCHEMA_SHA256) instanceof String sha && !sha.isBlank()) {
      tool.put(CustomMcpToolGuard.SCHEMA_SHA256, sha.trim());
    }
    var params = sanitizeParams(map.get("parameters"));
    if (!params.isEmpty()) {
      tool.put("parameters", params);
    }
    return Map.copyOf(tool);
  }

  private static Map<String, String> sanitizeParams(Object rawParams) {
    if (!(rawParams instanceof Map<?, ?> map)) {
      return Map.of();
    }
    var params = new LinkedHashMap<String, String>();
    for (var entry : map.entrySet()) {
      if (params.size() >= 24) {
        break;
      }
      if (entry.getKey() instanceof String k && !k.isBlank()) {
        var v = entry.getValue() == null ? "string" : String.valueOf(entry.getValue());
        params.put(k.trim(), v.length() > 160 ? v.substring(0, 160) : v);
      }
    }
    return Map.copyOf(params);
  }
}
