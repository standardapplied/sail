/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatItem.Detail;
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
 * Codex's chat against what its app server 0.163.0 wrote in real runs ({@code codex-chat/}: every
 * line it wrote, the account, ids of the installation and paths replaced).
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class CodexChatTest {

  private static final String THREAD = "01a243b2-9767-7182-8a77-48921557bb1d";
  private static final String FULL =
      "{\"approvalPolicy\":\"never\",\"sandbox\":\"danger-full-access\"";

  private static HarnessChat chat() {
    return Harnesses.of("codex").chat().orElseThrow();
  }

  private static HarnessChat.Launch fresh() {
    return new HarnessChat.Launch("full-access", null, null);
  }

  private static List<String> recorded(String recording) {
    var name = "/ai/singlr/sail/harness/codex-chat/" + recording + ".jsonl";
    try (var in = Objects.requireNonNull(CodexChatTest.class.getResourceAsStream(name), name)) {
      return new String(in.readAllBytes(), StandardCharsets.UTF_8).lines().toList();
    } catch (IOException unread) {
      throw new UncheckedIOException(unread);
    }
  }

  /** What a wire heard of a recording: every item, and every line it wrote back, in order. */
  private record Replayed(
      List<ChatItem> items, List<String> replies, List<HarnessChat.Heard> all) {}

  private static Replayed replay(HarnessChat.Wire wire, String recording) {
    var items = new ArrayList<ChatItem>();
    var replies = new ArrayList<String>();
    var all = new ArrayList<HarnessChat.Heard>();
    for (var line : recorded(recording)) {
      var heard = wire.read(line);
      items.addAll(heard.items());
      replies.addAll(heard.replies());
      all.add(heard);
    }
    return new Replayed(items, replies, all);
  }

  /** {@code items} with each message's fragments joined into the one text they spell. */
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

  /** {@code line} with the spaces its writer puts between members taken out. */
  private static String compact(String line) {
    var compact = new StringBuilder();
    var quoted = false;
    for (var index = 0; index < line.length(); index++) {
      var next = line.charAt(index);
      if (next == '"' && line.charAt(index - 1) != '\\') {
        quoted = !quoted;
      }
      if (quoted || next != ' ') {
        compact.append(next);
      }
    }
    return compact.toString();
  }

  /** A wire of {@code chat}'s whose every written line is read compact. */
  private static HarnessChat.Wire wire(HarnessChat chat, HarnessChat.Launch launch) {
    var wire = chat.wire(launch);
    return new HarnessChat.Wire() {
      @Override
      public List<String> opening() {
        return wire.opening().stream().map(CodexChatTest::compact).toList();
      }

      @Override
      public HarnessChat.Heard read(String line) {
        var heard = wire.read(line);
        return new HarnessChat.Heard(
            heard.items(),
            heard.asked(),
            heard.said(),
            heard.began(),
            heard.stop(),
            heard.replies().stream().map(CodexChatTest::compact).toList());
      }

      @Override
      public List<String> message(String text, List<HarnessChat.Image> images) {
        return wire.message(text, images).stream().map(CodexChatTest::compact).toList();
      }

      @Override
      public Optional<String> interrupt(String id) {
        return wire.interrupt(id).map(CodexChatTest::compact);
      }

      @Override
      public Optional<String> mode(String id, String mode) {
        return wire.mode(id, mode).map(CodexChatTest::compact);
      }

      @Override
      public String model(String id, String model) {
        return compact(wire.model(id, model));
      }
    };
  }

  private static HarnessChat.Wire wire(HarnessChat.Launch launch) {
    return wire(chat(), launch);
  }

  private static String response(String id, String result) {
    return "{\"id\":\"" + id + "\",\"result\":" + result + "}";
  }

  private static String refusal(String id, String words) {
    return "{\"error\":{\"code\":-32600,\"message\":\"" + words + "\"},\"id\":\"" + id + "\"}";
  }

  private static String notified(String method, String params) {
    return "{\"method\":\"" + method + "\",\"params\":" + params + "}";
  }

  /** A wire whose thread {@code t1} is named. */
  private static HarnessChat.Wire opened() {
    var wire = wire(fresh());
    wire.read(response("open", "{}"));
    wire.read(response("thread", "{\"thread\":{\"id\":\"t1\",\"model\":\"m1\"}}"));
    return wire;
  }

  @Test
  void itIsTheAppServerOnItsPipesInTheTerminalsOneMode() {
    var chat = chat();

    assertEquals(List.of("codex", "app-server"), chat.argv(fresh()));
    assertEquals(Harnesses.of("codex").modes(), chat.modes());
    assertTrue(chat.signsInInside());
    assertEquals("/login", chat.signInWord());
    assertEquals(List.of(), chat.always("commandExecution", Map.of(), List.of()));
    assertEquals(
        "Codex CLI asks nothing in a chat, so there is nothing to allow always.",
        chat.noAlways("commandExecution", Map.of(), List.of()));
  }

  @Test
  void aStoredKeyIsHandedByAProviderOfThisLaunchAndNamedWhenItsThreadResumes() {
    var chat = chat();
    var launch = new HarnessChat.Launch("full-access", null, THREAD, null, true);

    var argv = chat.argv(launch);
    var provider = argv.get(3).substring("model_provider=".length());
    assertTrue(provider.matches("sail_[0-9a-f]{12}"), provider);
    assertEquals(
        List.of(
            "codex",
            "app-server",
            "-c",
            "model_provider=" + provider,
            "-c",
            "model_providers."
                + provider
                + "={name=\"OpenAI\", base_url=\"https://api.openai.com/v1\","
                + " env_key=\"CODEX_API_KEY\", wire_api=\"responses\"}",
            "-c",
            "shell_environment_policy.set.CODEX_API_KEY=\"\""),
        argv);
    var opened = wire(chat, launch).read(response("open", "{}"));
    assertEquals(
        "{\"method\":\"thread/resume\",\"id\":\"thread\",\"params\":"
            + FULL
            + ",\"threadId\":\""
            + THREAD
            + "\",\"excludeTurns\":true,\"modelProvider\":\""
            + provider
            + "\"}}",
        opened.replies().getLast());
    assertFalse(provider.equals(chat().argv(launch).get(3).substring("model_provider=".length())));
  }

  @Test
  void itOpensWithInitializeThenAsksItsModelsAndStartsItsThread() {
    var wire = wire(new HarnessChat.Launch("full-access", "gpt-6.1-terra", null));

    assertEquals(
        List.of(
            "{\"method\":\"initialize\",\"id\":\"open\",\"params\":{\"clientInfo\":"
                + "{\"name\":\"sail\",\"title\":\"Sail\",\"version\":\"1\"}}}"),
        wire.opening());
    var opened = wire.read(recorded("turn").getFirst());
    assertEquals(
        List.of(
            "{\"method\":\"initialized\",\"params\":{}}",
            "{\"method\":\"model/list\",\"id\":\"models\",\"params\":{}}",
            "{\"method\":\"thread/start\",\"id\":\"thread\",\"params\":"
                + FULL
                + ",\"model\":\"gpt-6.1-terra\"}}"),
        opened.replies());
    assertEquals(List.of(), opened.items());
  }

  @Test
  void aRecordedTurnIsItsModelsItsSessionItsWordsAndItsCommand() {
    var replayed = replay(wire(fresh()), "turn");

    var models = assertInstanceOf(ChatItem.Models.class, replayed.items().getFirst());
    assertEquals(
        List.of(
            "gpt-6.1-terra",
            "gpt-6.1-sol",
            "gpt-6-astra",
            "gpt-6-sol",
            "gpt-6-luna",
            "gpt-5.6-luna"),
        models.models().stream().map(ChatItem.Model::name).toList());
    assertEquals("GPT-6.1 Terra", models.models().getFirst().label());
    var command = "/bin/bash -lc 'echo hello-from-codex .'";
    var call = "exec-1f7c885c-158e-4af3-95e9-349d0213c4bc";
    assertEquals(
        List.of(
            new ChatItem.Session("gpt-6-astra", "full-access", List.of(), List.of(), false),
            new ChatItem.Text(null, "I’ll run the command now.\n", true, false),
            new ChatItem.Tool(
                null,
                call,
                ChatItem.ToolKind.COMMAND,
                "echo hello-from-codex .",
                new Detail.Command(command, false, false),
                false),
            new ChatItem.ToolDone(null, call, "hello-from-codex .\n", false, false),
            new ChatItem.Text(null, "done", true, false),
            new ChatItem.TurnEnded(null, 33141, 52, 5563)),
        whole(replayed.items()).subList(1, whole(replayed.items()).size()));
    assertEquals(
        List.of("I", "’ll", " run"),
        replayed.items().stream()
            .filter(ChatItem.Text.class::isInstance)
            .map(item -> ((ChatItem.Text) item).text())
            .limit(3)
            .toList(),
        "its words arrive as it says them");
    assertEquals(
        new HarnessChat.Said("01a243b2-250c-7d90-9f84-6da3cbf7d01e", "full-access"),
        replayed.all().stream()
            .map(HarnessChat.Heard::said)
            .filter(Objects::nonNull)
            .findFirst()
            .orElseThrow());
    assertEquals(1, replayed.all().stream().filter(HarnessChat.Heard::began).count());
    assertTrue(replayed.all().stream().noneMatch(HarnessChat.Heard::stop));
  }

  @Test
  void aRecordedPatchIsOneEditOfEveryFileAndACutCommandEndsWithItsTurn() {
    var items = whole(replay(wire(fresh()), "edits").items());

    var edit =
        items.stream()
            .filter(ChatItem.Tool.class::isInstance)
            .map(ChatItem.Tool.class::cast)
            .filter(tool -> tool.kind() == ChatItem.ToolKind.EDIT)
            .findFirst()
            .orElseThrow();
    assertEquals("/home/dev/workspace/notes.txt, /home/dev/workspace/readme.txt", edit.words());
    assertEquals(
        new Detail.Edit(
            List.of(
                new ChatItem.Change(
                    ChatItem.ChangeKind.ADD,
                    "/home/dev/workspace/notes.txt",
                    null,
                    null,
                    "alpha\n",
                    false,
                    false),
                new ChatItem.Change(
                    ChatItem.ChangeKind.CHANGE,
                    "/home/dev/workspace/readme.txt",
                    null,
                    "probe\n",
                    "probe two\n",
                    false,
                    false))),
        edit.detail());
    assertTrue(items.contains(new ChatItem.ToolDone(null, edit.id(), null, false, false)));
    assertTrue(items.contains(new ChatItem.Text(null, "Red", true, false)));
    var cut = "exec-ebe548c3-a602-4a9a-a03e-22d0e0965005";
    var stopped = items.indexOf(new ChatItem.Interrupted());
    assertEquals(new ChatItem.ToolDone(null, cut, null, true, false), items.get(stopped - 1));
    assertEquals(new ChatItem.TurnEnded(null, 17465, 50, 2878), items.get(stopped + 1));
    var failed = assertInstanceOf(ChatItem.Failed.class, items.get(items.size() - 2));
    assertTrue(failed.words().contains("model_not_found"), failed.words());
    assertNull(failed.login());
    assertEquals(new ChatItem.TurnEnded(null, 0, 0, 213), items.getLast());
  }

  @Test
  void aResumedThreadIsNamedAgainAndWhatCodexAsksIsRefusedAtOnce() {
    var wire = wire(new HarnessChat.Launch("full-access", null, THREAD));

    assertEquals(
        "{\"method\":\"thread/resume\",\"id\":\"thread\",\"params\":"
            + FULL
            + ",\"threadId\":\""
            + THREAD
            + "\",\"excludeTurns\":true}}",
        wire.read(response("open", "{}")).replies().getLast());
    var replayed = replay(wire, "resumed");
    assertTrue(
        replayed
            .all()
            .contains(
                new HarnessChat.Heard(
                    List.of(new ChatItem.Unreadable(false, false)),
                    null,
                    null,
                    false,
                    false,
                    List.of(
                        "{\"id\":0,\"error\":{\"code\":-32601,"
                            + "\"message\":\"Sail answers no request.\"}}"))));
    assertEquals(
        new HarnessChat.Said(THREAD, "full-access"),
        replayed.all().stream()
            .map(HarnessChat.Heard::said)
            .filter(Objects::nonNull)
            .findFirst()
            .orElseThrow());
  }

  @Test
  void aRefusedKeyFailsItsTurnAsARefusedSignIn() {
    var items = replay(wire(fresh()), "key-refused").items();

    var failed = assertInstanceOf(ChatItem.Failed.class, items.get(items.size() - 2));
    assertEquals(new LoginOutcome.Refused(), failed.login());
    assertTrue(failed.words().startsWith("unexpected status 401 Unauthorized"), failed.words());
    assertInstanceOf(ChatItem.TurnEnded.class, items.getLast());
  }

  @Test
  void aThreadCodexRefusesFailsTheMessageHeldForItAndIsAskedForAgain() {
    var wire = wire(new HarnessChat.Launch("full-access", null, THREAD));
    wire.read(response("open", "{}"));
    var words = "failed to load configuration: Model provider `sail_aa11` not found";

    assertEquals(
        List.of(new ChatItem.Failed(words, null, false)), replay(wire, "provider-gone").items());
    var asked = wire.message("hello", List.of());
    assertEquals(1, asked.size());
    assertTrue(asked.getFirst().startsWith("{\"method\":\"thread/resume\""), asked.getFirst());
    assertEquals(List.of(), wire.message("again", List.of()));
    assertEquals(
        List.of(new ChatItem.Failed(words, null, false), new ChatItem.TurnEnded(null, 0, 0, 0)),
        replay(wire, "provider-gone").items());
    assertEquals(1, wire.message("once more", List.of()).size());
  }

  /**
   * A chat's first message is said as its process starts, before the opening is answered: it asks
   * no thread of its own (the opening's answer asks the one), and an opening refused fails it in
   * the app server's words, after which the next message asks for the thread.
   */
  @Test
  void aMessageSaidBeforeTheOpeningIsAnsweredAsksNoThreadOfItsOwn() {
    var wire = wire(fresh());
    var refused = wire(fresh());

    assertEquals(List.of(), wire.message("hi", List.of()));
    assertEquals(
        List.of("initialized", "model/list", "thread/start"),
        wire.read(response("open", "{}")).replies().stream()
            .map(line -> line.substring(11, line.indexOf('"', 11)))
            .toList());
    assertEquals(1, wire.read(response("thread", "{\"thread\":{\"id\":\"t1\"}}")).replies().size());
    assertEquals(List.of(), refused.message("hi", List.of()));
    assertEquals(
        List.of(new ChatItem.Failed("no", null, false), new ChatItem.TurnEnded(null, 0, 0, 0)),
        refused.read(refusal("open", "no")).items());
    assertTrue(refused.message("again", List.of()).getFirst().contains("\"thread/start\""));
  }

  @Test
  void aMessageSaidBeforeTheThreadIsNamedIsHeldThenHandedWithItsImages() {
    var wire = wire(fresh());
    wire.read(response("open", "{}"));

    assertEquals(
        List.of(), wire.message("look", List.of(new HarnessChat.Image("image/png", "QUJD"))));
    var named = wire.read(response("thread", "{\"thread\":{\"id\":\"t1\",\"model\":\"m1\"}}"));
    assertEquals(
        List.of(
            "{\"method\":\"turn/start\",\"id\":\"turn\",\"params\":{\"threadId\":\"t1\",\"input\":["
                + "{\"type\":\"text\",\"text\":\"look\"},"
                + "{\"type\":\"image\",\"url\":\"data:image/png;base64,QUJD\"}]}}"),
        named.replies());
    assertEquals(
        List.of(
            "{\"method\":\"turn/start\",\"id\":\"turn\",\"params\":{\"threadId\":\"t1\",\"input\":["
                + "{\"type\":\"text\",\"text\":\"next\"}]}}"),
        wire.message("next", List.of()));
  }

  /**
   * Recorded: a stop naming a turn the app server had answered but not yet started was refused and
   * the turn ran to its end, so a stop asked before {@code turn/started} writes nothing, is asked
   * as that line is read, and the refusal the recording holds is no word to the person.
   */
  @Test
  void aStopBeforeCodexSaysTheTurnStartedIsKeptUntilItDoes() {
    var early = recorded("stop-early");
    var wire = opened();

    assertEquals(Optional.empty(), wire.interrupt("s0"), "no turn at all");
    wire.message("go", List.of());
    assertEquals(Optional.empty(), wire.interrupt("s1"), "a turn asked for and not yet named");
    assertEquals(HarnessChat.Heard.of(List.of()), wire.read(early.get(0)), "a stop of no turn");
    var named = wire.read(early.get(1));
    assertEquals(List.of(true, false), List.of(named.began(), named.stop()));
    assertEquals(Optional.empty(), wire.interrupt("s2"), "a turn named and not yet started");
    assertEquals(HarnessChat.Heard.of(List.of()), wire.read(early.get(2)), "the recorded refusal");
    var underway = wire.read(early.get(3));
    assertEquals(List.of(false, true), List.of(underway.began(), underway.stop()));
    assertEquals(
        Optional.of(
            "{\"method\":\"turn/interrupt\",\"id\":\"s3\",\"params\":{\"threadId\":\"t1\","
                + "\"turnId\":\"01a243ca-7cb0-72e2-a234-d9c2111e093e\"}}"),
        wire.interrupt("s3"));
    assertFalse(wire.read(early.get(3)).stop(), "asked once");
  }

  /** Recorded: a stop sent as the turn started is taken and the turn ends interrupted. */
  @Test
  void aStopOfAStartedTurnNamesItAndTheNextTurnIsNotStopped() {
    var recording = recorded("stop-started");
    var wire = opened();
    wire.message("go", List.of());
    wire.read(recording.get(0));
    assertFalse(wire.read(recording.get(1)).stop());

    assertTrue(wire.interrupt("s1").orElseThrow().contains("\"turnId\":\"01a243cb-4ede-"));
    assertEquals(HarnessChat.Heard.of(List.of()), wire.read(recording.get(2)));
    assertEquals(
        List.of(new ChatItem.Interrupted(), new ChatItem.TurnEnded(null, 0, 0, 124)),
        wire.read(recording.get(3)).items());
    wire.message("again", List.of());
    assertEquals(Optional.empty(), wire.interrupt("s2"), "the turn that ended is not the open one");
    wire.read(refusal("turn", "gone"));
    wire.message("once more", List.of());
    wire.read(recording.get(0));
    assertFalse(wire.read(recording.get(1)).stop(), "a stop kept for a turn that never started");
  }

  @Test
  void aModelIsTheChatsOnceCodexListsItAndRidesTheNextTurnOnly() {
    var wire = opened();
    var listed =
        "{\"data\":[{\"id\":\"m2\",\"displayName\":\"M2\",\"description\":\"d\"},"
            + "{\"id\":\"m3\",\"hidden\":true},{\"id\":\"-m4\"}]}";

    assertEquals("{\"method\":\"model/list\",\"id\":\"a\",\"params\":{}}", wire.model("a", "m2"));
    assertEquals(Optional.empty(), wire.mode("c", "full-access"), "its one mode writes nothing");
    assertEquals(
        List.of(new ChatItem.ModelChanged("m2")), wire.read(response("a", listed)).items());
    assertTrue(wire.message("one", List.of()).getFirst().endsWith(",\"model\":\"m2\"}}"));
    assertTrue(wire.message("two", List.of()).getFirst().endsWith("\"two\"}]}}"));
    for (var unlisted : List.of("m3", "-m4", "m9")) {
      wire.model("b", unlisted);
      assertEquals(
          List.of(
              new ChatItem.Refused("b", unlisted + " is not a model this sign-in may use.", false)),
          wire.read(response("b", listed)).items());
    }
    assertTrue(wire.message("three", List.of()).getFirst().endsWith("\"three\"}]}}"));
  }

  @Test
  void whatCannotBeReadOrIsRefusedAtTheOpeningSaysSoAndNothingElse() {
    var wire = wire(fresh());

    assertEquals(HarnessChat.Heard.of(List.of()), wire.read("not json"));
    assertEquals(HarnessChat.Heard.of(List.of()), wire.read(notified("warning", "{}")));
    assertEquals(HarnessChat.Heard.of(List.of()), wire.read(refusal("models", "no")));
    assertEquals(
        List.of(new ChatItem.Failed("Not initialized", null, false)),
        wire.read(refusal("open", "Not initialized")).items());
    assertEquals(
        List.of(new ChatItem.Failed("gone", null, false), new ChatItem.TurnEnded(null, 0, 0, 0)),
        opened().read(refusal("turn", "gone")).items());
  }

  /**
   * Recorded: an MCP tool's call is a row at its start and its text at its end; a search names no
   * query until it ends, so it is a row only then, with what it found.
   */
  @Test
  void aRecordedMcpCallAndSearchAreRowsWithWhatTheyGaveBack() {
    var replayed = replay(opened(), "tools");

    assertEquals(
        List.of(
            new ChatItem.Tool(
                null,
                "exec-031f5aef-46a2-43f3-9a45-46b95f4c012a",
                ChatItem.ToolKind.MCP,
                "probe echo",
                new Detail.Other("echo", "{\"text\": \"hi\"}", false),
                false),
            new ChatItem.ToolDone(
                null, "exec-031f5aef-46a2-43f3-9a45-46b95f4c012a", "echo: hi", false, false),
            new ChatItem.Tool(
                null,
                "exec-aea986aa-8999-4968-954e-87d904d3612d",
                ChatItem.ToolKind.WEB,
                "OpenAI Codex app-server",
                new Detail.Search("OpenAI Codex app-server", null, false),
                false),
            new ChatItem.ToolDone(
                null,
                "exec-aea986aa-8999-4968-954e-87d904d3612d",
                "Unlocking the Codex harness: how we built the App Server | OpenAI"
                    + " https://openai.com/index/unlocking-the-codex-harness/\n"
                    + "Preview limitations – Sign in with ChatGPT | OpenAI Developers"
                    + " https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations",
                false,
                false)),
        replayed.items());
    assertEquals(List.of(), replayed.all().get(2).items(), "a search's start names no query");
  }

  @Test
  void aToolThatFailedOrGaveNothingBackSaysSoAndAMovedFileIsReadFromItsDiff() {
    var wire = opened();
    var mcp =
        "{\"item\":{\"type\":\"mcpToolCall\",\"id\":\"m\",\"server\":\"docs\","
            + "\"tool\":\"find\",\"arguments\":{\"q\":\"x\"},\"status\":\"failed\","
            + "\"result\":null,\"error\":{\"message\":\"no\"}}}";
    var empty =
        "{\"item\":{\"type\":\"webSearch\",\"id\":\"w\",\"query\":\"sail\",\"results\":[{}]}}";
    var moved =
        "{\"item\":{\"type\":\"fileChange\",\"id\":\"f\",\"changes\":["
            + "{\"path\":\"a\",\"kind\":{\"type\":\"update\",\"move_path\":\"b\"},"
            + "\"diff\":\"@@ -1,2 +1,2 @@\\n same\\n-old\\n+new\\n\"},"
            + "{\"path\":\"c\",\"kind\":{\"type\":\"delete\"},\"diff\":\"gone\\n\"},"
            + "{\"path\":\"d\",\"kind\":{\"type\":\"update\",\"move_path\":null}}]}}";
    var exit =
        "{\"item\":{\"type\":\"commandExecution\",\"id\":\"x\",\"command\":\"false\","
            + "\"commandActions\":[],\"status\":\"completed\",\"exitCode\":1,\"aggregatedOutput\":\"\"}}";

    wire.read(notified("item/started", mcp));
    assertEquals(
        List.of(new ChatItem.ToolDone(null, "m", null, true, false)),
        wire.read(notified("item/completed", mcp)).items());
    assertEquals(List.of(), wire.read(notified("item/completed", mcp)).items(), "ended once");
    assertEquals(List.of(), wire.read(notified("item/started", empty)).items());
    assertEquals(
        new ChatItem.ToolDone(null, "w", null, false, false),
        wire.read(notified("item/completed", empty)).items().getLast());
    assertEquals(
        new Detail.Edit(
            List.of(
                new ChatItem.Change(
                    ChatItem.ChangeKind.MOVE, "b", "a", "same\nold\n", "same\nnew\n", false, false),
                new ChatItem.Change(
                    ChatItem.ChangeKind.DELETE, "c", null, "gone\n", null, false, false),
                new ChatItem.Change(ChatItem.ChangeKind.CHANGE, "d", null, "", "", false, false))),
        ((ChatItem.Tool) wire.read(notified("item/started", moved)).items().getFirst()).detail());
    assertEquals(
        "false",
        ((ChatItem.Tool) wire.read(notified("item/started", exit)).items().getFirst()).words());
    assertEquals(
        List.of(new ChatItem.ToolDone(null, "x", "", true, false)),
        wire.read(notified("item/completed", exit)).items());
  }

  /**
   * The one rule for what has no row of its own: a compaction is the neutral notice; reasoning, a
   * plan, a sub-agent's call, an image viewed and anything unnamed are no item at all, at their
   * start, as they stream and at their end, and never a line a person cannot read.
   */
  @Test
  void whatHasNoNeutralItemIsNoRowAndACompactionIsItsNotice() {
    var wire = opened();

    assertEquals(
        List.of(new ChatItem.Compacted(null, 0, 0, false)),
        wire.read(
                notified(
                    "item/completed", "{\"item\":{\"type\":\"contextCompaction\",\"id\":\"c\"}}"))
            .items());
    for (var type :
        List.of(
            "reasoning", "plan", "collabAgentToolCall", "subAgentActivity", "imageView", "new")) {
      var item =
          "{\"item\":{\"type\":\""
              + type
              + "\",\"id\":\"i\",\"text\":\"t\",\"status\":\"failed\"}}";
      assertEquals(ChatItem.ToolKind.OTHER, chat().kind(type), type);
      assertEquals(
          HarnessChat.Heard.of(List.of()), wire.read(notified("item/started", item)), type);
      assertEquals(
          HarnessChat.Heard.of(List.of()), wire.read(notified("item/completed", item)), type);
    }
    for (var method :
        List.of(
            "item/reasoning/textDelta",
            "item/reasoning/summaryTextDelta",
            "item/plan/delta",
            "turn/plan/updated",
            "thread/compacted",
            "model/rerouted",
            "new/notice")) {
      assertEquals(
          HarnessChat.Heard.of(List.of()),
          wire.read(notified(method, "{\"itemId\":\"i\",\"delta\":\"thinking\"}")),
          method);
    }
  }

  /**
   * Its words stream: each fragment as it comes, a message's first a new paragraph, and the whole
   * message its end repeats is not said twice; a message that never streamed is said whole.
   */
  @Test
  void aMessagesWordsStreamAndAreNotSaidAgainAtItsEnd() {
    var wire = opened();
    var whole = "{\"item\":{\"type\":\"agentMessage\",\"id\":\"a\",\"text\":\"Hi there\"}}";

    assertEquals(
        List.of(
            List.of(new ChatItem.Text(null, "Hi", true, false)),
            List.of(),
            List.of(new ChatItem.Text(null, " there", false, false)),
            List.of(),
            List.of(new ChatItem.Text(null, "Hi there", true, false)),
            List.of(new ChatItem.Text(null, "B", true, false))),
        List.of(
            wire.read(notified("item/agentMessage/delta", "{\"itemId\":\"a\",\"delta\":\"Hi\"}"))
                .items(),
            wire.read(notified("item/agentMessage/delta", "{\"itemId\":\"a\",\"delta\":\"\"}"))
                .items(),
            wire.read(
                    notified("item/agentMessage/delta", "{\"itemId\":\"a\",\"delta\":\" there\"}"))
                .items(),
            wire.read(notified("item/completed", whole)).items(),
            wire.read(notified("item/completed", whole)).items(),
            wire.read(notified("item/agentMessage/delta", "{\"itemId\":\"b\",\"delta\":\"B\"}"))
                .items()));
    wire.read(notified("turn/completed", "{\"turn\":{\"status\":\"completed\"}}"));
    assertEquals(
        List.of(new ChatItem.Text(null, "B", true, false)),
        wire.read(
                notified(
                    "item/completed",
                    "{\"item\":{\"type\":\"agentMessage\",\"id\":\"b\",\"text\":\"B\"}}"))
            .items(),
        "a turn's end forgets what streamed in it");
  }

  /**
   * Recorded: a refused key is tried five times, each said as the neutral retry in the app server's
   * own count; a failure that is not tried again says nothing until its turn's end, and one whose
   * words hold no count is counted here.
   */
  @Test
  void aRequestTriedAgainIsTheNeutralRetryInCodexsOwnCount() {
    var retries =
        replay(opened(), "key-refused").items().stream()
            .filter(ChatItem.Retrying.class::isInstance)
            .map(ChatItem.Retrying.class::cast)
            .toList();
    var wire = opened();
    var plain =
        "{\"error\":{\"message\":\"Stream cut\",\"additionalDetails\":\"why\"},\"willRetry\":%s}";

    assertEquals(
        List.of(List.of(1, 5), List.of(2, 5), List.of(3, 5), List.of(4, 5), List.of(5, 5)),
        retries.stream().map(retry -> List.of(retry.attempt(), retry.attempts())).toList());
    assertTrue(retries.getFirst().error().startsWith("unexpected status 401 Unauthorized"));
    assertEquals(List.of(), wire.read(notified("error", plain.formatted("false"))).items());
    assertEquals(
        List.of(
            new ChatItem.Retrying(1, 1, 0, "why", false),
            new ChatItem.Retrying(2, 2, 0, "why", false)),
        List.of(
            wire.read(notified("error", plain.formatted("true"))).items().getFirst(),
            wire.read(notified("error", plain.formatted("true"))).items().getFirst()));
    wire.read(notified("turn/completed", "{\"turn\":{\"status\":\"completed\"}}"));
    assertEquals(
        List.of(new ChatItem.Retrying(1, 1, 0, "why", false)),
        wire.read(notified("error", plain.formatted("true"))).items(),
        "counted a turn at a time");
  }

  /** Each setting of the owner's one choice: the workspace's own sign-in taken, or a key only. */
  @Test
  void theOneSignInChoiceIsTheWorkspacesSignInOrAKeyOnly() {
    var codex = Harnesses.of("codex");
    var keyOnly = new CodexChat(codex.displayName(), codex.modes(), "CODEX_API_KEY", false);
    var either = new CodexChat(codex.displayName(), codex.modes(), "CODEX_API_KEY", true);
    var stored = new HarnessChat.Launch("full-access", null, null, null, true);

    assertEquals(CodexChat.TAKES_WORKSPACE_SIGN_IN, chat().signsInInside(), "the shipped choice");
    assertEquals(List.of(false, true), List.of(keyOnly.signsInInside(), either.signsInInside()));
    assertEquals(
        List.of(8, 8, 2),
        List.of(
            keyOnly.argv(stored).size(), either.argv(stored).size(), either.argv(fresh()).size()),
        "a stored key is handed alike under either; only the taken sign-in declares no provider");
  }

  @Test
  void aFailedTurnSaysWhatItSaysOfTheSignIn() {
    var limited = opened();
    limited.read(
        recorded("turn").stream()
            .filter(l -> l.contains("rateLimits/updated"))
            .findFirst()
            .orElseThrow());
    assertEquals(
        new ChatItem.Failed("no", new LoginOutcome.Limited("2026-12-12 00:54 UTC"), false),
        limited
            .read(
                notified(
                    "turn/completed",
                    "{\"turn\":{\"status\":\"failed\",\"error\":{\"message\":\"no\","
                        + "\"codexErrorInfo\":\"usageLimitExceeded\"}}}"))
            .items()
            .getFirst(),
        "a limit reached resets when the app server last said its limit does (recorded)");
    for (var said :
        Map.of(
                "\"usageLimitExceeded\"", new LoginOutcome.Limited(null),
                "\"unauthorized\"", new LoginOutcome.Refused(),
                "{\"responseStreamDisconnected\":{\"httpStatusCode\":401}}",
                    new LoginOutcome.Refused())
            .entrySet()) {
      var ended =
          "{\"turn\":{\"status\":\"failed\",\"error\":{\"message\":\"no\",\"codexErrorInfo\":"
              + said.getKey()
              + "}}}";
      assertEquals(
          new ChatItem.Failed("no", said.getValue(), false),
          opened().read(notified("turn/completed", ended)).items().getFirst());
    }
    var other =
        "{\"turn\":{\"status\":\"failed\",\"error\":{\"message\":\"no\",\"codexErrorInfo\":"
            + "{\"httpConnectionFailed\":{\"httpStatusCode\":503}}}}}";
    assertEquals(
        new ChatItem.Failed("no", null, false),
        opened().read(notified("turn/completed", other)).items().getFirst());
  }
}
