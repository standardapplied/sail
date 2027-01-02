/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.config.YamlUtil;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;

/**
 * Deterministic SHA-256 fingerprinting of {@code custom_mcp} tool descriptors ({@code name}, {@code
 * description}, recursively key-sorted {@code inputSchema}) for {@link CustomMcpToolGuard}.
 */
final class CustomMcpToolFingerprint {

  private CustomMcpToolFingerprint() {}

  static String fingerprint(String name, String description, Object rawInputSchema) {
    var payload = new LinkedHashMap<String, Object>();
    payload.put("name", name == null ? "" : name);
    payload.put("description", description == null ? "" : description);
    payload.put("input_schema", canonicalize(rawInputSchema));
    var json = YamlUtil.dumpJson(payload);
    try {
      var digest = MessageDigest.getInstance("SHA-256");
      return HexFormat.of().formatHex(digest.digest(json.getBytes(StandardCharsets.UTF_8)));
    } catch (NoSuchAlgorithmException impossible) {
      throw new IllegalStateException("SHA-256 unavailable", impossible);
    }
  }

  static Map<String, String> cachedHashesByName(Object raw) {
    if (!(raw instanceof List<?> list) || list.isEmpty()) {
      return Map.of();
    }
    var map = new LinkedHashMap<String, String>();
    for (var item : list) {
      if (item instanceof Map<?, ?> entry
          && entry.get("name") instanceof String name
          && !name.isBlank()
          && !map.containsKey(name)) {
        var hash = entry.get(CustomMcpToolGuard.SCHEMA_SHA256) instanceof String h ? h : "";
        map.put(name, hash);
      }
    }
    return map;
  }

  static Map<String, String> stringMap(Object raw) {
    if (!(raw instanceof Map<?, ?> map) || map.isEmpty()) {
      return Map.of();
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : map.entrySet()) {
      if (entry.getKey() instanceof String k && entry.getValue() instanceof String v) {
        out.put(k, v);
      }
    }
    return out;
  }

  static List<String> stringList(Object raw) {
    if (!(raw instanceof List<?> list) || list.isEmpty()) {
      return List.of();
    }
    var out = new ArrayList<String>(list.size());
    for (var item : list) {
      if (item instanceof String s && !s.isBlank()) {
        out.add(s);
      }
    }
    return out;
  }

  static Map<String, Object> reconcileDiscovery(
      Map<String, Object> existingConfig, List<Map<String, Object>> discoveredTools) {
    var nextConfig = new LinkedHashMap<>(existingConfig);
    var hadPriorDiscovery = existingConfig.containsKey(CustomMcpToolGuard.CACHED_TOOLS);
    var prevHashes = cachedHashesByName(existingConfig.get(CustomMcpToolGuard.CACHED_TOOLS));
    var approved = stringMap(existingConfig.get(CustomMcpToolGuard.APPROVED_TOOL_HASHES));
    var newTools =
        new LinkedHashSet<>(stringList(existingConfig.get(CustomMcpToolGuard.NEW_TOOLS)));
    var changedTools =
        new LinkedHashSet<>(stringList(existingConfig.get(CustomMcpToolGuard.CHANGED_TOOLS)));
    var discoveredByName = cachedHashesByName(discoveredTools);

    if (hadPriorDiscovery) {
      for (var entry : discoveredByName.entrySet()) {
        var name = entry.getKey();
        var prevHash = prevHashes.get(name);
        if (prevHash == null) {
          newTools.add(name);
        } else if (!Objects.equals(prevHash, entry.getValue())) {
          changedTools.add(name);
        }
      }
    }
    var nextApproved = new LinkedHashMap<String, String>();
    for (var entry : approved.entrySet()) {
      var currentHash = discoveredByName.get(entry.getKey());
      if (currentHash == null) {
        continue;
      }
      if (!Objects.equals(entry.getValue(), currentHash)) {
        changedTools.add(entry.getKey());
      } else {
        nextApproved.put(entry.getKey(), entry.getValue());
      }
    }
    newTools.retainAll(discoveredByName.keySet());
    changedTools.retainAll(discoveredByName.keySet());

    nextConfig.put(CustomMcpToolGuard.CACHED_TOOLS, discoveredTools);
    putOrRemove(
        nextConfig,
        CustomMcpToolGuard.APPROVED_TOOL_HASHES,
        nextApproved.isEmpty() ? null : nextApproved);
    putOrRemove(
        nextConfig,
        CustomMcpToolGuard.NEW_TOOLS,
        newTools.isEmpty() ? null : List.copyOf(newTools));
    putOrRemove(
        nextConfig,
        CustomMcpToolGuard.CHANGED_TOOLS,
        changedTools.isEmpty() ? null : List.copyOf(changedTools));
    return Map.copyOf(nextConfig);
  }

  static boolean discoveryChanged(
      Map<String, Object> previousConfig, Map<String, Object> nextConfig) {
    return !Objects.equals(
            cachedHashesByName(previousConfig.get(CustomMcpToolGuard.CACHED_TOOLS)),
            cachedHashesByName(nextConfig.get(CustomMcpToolGuard.CACHED_TOOLS)))
        || !Objects.equals(
            stringList(previousConfig.get(CustomMcpToolGuard.NEW_TOOLS)),
            stringList(nextConfig.get(CustomMcpToolGuard.NEW_TOOLS)))
        || !Objects.equals(
            stringList(previousConfig.get(CustomMcpToolGuard.CHANGED_TOOLS)),
            stringList(nextConfig.get(CustomMcpToolGuard.CHANGED_TOOLS)));
  }

  static void putOrRemove(Map<String, Object> map, String key, Object value) {
    if (value == null) {
      map.remove(key);
    } else {
      map.put(key, value);
    }
  }

  private static Object canonicalize(Object value) {
    if (value instanceof Map<?, ?> map) {
      var sorted = new TreeMap<String, Object>();
      for (var entry : map.entrySet()) {
        sorted.put(String.valueOf(entry.getKey()), canonicalize(entry.getValue()));
      }
      return sorted;
    }
    if (value instanceof List<?> list) {
      var out = new ArrayList<>(list.size());
      for (var item : list) {
        out.add(canonicalize(item));
      }
      return out;
    }
    return value;
  }
}
