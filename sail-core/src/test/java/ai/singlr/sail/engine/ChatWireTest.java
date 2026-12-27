/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.LoginOutcome;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * A chat item as its log keeps it and a client reads it: its type, the snake case of its record's
 * name, beside each field by its snake-case name, read off the record as it is, a nested record the
 * same way with its own type when it is one of a sealed set's, an enum in lower case, and nothing
 * for a field left unsaid. Each item here is one Claude Code wrote in the S0 probe.
 */
class ChatWireTest {

  private static final ai.singlr.sail.harness.HarnessChat CLAUDE =
      Harnesses.of("claude-code").chat().orElseThrow();

  private static ChatItem shown(String recording, int line) {
    return LiveChat.items(LiveStream.read(Recorded.line(recording, line)), CLAUDE).getFirst();
  }

  @Test
  void anItemsTypeIsItsRecordsNameInSnakeCase() {
    assertEquals(
        List.of("turn_ended", "tool_done", "self_started"),
        List.of(
            ChatWire.kind(ChatItem.TurnEnded.class),
            ChatWire.kind(ChatItem.ToolDone.class),
            ChatWire.kind(ChatItem.SelfStarted.class)));
    assertEquals(
        List.of("message", "delivered", "told"),
        List.of(
            ChatWire.kind(ChatWire.Message.class),
            ChatWire.kind(ChatWire.Delivered.class),
            ChatWire.kind(ChatWire.Told.class)));
  }

  @Test
  void sailsOwnEntriesSayTheirFieldsAsAnItemDoes() {
    assertEquals(
        Map.of("text", "look", "queued", true),
        ChatWire.fields(new ChatWire.Message("look", true, null, List.of())),
        "one that carries nothing says nothing of it");
    assertEquals(List.of(), ChatWire.Message.attachments(Map.of("text", "look")));
    assertEquals(
        Map.of(
            "text",
            "look",
            "queued",
            false,
            "client_id",
            "0f8fad5b-d9cb-469f-a165-70867728950e",
            "attachments",
            List.of("/home/dev/.sail/drops/s/1-shot.png")),
        ChatWire.fields(
            new ChatWire.Message(
                "look",
                false,
                "0f8fad5b-d9cb-469f-a165-70867728950e",
                List.of("/home/dev/.sail/drops/s/1-shot.png"))),
        "the id its client made, by its wire name, and the paths of what it carries");
    assertEquals(Map.of("message", 7L), ChatWire.fields(new ChatWire.Delivered(7)));
    assertEquals(
        Map.of("words", "Sail restarted."), ChatWire.fields(new ChatWire.Told("Sail restarted.")));
  }

  @Test
  void aCallsRowCarriesItsKindInLowerCaseAndItsDetailWithItsOwnType() {
    var row = ChatWire.fields((Record) shown("01-baseline-live-flags", 13));

    var expected = new LinkedHashMap<String, Object>();
    expected.put("id", "toolu_011VvCwXcvkemp321CMEyur6");
    expected.put("kind", "command");
    expected.put("words", "Print probe-ok");
    expected.put(
        "detail",
        Map.of("type", "command", "line", "echo probe-ok", "background", false, "clipped", false));
    expected.put("clipped", false);
    assertEquals(expected, row, "no under: the agent's own row");
  }

  @Test
  void aFailedTurnSaysItsLoginOutcomeByItsType() {
    var failed =
        ChatWire.fields(new ChatItem.Failed("Invalid API key", new LoginOutcome.Refused(), false));
    var limited =
        ChatWire.fields(new ChatItem.Failed("limit", new LoginOutcome.Limited("3pm (UTC)"), false));

    assertEquals(
        Map.of("words", "Invalid API key", "login", Map.of("type", "refused"), "clipped", false),
        failed);
    assertEquals(
        Map.of(
            "words",
            "limit",
            "login",
            Map.of("type", "limited", "resets", "3pm (UTC)"),
            "clipped",
            false),
        limited);
  }

  @Test
  void aQuestionsChoicesAreMapsOfTheirFieldsAndListsStayLists() {
    var question =
        ChatWire.fields(
            new ChatItem.Question(
                "r1",
                "t1",
                List.of(
                    new ChatItem.Asked(
                        "Which color?",
                        "Color",
                        List.of(new ChatItem.Choice("Red", "Choose red", false)),
                        false,
                        false))));

    assertEquals(
        Map.of(
            "id",
            "r1",
            "call",
            "t1",
            "questions",
            List.of(
                Map.of(
                    "question",
                    "Which color?",
                    "header",
                    "Color",
                    "choices",
                    List.of(Map.of("label", "Red", "about", "Choose red", "clipped", false)),
                    "multi_select",
                    false,
                    "clipped",
                    false))),
        question);
  }

  @Test
  void aTurnsCostIsANumberAndAnUnsaidOneIsLeftOut() {
    assertEquals(
        Map.of(
            "cost_usd", 0.000301485, "tokens_in", 23708L, "tokens_out", 86L, "duration_ms", 940L),
        ChatWire.fields((Record) shown("02b-relay-stdio", 138)));
    assertEquals(
        Map.of("tokens_in", 0L, "tokens_out", 0L, "duration_ms", 286L),
        ChatWire.fields(new ChatItem.TurnEnded(null, 0, 0, 286)));
  }

  @Test
  void promptMapsEveryRequestKindToPlainQuestionAndAllowedDecisionOptions() {
    var withoutAlways =
        new ChatItem.Permission(
            "r1",
            "c1",
            null,
            ChatItem.ToolKind.COMMAND,
            "Run date",
            null,
            new ChatItem.Detail.Command("date", false, false),
            List.of(),
            false);
    var withAlways =
        new ChatItem.Permission(
            "r2",
            "c2",
            null,
            ChatItem.ToolKind.COMMAND,
            "Run echo",
            null,
            new ChatItem.Detail.Command("echo hi", false, false),
            List.of(new ChatItem.Always(List.of("Allow echo"))),
            false);
    var question =
        new ChatItem.Question(
            "r3",
            "c3",
            List.of(
                new ChatItem.Asked("First?", "H1", List.of(), false, false),
                new ChatItem.Asked("Second?", "H2", List.of(), false, false)));
    var plan = new ChatItem.Plan("r4", "c4", "Write hello.txt", false);

    assertEquals(
        new ChatWire.Prompt("Run date", List.of("allow", "deny")), ChatWire.prompt(withoutAlways));
    assertEquals(
        new ChatWire.Prompt("Run echo", List.of("allow", "allow_always", "deny")),
        ChatWire.prompt(withAlways));
    assertEquals(
        new ChatWire.Prompt("First?\nSecond?", List.of("answer")), ChatWire.prompt(question));
    assertEquals(
        new ChatWire.Prompt("Write hello.txt", List.of("allow", "deny")), ChatWire.prompt(plan));

    var reqObj = ChatWire.requestObject(plan);
    assertEquals("plan", reqObj.get("type"));
    assertEquals("Write hello.txt", reqObj.get("plan"));

    assertEquals(
        Map.of("decision", "allow"),
        ChatWire.replyFields(new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
    assertEquals(
        Map.of("decision", "deny", "message", "No"),
        ChatWire.replyFields(new ChatWire.Reply(ChatWire.Decision.DENY, "No", List.of())));
    var answered =
        ChatWire.replyFields(
            new ChatWire.Reply(
                ChatWire.Decision.ANSWER,
                null,
                List.of(new ChatWire.Answer("First?", List.of("A"), null))));
    assertEquals("answer", answered.get("decision"));
    assertEquals(
        List.of(Map.of("question", "First?", "chosen", List.of("A"))), answered.get("answers"));
  }

  @Test
  void replyFieldsMatchesReflectiveFieldsWithoutReflectionAcrossAllReplyShapes() {
    var samples =
        List.of(
            new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of()),
            new ChatWire.Reply(ChatWire.Decision.ALLOW_ALWAYS, null, List.of()),
            new ChatWire.Reply(ChatWire.Decision.ALLOW_ALWAYS, null, List.of(), "Edited always"),
            new ChatWire.Reply(ChatWire.Decision.DENY, null, List.of()),
            new ChatWire.Reply(ChatWire.Decision.DENY, "Not now", List.of()),
            new ChatWire.Reply(
                ChatWire.Decision.ANSWER,
                null,
                List.of(
                    new ChatWire.Answer("Q1?", List.of("A", "B"), null),
                    new ChatWire.Answer("Q2?", List.of(), "custom words"))),
            new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of(), "Edited message body"));

    for (var reply : samples) {
      var expected = ChatWire.fields(reply);
      if (reply.answers().isEmpty()) {
        expected.remove("answers");
      }
      var actual = ChatWire.replyFields(reply);
      assertEquals(List.copyOf(expected.entrySet()), List.copyOf(actual.entrySet()));
    }
  }
}
