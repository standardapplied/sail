/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.StubHarness;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Proxy;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.concurrent.TimeUnit;
import java.util.function.Function;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * What the agents route says of each harness's forms and chat, read from {@link Harness#chat}, the
 * seam a chat's open reads too; and the one sign-in switch, {@link HarnessChat#signsInInside},
 * turned off through a stand-in of Claude Code's chat, at an open and at each start of a chat's
 * process.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ChatFormsTest {

  private static final Harness CLAUDE = Harnesses.of("claude-code");

  /** A harness with no chat form, which neither harness Sail ships is. */
  private static final Harness PLAIN = StubHarness.loggingInThrough("plain", OptionalInt.empty());

  /**
   * L10: Claude Code offers a chat in its chat modes, signing in inside, with what its sign-in's
   * sheet says and the one host a link it prints is opened on; Codex a chat in its one mode; a
   * harness with no chat offers none.
   */
  @Test
  void eachOfferSaysTheFormsItsHarnessTakesAndHowItChats() {
    var claude = new AgentOffer(CLAUDE, null, true, null, null, true).toMap();
    var codex = new AgentOffer(Harnesses.of("codex"), null, true, null, null, true).toMap();
    var plain = new AgentOffer(PLAIN, null, true, null, null, true).toMap();

    assertEquals(List.of("terminal", "chat"), claude.get("forms"));
    assertEquals(
        Map.of(
            "mode_default",
            "default",
            "inside",
            true,
            "sign_in",
            Map.of(
                "word",
                "/login",
                "how",
                List.of(Map.of("text", "You sign in when you send your first message.")),
                "line",
                List.of(Map.of("text", "Sign in in your browser, then paste the code here.")),
                "hosts",
                List.of("claude.com", "platform.claude.com")),
            "modes",
            CLAUDE.chat().orElseThrow().modes().stream()
                .map(
                    mode ->
                        Map.of(
                            "mode",
                            mode.name(),
                            "label",
                            mode.label(),
                            "about",
                            mode.about(),
                            "risky",
                            mode.risky()))
                .toList()),
        claude.get("chat"));
    assertEquals(
        List.of("Asks first", "Edits freely", "Plans first"),
        modeLabels(claude),
        "the chat's modes in S1's words, beside the terminal's");
    assertEquals(List.of("terminal", "chat"), codex.get("forms"));
    assertEquals(
        List.of("full-access", List.of("Full access")),
        List.of(((Map<?, ?>) codex.get("chat")).get("mode_default"), modeLabels(codex)),
        "Codex chats in its terminal's one mode");
    assertEquals(List.of("terminal"), plain.get("forms"));
    assertFalse(plain.containsKey("chat"));
  }

  /**
   * A harness the workspace does not let start inside offers no inside chat either, and so no way
   * for a chat to sign a person in.
   */
  @Test
  void anOfferThatDoesNotStartInsideOffersNoInsideChat() {
    var offered = new AgentOffer(CLAUDE, null, false, null, null, true).toMap();

    assertEquals(false, ((Map<?, ?>) offered.get("chat")).get("inside"));
    assertFalse(((Map<?, ?>) offered.get("chat")).containsKey("sign_in"));
  }

  /**
   * Each offer holds only the forms this runner opens now: with a terminal door, a terminal and,
   * for a harness that chats, a chat; with none, Claude Code a chat alone and a harness with no
   * chat nothing.
   */
  @Test
  void anOfferHoldsOnlyTheFormsThisRunnerOpens() {
    assertEquals(
        List.of(List.of("terminal", "chat"), List.of("chat"), List.of("terminal"), List.of()),
        List.of(
            offer(CLAUDE, true).get("forms"),
            offer(CLAUDE, false).get("forms"),
            offer(PLAIN, true).get("forms"),
            offer(PLAIN, false).get("forms")));
    var withDoor = new HashMap<>((Map<?, ?>) offer(CLAUDE, true).get("chat"));
    assertNotNull(withDoor.remove("sign_in"), "a chat signs a person in through the door");
    assertEquals(
        withDoor,
        offer(CLAUDE, false).get("chat"),
        "a chat is offered alike with or without a terminal door, but signs no one in without one,"
            + " since the harness's own sign-in runs in a terminal");
  }

  /**
   * An offer left with no form is not offered, and an answer left with none says once why nothing
   * starts here, in the ticket route's words; an answer with a form left refuses nothing.
   */
  @Test
  void anOfferWithNoFormIsNotOfferedAndAnAnswerLeftWithNoneSaysWhyOnce() {
    var some =
        AgentOffersResponse.opening(
                "acme",
                "try",
                "sam",
                true,
                false,
                List.of(offered(CLAUDE, false), offered(PLAIN, false)))
            .toMap();
    var none =
        AgentOffersResponse.opening(
                "acme", "try", "sam", true, false, List.of(offered(PLAIN, false)))
            .toMap();
    var both =
        AgentOffersResponse.opening(
                "acme",
                "try",
                "sam",
                true,
                true,
                List.of(offered(CLAUDE, true), offered(PLAIN, true)))
            .toMap();

    assertEquals(List.of("claude-code"), harnesses(some));
    assertFalse(some.containsKey("refusal"));
    assertEquals(List.of("claude-code", "plain"), harnesses(both));
    assertFalse(both.containsKey("refusal"));
    assertEquals(List.of(), none.get("offered"));
    var refusal = (Map<?, ?>) none.get("refusal");
    assertEquals(
        List.of(
            "terminal_not_offered",
            "This runner offers no terminal over the network; ask an admin."),
        List.of(refusal.get("code"), refusal.get("message")));
    assertEquals(
        List.of("project", "workspace", "owner", "running", "terminal", "refusal", "offered"),
        List.copyOf(none.keySet()),
        "said once, on the answer");
  }

  /**
   * The answer says whether this runner opens a terminal at all, for what is not an offer (a Shell,
   * a shell beside a chat), as the runner has its door or not, whatever is left to offer.
   */
  @Test
  void theAnswerSaysWhetherThisRunnerOpensATerminal() {
    assertEquals(
        List.of(true, false, false),
        List.of(
            AgentOffersResponse.opening(
                    "acme", "try", "sam", true, true, List.of(offered(PLAIN, true)))
                .toMap()
                .get("terminal"),
            AgentOffersResponse.opening(
                    "acme", "try", "sam", true, false, List.of(offered(CLAUDE, false)))
                .toMap()
                .get("terminal"),
            AgentOffersResponse.opening(
                    "acme", "try", "sam", true, false, List.of(offered(PLAIN, false)))
                .toMap()
                .get("terminal")));
  }

  /**
   * A chat's open refuses a harness with no chat by the rule its offer keeps its forms by: sent to
   * a terminal where this runner opens one, and to nothing on a runner with no terminal door.
   */
  @Test
  void aHarnessWithNoChatIsSentToATerminalOnlyWhereThisRunnerOpensOne() {
    assertEquals(
        List.of("plain has no chat form; start it in a terminal.", "plain has no chat form."),
        List.of(
            assertThrows(IllegalArgumentException.class, () -> ChatLaunch.form(PLAIN, false, true))
                .getMessage(),
            assertThrows(IllegalArgumentException.class, () -> ChatLaunch.form(PLAIN, false, false))
                .getMessage()));
  }

  /**
   * The chats route tells a chat's open whether this runner has its terminal door, so its refusal
   * of a harness with no chat sends a person to a terminal only where one opens.
   */
  @Test
  void theChatsRouteSendsAHarnessWithNoChatToATerminalOnlyWhereThisRunnerHasItsDoor(
      @TempDir Path dir) throws Exception {
    try (var bench = new ChatBench(dir);
        var chatless = bench.restarted(launching(bench, name -> PLAIN))) {
      var token =
          Acting.system(() -> new TokenStore(bench.db).create("sam", "member", bench.samId, null))
              .token();
      var operations =
          new TestOperations() {
            @Override
            public ChatHost chats() {
              return chatless;
            }
          };
      var door =
          new TerminalTickets(
              (credential, action, target, workspace) -> {
                throw new IOException("no terminal host here");
              },
              new InetSocketAddress("127.0.0.1", 0));

      assertEquals(
          List.of(
              "422 plain has no chat form; start it in a terminal.", "422 plain has no chat form."),
          List.of(
              openOver(operations, bench, token, Optional.of(door)),
              openOver(operations, bench, token, Optional.empty())));
    }
  }

  /**
   * {@code token}'s open of a chat with the stub in acme's workspace try, over the router served
   * with terminal door {@code terminal}: its status and words.
   */
  private static String openOver(
      Operations operations, ChatBench bench, String token, Optional<TerminalTickets> terminal)
      throws Exception {
    var auth = TestAuth.tokens(bench.db);
    var server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext(
        "/",
        new ApiRouter(operations, auth, new RateLimitGate(), new AgentLogStreamer(auth), terminal));
    server.start();
    try (var client = HttpClient.newHttpClient()) {
      var response =
          client.send(
              HttpRequest.newBuilder(
                      URI.create(
                          "http://127.0.0.1:"
                              + server.getAddress().getPort()
                              + "/v1/projects/acme/workspaces/try/chats"))
                  .header("Authorization", "Bearer " + token)
                  .POST(
                      HttpRequest.BodyPublishers.ofString(
                          "{\"harness\":\"plain\",\"mode\":\"default\"}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      return response.statusCode()
          + " "
          + ((Map<?, ?>) YamlUtil.parseMap(response.body()).get("error")).get("message");
    } finally {
      server.stop(0);
    }
  }

  private static AgentOffer offered(Harness harness, boolean terminal) {
    return new AgentOffer(harness, null, true, null, null, terminal);
  }

  private static Map<String, Object> offer(Harness harness, boolean terminal) {
    return offered(harness, terminal).toMap();
  }

  private static List<Object> harnesses(Map<String, Object> answer) {
    return ((List<?>) answer.get("offered"))
        .stream().<Object>map(offer -> ((Map<?, ?>) offer).get("harness")).toList();
  }

  /** L11, I7: the switch off says so on the route and refuses an inside open; a key open works. */
  @Test
  void withTheSwitchOffAChatTakesTheStoredKeyAndNotTheSignInInside() {
    var outside = signingInOutside();
    var offered = new AgentOffer(outside, null, true, null, null, true).toMap();
    var claude = new AgentOffer(CLAUDE, null, true, null, null, true).toMap();

    assertEquals(false, ((Map<?, ?>) offered.get("chat")).get("inside"));
    assertEquals(true, offered.get("inside"), "a terminal still starts signed in inside");
    assertEquals(claude.get("kinds"), offered.get("kinds"), "an API key is always offered");
    var refused =
        assertThrows(IllegalArgumentException.class, () -> ChatLaunch.form(outside, true, true));
    assertEquals(
        "Claude Code's chat takes your stored API key here, not the sign-in made in the workspace.",
        refused.getMessage());
    assertSame(outside.chat().orElseThrow(), ChatLaunch.form(outside, false, true));
    assertEquals(
        CLAUDE.chat().orElseThrow().modes(),
        ChatLaunch.form(CLAUDE, true, true).modes(),
        "Claude Code's own chat signs in inside");
  }

  /**
   * The switch holds at each start of a chat's process, not at its open alone: a chat opened signed
   * in inside is not started on that sign-in once the switch is off, refused in the open's words,
   * and nothing starts.
   */
  @Test
  void aChatOpenedInsideIsNotStartedInsideOnceTheSwitchIsOff(@TempDir Path dir) {
    try (var bench = new ChatBench(dir)) {
      var session =
          ChatBench.as(
                  "tom",
                  () -> bench.host.open("acme", "tom", "claude-code", "default", null, true, true))
              .session();
      var chat = bench.store.find(session).orElseThrow();
      var switchedOff = launching(bench, name -> signingInOutside());
      var launched = new ArrayList<Boolean>();

      var refused =
          assertThrows(
              IllegalArgumentException.class,
              () -> ChatBench.as("tom", () -> switchedOff.start(chat, null, launched::add)));

      assertEquals(
          "Claude Code's chat takes your stored API key here, not the sign-in made in the workspace.",
          refused.getMessage());
      assertEquals(List.of(), launched, "no process was about to start");
      assertEquals(0, bench.processes.starts.size());
    }
  }

  /** How {@code bench}'s box admits and starts chats of the harness {@code harnesses} names. */
  static ChatLaunch launching(ChatBench bench, Function<String, Harness> harnesses) {
    return new ChatLaunch(
        bench.door,
        bench.fdes,
        ProjectReader.ofCatalog(new ProjectStore(bench.db)),
        bench.processes,
        bench.processes.container(),
        TestAuth.roles(bench.db),
        harnesses);
  }

  private static List<Object> modeLabels(Map<String, Object> offer) {
    return ((List<?>) ((Map<?, ?>) offer.get("chat")).get("modes"))
        .stream().<Object>map(mode -> ((Map<?, ?>) mode).get("label")).toList();
  }

  /** Claude Code, whose chat form is its own but for a switch that is off. */
  private static Harness signingInOutside() {
    var chat = CLAUDE.chat().orElseThrow();
    var outside = standIn(HarnessChat.class, chat, "signsInInside", false);
    return standIn(Harness.class, CLAUDE, "chat", Optional.of(outside));
  }

  /** {@code real}, as {@code type}, but answering {@code answer} to {@code method}. */
  private static <T> T standIn(Class<T> type, T real, String method, Object answer) {
    return type.cast(
        Proxy.newProxyInstance(
            type.getClassLoader(),
            new Class<?>[] {type},
            (proxy, called, args) -> {
              if (called.getName().equals(method)) {
                return answer;
              }
              try {
                return called.invoke(real, args);
              } catch (InvocationTargetException thrown) {
                throw thrown.getCause();
              }
            }));
  }
}
