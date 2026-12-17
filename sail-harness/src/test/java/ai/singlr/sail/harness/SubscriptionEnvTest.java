/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.LaunchEnv;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.Test;

class SubscriptionEnvTest {

  private static LinkedHashMap<String, String> ambientEnv() {
    var env = new LinkedHashMap<String, String>();
    env.put("PATH", "/usr/bin:/bin");
    env.put("ANTHROPIC_API_KEY", "sk-ant-ambient");
    env.put("ANTHROPIC_AUTH_TOKEN", "tok-ambient");
    env.put("OPENAI_API_KEY", "sk-openai-ambient");
    env.put("CODEX_API_KEY", "sk-codex-ambient");
    env.put("HOME", "/home/dev");
    return env;
  }

  @Test
  void subscriptionModeScrubsBillingTrapVariablesAndPreservesOtherEnv() {
    var claudeEnv = ambientEnv();
    SubscriptionEnv.scrubApiKeys(claudeEnv, Harnesses.of("claude-code"), true);

    assertFalse(claudeEnv.containsKey("ANTHROPIC_API_KEY"));
    assertFalse(claudeEnv.containsKey("ANTHROPIC_AUTH_TOKEN"));
    assertFalse(claudeEnv.containsKey("OPENAI_API_KEY"));
    assertEquals("/usr/bin:/bin", claudeEnv.get("PATH"));
    assertEquals("/home/dev", claudeEnv.get("HOME"));

    var codexEnv = ambientEnv();
    SubscriptionEnv.scrubApiKeys(codexEnv, Harnesses.of("codex"), true);

    assertFalse(codexEnv.containsKey("ANTHROPIC_API_KEY"));
    assertFalse(codexEnv.containsKey("ANTHROPIC_AUTH_TOKEN"));
    assertFalse(codexEnv.containsKey("OPENAI_API_KEY"));
    assertFalse(codexEnv.containsKey("CODEX_API_KEY"));
    assertEquals("/home/dev", codexEnv.get("HOME"));
  }

  @Test
  void apiKeyModePreservesExplicitApiKeys() {
    var env = ambientEnv();
    SubscriptionEnv.scrubApiKeys(env, Harnesses.of("claude-code"), false);

    assertEquals("sk-ant-ambient", env.get("ANTHROPIC_API_KEY"));
    assertEquals("tok-ambient", env.get("ANTHROPIC_AUTH_TOKEN"));
    assertEquals("sk-openai-ambient", env.get("OPENAI_API_KEY"));
    assertEquals("sk-codex-ambient", env.get("CODEX_API_KEY"));
  }

  @Test
  void explicitlySuppliedAuthTokenIsPreservedWhileAmbientKeysAreScrubbed() {
    var env = ambientEnv();
    SubscriptionEnv.scrubApiKeys(
        env, Harnesses.of("claude-code"), true, Set.of("ANTHROPIC_AUTH_TOKEN"));

    assertFalse(env.containsKey("ANTHROPIC_API_KEY"));
    assertFalse(env.containsKey("OPENAI_API_KEY"));
    assertEquals("tok-ambient", env.get("ANTHROPIC_AUTH_TOKEN"));
  }

  @Test
  void shellUnsetAndLaunchEnvUnsetLinesCoverHarnessVariablesAndRejectBadNames() {
    var claude = Harnesses.of("claude-code");
    var codex = Harnesses.of("codex");

    assertEquals(
        List.of("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY"),
        SubscriptionEnv.variablesToScrub(claude));
    assertEquals(
        List.of("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY"),
        SubscriptionEnv.variablesToScrub(codex));
    assertEquals(SubscriptionEnv.BILLING_TRAP_VARS, SubscriptionEnv.variablesToScrub(null));

    assertEquals(
        "unset -v -- ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN OPENAI_API_KEY",
        SubscriptionEnv.unsetCommand(claude));
    assertEquals(
        "ANTHROPIC_API_KEY\nANTHROPIC_AUTH_TOKEN\nOPENAI_API_KEY\nCODEX_API_KEY\n",
        LaunchEnv.subscriptionLines(codex));
    assertTrue(SubscriptionEnv.unsetLines(claude).contains("ANTHROPIC_API_KEY\n"));
    assertFalse(SubscriptionEnv.unsetLines(claude).contains("="));

    assertThrows(
        IllegalArgumentException.class, () -> SubscriptionEnv.requireValidVarName("BAD;rm -rf /"));
    assertThrows(IllegalArgumentException.class, () -> SubscriptionEnv.requireValidVarName("1BAD"));
    assertThrows(IllegalArgumentException.class, () -> SubscriptionEnv.requireValidVarName(""));
    assertThrows(IllegalArgumentException.class, () -> SubscriptionEnv.requireValidVarName(null));
  }
}
