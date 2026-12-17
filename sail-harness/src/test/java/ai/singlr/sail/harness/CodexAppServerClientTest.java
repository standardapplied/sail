/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.harness.CodexAppServerProtocol.ApprovalRequest;
import ai.singlr.sail.harness.CodexAppServerProtocol.Event;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound;
import ai.singlr.sail.harness.CodexAppServerProtocol.ItemKind;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

@Timeout(value = 30, unit = TimeUnit.SECONDS)
class CodexAppServerClientTest {

  @TempDir Path dir;

  private Path writeMockServer() throws IOException {
    var script = dir.resolve("mock_codex_app_server.py");
    Files.writeString(
        script,
        """
        import json, os, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            msg = json.loads(raw)
            method = msg.get("method")
            req_id = msg.get("id")
            params = msg.get("params", {})

            if method == "initialize":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "userAgent": "mock-codex/1.0",
                        "env": {
                            "OPENAI_API_KEY": os.environ.get("OPENAI_API_KEY"),
                            "CODEX_API_KEY": os.environ.get("CODEX_API_KEY"),
                            "ANTHROPIC_API_KEY": os.environ.get("ANTHROPIC_API_KEY"),
                            "ANTHROPIC_AUTH_TOKEN": os.environ.get("ANTHROPIC_AUTH_TOKEN"),
                        },
                    },
                })
            elif method == "initialized":
                continue
            elif method == "thread/start":
                if params.get("die"):
                    sys.exit(2)
                if params.get("hang"):
                    send({"method": "custom/hanging", "params": {}})
                    continue
                send({"jsonrpc": "2.0", "id": req_id, "result": {"thread": {"id": "th-100"}}})
            elif method == "thread/resume":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"thread": {"id": params["threadId"], "resumed": True}},
                })
            elif method == "turn/start":
                text = params["input"][0]["text"]
                send({"jsonrpc": "2.0", "id": req_id, "result": {"turn": {"id": "turn-1"}}})
                send({"method": "turn/started", "params": {"threadId": params["threadId"], "turn": {"id": "turn-1"}}})
                if text == "oversize":
                    sys.stdout.write('{"method":"item/agentMessage/delta","params":{"itemId":"x","delta":"' + ('A' * 500) + '"}}\\n')
                    sys.stdout.flush()
                    send({"method": "turn/completed", "params": {"threadId": params["threadId"], "turn": {"id": "turn-1", "status": "completed"}}})
                elif text == "unhandled-and-parse-error":
                    send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
                    send({"jsonrpc": "2.0", "id": 77, "method": "item/commandExecution/requestApproval", "params": {"itemId": "c77", "command": "ls"}})
                elif text == "throw-then-complete":
                    send({"method": "item/agentMessage/delta", "params": {"itemId": "m1", "delta": "trigger-throw"}})
                    send({"method": "turn/completed", "params": {"threadId": params["threadId"], "turn": {"id": "turn-1", "status": "completed"}}})
                else:
                    send({"method": "item/reasoning/textDelta", "params": {"itemId": "r1", "delta": "thinking"}})
                    send({"method": "item/agentMessage/delta", "params": {"itemId": "m1", "delta": "hello"}})
                    send({
                        "jsonrpc": "2.0",
                        "id": 9001,
                        "method": "item/commandExecution/requestApproval",
                        "params": {"itemId": "cmd-1", "command": "mvn test", "cwd": "/work"},
                    })
            elif method == "turn/steer":
                send({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"steered": True, "expectedTurnId": params["expectedTurnId"]},
                })
            elif method == "turn/interrupt":
                send({"jsonrpc": "2.0", "id": req_id, "result": {"interrupted": True}})
                send({"method": "turn/completed", "params": {"threadId": params["threadId"], "turn": {"id": params["turnId"], "status": "interrupted"}}})
            elif req_id == 77:
                code = msg.get("error", {}).get("code")
                send({"method": "item/agentMessage/delta", "params": {"itemId": "c77", "delta": "err=" + str(code)}})
                send({"method": "turn/completed", "params": {"threadId": "th-100", "turn": {"id": "turn-1", "status": "completed"}}})
            elif req_id == 9001:
                decision = msg.get("result", {}).get("decision")
                send({"method": "item/commandExecution/outputDelta", "params": {"itemId": "cmd-1", "delta": "decision=" + str(decision)}})
                send({
                    "jsonrpc": "2.0",
                    "id": "ui-9002",
                    "method": "item/tool/requestUserInput",
                    "params": {"itemId": "ui-1", "prompt": "Ship?", "questions": [{"id": "q1"}]},
                })
            elif req_id == "ui-9002":
                answers = msg.get("result", {}).get("answers", {})
                send({"method": "item/mcpToolCall/progress", "params": {"itemId": "mcp-1", "delta": "ans=" + str(answers.get("q1"))}})
                send({"method": "turn/completed", "params": {"threadId": "th-100", "turn": {"id": "turn-1", "status": "completed"}}})
        """);
    return script;
  }

  private CodexAppServerClient.Options pythonOptions(
      Path script, Map<String, String> env, boolean subscriptionMode, int maxLineChars) {
    return new CodexAppServerClient.Options(
        List.of("python3", "-u", script.toString()),
        dir,
        env,
        subscriptionMode,
        maxLineChars,
        Duration.ofSeconds(10),
        Duration.ofSeconds(2));
  }

  @Test
  void fullBidirectionalLifecycleApprovalsSteerInterruptAndCleanShutdown() throws Exception {
    var script = writeMockServer();
    BlockingQueue<Inbound.Notification> notifications = new LinkedBlockingQueue<>();
    var completed = new CountDownLatch(1);
    var clientRef = new AtomicReference<CodexAppServerClient>();

    var handlers =
        new CodexAppServerClient.Handlers(
            note -> {
              notifications.add(note);
              if (note.event() instanceof Event.TurnCompleted) {
                completed.countDown();
              }
            },
            req -> {
              try {
                var c = clientRef.get();
                switch (req.approval()) {
                  case ApprovalRequest.CommandExecution cmd ->
                      c.respondApproval(cmd.requestId(), "accept");
                  case ApprovalRequest.UserInput ui ->
                      c.respondUserInput(ui.requestId(), Map.of("q1", "yes"));
                  default -> c.respondApproval(req.rawId(), "decline");
                }
              } catch (IOException e) {
                throw new RuntimeException(e);
              }
            },
            null);

    CodexAppServerClient client;
    try (var started =
        CodexAppServerClient.start(
            pythonOptions(script, Map.of(), true, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            handlers)) {
      client = started;
      clientRef.set(started);

      var init = started.initialize("sail", "1.0");
      assertFalse(init.isError());
      assertEquals("mock-codex/1.0", init.result().get("userAgent"));

      var thread = started.startThread(Map.of("approvalPolicy", "on-request"));
      assertEquals("th-100", CodexAppServerProtocol.map(thread.result().get("thread")).get("id"));

      var resumed = started.resumeThread("th-100", Map.of("excludeTurns", true));
      assertEquals(
          Boolean.TRUE, CodexAppServerProtocol.map(resumed.result().get("thread")).get("resumed"));

      var turn = started.startTurn("th-100", "run tests");
      assertEquals("turn-1", CodexAppServerProtocol.map(turn.result().get("turn")).get("id"));

      assertTrue(completed.await(5, TimeUnit.SECONDS), "turn should complete after approvals");

      var steered = started.steerTurn("th-100", "turn-1", "check edge cases");
      assertEquals("turn-1", steered.result().get("expectedTurnId"));

      var interrupted = started.interruptTurn("th-100", "turn-1");
      assertEquals(Boolean.TRUE, interrupted.result().get("interrupted"));
    }

    assertFalse(client.isAlive(), "child process must be reaped on close");
    client.close();

    var deltas =
        notifications.stream()
            .map(Inbound.Notification::event)
            .filter(Event.ItemDelta.class::isInstance)
            .map(Event.ItemDelta.class::cast)
            .toList();
    assertTrue(
        deltas.stream()
            .anyMatch(d -> d.kind() == ItemKind.REASONING && "thinking".equals(d.delta())));
    assertTrue(
        deltas.stream()
            .anyMatch(d -> d.kind() == ItemKind.AGENT_MESSAGE && "hello".equals(d.delta())));
    assertTrue(
        deltas.stream()
            .anyMatch(
                d ->
                    d.kind() == ItemKind.COMMAND_EXECUTION && "decision=accept".equals(d.delta())));
    assertTrue(
        deltas.stream()
            .anyMatch(d -> d.kind() == ItemKind.MCP_TOOL_CALL && "ans=yes".equals(d.delta())));
  }

  @Test
  void oversizeLineTriggersErrorHandlerAndStreamStaysAlive() throws Exception {
    var script = writeMockServer();
    var sawOversize = new CountDownLatch(1);
    var sawCompleted = new CountDownLatch(1);
    var errorRef = new AtomicReference<Throwable>();

    var handlers =
        new CodexAppServerClient.Handlers(
            note -> {
              if (note.event() instanceof Event.TurnCompleted) {
                sawCompleted.countDown();
              }
            },
            null,
            err -> {
              errorRef.set(err);
              sawOversize.countDown();
            });

    try (var client =
        CodexAppServerClient.start(pythonOptions(script, Map.of(), true, 256), handlers)) {
      client.initialize("sail", "1.0");
      client.startTurn("th-100", "oversize");

      assertTrue(sawOversize.await(5, TimeUnit.SECONDS));
      assertInstanceOf(BoundedLineReader.LineTooLongException.class, errorRef.get());
      assertTrue(sawCompleted.await(5, TimeUnit.SECONDS));
    }
  }

  @Test
  void subscriptionModeScrubsInheritedApiKeysWhileApiKeyModePreservesThem() throws Exception {
    var script = writeMockServer();
    var ambient =
        Map.of(
            "OPENAI_API_KEY", "sk-openai-trap",
            "CODEX_API_KEY", "sk-codex-trap",
            "ANTHROPIC_API_KEY", "sk-ant-trap",
            "ANTHROPIC_AUTH_TOKEN", "tok-trap");

    try (var client =
        CodexAppServerClient.startWithBaseEnv(
            pythonOptions(script, Map.of(), true, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            CodexAppServerClient.Handlers.NOOP,
            ambient)) {
      var env = CodexAppServerProtocol.map(client.initialize("sail", "1.0").result().get("env"));
      assertNull(env.get("OPENAI_API_KEY"));
      assertNull(env.get("CODEX_API_KEY"));
      assertNull(env.get("ANTHROPIC_API_KEY"));
      assertNull(env.get("ANTHROPIC_AUTH_TOKEN"));
    }

    try (var client =
        CodexAppServerClient.startWithBaseEnv(
            pythonOptions(script, Map.of(), false, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            CodexAppServerClient.Handlers.NOOP,
            ambient)) {
      var env = CodexAppServerProtocol.map(client.initialize("sail", "1.0").result().get("env"));
      assertEquals("sk-openai-trap", env.get("OPENAI_API_KEY"));
      assertEquals("sk-codex-trap", env.get("CODEX_API_KEY"));
      assertEquals("sk-ant-trap", env.get("ANTHROPIC_API_KEY"));
      assertEquals("tok-trap", env.get("ANTHROPIC_AUTH_TOKEN"));
    }
  }

  @Test
  void childDeathAndCloseFailInFlightRequestsImmediately() throws Exception {
    var script = writeMockServer();
    try (var dying =
        CodexAppServerClient.start(
            pythonOptions(script, Map.of(), true, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            CodexAppServerClient.Handlers.NOOP)) {
      dying.initialize("sail", "1.0");
      assertThrows(IOException.class, () -> dying.startThread(Map.of("die", true)));
      assertThrows(IOException.class, () -> dying.startThread(Map.of()));
    }

    var hanging = new CountDownLatch(1);
    var clientRef = new AtomicReference<CodexAppServerClient>();
    var handlers =
        new CodexAppServerClient.Handlers(
            note -> {
              if ("custom/hanging".equals(note.method())) {
                hanging.countDown();
              }
            },
            null,
            null);
    try (var closing =
        CodexAppServerClient.start(
            pythonOptions(script, Map.of(), true, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            handlers)) {
      clientRef.set(closing);
      closing.initialize("sail", "1.0");
      Thread.ofVirtual()
          .start(
              () -> {
                try {
                  if (hanging.await(5, TimeUnit.SECONDS)) {
                    clientRef.get().close();
                  }
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
              });
      assertThrows(IOException.class, () -> closing.startThread(Map.of("hang", true)));
    }
  }

  @Test
  void unhandledServerRequestRepliesMethodNotFoundAndNullIdErrorRoutesToOnError() throws Exception {
    var script = writeMockServer();
    var completed = new CountDownLatch(1);
    var nullIdError = new AtomicReference<Throwable>();
    var errDelta = new AtomicReference<String>();
    var handlers =
        new CodexAppServerClient.Handlers(
            note -> {
              if (note.event() instanceof Event.ItemDelta d) {
                errDelta.set(d.delta());
              }
              if (note.event() instanceof Event.TurnCompleted) {
                completed.countDown();
              }
            },
            null,
            nullIdError::set);

    try (var client =
        CodexAppServerClient.start(
            pythonOptions(script, Map.of(), true, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            handlers)) {
      client.initialize("sail", "1.0");
      client.startTurn("th-100", "unhandled-and-parse-error");
      assertTrue(completed.await(5, TimeUnit.SECONDS));
    }

    assertEquals("err=-32601", errDelta.get());
    assertNotNull(nullIdError.get());
    assertTrue(nullIdError.get().getMessage().contains("-32700"));
  }

  @Test
  void throwingHandlerAndReentrantGuardsKeepReaderAliveAndAvoidDeadlock() throws Exception {
    var script = writeMockServer();
    var completed = new CountDownLatch(1);
    var reentrantRef = new AtomicReference<Throwable>();
    var callbackErr = new AtomicReference<Throwable>();
    var clientRef = new AtomicReference<CodexAppServerClient>();
    var handlers =
        new CodexAppServerClient.Handlers(
            note -> {
              if (note.event() instanceof Event.ItemDelta d && "trigger-throw".equals(d.delta())) {
                reentrantRef.set(
                    assertThrows(
                        IllegalStateException.class, () -> clientRef.get().startThread(Map.of())));
                throw new IllegalStateException("buggy-listener");
              }
              if (note.event() instanceof Event.TurnCompleted) {
                completed.countDown();
                clientRef.get().close();
              }
            },
            null,
            err -> {
              callbackErr.set(err);
              throw new RuntimeException("onError-must-not-kill-reader");
            });

    try (var client =
        CodexAppServerClient.start(
            pythonOptions(script, Map.of(), true, CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS),
            handlers)) {
      clientRef.set(client);
      client.initialize("sail", "1.0");
      client.startTurn("th-100", "throw-then-complete");
      assertTrue(completed.await(5, TimeUnit.SECONDS));
    }

    assertInstanceOf(IllegalStateException.class, reentrantRef.get());
    assertNotNull(callbackErr.get());
    assertEquals("buggy-listener", callbackErr.get().getMessage());
  }

  @Test
  void closeForceReapsStubbornChildAfterSigIgnIsInstalled() throws Exception {
    var stubborn = dir.resolve("stubborn.py");
    Files.writeString(
        stubborn,
        """
        import json, signal, sys, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        sys.stdout.write(json.dumps({"method": "stubborn/ready", "params": {}}) + "\\n")
        sys.stdout.flush()
        while True:
            time.sleep(10)
        """);
    var ready = new CountDownLatch(1);
    var options =
        new CodexAppServerClient.Options(
            List.of("python3", "-u", stubborn.toString()),
            dir,
            Map.of(),
            true,
            CodexAppServerProtocol.DEFAULT_MAX_LINE_CHARS,
            Duration.ofSeconds(2),
            Duration.ofMillis(50));
    var handlers =
        new CodexAppServerClient.Handlers(
            note -> {
              if ("stubborn/ready".equals(note.method())) {
                ready.countDown();
              }
            },
            null,
            null);

    CodexAppServerClient closedRef;
    try (var client = CodexAppServerClient.start(options, handlers)) {
      closedRef = client;
      assertTrue(ready.await(5, TimeUnit.SECONDS), "child must install SIG_IGN before close");
      assertTrue(client.isAlive());
    }
    assertFalse(closedRef.isAlive());
    assertNotNull(CodexAppServerClient.Options.defaults(dir));

    assertThrows(
        IllegalArgumentException.class,
        () ->
            new CodexAppServerClient.Options(
                List.of("true"), dir, Map.of(), true, 1024, Duration.ZERO, Duration.ZERO));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            new CodexAppServerClient.Options(
                List.of("true"),
                dir,
                Map.of(),
                true,
                1024,
                Duration.ofSeconds(1),
                Duration.ofMillis(-1)));
  }
}
