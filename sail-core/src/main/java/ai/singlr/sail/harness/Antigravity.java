/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Remedy;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;
import java.util.OptionalInt;

/** Google's Antigravity CLI, {@code agy}: a session a person starts, in a terminal or a chat. */
final class Antigravity implements Harness {

  private static final String BINARY = "agy";
  private static final String GEMINI_API = "https://generativelanguage.googleapis.com";
  private static final String KEY_SETTINGS = " --settings '{\"modelProvider\":\"gemini\"}'";
  private static final String SKIP_PERMISSIONS = " --dangerously-skip-permissions";

  static final Mode SKIPS_PERMISSIONS =
      new Mode(
          "skip-permissions",
          "Skip permissions",
          "Runs everything without asking.",
          SKIP_PERMISSIONS,
          true);

  @Override
  public String yamlName() {
    return "antigravity";
  }

  @Override
  public String binaryName() {
    return BINARY;
  }

  @Override
  public String displayName() {
    return "Antigravity CLI";
  }

  @Override
  public String installCommand() {
    return "curl -fsSL https://antigravity.google/cli/install.sh | bash";
  }

  @Override
  public String skillsDir() {
    return ".agents/skills/";
  }

  @Override
  public List<Mode> modes() {
    return List.of(
        new Mode("default", "Antigravity's own", "Uses Antigravity's default mode.", "", false),
        new Mode(
            "accept-edits",
            "Accept edits",
            "Edits files without asking; asks before commands.",
            " --mode accept-edits",
            false),
        new Mode("plan", "Plan", "Plans before it writes code.", " --mode plan", false),
        SKIPS_PERMISSIONS);
  }

  @Override
  public Optional<HarnessChat> chat() {
    return Optional.of(new AntigravityChat(displayName(), AntigravityChat.TAKES_WORKSPACE_SIGN_IN));
  }

  @Override
  public InteractiveLogin interactiveLogin(LoginKind kind) {
    return new InteractiveLogin("", KEY_SETTINGS);
  }

  @Override
  public SignIn signIn() {
    return new SignIn(
        "Your Google account",
        Remedy.of("Choose “Google OAuth” when it starts."),
        Remedy.NONE,
        BINARY + " acp --login",
        BINARY + " models",
        1,
        Remedy.of("Sign in in your browser, then paste the code here."),
        List.of("accounts.google.com"),
        SignIn.Flow.PASTE_CODE,
        "Paste the authorization code or callback URL from Google.");
  }

  @Override
  public List<String> storedLogins() {
    return List.of(".gemini");
  }

  @Override
  public List<LoginKind> loginKinds() {
    var fixed = new LinkedHashMap<String, String>();
    fixed.put("GOOGLE_GEMINI_BASE_URL", GEMINI_API);
    return List.of(
        new LoginKind(
            "api-key",
            "GEMINI_API_KEY",
            "API key",
            Remedy.of("Create an API key at aistudio.google.com/apikey"),
            fixed));
  }

  @Override
  public List<String> credentialSwitches() {
    return List.of("AGY_ADC_AUTH", "GOOGLE_GENAI_USE_VERTEXAI");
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
