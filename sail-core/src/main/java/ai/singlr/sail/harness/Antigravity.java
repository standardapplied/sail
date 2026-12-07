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

/**
 * Google's Antigravity CLI, {@code agy}: a session a person starts, in a terminal or a chat. Sail
 * starts no run of its own on it ({@link #hooks}).
 */
final class Antigravity implements Harness {

  private static final String BINARY = "agy";

  /** The Gemini API, the one address a stored key is sent to. */
  private static final String GEMINI_API = "https://generativelanguage.googleapis.com";

  /**
   * What makes {@code agy} take its key: {@code GEMINI_API_KEY} alone has no effect until its
   * {@code modelProvider} setting says {@code gemini}. Given as {@code --settings}, "for this
   * session only, never saved", it leaves the person's own settings file and sign-in as they were
   * (1.5.24, measured: a turn runs, and nothing under {@code ~/.gemini} holds the key).
   */
  private static final String KEY_SETTINGS = " --settings '{\"modelProvider\":\"gemini\"}'";

  private static final String SKIP_PERMISSIONS = " --dangerously-skip-permissions";

  /**
   * Its flag that asks nothing, which {@code agy} and {@code agy acp} each take as they start and
   * no mode of agy's is ("Auto-approve all tool permission requests", 1.5.25): one mode, named
   * once, for its terminal and its chat.
   */
  static final Mode SKIPS_PERMISSIONS =
      new Mode(
          "skip-permissions",
          "Skip permissions",
          "Runs everything without asking.",
          SKIP_PERMISSIONS,
          true);

  private static final List<String> EFFORTS = List.of("low", "medium", "high", "xhigh");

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

  /**
   * Refused: a run is watched through Sail's hooks, and this harness runs none ({@link #hooks}).
   *
   * @throws IllegalStateException always
   */
  @Override
  public String headless(Launch launch) {
    throw new IllegalStateException(runRefusal().orElseThrow());
  }

  /** Its {@code plan} mode is an instruction to the model, not something the harness enforces. */
  @Override
  public Optional<String> readOnlyRefusal() {
    return Optional.of(
        displayName()
            + " has no harness-enforced read-only session: its plan mode asks the model to plan"
            + " and stops nothing.");
  }

  /**
   * Its own start, with no flag ({@code --mode default} is refused: "valid: accept-edits, auto,
   * plan"), then the modes it takes in a workspace, as {@code agy --help} names them, and its flag
   * that asks nothing. Its {@code auto} is left out: it needs agy's terminal sandbox, which cannot
   * start in a container that blocks user namespaces, where agy takes the flag and starts in its
   * own mode instead (1.5.24, measured).
   */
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

  /** Its chat, over the Agent Client Protocol ({@link AntigravityChat}). */
  @Override
  public Optional<HarnessChat> chat() {
    return Optional.of(new AntigravityChat(displayName(), AntigravityChat.TAKES_WORKSPACE_SIGN_IN));
  }

  @Override
  public InteractiveLogin interactiveLogin(LoginKind kind) {
    return new InteractiveLogin("", KEY_SETTINGS);
  }

  /**
   * Its own sign-in with a Google account, which it asks for when it starts signed out ("Google
   * OAuth"), and which {@code agy acp --login} makes on its own: it prints the sign-in page's link,
   * on {@code accounts.google.com}, and reads the code that page shows, so it works where no
   * browser opens. agy has no status command that makes no request: {@code agy models} exits 0
   * signed in and 1 signed out, the network reachable or not (1.5.24, measured signed out and with
   * a key; its exit signed in with the network down is not measured).
   */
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
        List.of("accounts.google.com"));
  }

  /**
   * Everything agy keeps ({@code --gemini-dir}, "Path where Gemini files are stored"): with no
   * keyring in a workspace its sign-in rests in a file there that Google does not name, beside the
   * person's conversations.
   */
  @Override
  public List<String> storedLogins() {
    return List.of(".gemini");
  }

  @Override
  public String interactive(boolean fullPermissions) {
    return fullPermissions ? BINARY + SKIP_PERMISSIONS : BINARY;
  }

  @Override
  public String attach(String sessionId) {
    return sessionId != null
        ? BINARY + " --conversation " + Harness.requireSafeSessionId(sessionId)
        : BINARY;
  }

  /** The levels of {@code --effort} that are Sail's own: {@code max} is not. */
  @Override
  public List<String> efforts() {
    return EFFORTS;
  }

  @Override
  public ReportFile reportFile() {
    return ReportFile.AGENT_LOG;
  }

  @Override
  public List<String> reportMarkers() {
    return List.of();
  }

  @Override
  public RunUsage usage(String report) {
    return RunUsage.NONE;
  }

  @Override
  public Optional<LoginOutcome> loginOutcome(String report) {
    return Optional.empty();
  }

  /**
   * A Gemini API key, read from {@code GEMINI_API_KEY} once {@link #KEY_SETTINGS} says so, and sent
   * to the Gemini API alone: {@code GOOGLE_GEMINI_BASE_URL} would send it elsewhere (1.5.24,
   * measured). agy does not read {@code GOOGLE_API_KEY}.
   */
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

  /** What turns on a Google Cloud project's credentials in place of any login. */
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

  /**
   * None: agy's hook file takes another shape than the one Sail writes ({@code SessionStart} and
   * {@code Stop} take bare handlers; a file with a group there is rejected whole, 1.5.24,
   * measured), and its hooks are given other fields ({@code conversationId}) and answer in other
   * words ({@code decision: continue}) than Sail's scripts read and write.
   */
  @Override
  public Optional<HookFile> hooks() {
    return Optional.empty();
  }
}
