/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ProjectStore;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Installs both {@code claude-code} and {@code codex} in {@link ChatBench}'s {@code acme} project
 * and scripts Codex app-server handshakes and wire notifications for {@link ThreadTurnsModelTest}.
 */
final class CodexModelHarness {

  private static final class CodexState {
    volatile String threadId;
    volatile String turnId;
    final CountDownLatch ready = new CountDownLatch(1);

    CodexState(String threadId) {
      this.threadId = threadId;
    }
  }

  private final AtomicLong seq = new AtomicLong();
  private final ConcurrentHashMap<FakeAgentProcess.Fake, CodexState> states =
      new ConcurrentHashMap<>();

  /** Installs both Claude Code and Codex in {@code acme} and stores Sam's Codex API key. */
  static void install(ChatBench chat) {
    Acting.system(
        () ->
            new ProjectStore(chat.db)
                .upsert(
                    TestDefinitions.yaml(
                        "name: acme\nagent:\n  type: claude-code\n"
                            + "  install: [claude-code, codex]\n")));
    chat.fdes
        .logins()
        .store(chat.samId, Harnesses.of("codex"), "work", "api-key", "fake-codex-key");
  }

  /**
   * Scripts every future process started on {@code chat}; Codex processes answer RPC handshakes.
   */
  void attachTo(ChatBench chat) {
    chat.processes.onStart(
        fake -> {
          var started = chat.processes.starts.getLast();
          if (!started.command().isEmpty() && "codex".equals(started.command().getFirst())) {
            var state = new CodexState(nextId("01a243b2-250c-7d90-9f84-"));
            states.put(fake, state);
            fake.onClose(
                () -> {
                  fake.exitsIfRunning();
                  state.ready.countDown();
                });
            fake.onWrite(line -> answer(fake, state, YamlUtil.parseJsonLine(line, 1 << 20)));
          } else {
            fake.onClose(fake::exitsIfRunning);
          }
        });
  }

  /**
   * Waits for a newly started Codex process to complete its handshake and emit {@code
   * turn/started}.
   */
  void awaitReady(FakeAgentProcess.Fake fake, FakeContainer container) {
    var state = states.get(fake);
    if (state == null || fake.stdinClosed() || !container.alive(fake.runId)) {
      return;
    }
    try {
      assertTrue(
          state.ready.await(ChatBench.PATIENCE.toSeconds(), TimeUnit.SECONDS),
          "Codex fake never received turn/start for run " + fake.runId);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new AssertionError("Interrupted waiting for Codex turn/start", interrupted);
    }
  }

  String textLine(int counter) {
    return notified(
        "item/agentMessage/delta",
        "{\"itemId\":\"msg-" + counter + "\",\"delta\":\"Codex reply.\"}");
  }

  String[] toolLines(int counter) {
    var cmd =
        "{\"type\":\"commandExecution\",\"id\":\"exec-"
            + counter
            + "\",\"command\":\"/bin/bash -lc 'echo hi'\","
            + "\"commandActions\":[{\"type\":\"unknown\",\"command\":\"echo hi\"}],"
            + "\"status\":\"%s\",\"aggregatedOutput\":%s,\"exitCode\":%s}";
    return new String[] {
      notified("item/started", "{\"item\":" + cmd.formatted("inProgress", "null", "null") + "}"),
      notified("item/completed", "{\"item\":" + cmd.formatted("completed", "\"hi\\n\"", "0") + "}")
    };
  }

  String endLine(FakeAgentProcess.Fake fake) {
    var state = states.get(fake);
    return notified(
        "turn/completed",
        "{\"threadId\":\""
            + state.threadId
            + "\",\"turn\":{\"id\":\""
            + state.turnId
            + "\",\"status\":\"completed\",\"error\":null,\"durationMs\":40}}");
  }

  void clear() {
    states.clear();
  }

  @SuppressWarnings("unchecked")
  private void answer(FakeAgentProcess.Fake fake, CodexState state, Map<String, Object> asked) {
    var id = asked.get("id");
    var method = String.valueOf(asked.get("method"));
    switch (method) {
      case "initialize" -> fake.says(response(id, "{\"userAgent\":\"sail/0.163.0\"}"));
      case "model/list" ->
          fake.says(
              response(
                  id,
                  "{\"data\":[{\"id\":\"gpt-6-astra\",\"displayName\":\"GPT-6 Astra\","
                      + "\"description\":\"Frontier\",\"hidden\":false,\"isDefault\":true}],"
                      + "\"nextCursor\":null}"));
      case "thread/start", "thread/resume" -> {
        var params = (Map<String, Object>) asked.get("params");
        if (params != null && params.get("threadId") instanceof String resumed) {
          state.threadId = resumed;
        }
        fake.says(
            response(
                id,
                "{\"thread\":{\"id\":\""
                    + state.threadId
                    + "\",\"modelProvider\":\"openai\",\"model\":\"gpt-6-astra\"}}"));
      }
      case "turn/start" -> {
        var turnId = nextId("01a243b2-255d-7c23-928d-");
        state.turnId = turnId;
        fake.says(
            response(id, "{\"turn\":{\"id\":\"" + turnId + "\",\"status\":\"inProgress\"}}"),
            notified(
                "turn/started",
                "{\"threadId\":\"" + state.threadId + "\",\"turn\":{\"id\":\"" + turnId + "\"}}"));
        state.ready.countDown();
      }
      default -> {}
    }
  }

  private String nextId(String prefix) {
    return prefix + String.format("%012x", seq.incrementAndGet());
  }

  private static String response(Object id, String result) {
    return "{\"id\":\"" + id + "\",\"result\":" + result + "}";
  }

  private static String notified(String method, String params) {
    return "{\"method\":\"" + method + "\",\"params\":" + params + "}";
  }
}
