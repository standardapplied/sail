/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Strings;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.SequencedMap;
import java.util.regex.Pattern;

/**
 * A coding harness sail drives inside a workspace container: everything that differs between Claude
 * Code, Codex and Antigravity, asked of one adapter. Sail names a harness by its {@link #yamlName}
 * and resolves it through {@link Harnesses}; nothing outside this package compares a harness with a
 * name or branches on one.
 */
public interface Harness {

  Pattern SAFE_SESSION_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._-]{0,127}");

  /** The name a definition uses, such as {@code claude-code}. */
  String yamlName();

  /** The CLI binary name on PATH. */
  String binaryName();

  /** Human-readable display name. */
  String displayName();

  /** The shell command that installs the CLI inside a container. */
  String installCommand();

  /**
   * The home-level skills directory, relative to {@code $HOME}, with a trailing slash. A skill
   * lives at {@code <skillsDir><name>/SKILL.md}.
   */
  String skillsDir();

  /** The folder of the skill named {@code name}, relative to {@code $HOME}, without a slash. */
  default String skillFolder(String name) {
    return skillsDir() + name;
  }

  /** How a person chats with this harness, or empty for a harness with no chat. */
  default Optional<HarnessChat> chat() {
    return Optional.empty();
  }

  /** The forms a session of this harness takes: a terminal, and a chat when it has one. */
  default List<SessionForm> forms() {
    return chat().isPresent()
        ? List.of(SessionForm.TERMINAL, SessionForm.CHAT)
        : List.of(SessionForm.TERMINAL);
  }

  /**
   * A mode a person starts an interactive session of this harness in: its {@code name} as a start
   * asks for it, what the harness calls it ({@code label}) and does in it ({@code about}), in its
   * own words, the {@code args} its command takes for it, empty for none, and whether it skips the
   * harness's own permission checks entirely ({@code risky}), which a client warns of.
   */
  record Mode(String name, String label, String about, String args, boolean risky) {

    /**
     * The one of {@code offered}, the modes of the harness {@code harness} names, called {@code
     * name}.
     *
     * @throws IllegalArgumentException naming the modes it takes, for any other
     */
    public static Mode named(List<Mode> offered, String name, String harness) {
      return offered.stream()
          .filter(mode -> mode.name().equals(name))
          .findFirst()
          .orElseThrow(
              () ->
                  new IllegalArgumentException(
                      harness
                          + " takes no mode '"
                          + name
                          + "' in a workspace; it takes "
                          + String.join(", ", offered.stream().map(Mode::name).toList())
                          + "."));
    }
  }

  /**
   * The modes an interactive session of this harness starts in inside a workspace, each distinct
   * behaviour once, the first the one it starts in until a person chooses.
   */
  List<Mode> modes();

  /**
   * The interactive command in {@code mode}, one of {@link #modes}.
   *
   * @throws IllegalArgumentException naming the modes it takes, for any other
   */
  default String interactive(String mode) {
    return binaryName() + Mode.named(modes(), mode, displayName()).args();
  }

  /**
   * Extra CLI arguments appended when the host launches an interactive session of this harness so
   * it emits terminal notifications Sail parses (BEL, OSC 9, OSC 777, or OSC 7501) by default.
   * Empty when the harness already notifies via OSC 7501 or needs no extra flags.
   */
  default String interactiveNotificationArgs() {
    return "";
  }

  /**
   * How an interactive session takes a login of {@code kind}, exported as the kind's variable:
   * {@code step}, shell text run before the harness starts, and {@code args}, appended to its
   * command, each naming no value.
   */
  record InteractiveLogin(String step, String args) {
    /** The harness reads the kind's variable itself and keeps nothing of it. */
    public static final InteractiveLogin READS_ITS_VARIABLE = new InteractiveLogin("", "");
  }

  /** {@link InteractiveLogin} for a login of {@code kind}. */
  default InteractiveLogin interactiveLogin(LoginKind kind) {
    return InteractiveLogin.READS_ITS_VARIABLE;
  }

  /** This harness's own sign-in, which a person makes in a session of it in their workspace. */
  SignIn signIn();

  /**
   * Where, under the dev user's home, this harness keeps a login, or a part of one, that a person
   * made in its session: the files and folders a workspace loses when it leaves its person.
   */
  default List<String> storedLogins() {
    return List.of();
  }

  /**
   * Home-relative path whose presence (a non-empty regular file, or a directory containing at least
   * one non-empty regular file) indicates a persisted subscription sign-in for this harness.
   */
  default Optional<String> primaryLoginPath() {
    var logins = storedLogins();
    return logins.isEmpty() ? Optional.empty() : Optional.of(logins.getFirst());
  }

  /** The key kinds this harness reads from its environment. */
  List<LoginKind> loginKinds();

  /**
   * Every variable this harness takes a credential from, its kinds' and any that outranks them: a
   * session started with a stored login has each but its own kind's set empty.
   */
  default List<String> loginVariables() {
    return loginKinds().stream().map(LoginKind::variable).toList();
  }

  /** The variables that make this harness take its credential from a cloud provider's account. */
  default List<String> credentialSwitches() {
    return List.of();
  }

  /** What a stored login of {@code kind} sets beside its own key, in order. */
  default SequencedMap<String, String> pinned(LoginKind kind) {
    var pinned = new LinkedHashMap<String, String>();
    loginVariables().stream()
        .filter(variable -> !variable.equals(kind.variable()))
        .forEach(variable -> pinned.put(variable, ""));
    credentialSwitches().forEach(variable -> pinned.put(variable, ""));
    pinned.putAll(kind.fixed());
    return Collections.unmodifiableSequencedMap(pinned);
  }

  /** The kind of login this harness declares as {@code kind}; empty for none, or a null kind. */
  default Optional<LoginKind> declaredKind(String kind) {
    return loginKinds().stream().filter(declared -> declared.kind().equals(kind)).findFirst();
  }

  /**
   * The kind of login this harness declares as {@code kind}, its first when {@code kind} is blank.
   *
   * @throws IllegalArgumentException naming the kinds it declares, when it declares no such kind
   */
  default LoginKind loginKind(String kind) {
    if (Strings.isBlank(kind)) {
      return loginKinds().getFirst();
    }
    return declaredKind(kind)
        .orElseThrow(
            () ->
                new IllegalArgumentException(
                    displayName()
                        + " takes no login of kind '"
                        + kind
                        + "'; it takes "
                        + String.join(", ", loginKinds().stream().map(LoginKind::kind).toList())
                        + "."));
  }

  /**
   * The local port an interactive session's login flow listens on, which the engineer forwards over
   * SSH, or empty when the harness logs in without one.
   */
  OptionalInt loginTunnelPort();

  /** A line of advice printed before an interactive session, when the harness has one. */
  Optional<String> interactiveTip();

  /** Whether a recorded session id is safe to pass as an argument. */
  static boolean isSafeSessionId(String sessionId) {
    return sessionId != null && SAFE_SESSION_ID.matcher(sessionId).matches();
  }

  /** {@code sessionId}, once it is known {@link #isSafeSessionId safe}. */
  static String requireSafeSessionId(String sessionId) {
    if (!isSafeSessionId(sessionId)) {
      throw new IllegalArgumentException(
          "Malformed session id; refusing to build a resume command from untrusted data.");
    }
    return sessionId;
  }
}
