/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * Prevents non-interactive coding harnesses running on a user's OAuth subscription from silently
 * falling back to ambient pay-per-token API keys in the process or shell environment.
 *
 * <p>When {@code subscriptionMode} is {@code true}, {@link #BILLING_TRAP_VARS} and any API-key
 * variable declared by the harness are removed from the child environment unless explicitly
 * supplied by the caller. When {@code subscriptionMode} is {@code false} (explicit API-key mode),
 * the environment is left untouched.
 */
public final class SubscriptionEnv {

  private static final Pattern SAFE_VAR_NAME = Pattern.compile("[A-Za-z_][A-Za-z0-9_]*");

  /** Ambient API-key variables that override OAuth subscription logins in coding CLIs. */
  public static final List<String> BILLING_TRAP_VARS =
      List.of("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY");

  private SubscriptionEnv() {}

  /**
   * Returns the ordered, deduplicated environment variable names to scrub when running {@code
   * harness} in subscription mode, validated as POSIX shell identifiers.
   */
  public static List<String> variablesToScrub(Harness harness) {
    var vars = new LinkedHashSet<>(BILLING_TRAP_VARS);
    if (harness != null) {
      for (var kind : harness.loginKinds()) {
        if ("api-key".equals(kind.kind())) {
          vars.add(requireValidVarName(kind.variable()));
        }
      }
    }
    return List.copyOf(new ArrayList<>(vars));
  }

  /**
   * Removes billing-trap API keys from {@code env} when {@code subscriptionMode} is {@code true};
   * preserves explicit API keys when {@code subscriptionMode} is {@code false}.
   */
  public static void scrubApiKeys(
      Map<String, String> env, Harness harness, boolean subscriptionMode) {
    scrubApiKeys(env, harness, subscriptionMode, Set.of());
  }

  /**
   * Removes billing-trap API keys from {@code env} when {@code subscriptionMode} is {@code true},
   * preserving any variable explicitly supplied by the harness login in {@code explicitlySupplied}.
   */
  public static void scrubApiKeys(
      Map<String, String> env,
      Harness harness,
      boolean subscriptionMode,
      Set<String> explicitlySupplied) {
    Objects.requireNonNull(env, "env");
    Objects.requireNonNull(explicitlySupplied, "explicitlySupplied");
    if (!subscriptionMode) {
      return;
    }
    for (var variable : variablesToScrub(harness)) {
      if (!explicitlySupplied.contains(variable)) {
        env.remove(variable);
      }
    }
  }

  /**
   * Shell command fragment that unsets every subscription billing-trap variable for {@code
   * harness}.
   */
  public static String unsetCommand(Harness harness) {
    return "unset -v -- " + String.join(" ", variablesToScrub(harness));
  }

  /**
   * {@code launch.env} directive lines (bare variable names, no {@code =}) that instruct {@link
   * ai.singlr.sail.engine.LaunchEnv#read} to truly {@code unset} every subscription billing-trap
   * variable rather than exporting empty strings.
   */
  public static String unsetLines(Harness harness) {
    var lines = new StringBuilder();
    for (var variable : variablesToScrub(harness)) {
      lines.append(variable).append('\n');
    }
    return lines.toString();
  }

  static String requireValidVarName(String name) {
    if (name == null || !SAFE_VAR_NAME.matcher(name).matches()) {
      throw new IllegalArgumentException("Invalid environment variable name: '" + name + "'");
    }
    return name;
  }
}
