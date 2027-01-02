/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.McpPolicyEvaluator;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.store.Sqlite;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** SQL row mapping and JSON serialization helpers for {@link ConnectorStore}. */
final class ConnectorCodec {

  private ConnectorCodec() {}

  static ConnectorRecord mapRecord(Sqlite.Row row, IntegrationSecrets secrets) {
    var enc = row.bytes(10);
    var summary =
        new ConnectorSummary(
            row.text(0),
            row.text(1),
            row.text(2),
            ConnectorScope.of(row.text(3)).orElseThrow(),
            row.text(4),
            row.text(5),
            ConnectorProviderKind.of(row.text(6)).orElseThrow(),
            row.text(7),
            ConnectorStatus.of(row.text(8)).orElseThrow(),
            parseMap(row.text(9)),
            secrets.secretKeys(enc),
            parseStringList(row.text(11)),
            parsePolicies(row.text(12)),
            row.text(13),
            row.text(14),
            row.text(21),
            row.instant(15),
            row.instant(16),
            row.isNull(17) ? null : row.instant(17),
            row.isNull(18) ? null : row.instant(18),
            row.text(19),
            row.isNull(20) ? null : row.instant(20));
    return new ConnectorRecord(summary, enc);
  }

  static String resolveActorNameInTx(Sqlite db, String actor) {
    if (Strings.isBlank(actor)) {
      return null;
    }
    return db.queryOne(
            """
            SELECT COALESCE(
                (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
                   FROM fdes f WHERE f.id = ?1),
                (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
                   FROM fdes f WHERE f.handle = ?1))""",
            row -> row.text(0),
            actor)
        .orElse(null);
  }

  static String normalizeEmail(String email) {
    if (email == null || email.isBlank()) {
      return null;
    }
    var trimmed = email.trim();
    ConnectorValidator.requireNoControlChars(trimmed, "account_email");
    return trimmed;
  }

  static String dumpPolicies(Map<String, ToolPolicy> policies) {
    var raw = new LinkedHashMap<String, Object>();
    policies.forEach((k, v) -> raw.put(k, v.wire()));
    return YamlUtil.dumpJson(raw);
  }

  static Map<String, Object> validateStringConfig(Map<String, Object> config) {
    if (config == null || config.isEmpty()) {
      return Map.of();
    }
    if (config.size() > 16) {
      throw new IllegalArgumentException("config may contain at most 16 entries.");
    }
    var normalized = new LinkedHashMap<String, Object>();
    for (var entry : config.entrySet()) {
      var key = Strings.requireNonBlank(entry.getKey(), "config key");
      ConnectorValidator.requireNoControlChars(key, "config key");
      if (!(entry.getValue() instanceof String text)) {
        throw new IllegalArgumentException("config['" + key + "'] must be a string.");
      }
      ConnectorValidator.requireNoControlChars(text, "config['" + key + "']");
      normalized.put(key, text);
    }
    return Map.copyOf(normalized);
  }

  private static Map<String, Object> parseMap(String json) {
    if (Strings.isBlank(json)) {
      return Map.of();
    }
    return YamlUtil.parseMap(json);
  }

  private static List<String> parseStringList(String json) {
    if (Strings.isBlank(json)) {
      return List.of();
    }
    var wrapped = YamlUtil.parseMap("{\"items\":" + json + "}");
    if (!(wrapped.get("items") instanceof List<?> list)) {
      return List.of();
    }
    var out = new ArrayList<String>(list.size());
    for (var item : list) {
      if (item instanceof String text && !text.isBlank()) {
        out.add(text);
      }
    }
    return List.copyOf(out);
  }

  private static Map<String, ToolPolicy> parsePolicies(String json) {
    if (Strings.isBlank(json)) {
      return Map.of();
    }
    return McpPolicyEvaluator.parsePolicyMap(YamlUtil.parseMap(json));
  }
}
