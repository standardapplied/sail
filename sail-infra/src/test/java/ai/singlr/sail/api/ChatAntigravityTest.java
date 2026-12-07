/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * Antigravity's chat through the host, its routes and its log: a process standing in for {@code agy
 * acp} answers each line Sail writes in the shapes 1.5.25 was measured writing (the recordings
 * themselves are read in {@code AntigravityChatTest}), its session always saying agy's own mode, as
 * it does with its flag that asks nothing and without.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ChatAntigravityTest {

  private static final String SESSION = "598b7c53-6fc1-4ef7-bbe4-c00b568ade89";

  @TempDir Path dir;
  private ChatBench bench;
  private final Semaphore turnsEnded = new Semaphore(0);

  @BeforeEach
  void setUp() {
    bench = new ChatBench(dir);
    Acting.system(
        () -> {
          new ProjectStore(bench.db)
              .upsert(
                  TestDefinitions.yaml(
                      "name: acme\n"
                          + "agent:\n"
                          + "  type: claude-code\n"
                          + "  install: [claude-code, antigravity]\n"));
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
      case "initialize" -> fake.says(response(id, "{\"protocolVersion\":1}"));
      case "session/new", "session/resume" ->
          fake.says(
              response(
                  id,
                  "{\"sessionId\":\"" + SESSION + "\",\"modes\":{\"currentModeId\":\"default\"}}"));
      case "session/set_mode" ->
          fake.says(
              response(id, "{}"),
              "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\""
                  + SESSION
                  + "\",\"update\":{\"sessionUpdate\":\"current_mode_update\",\"currentModeId\":\""
                  + ((Map<?, ?>) asked.get("params")).get("modeId")
                  + "\"}}}");
      case "session/prompt" -> {
        fake.says(response(id, "{\"stopReason\":\"end_turn\"}"));
        turnsEnded.release();
      }
      default -> {}
    }
  }

  private static String response(Object id, String result) {
    return "{\"jsonrpc\":\"2.0\",\"id\":\"" + id + "\",\"result\":" + result + "}";
  }

  /** Sends {@code text} and waits for its turn's end, read by the process that ran it. */
  private FakeAgentProcess.Fake turn(String session, String text) throws InterruptedException {
    bench.send(session, text);
    assertTrue(turnsEnded.tryAcquire(20, TimeUnit.SECONDS), "the turn never ended");
    var fake = bench.processes.latest();
    fake.settle();
    return fake;
  }

  /** Puts {@code session} in {@code mode}, which ends {@code fake}, and sees its end out. */
  private void relaunched(String session, String mode, FakeAgentProcess.Fake fake) {
    as("sam", () -> bench.host.answers().mode(session, Map.of("mode", mode)));
    fake.awaitStdinClosed();
    ChatBench.over(fake);
  }

  private static List<Object> methods(FakeAgentProcess.Fake fake) {
    return fake.written.stream()
        .map(line -> YamlUtil.parseJsonLine(line, 1 << 20).get("method"))
        .toList();
  }

  /**
   * Its flag that asks nothing is set only as agy starts, so a change to it or from it is asked of
   * no process: the one that holds the chat is ended between turns, and the next message resumes
   * the session in a process launched in the mode chosen, said in the flag's name while it holds.
   */
  @Test
  void aChangeAcrossItsFlagEndsTheProcessAndTheNextMessageResumesInIt() throws Exception {
    var session =
        as("sam", () -> bench.host.open("acme", "try", "antigravity", "default", null, true, true))
            .session();
    var asking = turn(session, "Hello");

    relaunched(session, "skip-permissions", asking);
    var skipping = turn(session, "Again");
    var said = bench.store.find(session).orElseThrow().mode();
    relaunched(session, "plan", skipping);
    var planning = turn(session, "Plan it");

    assertEquals(
        List.of("initialize", "session/new", "session/prompt"),
        methods(asking),
        "no line asked the change of the process it ended");
    assertEquals(
        List.of(
            List.of("agy", "acp"),
            List.of("agy", "acp", "--dangerously-skip-permissions"),
            List.of("agy", "acp")),
        bench.processes.starts.stream().map(FakeAgentProcess.Started::command).toList());
    assertEquals(List.of("initialize", "session/resume", "session/prompt"), methods(skipping));
    assertEquals("skip-permissions", said);
    assertEquals(
        List.of("initialize", "session/resume", "session/set_mode", "session/prompt"),
        methods(planning));
    assertEquals(
        List.of(false, false),
        bench.items(session).stream()
            .filter(item -> "mode_set".equals(item.get("type")))
            .map(item -> item.containsKey("request"))
            .toList(),
        "each logged as kept for the next process, asked of none");
    assertEquals("plan", bench.store.find(session).orElseThrow().mode());
  }
}
