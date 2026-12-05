/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.harness.Harness.Launch;
import java.util.List;
import java.util.OptionalInt;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.NullSource;
import org.junit.jupiter.params.provider.ValueSource;

/** What every harness sail knows must answer, run over {@link Harnesses#all}. */
class HarnessContractTest {

  private static final String TASK = "/home/dev/.sail/agent-task.txt";
  private static final String MALFORMED_ID =
      "Malformed session id; refusing to build a resume command from replicated data.";

  static Stream<Harness> harnesses() {
    return Harnesses.all().stream();
  }

  /** The harnesses Sail starts runs on: the ones that run its hooks. */
  static Stream<Harness> running() {
    return harnesses().filter(harness -> harness.hooks().isPresent());
  }

  static Stream<Harness> startedByAPersonOnly() {
    return harnesses().filter(harness -> harness.hooks().isEmpty());
  }

  @ParameterizedTest
  @MethodSource("startedByAPersonOnly")
  void aHarnessThatRunsNoHooksRefusesARunNamingItself(Harness harness) {
    var refused =
        assertThrows(
            IllegalStateException.class,
            () -> harness.headless(new Launch(TASK, true, null, null, null, true, null)));

    assertEquals(harness.runRefusal().orElseThrow(), refused.getMessage());
    assertTrue(refused.getMessage().startsWith(harness.displayName()), refused.getMessage());
    assertTrue(harness.readOnlyRefusal().isPresent(), harness.yamlName());
    assertTrue(harness.live(new Harness.LiveLaunch(true, null, null)).isEmpty());
  }

  @ParameterizedTest
  @MethodSource("running")
  void aHarnessThatRunsHooksRefusesNoRun(Harness harness) {
    assertTrue(harness.runRefusal().isEmpty(), harness.yamlName());
  }

  @Test
  void antigravityIsTheOneHarnessSailStartsNoRunOn() {
    assertEquals(List.of("antigravity"), startedByAPersonOnly().map(Harness::yamlName).toList());
  }

  /** I6: a harness's forms are read from its chat form alone, never from which harness it is. */
  @ParameterizedTest
  @MethodSource("harnesses")
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void aHarnessChatsExactlyWhenItHasAChatForm(Harness harness) {
    assertEquals(
        harness.chat().isPresent()
            ? List.of(SessionForm.TERMINAL, SessionForm.CHAT)
            : List.of(SessionForm.TERMINAL),
        harness.forms(),
        harness.yamlName());
  }

  /** I6, I7: Claude Code and Codex each chat, signing in inside at the owner's default. */
  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void claudeCodeAndCodexEachChatAndSignInInside() {
    var claude = Harnesses.of("claude-code");

    assertEquals(List.of(SessionForm.TERMINAL, SessionForm.CHAT), claude.forms());
    assertTrue(claude.chat().orElseThrow().signsInInside());
    var codex = Harnesses.of("codex");
    assertEquals(List.of(SessionForm.TERMINAL, SessionForm.CHAT), codex.forms());
    assertTrue(codex.chat().orElseThrow().signsInInside());
    assertEquals(
        List.of(SessionForm.TERMINAL),
        StubHarness.loggingInThrough("claude-code", OptionalInt.empty()).forms(),
        "a harness named claude-code with no chat form takes no chat");
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void identityIsNotBlank(Harness harness) {
    for (var identity :
        List.of(
            harness.yamlName(),
            harness.binaryName(),
            harness.displayName(),
            harness.installCommand(),
            harness.skillsDir())) {
      assertFalse(identity.isBlank(), harness.yamlName());
    }
    assertEquals(harness, Harnesses.of(harness.yamlName()));
  }

  @ParameterizedTest
  @MethodSource("running")
  void theHookFileNamesEveryRequiredHook(Harness harness) {
    var hooks = harness.hooks().orElseThrow();
    var declared = hooks.groups().stream().flatMap(group -> group.hooks().stream()).toList();

    for (var required : SailHook.required()) {
      assertTrue(declared.contains(required), harness.yamlName() + " runs " + required);
    }
    assertTrue(hooks.path().startsWith("/home/dev/"), hooks.path());
  }

  @ParameterizedTest
  @MethodSource("running")
  void headlessWithAMalformedSessionIdThrows(Harness harness) {
    var ex =
        assertThrows(
            IllegalArgumentException.class,
            () -> harness.headless(new Launch(TASK, true, null, null, "a; rm -rf /", true, null)));

    assertEquals(MALFORMED_ID, ex.getMessage());
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void readOnlyWithAMalformedSessionIdThrowsItOrTheRefusal(Harness harness) {
    var launch = new Launch(TASK, false, null, null, "a; rm -rf /", true, null);

    if (harness.readOnlyRefusal().isPresent()) {
      var ex = assertThrows(IllegalStateException.class, () -> harness.readOnly(launch));
      assertEquals(
          harness.displayName()
              + " has no harness-enforced read-only session inside a sail container; the room"
              + " lane refuses to launch it.",
          ex.getMessage());
      return;
    }
    var ex = assertThrows(IllegalArgumentException.class, () -> harness.readOnly(launch));
    assertEquals(MALFORMED_ID, ex.getMessage());
  }

  @Test
  void ordinarySessionIdShapesAreSafe() {
    assertTrue(Harness.isSafeSessionId("0198f00d-1234-7000-8000-abcdefabcdef"));
    assertTrue(Harness.isSafeSessionId("abc-123"));
    assertTrue(Harness.isSafeSessionId("a"));
    assertTrue(Harness.isSafeSessionId("9session.name_x"));
    assertTrue(Harness.isSafeSessionId("a".repeat(128)));
  }

  @Test
  void aSessionIdStartingWithADashIsRejectedAsOptionInjection() {
    assertFalse(
        Harness.isSafeSessionId("--dangerously-bypass-approvals-and-sandbox"),
        "a leading '-' would be parsed by the harness as an option, not a session id");
    assertFalse(Harness.isSafeSessionId("-r"));
    assertFalse(Harness.isSafeSessionId(".hidden"));
    assertFalse(Harness.isSafeSessionId("_x"));
  }

  @Test
  void aSessionIdWithShellMetacharactersOrOversizeOrNoneIsRejected() {
    assertFalse(Harness.isSafeSessionId("abc; rm -rf /"));
    assertFalse(Harness.isSafeSessionId("abc$(id)"));
    assertFalse(Harness.isSafeSessionId(""));
    assertFalse(Harness.isSafeSessionId(null));
    assertFalse(Harness.isSafeSessionId("a".repeat(129)));
  }

  @ParameterizedTest
  @ValueSource(
      strings = {
        "a b", "a;b", "a$b", "a/b", "a|b", "a&b", "a`b", "a'b", "a\"b", "a(b", "a>b", "a\nb",
        "abc\n", "a\\b", "a*b", "a~b", "a=b", "a,b", "a:b", "a\tb"
      })
  void eachCharacterOutsideTheSafeSetIsRejectedOnItsOwn(String sessionId) {
    assertFalse(Harness.isSafeSessionId(sessionId), sessionId);
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void attachRefusesAMalformedSessionIdAndStartsAFreshConversationForNone(Harness harness) {
    var ex = assertThrows(IllegalArgumentException.class, () -> harness.attach("a; rm -rf /"));

    assertEquals(MALFORMED_ID, ex.getMessage());
    assertEquals(harness.binaryName(), harness.attach(null));
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void everyPathAHarnessNamesUnderTheHomeDirectoryIsRelativeToIt(Harness harness) {
    assertFalse(harness.skillsDir().startsWith("/"), harness.skillsDir());
    assertTrue(harness.skillsDir().endsWith("/"), "a skill lives at <skillsDir><name>/SKILL.md");
    assertEquals(harness.skillsDir() + "mine", harness.skillFolder("mine"));
  }

  @ParameterizedTest
  @NullSource
  @ValueSource(strings = {"", "  "})
  void aLaunchNamesTheTaskFileItReads(String taskFile) {
    assertThrows(
        IllegalArgumentException.class,
        () -> new Launch(taskFile, true, null, null, null, true, null));
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void everyHarnessDeclaresExactlyOneKey(Harness harness) {
    var kinds = harness.loginKinds();

    assertEquals(
        1,
        kinds.size(),
        harness.yamlName() + " has two ways in, its own sign-in or one stored key: " + kinds);
    for (var kind : kinds) {
      assertTrue(kind.variable().matches("[A-Z][A-Z0-9_]*"), kind.variable());
      assertFalse(kind.howToMake().isEmpty(), kind.kind());
      assertEquals(
          List.of(),
          kind.howToMake().commands(),
          "a kind is a key its service issues for programs, made where the service says, never by"
              + " running a harness that is signed in: "
              + kind.howToMake());
      assertTrue(
          kind.fixed().keySet().stream()
              .noneMatch(
                  fixed ->
                      harness.loginVariables().contains(fixed)
                          || harness.credentialSwitches().contains(fixed)),
          "a fixed value is never a credential the run's lines set empty: " + kind.fixed());
      assertEquals(kind, harness.loginKind(kind.kind()));
    }
    assertEquals(kinds.getFirst(), harness.loginKind(null));
    assertTrue(
        harness.loginVariables().containsAll(kinds.stream().map(LoginKind::variable).toList()),
        "a run on a stored login sets empty every other variable its harness reads");
    assertEquals(kinds.getFirst(), harness.loginKind(" "));
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void everyHarnessNamesItsOwnSignInInWordsAndRunsAndReadsItWithItsOwnBinary(Harness harness) {
    var signIn = harness.signIn();

    assertFalse(signIn.name().isBlank(), harness.yamlName());
    assertFalse(signIn.how().isEmpty(), harness.yamlName());
    assertEquals(
        List.of(),
        signIn.how().commands(),
        "the sign-in's sentence is words a person reads in the panel: " + signIn.how());
    for (var command : List.of(signIn.command(), signIn.status())) {
      assertTrue(
          command.startsWith(harness.binaryName() + " "),
          "the sign-in is made and read by the harness itself, never by Sail: " + command);
    }
    assertFalse(signIn.line().isEmpty(), harness.yamlName());
    assertEquals(
        List.of(), signIn.line().commands(), "the sheet's line is words: " + signIn.line());
  }

  /**
   * A sign-in's hosts are plain hosts a client compares a link's host with exactly: a scheme, a
   * port, a path, a trailing dot, upper case, a name with no dot or no host at all is refused.
   */
  @ParameterizedTest
  @ValueSource(
      strings = {
        "https://claude.com",
        "claude.com:443",
        "claude.com/",
        "claude.com.",
        "Claude.com",
        "localhost",
        "user@claude.com",
        ".claude.com",
        ""
      })
  void aSignInsHostIsAPlainHost(String host) {
    assertThrows(
        IllegalArgumentException.class,
        () ->
            new SignIn(
                "Yours",
                Remedy.of("Sign in."),
                Remedy.NONE,
                "x in",
                "x status",
                1,
                Remedy.of("Here."),
                List.of(host)));
  }

  /** A sign-in names at least one host its page's link is on, or no link of it would ever open. */
  @Test
  void aSignInNamesTheHostsItsLinkIsOn() {
    var refused =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                new SignIn(
                    "Yours",
                    Remedy.of("Sign in."),
                    Remedy.NONE,
                    "x in",
                    "x status",
                    1,
                    Remedy.of("Here."),
                    List.of()));
    assertEquals("a sign-in names the hosts its page's link is on", refused.getMessage());
  }

  /**
   * A status's signed-out exit is one the harness gives of its own: never 0, which is signed in,
   * nor what a shell or a timeout ends it with (124 and up), which is no answer.
   */
  @ParameterizedTest
  @ValueSource(ints = {0, -1, 124, 126, 127, 137})
  void aSignedOutExitIsTheStatussOwn(int exit) {
    assertThrows(
        IllegalArgumentException.class,
        () ->
            new SignIn(
                "Yours",
                Remedy.of("Sign in."),
                Remedy.NONE,
                "x in",
                "x status",
                exit,
                Remedy.of("Here."),
                List.of("x.example")));
    assertEquals(
        SignIn.LAST_OWN_EXIT,
        new SignIn(
                "Yours",
                Remedy.of("Sign in."),
                Remedy.NONE,
                "x in",
                "x status",
                SignIn.LAST_OWN_EXIT,
                Remedy.of("Here."),
                List.of("x.example"))
            .signedOut());
  }

  /**
   * What New Session says of a harness, each mode's words (a chat's too), its sign-in's and what a
   * person must do beyond them (the sign-in's {@code more}, words alone, behind Learn more), is one
   * short sentence of what happens to the person, at most 50 characters, never of how the harness
   * works inside.
   */
  @ParameterizedTest
  @MethodSource("harnesses")
  void everyModeAndSignInIsSaidInOneShortSentence(Harness harness) {
    var said =
        Stream.concat(
                Stream.concat(
                        harness.modes().stream(),
                        harness.chat().stream().flatMap(chat -> chat.modes().stream()))
                    .map(Harness.Mode::about),
                Stream.of(harness.signIn().how(), harness.signIn().more())
                    .filter(remedy -> !remedy.isEmpty())
                    .map(Remedy::plain))
            .toList();

    assertEquals(
        List.of(),
        said.stream()
            .filter(
                words ->
                    words.split(" ").length > 9
                        || words.length() > 50
                        || !words.endsWith(".")
                        || words.indexOf('.') != words.length() - 1
                        || Stream.of("sandbox", "bubblewrap", "Sail ", "classifier")
                            .anyMatch(words::contains))
            .toList(),
        harness.yamlName() + " says more than one short sentence of what happens to the person");
    assertEquals(List.of(), harness.signIn().more().commands(), harness.yamlName());
  }

  @ParameterizedTest
  @MethodSource("harnesses")
  void aKindTheHarnessDoesNotDeclareIsRefusedNamingTheOnesItDoes(Harness harness) {
    var ex = assertThrows(IllegalArgumentException.class, () -> harness.loginKind("session"));

    assertEquals(
        harness.displayName()
            + " takes no login of kind 'session'; it takes "
            + String.join(", ", harness.loginKinds().stream().map(LoginKind::kind).toList())
            + ".",
        ex.getMessage());
  }
}
