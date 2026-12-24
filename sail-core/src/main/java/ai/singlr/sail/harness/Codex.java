/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Remedy;
import java.security.SecureRandom;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;
import java.util.OptionalInt;

/** Codex CLI: {@code codex}, run in a terminal or chat inside a workspace. */
final class Codex implements Harness {

  private static final String BINARY = "codex";
  private static final SecureRandom RANDOM = new SecureRandom();
  private static final String OPENAI_API = "https://api.openai.com/v1";
  private static final String AUTH = ".codex/auth.json";

  @Override
  public String yamlName() {
    return "codex";
  }

  @Override
  public String binaryName() {
    return BINARY;
  }

  @Override
  public String displayName() {
    return "Codex CLI";
  }

  @Override
  public String installCommand() {
    return "curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh";
  }

  @Override
  public String skillsDir() {
    return ".agents/skills/";
  }

  @Override
  public List<Mode> modes() {
    return List.of(
        new Mode(
            "full-access",
            "Full access",
            "Runs everything without asking.",
            " --dangerously-bypass-approvals-and-sandbox",
            true));
  }

  @Override
  public String interactiveNotificationArgs() {
    return " -c tui.notifications=true -c tui.notification_method=osc777"
        + " -c tui.notification_condition=always";
  }

  @Override
  public InteractiveLogin interactiveLogin(LoginKind kind) {
    return new InteractiveLogin("", provider(kind));
  }

  private static String provider(LoginKind kind) {
    var options = providerOptions(providerId(), kind.variable());
    return " -c " + options.get(0) + " -c '" + options.get(1) + "' -c '" + options.get(2) + "'";
  }

  static List<String> providerOptions(String id, String variable) {
    return List.of(
        "model_provider=" + id,
        "model_providers."
            + id
            + "={name=\"OpenAI\", base_url=\""
            + OPENAI_API
            + "\", env_key=\""
            + variable
            + "\", wire_api=\"responses\"}",
        "shell_environment_policy.set." + variable + "=\"\"");
  }

  static String providerId() {
    var drawn = new byte[6];
    RANDOM.nextBytes(drawn);
    return "sail_" + HexFormat.of().formatHex(drawn);
  }

  @Override
  public SignIn signIn() {
    return new SignIn(
        "Your ChatGPT account",
        Remedy.of("Choose “Sign in with Device Code” when it starts."),
        Remedy.of("First turn it on in ChatGPT's security settings."),
        BINARY + " login --device-auth",
        BINARY + " login status",
        1,
        Remedy.of("Sign in in your browser with the code shown here."),
        List.of("auth.openai.com"),
        SignIn.Flow.DEVICE_CODE,
        "");
  }

  @Override
  public Optional<HarnessChat> chat() {
    return Optional.of(
        new CodexChat(
            displayName(),
            modes(),
            loginKinds().getFirst().variable(),
            CodexChat.TAKES_WORKSPACE_SIGN_IN));
  }

  @Override
  public List<String> storedLogins() {
    return List.of(AUTH);
  }

  @Override
  public List<LoginKind> loginKinds() {
    return List.of(
        new LoginKind(
            "api-key",
            "CODEX_API_KEY",
            "API key",
            Remedy.of("Create an API key at platform.openai.com/api-keys"),
            new LinkedHashMap<>()));
  }

  @Override
  public List<String> loginVariables() {
    return List.of("CODEX_API_KEY", "CODEX_ACCESS_TOKEN");
  }

  @Override
  public OptionalInt loginTunnelPort() {
    return OptionalInt.empty();
  }

  @Override
  public Optional<String> interactiveTip() {
    return Optional.empty();
  }
}
