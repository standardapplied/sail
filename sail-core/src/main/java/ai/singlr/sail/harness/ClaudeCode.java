/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ContainerExec;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalInt;

/** Claude Code: {@code claude}, run in a terminal or chat inside a workspace. */
final class ClaudeCode implements Harness {

  private static final String BINARY = "claude";
  private static final String BASE_URL = "ANTHROPIC_BASE_URL";
  private static final String UNIX_SOCKET = "ANTHROPIC_UNIX_SOCKET";
  private static final String HOST_MANAGED = "CLAUDE_CODE_PROVIDER_MANAGED_BY_HOST";

  static final List<String> STREAMING =
      List.of(
          BINARY,
          "--print",
          "--input-format",
          "stream-json",
          "--output-format",
          "stream-json",
          "--verbose",
          "--include-partial-messages");

  private static final String CREDENTIALS = ".claude/.credentials.json";

  @Override
  public String yamlName() {
    return "claude-code";
  }

  @Override
  public String binaryName() {
    return BINARY;
  }

  @Override
  public String displayName() {
    return "Claude Code";
  }

  @Override
  public String installCommand() {
    return "curl -fsSL https://claude.ai/install.sh | bash";
  }

  @Override
  public String skillsDir() {
    return ".claude/skills/";
  }

  @Override
  public Optional<HarnessChat> chat() {
    return Optional.of(new ClaudeCodeChat(displayName()));
  }

  @Override
  public InteractiveLogin interactiveLogin(LoginKind kind) {
    var env = new LinkedHashMap<String, Object>(pinned(kind));
    env.remove(HOST_MANAGED);
    env.put(kind.variable(), "");
    var settings = new LinkedHashMap<String, Object>();
    settings.put("apiKeyHelper", "printenv SAIL_ANTHROPIC_API_KEY");
    settings.put("env", env);
    return new InteractiveLogin(
        "export SAIL_ANTHROPIC_API_KEY=\"$ANTHROPIC_API_KEY\"; unset ANTHROPIC_API_KEY "
            + HOST_MANAGED,
        " --settings '" + YamlUtil.dumpJsonValue(settings) + "'");
  }

  @Override
  public SignIn signIn() {
    return new SignIn(
        "Your Claude account",
        Remedy.of("Sign in with Claude when it starts."),
        Remedy.NONE,
        BINARY + " auth login",
        BINARY + " auth status",
        1,
        Remedy.of("Sign in in your browser, then paste the code here."),
        List.of("claude.com", "claude.ai", "platform.claude.com"),
        SignIn.Flow.PASTE_CODE,
        "Paste the code from Claude, including the # in the middle.");
  }

  @Override
  public List<String> storedLogins() {
    return List.of(CREDENTIALS, ".claude.json", ".claude/backups");
  }

  @Override
  public List<Mode> modes() {
    return List.of(
        new Mode("default", "Claude Code's own", "Uses Claude Code's default mode.", "", false),
        permissionMode("manual", "Manual", "Asks before edits and most commands.", false),
        permissionMode(
            "acceptEdits", "Accept edits", "Edits and deletes files without asking.", false),
        permissionMode("plan", "Plan", "Edits nothing until you approve its plan.", false),
        permissionMode("auto", "Auto", "Runs without asking; blocks what looks risky.", false),
        permissionMode(
            "dontAsk", "Don't ask", "Runs only pre-approved actions; refuses the rest.", false),
        permissionMode(
            "bypassPermissions", "Bypass permissions", "Runs everything without asking.", true));
  }

  static Mode permissionMode(String name, String label, String about, boolean risky) {
    return new Mode(name, label, about, " --permission-mode " + name, risky);
  }

  @Override
  public List<LoginKind> loginKinds() {
    var fixed = new LinkedHashMap<String, String>();
    fixed.put(BASE_URL, "https://api.anthropic.com");
    fixed.put(UNIX_SOCKET, "");
    fixed.put(HOST_MANAGED, "1");
    return List.of(
        new LoginKind(
            "api-key",
            "ANTHROPIC_API_KEY",
            "API key",
            Remedy.of("Create an API key in the Claude Console"),
            fixed));
  }

  @Override
  public List<String> loginVariables() {
    return List.of(
        "ANTHROPIC_AUTH_TOKEN",
        "ANTHROPIC_API_KEY",
        "CLAUDE_CODE_OAUTH_TOKEN",
        "CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR",
        "CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR",
        "CLAUDE_CODE_GATEWAY_TOKEN_FILE_DESCRIPTOR",
        "CLAUDE_CODE_WEBSOCKET_AUTH_FILE_DESCRIPTOR",
        "ANTHROPIC_CUSTOM_HEADERS");
  }

  @Override
  public List<String> credentialSwitches() {
    return List.of(
        "CLAUDE_CODE_USE_BEDROCK",
        "CLAUDE_CODE_USE_VERTEX",
        "CLAUDE_CODE_USE_FOUNDRY",
        "CLAUDE_CODE_USE_MANTLE",
        "CLAUDE_CODE_USE_ANTHROPIC_AWS",
        "CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD");
  }

  @Override
  public OptionalInt loginTunnelPort() {
    return OptionalInt.of(3000);
  }

  @Override
  public Optional<String> interactiveTip() {
    return Optional.of(
        "Type /rc inside Claude Code to connect from your phone via Remote Control.");
  }

  /** Inline settings JSON passed via {@code --settings} to every chat process. */
  static String chatSettingsJson() {
    var settings = new LinkedHashMap<String, Object>();
    settings.put("includeCoAuthoredBy", false);
    settings.put("permissions", Map.of("deny", readDenyRules()));
    return YamlUtil.dumpJsonValue(settings);
  }

  /**
   * Inline settings JSON for isolated company thread launches: adds highest-precedence {@code env}
   * disabling personal {@code claude.ai} cloud connectors so container login profiles or user
   * {@code settings.json} cannot re-enable them.
   */
  static String isolatedChatSettingsJson() {
    var settings = new LinkedHashMap<String, Object>();
    settings.put("includeCoAuthoredBy", false);
    settings.put("env", Map.of(HarnessChat.DISABLE_CLAUDEAI_MCP_ENV, "false"));
    settings.put("permissions", Map.of("deny", readDenyRules()));
    return YamlUtil.dumpJsonValue(settings);
  }

  private static List<String> readDenyRules() {
    return List.of(
        readDeny(ContainerExec.DEV_HOME + "/.ssh/**"),
        readDeny(ContainerExec.DEV_GIT_CREDENTIALS),
        readDeny(ContainerExec.DEV_GIT_CREDENTIALS_NEW),
        readDeny(ContainerExec.DEV_HOME + "/.config/gh/**"),
        readDeny(ContainerExec.DEV_HOME + "/" + ContainerExec.GH_TOKEN_FILE),
        readDeny(ContainerExec.DEV_HOME + "/.sail/sessions/**"));
  }

  private static String readDeny(String path) {
    return "Read(/" + path + ")";
  }
}
