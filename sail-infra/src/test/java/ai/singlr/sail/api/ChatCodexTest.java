/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.function.BiConsumer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * Codex's chat through the host, its routes and its log, as Claude Code's goes: a process standing
 * in for {@code codex app-server} answers each line Sail writes in the shapes 0.163.0 was recorded
 * writing (the recordings themselves are read in {@code CodexChatTest}). It starts, runs a turn
 * whose words stream, is stopped, is started again resuming its thread, and dies mid-turn.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ChatCodexTest {

  private static final String THREAD = "01a243b2-250c-7d90-9f84-6da3cbf7d01e";
  private static final String TURN = "01a243b2-255d-7c23-928d-18b0205f9eb6";
  private static final String STARTED =
      notified(
          "turn/started", "{\"threadId\":\"" + THREAD + "\",\"turn\":{\"id\":\"" + TURN + "\"}}");

  @TempDir Path dir;
  private ChatBench bench;

  /** How the app server standing in answers a turn's start, asked as the id it is handed. */
  private volatile BiConsumer<FakeAgentProcess.Fake, Object> turn = this::wholeTurn;

  private final Semaphore turnsEnded = new Semaphore(0);
  private final Semaphore turnsNamed = new Semaphore(0);

  /**
   * One permit a process: it answers its opening only once the message that started it is logged.
   */
  private final Semaphore mayOpen = new Semaphore(0);

  @BeforeEach
  void setUp() {
    bench = new ChatBench(dir);
    Acting.system(
        () -> {
          new ProjectStore(bench.db)
              .upsert(
                  TestDefinitions.yaml(
                      "name: acme\nagent:\n  type: claude-code\n  install: [claude-code, codex]\n"));
        });
    bench.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          fake.onWrite(line -> answer(fake, YamlUtil.parseJsonLine(line, 1 << 20)));
        });
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  private void answer(FakeAgentProcess.Fake fake, Map<String, Object> asked) {
    var id = asked.get("id");
    switch (String.valueOf(asked.get("method"))) {
      case "initialize" ->
          Thread.ofVirtual()
              .start(
                  () -> {
                    mayOpen.acquireUninterruptibly();
                    fake.says(response(id, "{\"userAgent\":\"sail/0.163.0\"}"));
                  });
      case "model/list" ->
          fake.says(
              response(
                  id,
                  "{\"data\":[{\"id\":\"gpt-6-astra\",\"displayName\":\"GPT-6 Astra\","
                      + "\"description\":\"Frontier\",\"hidden\":false,\"isDefault\":true}],"
                      + "\"nextCursor\":null}"));
      case "thread/start", "thread/resume" ->
          fake.says(
              response(
                  id,
                  "{\"thread\":{\"id\":\""
                      + THREAD
                      + "\",\"modelProvider\":\"openai\",\"model\":\"gpt-6-astra\"}}"));
      case "turn/start" -> turn.accept(fake, id);
      case "turn/interrupt" -> {
        fake.says(response(id, "{}"), ended("interrupted"));
        turnsEnded.release();
      }
      default -> {}
    }
  }

  /** A turn as recorded: named, started, its words in fragments, a command, its end. */
  private void wholeTurn(FakeAgentProcess.Fake fake, Object id) {
    var command =
        "{\"type\":\"commandExecution\",\"id\":\"exec-1\",\"command\":\"/bin/bash -lc 'echo hi'\","
            + "\"commandActions\":[{\"type\":\"unknown\",\"command\":\"echo hi\"}],\"status\":\"%s\","
            + "\"aggregatedOutput\":%s,\"exitCode\":%s}";
    fake.says(
        response(id, "{\"turn\":{\"id\":\"" + TURN + "\",\"status\":\"inProgress\"}}"),
        STARTED,
        notified("item/agentMessage/delta", "{\"itemId\":\"msg-1\",\"delta\":\"Run\"}"),
        notified("item/agentMessage/delta", "{\"itemId\":\"msg-1\",\"delta\":\"ning.\"}"),
        notified(
            "item/completed",
            "{\"item\":{\"type\":\"agentMessage\",\"id\":\"msg-1\",\"text\":\"Running.\"}}"),
        notified(
            "item/started", "{\"item\":" + command.formatted("inProgress", "null", "null") + "}"),
        notified(
            "item/completed",
            "{\"item\":" + command.formatted("completed", "\"hi\\n\"", "0") + "}"),
        notified(
            "thread/tokenUsage/updated",
            "{\"tokenUsage\":{\"last\":{\"inputTokens\":120,\"outputTokens\":7}}}"),
        ended("completed"));
    turnsEnded.release();
  }

  /** A turn the app server names and no more, until a test says more of it. */
  private void namedOnly(FakeAgentProcess.Fake fake, Object id) {
    fake.says(response(id, "{\"turn\":{\"id\":\"" + TURN + "\",\"status\":\"inProgress\"}}"));
    turnsNamed.release();
  }

  private static String response(Object id, String result) {
    return "{\"id\":\"" + id + "\",\"result\":" + result + "}";
  }

  private static String notified(String method, String params) {
    return "{\"method\":\"" + method + "\",\"params\":" + params + "}";
  }

  private static String ended(String status) {
    return notified(
        "turn/completed",
        "{\"threadId\":\""
            + THREAD
            + "\",\"turn\":{\"id\":\""
            + TURN
            + "\",\"status\":\""
            + status
            + "\",\"error\":null,\"durationMs\":40}}");
  }

  /** Sam's Codex chat in his workspace, on the sign-in made there. */
  private String samsCodexChat() {
    return as("sam", () -> bench.host.open("acme", "try", "codex", "full-access", null, true, true))
        .session();
  }

  /** Sends {@code text}, which starts a process, and lets that process open once it is logged. */
  private void starting(String session, String text) {
    bench.send(session, text);
    mayOpen.release();
  }

  private void await(Semaphore reached, String otherwise) throws InterruptedException {
    assertTrue(reached.tryAcquire(20, TimeUnit.SECONDS), otherwise);
    bench.processes.latest().settle();
  }

  /** The method of each line Sail wrote {@code fake}, in order. */
  private static List<Object> methods(FakeAgentProcess.Fake fake) {
    return fake.written.stream()
        .map(line -> YamlUtil.parseJsonLine(line, 1 << 20).get("method"))
        .toList();
  }

  @Test
  void aTurnStartsTheAppServerStreamsItsWordsRunsItsCommandAndEnds() throws Exception {
    var session = samsCodexChat();

    starting(session, "run echo hi");
    await(turnsEnded, "the turn never ended");

    var fake = bench.processes.latest();
    assertEquals(List.of("codex", "app-server"), bench.processes.starts.getFirst().command());
    assertEquals(
        List.of("initialize", "initialized", "model/list", "thread/start", "turn/start"),
        methods(fake),
        "opened, then the thread, and the message held for it handed once it is named");
    assertEquals(
        List.of("message", "models", "session", "text", "tool", "tool_done", "turn_ended"),
        bench.kinds(session));
    var items = bench.items(session);
    assertEquals(
        List.of("Running.", "echo hi", "hi\n"),
        List.of(items.get(3).get("text"), items.get(4).get("words"), items.get(5).get("output")),
        "its fragments are one text, said once though its end repeats it whole");
    assertEquals("120 7", items.get(6).get("tokens_in") + " " + items.get(6).get("tokens_out"));
    assertEquals(THREAD, bench.store.find(session).orElseThrow().conversation());
    assertFalse(bench.store.find(session).orElseThrow().turnOpen());
  }

  /**
   * A stop pressed before the app server says the turn started writes it nothing, since it was
   * recorded refusing that stop and running on; the stop reaches it, naming the turn, as soon as it
   * says so.
   */
  @Test
  void aStopBeforeTheTurnStartedReachesCodexOnceItHas() throws Exception {
    turn = this::namedOnly;
    var session = samsCodexChat();
    starting(session, "run sleep 60");
    await(turnsNamed, "the turn was never named");
    var fake = bench.processes.latest();

    as("sam", () -> bench.host.answers().interrupt(session));
    fake.settle();
    assertEquals("turn/start", methods(fake).getLast(), "nothing is written of a stop yet");

    fake.says(STARTED);
    await(turnsEnded, "the stop never reached the app server");

    var stop = YamlUtil.parseJsonLine(fake.written.getLast(), 1 << 20);
    assertEquals(
        List.of("turn/interrupt", Map.of("threadId", THREAD, "turnId", TURN)),
        List.of(stop.get("method"), stop.get("params")));
    assertEquals(
        List.of("message", "models", "session", "interrupted", "turn_ended"), bench.kinds(session));
    turn = this::wholeTurn;
    bench.send(session, "and now?");
    await(turnsEnded, "the next turn never ended");
    assertEquals("turn_ended", bench.kinds(session).getLast(), "the process takes the next turn");
    assertEquals(1, bench.processes.starts.size());
  }

  /**
   * A mode change in a chat of one mode writes the app server nothing, and a process started after
   * the first ended resumes the thread it named, on a stored key through the provider its launch
   * declares.
   */
  @Test
  void aModeChangeWritesNothingAndTheNextProcessResumesTheThreadOnAStoredKey() throws Exception {
    bench.fdes.logins().store(bench.samId, Harnesses.of("codex"), "work", "api-key", "fake-key");
    var session =
        as("sam", () -> bench.host.open("acme", "try", "codex", "full-access", null, false, true))
            .session();
    starting(session, "run echo hi");
    await(turnsEnded, "the turn never ended");
    var first = bench.processes.latest();
    var written = first.written.size();

    as("sam", () -> bench.host.answers().mode(session, Map.of("mode", "full-access")));
    first.settle();
    assertEquals(written, first.written.size(), "a mode change is no line to Codex");

    first.exits(0);
    ChatBench.over(first);
    starting(session, "which file?");
    await(turnsEnded, "the resumed turn never ended");

    var second = bench.processes.latest();
    var argv = bench.processes.starts.getLast().command();
    assertEquals(List.of("codex", "app-server", "-c"), argv.subList(0, 3));
    assertTrue(argv.get(3).startsWith("model_provider=sail_"), "a provider of this launch");
    assertTrue(argv.get(5).contains("env_key=\"CODEX_API_KEY\""), "the key by its variable alone");
    assertFalse(String.join(" ", argv).contains("fake-key"), "never the key itself");
    var resume = YamlUtil.parseJsonLine(second.written.get(3), 1 << 20);
    assertEquals("thread/resume", resume.get("method"));
    var params = (Map<?, ?>) resume.get("params");
    assertEquals(
        List.of(THREAD, true, argv.get(3).substring("model_provider=".length())),
        List.of(params.get("threadId"), params.get("excludeTurns"), params.get("modelProvider")));
    assertEquals("turn_ended", bench.kinds(session).getLast());
  }

  /** A process that dies mid-turn has its turn cut, said why, and the next message resumes it. */
  @Test
  void aProcessThatDiesMidTurnIsSaidItsTurnCutAndTheNextMessageResumesItsThread() throws Exception {
    turn =
        (fake, id) -> {
          fake.says(
              response(id, "{\"turn\":{\"id\":\"" + TURN + "\",\"status\":\"inProgress\"}}"),
              STARTED,
              notified(
                  "item/started",
                  "{\"item\":{\"type\":\"commandExecution\",\"id\":\"exec-1\","
                      + "\"command\":\"sleep 60\",\"commandActions\":[],\"status\":\"inProgress\"}}"));
          turnsNamed.release();
        };
    var session = samsCodexChat();
    starting(session, "run sleep 60");
    await(turnsNamed, "the turn never began");
    var fake = bench.processes.latest();

    fake.exits(1);
    ChatBench.over(fake);

    var items = bench.items(session);
    assertEquals(
        List.of("message", "models", "session", "tool", "told", "tool_done", "interrupted"),
        items.stream().map(item -> item.get("type")).toList());
    assertEquals(
        "Codex CLI's process ended before its turn did (exit code 1); your next message starts it"
            + " again.",
        items.get(4).get("words"));
    assertFalse(bench.store.find(session).orElseThrow().turnOpen());
    turn = this::wholeTurn;
    starting(session, "again");
    await(turnsEnded, "the resumed turn never ended");
    assertEquals(
        List.of("initialize", "initialized", "model/list", "thread/resume", "turn/start"),
        methods(bench.processes.latest()));
  }
}
