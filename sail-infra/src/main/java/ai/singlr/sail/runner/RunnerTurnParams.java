/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.SubscriptionEnv;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Parameter validation and scrubbed process environment builder for {@link
 * LocalRunnerChatExecutor}.
 */
final class RunnerTurnParams {

  private RunnerTurnParams() {}

  static Map<String, String> buildProcessEnv(
      Map<String, String> baseEnv,
      Harness harness,
      boolean subscriptionMode,
      Map<String, String> loginEnv,
      String companySocketPath) {
    var env = new LinkedHashMap<>(baseEnv);
    RunnerProcessLauncher.scrubRunnerCredentials(env);
    SubscriptionEnv.scrubApiKeys(env, harness, subscriptionMode);
    if (!subscriptionMode && loginEnv != null && !loginEnv.isEmpty()) {
      env.putAll(loginEnv);
    }
    if (companySocketPath != null && !companySocketPath.isBlank()) {
      env.put("SAIL_COMPANY_SOCKET", companySocketPath);
    }
    if ("claude-code".equals(harness.yamlName())) {
      env.put(HarnessChat.DISABLE_CLAUDEAI_MCP_ENV, "false");
    }
    return env;
  }

  static Map<String, String> validatedLoginEnv(Object raw, Harness harness) {
    if (!(raw instanceof Map<?, ?> map) || map.isEmpty()) {
      return Map.of();
    }
    var allowedKeys = new HashSet<String>();
    for (var kind : harness.loginKinds()) {
      allowedKeys.add(kind.variable());
      allowedKeys.addAll(kind.fixed().keySet());
    }
    var out = new LinkedHashMap<String, String>();
    for (var entry : map.entrySet()) {
      if (entry.getKey() instanceof String key
          && allowedKeys.contains(key)
          && entry.getValue() instanceof String val) {
        out.put(key, val);
      }
    }
    return Map.copyOf(out);
  }

  static String validatedModel(String model) {
    if (model != null && !HarnessChat.Launch.isModel(model)) {
      throw new IllegalArgumentException("Invalid model name: '" + model + "'.");
    }
    return model;
  }

  static String stringParam(Map<String, Object> params, String key) {
    return params != null && params.get(key) instanceof String value ? value : "";
  }

  static String stringParamOrNull(Map<String, Object> params, String key) {
    var value = stringParam(params, key);
    return Strings.isBlank(value) ? null : value;
  }

  static String stringParamOrDefault(Map<String, Object> params, String key, String fallback) {
    var value = stringParam(params, key);
    return Strings.isBlank(value) ? fallback : value;
  }

  static long longParam(Map<String, Object> params, String key, long fallback) {
    return params != null && params.get(key) instanceof Number n ? n.longValue() : fallback;
  }
}
