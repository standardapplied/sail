/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatItem.Detail;
import ai.singlr.sail.engine.ChatWire;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

/**
 * Antigravity's chat against what {@code agy acp} 1.5.24 wrote in real runs ({@code
 * antigravity-chat/}: every line it wrote, the ids of the requests it answered set to the wire's
 * own). A line no run recorded is said so where a test writes one.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class AntigravityChatTest {

  private static final String TURN_SESSION = "5ba51188-8034-4666-ad22-cb14a245f646";
  private static final String SESSION = "598b7c53-6fc1-4ef7-bbe4-c00b568ade89";

  private static HarnessChat chat() {
    return Harnesses.of("antigravity").chat().orElseThrow();
  }

  private static HarnessChat.Launch launch(String mode, String resume, boolean stored) {
    return new HarnessChat.Launch(mode, null, resume, null, stored);
  }

  private static List<String> recorded(String recording) {
    var name = "/ai/singlr/sail/harness/antigravity-chat/" + recording + ".jsonl";
    try (var in =
        Objects.requireNonNull(AntigravityChatTest.class.getResourceAsStream(name), name)) {
      return new String(in.readAllBytes(), StandardCharsets.UTF_8).lines().toList();
    } catch (IOException unread) {
      throw new UncheckedIOException(unread);
    }
  }

  /** Everything a wire heard of {@code lines}: its items, the lines it wrote back, and each. */
  private record Replayed(List<ChatItem> items, List<String> replies, List<HarnessChat.Heard> all) {

    HarnessChat.Heard asking() {
      return all.stream().filter(heard -> heard.asked() != null).findFirst().orElseThrow();
    }
  }

  private static Replayed replay(HarnessChat.Wire wire, List<String> lines) {
    var items = new ArrayList<ChatItem>();
    var replies = new ArrayList<String>();
    var all = new ArrayList<HarnessChat.Heard>();
    for (var line : lines) {
      var heard = wire.read(line);
      items.addAll(heard.items());
      replies.addAll(heard.replies());
      all.add(heard);
    }
    return new Replayed(items, replies, all);
  }

  /** The first {@code count} lines of {@code recording}, and the rest. */
  private static List<String> head(String recording, int count) {
    return recorded(recording).subList(0, count);
  }

  private static List<String> tail(String recording, int from) {
    var lines = recorded(recording);
    return lines.subList(from, lines.size());
  }

  private static Map<String, Object> parsed(String line) {
    return YamlUtil.parseJsonLine(line, 1 << 20);
  }

  private static Map<String, Object> params(String line) {
    return AntigravityChat.map(parsed(line).get("params"));
  }

  /** {@code items} with each paragraph's fragments joined into the text they spell. */
  private static List<ChatItem> whole(List<ChatItem> items) {
    var whole = new ArrayList<ChatItem>();
    for (var item : items) {
      if (item instanceof ChatItem.Text more
          && !more.newParagraph()
          && whole.getLast() instanceof ChatItem.Text begun) {
        whole.set(
            whole.size() - 1, new ChatItem.Text(null, begun.text() + more.text(), true, false));
      } else {
        whole.add(item);
      }
    }
    return whole;
  }

  @Test
  void itRunsAsAgentClientProtocolOverItsPipesInTheModesAWorkspaceListsAndItsFlag() {
    var chat = chat();
    assertEquals(List.of("agy", "acp"), chat.argv(launch("default", null, true)));
    assertEquals(
        List.of("default", "accept-edits", "plan", "skip-permissions"),
        chat.modes().stream().map(Harness.Mode::name).toList());
    assertEquals(
        List.of("Asks first", "Edits freely", "Plans first", "Skip permissions"),
        chat.modes().stream().map(Harness.Mode::label).toList());
    assertTrue(chat.signsInInside());
    assertEquals("/login", chat.signInWord());
  }

  @Test
  void itsFlagThatAsksNothingIsTheTerminalsOwnModeAndALaunchsAlone() {
    var chat = chat();
    var skipping = chat.modes().getLast();
    assertEquals(Harnesses.of("antigravity").modes().getLast(), skipping, "one mode, named once");
    assertTrue(skipping.risky());
    assertEquals(
        List.of("agy", "acp", "--dangerously-skip-permissions"),
        chat.argv(launch("skip-permissions", SESSION, false)));
    assertEquals(List.of("agy", "acp"), chat.argv(launch("plan", SESSION, false)));
  }

  @Test
  void launchedWithItsFlagItIsKeptInAgysOwnModeAndSaidInTheFlags() {
    var wire = chat().wire(launch("skip-permissions", null, true));
    replay(wire, head("turn", 2));
    var named = wire.read(recorded("turn").get(2));
    assertEquals(new HarnessChat.Said(TURN_SESSION, "skip-permissions"), named.said());
    assertEquals(
        List.of(
            new ChatItem.Session(
                "gemini-3.1-pro", "skip-permissions", List.of(), List.of(), false)),
        named.items());
    assertEquals(List.of(), named.replies(), "agy's own mode is the one it is in");
    assertEquals(Optional.empty(), wire.mode("m1", "skip-permissions"), "the mode it is in");
    assertEquals(
        new HarnessChat.Said(null, "skip-permissions"), wire.read(recorded("modes").get(1)).said());

    var resumed = chat().wire(launch("skip-permissions", SESSION, true));
    var lines = recorded("resumed");
    replay(resumed, lines.subList(0, 2));
    var inPlan =
        resumed.read(
            lines.get(2).replace("\"currentModeId\":\"default\"", "\"currentModeId\":\"plan\""));
    assertEquals(
        Map.of("sessionId", SESSION, "modeId", "default"),
        params(inPlan.replies().getFirst()),
        "a line no run recorded: resumed in plan, it is put back in its own mode");
    assertEquals(new HarnessChat.Said(SESSION, "skip-permissions"), inPlan.said());
  }

  @Test
  void aChangeAcrossItsFlagTakesANewProcessAndNoOtherDoes() {
    var modes = List.of("skip-permissions", "default", "accept-edits", "plan");
    var asking = chat().wire(launch("default", null, false));
    var skipping = chat().wire(launch("skip-permissions", null, false));
    assertEquals(
        List.of(true, false, false, false), modes.stream().map(asking::relaunches).toList());
    assertEquals(
        List.of(false, true, true, true), modes.stream().map(skipping::relaunches).toList());
    assertFalse(
        Harnesses.of("codex")
            .chat()
            .orElseThrow()
            .wire(launch("full-access", null, false))
            .relaunches("full-access"),
        "a wire that says nothing of it takes every mode in its process");
  }

  @Test
  void itOpensOfferingNoFileSystemAndNoTerminal() {
    var opening = chat().wire(launch("default", null, false)).opening();
    assertEquals(1, opening.size());
    var open = parsed(opening.getFirst());
    assertEquals("2.0", open.get("jsonrpc"));
    assertEquals("initialize", open.get("method"));
    var offered = AntigravityChat.map(params(opening.getFirst()).get("clientCapabilities"));
    assertEquals(Map.of("readTextFile", false, "writeTextFile", false), offered.get("fs"));
    assertEquals(false, offered.get("terminal"));
  }

  @Test
  void aStoredKeyIsTakenThenTheSessionStartsInTheWorkspaceAndATurnIsTold() {
    var wire = chat().wire(launch("default", null, true));
    var opened = replay(wire, head("turn", 1));
    assertEquals("authenticate", parsed(opened.replies().getFirst()).get("method"));
    assertEquals(Map.of("methodId", "gemini-api-key"), params(opened.replies().getFirst()));
    var signedIn = replay(wire, head("turn", 2).subList(1, 2));
    assertEquals("session/new", parsed(signedIn.replies().getFirst()).get("method"));
    assertEquals("/home/dev/workspace", params(signedIn.replies().getFirst()).get("cwd"));
    assertEquals(List.of(), params(signedIn.replies().getFirst()).get("mcpServers"));
    var named = wire.read(recorded("turn").get(2));
    assertEquals(new HarnessChat.Said(TURN_SESSION, "default"), named.said());
    assertEquals(
        List.of(new ChatItem.Session("gemini-3.1-pro", "default", List.of(), List.of(), false)),
        named.items());
    assertEquals(List.of(), named.replies(), "a launch in the mode it is in sets none");

    var prompt = wire.message("Reply with exactly the word: apple", List.of()).getFirst();
    assertEquals("session/prompt", parsed(prompt).get("method"));
    assertEquals(TURN_SESSION, params(prompt).get("sessionId"));
    var first = replay(wire, recorded("turn").subList(3, 8));
    assertEquals(
        List.of(
            new ChatItem.Text(null, "apple", true, false),
            new ChatItem.TurnEnded(null, 9176, 83, 0)),
        first.items());
  }

  @Test
  void aCallItAsksForIsAPersonsToAllowOnceAndItsEndSaysWhatItGaveBack() {
    var wire = chat().wire(launch("default", null, true));
    replay(wire, head("turn", 8));
    wire.message("Run the shell command `echo hello > made.txt`.", List.of());
    var second = replay(wire, tail("turn", 8));
    var command = new Detail.Command("echo hello > made.txt", false, false);
    var call = "call_9876980591533860828";
    assertEquals(
        List.of(
            new ChatItem.Tool(
                null, call, ChatItem.ToolKind.COMMAND, "Create file with echo", command, false),
            new ChatItem.Permission(
                "1",
                call,
                null,
                ChatItem.ToolKind.COMMAND,
                "Create file with echo",
                null,
                command,
                List.of(),
                false),
            new ChatItem.ToolDone(
                null,
                call,
                "Command exited with code 0.\n\nNo output from the command.",
                false,
                false),
            new ChatItem.Text(
                null,
                "The command has been executed and `made.txt` has been created. It is done!",
                true,
                false),
            new ChatItem.TurnEnded(null, 4329 + 14396, 212, 0)),
        whole(second.items()));
    var allowed =
        parsed(
            second
                .asking()
                .asked()
                .answer(new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
    assertEquals("1", allowed.get("id"));
    assertEquals(
        Map.of("outcome", Map.of("outcome", "selected", "optionId", "allow")),
        allowed.get("result"));
  }

  @Test
  void anEditIsDeniedOrAllowedAndAWholeFileOrAReplacementIsShownAsItsChange() {
    var wire = chat().wire(launch("default", null, true));
    var edits = recorded("edits");
    replay(wire, edits.subList(0, 3));
    var path = "/home/ubuntu/work/notes.txt";
    var denied = replay(wire, edits.subList(3, 14));
    var written =
        new Detail.Edit(
            List.of(
                new ChatItem.Change(
                    ChatItem.ChangeKind.CHANGE, path, null, null, "one", false, false)));
    var permission = (ChatItem.Permission) denied.asking().items().getFirst();
    assertEquals(ChatItem.ToolKind.EDIT, permission.kind());
    assertEquals(written, permission.detail());
    assertEquals("File notes.txt", permission.words());
    var no =
        parsed(
            denied
                .asking()
                .asked()
                .answer(new ChatWire.Reply(ChatWire.Decision.DENY, "Not that file.", List.of())));
    assertEquals(
        Map.of("outcome", Map.of("outcome", "selected", "optionId", "deny")), no.get("result"));
    assertTrue(
        denied.items().stream()
            .anyMatch(item -> item instanceof ChatItem.ToolDone done && done.failed()),
        "the call denied did not end failed: " + denied.items());

    var rest = replay(wire, edits.subList(14, edits.size()));
    var replaced =
        rest.items().stream()
            .filter(ChatItem.Tool.class::isInstance)
            .map(ChatItem.Tool.class::cast)
            .map(ChatItem.Tool::detail)
            .toList();
    assertEquals(
        List.of(
            written,
            new Detail.Edit(
                List.of(
                    new ChatItem.Change(
                        ChatItem.ChangeKind.CHANGE, path, null, "one", "two", false, false)))),
        replaced);
    assertEquals(2, rest.items().stream().filter(ChatItem.TurnEnded.class::isInstance).count());
  }

  @Test
  void itOffersNeitherAlwaysNorAnAnswerToAQuestion() {
    var wire = chat().wire(launch("default", null, true));
    var turn = recorded("turn");
    replay(wire, turn.subList(0, 8));
    var asked = replay(wire, turn.subList(8, turn.size())).asking().asked();
    var always =
        assertThrows(
            IllegalArgumentException.class,
            () ->
                asked.answer(new ChatWire.Reply(ChatWire.Decision.ALLOW_ALWAYS, null, List.of())));
    assertEquals("Antigravity CLI offers to allow a call once, never always.", always.getMessage());
    assertThrows(
        IllegalArgumentException.class,
        () ->
            asked.answer(
                new ChatWire.Reply(
                    ChatWire.Decision.ANSWER,
                    null,
                    List.of(new ChatWire.Answer("Which?", List.of("Red"), null)))));
    assertEquals(List.of(), chat().always("run_command", Map.of(), List.of()));
  }

  @Test
  void aStopCancelsTheTurnAndAnswersWhatItStillAsksCancelled() {
    var wire = chat().wire(launch("default", null, true));
    replay(wire, recorded("edits").subList(0, 3));
    var stop = recorded("stop");
    wire.message("Run the shell command `sleep 45`.", List.of());
    var asked = replay(wire, stop.subList(0, 6));
    asked.asking().asked().answer(new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()));
    var cancel = wire.interrupt("stop-1").orElseThrow();
    assertEquals(1, cancel.lines().count(), "a request answered is not answered again");
    assertEquals("session/cancel", parsed(cancel).get("method"));
    assertEquals(Map.of("sessionId", SESSION), params(cancel));
    var stopped = replay(wire, stop.subList(6, 9));
    var sleep = "call_8317312968613743938";
    assertEquals(
        List.of(
            new ChatItem.ToolDone(
                null,
                sleep,
                "Command was terminated by signal or canceled.\n\nNo output from the command.",
                true,
                false),
            new ChatItem.Interrupted(),
            new ChatItem.TurnEnded(null, 9675, 506, 0)),
        stopped.items());

    wire.message("Run the shell command `date`.", List.of());
    replay(wire, stop.subList(9, 13));
    var both = wire.interrupt("stop-2").orElseThrow().lines().toList();
    assertEquals(2, both.size());
    assertEquals("session/cancel", parsed(both.get(0)).get("method"));
    assertEquals("5", parsed(both.get(1)).get("id"));
    assertEquals(
        Map.of("outcome", Map.of("outcome", "cancelled")), parsed(both.get(1)).get("result"));
    var ended = replay(wire, stop.subList(13, stop.size())).items();
    assertTrue(ended.contains(new ChatItem.Interrupted()), "the stop did not end the turn stopped");
    assertEquals(Optional.empty(), wire.interrupt("stop-3"), "a turn not under way was stopped");
  }

  @Test
  void aStopBeforeTheSessionIsNamedEndsTheHeldTurnWithNothingSent() {
    var wire = chat().wire(launch("default", null, true));
    assertEquals(List.of(), wire.message("Hello", List.of()), "a message went before the opening");
    assertEquals(Optional.empty(), wire.interrupt("stop"));
    var named = replay(wire, recorded("edits").subList(0, 3));
    assertEquals(
        List.of(
            new ChatItem.Session("gemini-3.1-pro", "default", List.of(), List.of(), false),
            new ChatItem.Interrupted(),
            new ChatItem.TurnEnded(null, 0, 0, 0)),
        named.items());
    assertTrue(
        named.replies().stream().noneMatch(line -> line.contains("session/prompt")),
        "the held message was sent after its stop: " + named.replies());
    assertEquals(Optional.empty(), wire.interrupt("again"), "no turn is under way");
  }

  @Test
  void aModeIsSetAndSaidAndOneItRefusesIsRefusedInItsWords() {
    var wire = chat().wire(launch("default", null, true));
    replay(wire, recorded("edits").subList(0, 3));
    var set = wire.mode("m1", "accept-edits").orElseThrow();
    assertEquals("session/set_mode", parsed(set).get("method"));
    assertEquals(Map.of("sessionId", SESSION, "modeId", "accept-edits"), params(set));
    wire.mode("m2", "nope");
    var modes = recorded("modes");
    var said = replay(wire, modes);
    assertEquals(
        List.of(
            new ChatItem.ModeChanged("accept-edits", false),
            new ChatItem.Refused("m2", "Unknown mode: nope", false)),
        said.items());
    assertTrue(
        said.all()
            .contains(
                new HarnessChat.Heard(
                    List.of(new ChatItem.ModeChanged("accept-edits", false)),
                    null,
                    new HarnessChat.Said(null, "accept-edits"),
                    false,
                    false,
                    List.of())));
  }

  @Test
  void aModeChosenBeforeTheSessionIsNamedIsSetOnceItIsAndARefusalOfItIsSaid() {
    var wire = chat().wire(launch("plan", null, true));
    assertEquals(Optional.empty(), wire.mode("early", "accept-edits"));
    var named = replay(wire, recorded("edits").subList(0, 3));
    var set = named.replies().getLast();
    assertEquals("session/set_mode", parsed(set).get("method"));
    assertEquals("accept-edits", params(set).get("modeId"));
    var refusal = recorded("modes").getLast().replace("\"id\":\"m2\"", "\"id\":\"mode\"");
    assertEquals(
        List.of(new ChatItem.Refused(null, "Unknown mode: nope", false)),
        wire.read(refusal).items());
  }

  @Test
  void signedOutTheSessionIsRefusedAndTheNextMessageAsksForItAgain() {
    var wire = chat().wire(launch("default", null, false));
    var lines = recorded("signed-out");
    var opened = wire.read(lines.get(0));
    assertEquals(
        "session/new",
        parsed(opened.replies().getFirst()).get("method"),
        "a key was taken unhanded");
    assertEquals(List.of(new ChatItem.SignedOut()), wire.read(lines.get(1)).items());
    var again = wire.message("Hello", List.of());
    assertEquals("session/new", parsed(again.getFirst()).get("method"));
    assertEquals(
        List.of(new ChatItem.SignedOut(), new ChatItem.TurnEnded(null, 0, 0, 0)),
        wire.read(lines.get(1)).items(),
        "the held message's turn did not end");
  }

  @Test
  void aResumedSessionAnswersFromItsHistoryAndOneThatCannotBeReadFailsTheTurn() {
    var wire = chat().wire(launch("plan", SESSION, true));
    var resumed = recorded("resumed");
    var signedIn = replay(wire, resumed.subList(0, 2));
    var resume = signedIn.replies().getLast();
    assertEquals("session/resume", parsed(resume).get("method"));
    assertEquals(SESSION, params(resume).get("sessionId"));
    var named = wire.read(resumed.get(2));
    assertEquals(
        new HarnessChat.Said(SESSION, "default"), named.said(), "agy resumed in its own mode");
    assertEquals(
        Map.of("sessionId", SESSION, "modeId", "plan"),
        params(named.replies().getFirst()),
        "the mode it was in was not set again");
    wire.message("What is the one-word content of notes.txt?", List.of());
    var answered = whole(replay(wire, resumed.subList(3, resumed.size())).items());
    assertTrue(
        answered.getFirst() instanceof ChatItem.Text text && text.text().endsWith("two"),
        "the resumed session did not answer from its history: " + answered);

    var lost = chat().wire(launch("default", "00000000-0000-4000-8000-000000000000", true));
    assertEquals(List.of(), lost.message("Hello", List.of()));
    var refused = replay(lost, recorded("resume-refused")).items();
    assertEquals(2, refused.size());
    assertTrue(
        refused.getFirst() instanceof ChatItem.Failed failed
            && failed.words().startsWith("Failed to read session"),
        "" + refused);
    assertEquals(new ChatItem.TurnEnded(null, 0, 0, 0), refused.getLast());
  }

  @Test
  void aQuestionItCannotAskIsItsWordsAndItsCallEndsWithItsTurn() {
    var wire = chat().wire(launch("default", null, true));
    replay(wire, recorded("edits").subList(0, 3));
    wire.message("Ask me one multiple-choice question.", List.of());
    var items = replay(wire, recorded("question")).items();
    var call = "call_12004748153047043233";
    var tool = (ChatItem.Tool) items.getFirst();
    assertEquals(ChatItem.ToolKind.OTHER, tool.kind());
    assertEquals("Run ask_question", tool.words());
    assertTrue(tool.detail() instanceof Detail.Other other && "ask_question".equals(other.name()));
    assertEquals(
        new ChatItem.Text(null, "\nWhich colour?\n- [1] Red\n- [2] Blue\n", true, false),
        items.get(1));
    assertEquals(new ChatItem.ToolDone(null, call, null, true, false), items.get(2));
    assertTrue(items.getLast() instanceof ChatItem.TurnEnded);
  }

  @Test
  void anImageRidesAsTheProtocolsImageContent() {
    var wire = chat().wire(launch("default", null, true));
    replay(wire, recorded("edits").subList(0, 3));
    var prompt =
        wire.message("What is this?", List.of(new HarnessChat.Image("image/png", "aGk=")))
            .getFirst();
    assertEquals(
        List.of(
            Map.of("type", "text", "text", "What is this?"),
            Map.of("type", "image", "mimeType", "image/png", "data", "aGk=")),
        params(prompt).get("prompt"));
  }

  /** No run recorded agy asking any of these: lines written here, in the protocol's shape. */
  @Test
  void anythingElseItAsksIsRefusedAndALineThatCannotBeReadSaysNothing() {
    var wire = chat().wire(launch("default", null, true));
    var asked =
        wire.read(
            "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"fs/read_text_file\",\"params\":{\"path\":\"/etc/passwd\"}}");
    assertEquals(List.of(new ChatItem.Unreadable(false, false)), asked.items());
    var refusal = parsed(asked.replies().getFirst());
    assertEquals(7, ((Number) refusal.get("id")).intValue());
    assertEquals(
        -32601, ((Number) AntigravityChat.map(refusal.get("error")).get("code")).intValue());
    assertEquals(HarnessChat.Heard.of(List.of()), wire.read("not json"));
    var failed =
        "{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32603,\"message\":\"broken\"},\"id\":\"%s\"}";
    assertEquals(
        List.of(new ChatItem.Failed("broken", null, false)),
        wire.read(failed.formatted("initialize")).items());
    var keyRefused = chat().wire(launch("default", null, true));
    keyRefused.read(recorded("turn").getFirst());
    keyRefused.message("Hello", List.of());
    assertEquals(
        List.of(new ChatItem.Failed("broken", null, false), new ChatItem.TurnEnded(null, 0, 0, 0)),
        keyRefused.read(failed.formatted("authenticate")).items());
    var turnRefused = chat().wire(launch("default", null, true));
    replay(turnRefused, recorded("edits").subList(0, 3));
    turnRefused.message("Hello", List.of());
    assertEquals(
        List.of(new ChatItem.Failed("broken", null, false), new ChatItem.TurnEnded(null, 0, 0, 0)),
        turnRefused.read(failed.formatted("prompt")).items());
    assertThrows(IllegalStateException.class, () -> wire.model("m", "gemini-3.1-pro"));
  }
}
