/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/** Input sanitization helpers for {@link TransportValidator}. */
final class TransportSanitizer {

  static final Pattern ENV_KEY = Pattern.compile("[A-Za-z_][A-Za-z0-9_]*");
  static final Pattern HEADER_KEY = Pattern.compile("[!#$%&'*+\\-.^_`|~0-9A-Za-z]+");

  private TransportSanitizer() {}

  static void rejectUnknown(Map<String, Object> map, Set<String> allowed) {
    for (var key : map.keySet()) {
      if (!allowed.contains(key)) {
        throw new IllegalArgumentException("Unknown transport field '" + key + "'.");
      }
    }
  }

  static String requireString(Map<String, Object> map, String field) {
    var raw = map.get(field);
    if (!(raw instanceof String value) || value.isBlank()) {
      throw new IllegalArgumentException("transport." + field + " must be a non-blank string.");
    }
    requireNoControlChars(value, "transport." + field);
    return value.trim();
  }

  static List<String> stringList(Object raw) {
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException("transport.args must be a list of strings.");
    }
    var out = new ArrayList<String>(list.size());
    for (var item : list) {
      if (!(item instanceof String s)) {
        throw new IllegalArgumentException("transport.args must contain only strings.");
      }
      requireNoControlChars(s, "transport.args");
      out.add(s);
    }
    return List.copyOf(out);
  }

  static Map<String, String> stringMap(Object raw, String field, Pattern keyPattern) {
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException(field + " must be a map of string to string.");
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : map.entrySet()) {
      if (!(entry.getKey() instanceof String k) || !(entry.getValue() instanceof String v)) {
        throw new IllegalArgumentException(field + " must map strings to strings.");
      }
      requireKeyAndValue(k, v, field, keyPattern);
      out.put(k, v);
    }
    return Map.copyOf(out);
  }

  static void requireKeyAndValue(String key, String value, String field, Pattern keyPattern) {
    requireNoControlChars(key, field + " key");
    requireNoControlChars(value, field + "['" + key + "']");
    if (!keyPattern.matcher(key).matches()) {
      throw new IllegalArgumentException("Invalid key '" + key + "' in " + field + ".");
    }
  }

  static void requireNoControlChars(String value, String field) {
    for (var i = 0; i < value.length(); i++) {
      if (Character.isISOControl(value.charAt(i))) {
        throw new IllegalArgumentException(field + " must not contain control characters.");
      }
    }
  }
}
