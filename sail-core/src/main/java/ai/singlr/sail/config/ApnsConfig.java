/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import ai.singlr.sail.common.Strings;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * Apple Push Notification service (APNs) token-based provider credentials from {@code host.yaml}:
 * the 10-character key ID ({@code key_id}), 10-character Apple Developer Team ID ({@code team_id}),
 * path to the {@code .p8} PKCS#8 private key on disk ({@code key_path}), and bundle identifier
 * topic ({@code topic}). Disabled until all four fields are configured.
 */
public record ApnsConfig(String keyId, String teamId, String keyPath, String topic) {

  public static final String DEFAULT_TEAM_ID = "5PBCN46VSQ";
  public static final String DEFAULT_TOPIC = "sh.standardapplied.sail";

  private static final Pattern APPLE_TEN_CHAR = Pattern.compile("[A-Z0-9]{10}");
  private static final Pattern BUNDLE_TOPIC = Pattern.compile("[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+");

  public ApnsConfig {
    keyId = normalizeId(keyId, "APNs key ID");
    teamId = normalizeId(teamId, "APNs team ID");
    keyPath = Strings.isBlank(keyPath) ? null : keyPath.strip();
    topic = normalizeTopic(topic);
  }

  public static ApnsConfig disabled() {
    return new ApnsConfig(null, null, null, null);
  }

  public boolean isConfigured() {
    return keyId != null && teamId != null && keyPath != null && topic != null;
  }

  public static void requireValidAppleId(String value, String label) {
    if (Strings.isBlank(value) || !APPLE_TEN_CHAR.matcher(value.strip()).matches()) {
      throw new IllegalArgumentException(
          "Invalid " + label + ": '" + value + "'. Expected 10 uppercase alphanumeric characters.");
    }
  }

  public static void requireValidTopic(String value) {
    if (Strings.isBlank(value)
        || value.strip().length() > 128
        || !BUNDLE_TOPIC.matcher(value.strip()).matches()) {
      throw new IllegalArgumentException(
          "Invalid APNs topic: '"
              + value
              + "'. Expected a reverse-DNS bundle identifier such as "
              + DEFAULT_TOPIC
              + ".");
    }
  }

  private static String normalizeId(String value, String label) {
    if (Strings.isBlank(value)) {
      return null;
    }
    var trimmed = value.strip();
    requireValidAppleId(trimmed, label);
    return trimmed;
  }

  private static String normalizeTopic(String value) {
    if (Strings.isBlank(value)) {
      return null;
    }
    var trimmed = value.strip();
    requireValidTopic(trimmed);
    return trimmed;
  }

  public static ApnsConfig fromMap(Map<String, Object> map) {
    if (map == null) {
      return disabled();
    }
    return new ApnsConfig(
        (String) map.get("key_id"),
        (String) map.get("team_id"),
        (String) map.get("key_path"),
        (String) map.get("topic"));
  }

  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    if (keyId != null) {
      map.put("key_id", keyId);
    }
    if (teamId != null) {
      map.put("team_id", teamId);
    }
    if (keyPath != null) {
      map.put("key_path", keyPath);
    }
    if (topic != null) {
      map.put("topic", topic);
    }
    return map;
  }
}
