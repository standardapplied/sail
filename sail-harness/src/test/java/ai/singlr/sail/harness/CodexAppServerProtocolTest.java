/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.CodexAppServerProtocol.ApprovalRequest;
import ai.singlr.sail.harness.CodexAppServerProtocol.Event;
import ai.singlr.sail.harness.CodexAppServerProtocol.Inbound;
import ai.singlr.sail.harness.CodexAppServerProtocol.ItemKind;
import java.io.StringReader;
import java.util.Map;
import org.junit.jupiter.api.Test;

class CodexAppServerProtocolTest {

  @Test
  void outboundRequestsFollowJsonRpc20Shape() {
    var init = YamlUtil.parseMap(CodexAppServerProtocol.initializeRequest("1", "sail", "1.0"));
    assertEquals("2.0", init.get("jsonrpc"));
    assertEquals("1", init.get("id"));
    assertEquals("initialize", init.get("method"));

    var initialized = YamlUtil.parseMap(CodexAppServerProtocol.initializedNotification());
    assertEquals("2.0", initialized.get("jsonrpc"));
    assertEquals("initialized", initialized.get("method"));
    assertNull(initialized.get("id"));

    var started =
        YamlUtil.parseMap(
            CodexAppServerProtocol.threadStartRequest("2", Map.of("approvalPolicy", "on-request")));
    assertEquals("thread/start", started.get("method"));
    assertEquals(
        "on-request", CodexAppServerProtocol.map(started.get("params")).get("approvalPolicy"));

    var resumed =
        YamlUtil.parseMap(
            CodexAppServerProtocol.threadResumeRequest("3", "th-42", Map.of("excludeTurns", true)));
    assertEquals("thread/resume", resumed.get("method"));
    assertEquals("th-42", CodexAppServerProtocol.map(resumed.get("params")).get("threadId"));

    var turn =
        YamlUtil.parseMap(
            CodexAppServerProtocol.turnStartRequest(
                "4", "th-42", CodexAppServerProtocol.textInput("hi"), Map.of("model", "gpt-5")));
    assertEquals("turn/start", turn.get("method"));
    assertEquals("gpt-5", CodexAppServerProtocol.map(turn.get("params")).get("model"));

    var steer =
        YamlUtil.parseMap(
            CodexAppServerProtocol.turnSteerRequest(
                "5", "th-42", "turn-9", CodexAppServerProtocol.textInput("focus on tests")));
    assertEquals("turn/steer", steer.get("method"));
    var steerParams = CodexAppServerProtocol.map(steer.get("params"));
    assertEquals("th-42", steerParams.get("threadId"));
    assertEquals("turn-9", steerParams.get("expectedTurnId"));

    var interrupt =
        YamlUtil.parseMap(CodexAppServerProtocol.turnInterruptRequest("6", "th-42", "turn-9"));
    assertEquals("turn/interrupt", interrupt.get("method"));
    assertEquals("turn-9", CodexAppServerProtocol.map(interrupt.get("params")).get("turnId"));

    var approval = YamlUtil.parseMap(CodexAppServerProtocol.approvalResponse(7, "accept"));
    assertEquals(7, approval.get("id"));
    assertEquals("accept", CodexAppServerProtocol.map(approval.get("result")).get("decision"));

    var input =
        YamlUtil.parseMap(
            CodexAppServerProtocol.userInputResponse("req-2", Map.of("confirm", "yes")));
    assertEquals("req-2", input.get("id"));
    assertEquals(
        Map.of("confirm", "yes"), CodexAppServerProtocol.map(input.get("result")).get("answers"));

    var err =
        YamlUtil.parseMap(
            CodexAppServerProtocol.errorResponse(
                9, CodexAppServerProtocol.METHOD_NOT_FOUND, "nope"));
    assertEquals(-32601, CodexAppServerProtocol.map(err.get("error")).get("code"));
  }

  @Test
  void inboundDeltasLifecycleAndTurnEventsAreClassified() {
    var deltaCases =
        Map.of(
            "item/agentMessage/delta", ItemKind.AGENT_MESSAGE,
            "item/reasoning/textDelta", ItemKind.REASONING,
            "item/commandExecution/outputDelta", ItemKind.COMMAND_EXECUTION,
            "item/fileChange/delta", ItemKind.FILE_CHANGE,
            "item/mcpToolCall/progress", ItemKind.MCP_TOOL_CALL);
    for (var entry : deltaCases.entrySet()) {
      var line =
          "{\"method\":\""
              + entry.getKey()
              + "\",\"params\":{\"itemId\":\"it-1\",\"delta\":\"chunk\"}}";
      var note =
          assertInstanceOf(
              Inbound.Notification.class, CodexAppServerProtocol.parseLine(line, 4096));
      var delta = assertInstanceOf(Event.ItemDelta.class, note.event());
      assertEquals(entry.getValue(), delta.kind(), entry.getKey());
      assertEquals("it-1", delta.itemId());
      assertEquals("chunk", delta.delta());
    }

    var started =
        assertInstanceOf(
            Inbound.Notification.class,
            CodexAppServerProtocol.parseLine(
                "{\"method\":\"turn/started\",\"params\":{\"threadId\":\"th-1\",\"turn\":{\"id\":\"tu-1\"}}}",
                4096));
    assertEquals(new Event.TurnStarted("th-1", "tu-1"), started.event());

    var completed =
        assertInstanceOf(
            Inbound.Notification.class,
            CodexAppServerProtocol.parseLine(
                "{\"method\":\"turn/completed\",\"params\":{\"threadId\":\"th-1\","
                    + "\"turn\":{\"id\":\"tu-1\",\"status\":\"failed\",\"error\":{\"message\":\"boom\"}}}}",
                4096));
    var done = assertInstanceOf(Event.TurnCompleted.class, completed.event());
    assertEquals("failed", done.status());
    assertEquals("boom", done.errorMessage());

    var lifecycle =
        assertInstanceOf(
            Inbound.Notification.class,
            CodexAppServerProtocol.parseLine(
                "{\"method\":\"item/started\",\"params\":{\"item\":{\"type\":\"commandExecution\",\"id\":\"c1\"}}}",
                4096));
    var itemEvent = assertInstanceOf(Event.ItemLifecycle.class, lifecycle.event());
    assertEquals(ItemKind.COMMAND_EXECUTION, itemEvent.kind());
    assertEquals("c1", itemEvent.itemId());
  }

  @Test
  void inboundServerRequestsAndResponsesAreClassified() {
    var cmdReq =
        assertInstanceOf(
            Inbound.ServerRequest.class,
            CodexAppServerProtocol.parseLine(
                "{\"id\":42,\"method\":\"item/commandExecution/requestApproval\","
                    + "\"params\":{\"itemId\":\"c1\",\"command\":\"git status\",\"cwd\":\"/repo\"}}",
                4096));
    var cmdApproval = assertInstanceOf(ApprovalRequest.CommandExecution.class, cmdReq.approval());
    assertEquals(42, cmdApproval.requestId());
    assertEquals("git status", cmdApproval.command());
    assertEquals("/repo", cmdApproval.cwd());

    var fileReq =
        assertInstanceOf(
            Inbound.ServerRequest.class,
            CodexAppServerProtocol.parseLine(
                "{\"id\":\"f-1\",\"method\":\"item/fileChange/requestApproval\","
                    + "\"params\":{\"itemId\":\"fc1\",\"changes\":[{\"path\":\"a.java\"}]}}",
                4096));
    var fileApproval = assertInstanceOf(ApprovalRequest.FileChange.class, fileReq.approval());
    assertEquals("f-1", fileApproval.requestId());
    assertEquals(1, fileApproval.changes().size());

    var inputReq =
        assertInstanceOf(
            Inbound.ServerRequest.class,
            CodexAppServerProtocol.parseLine(
                "{\"id\":\"u-1\",\"method\":\"item/tool/requestUserInput\","
                    + "\"params\":{\"itemId\":\"ui1\",\"prompt\":\"Proceed?\",\"questions\":[{\"id\":\"q1\"}]}}",
                4096));
    var userInput = assertInstanceOf(ApprovalRequest.UserInput.class, inputReq.approval());
    assertEquals("Proceed?", userInput.prompt());
    assertEquals(1, userInput.questions().size());

    var okResp =
        assertInstanceOf(
            Inbound.Response.class,
            CodexAppServerProtocol.parseLine("{\"id\":\"1\",\"result\":{\"ok\":true}}", 4096));
    assertFalse(okResp.isError());
    assertEquals(Boolean.TRUE, okResp.result().get("ok"));

    var errResp =
        assertInstanceOf(
            Inbound.Response.class,
            CodexAppServerProtocol.parseLine(
                "{\"id\":\"2\",\"error\":{\"code\":-32602,\"message\":\"bad params\"}}", 4096));
    assertTrue(errResp.isError());
    assertEquals(-32602, errResp.error().code());
    assertEquals("bad params", errResp.error().message());

    var nullIdErr =
        assertInstanceOf(
            Inbound.Response.class,
            CodexAppServerProtocol.parseLine(
                "{\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}", 4096));
    assertNull(nullIdErr.id());
    assertTrue(nullIdErr.isError());
    assertEquals(-32700, nullIdErr.error().code());
    assertEquals("Parse error", nullIdErr.error().message());

    var scalarErr =
        assertInstanceOf(
            Inbound.Response.class,
            CodexAppServerProtocol.parseLine("{\"id\":\"3\",\"error\":\"boom\"}", 4096));
    assertTrue(scalarErr.isError());
    assertEquals("boom", scalarErr.error().message());

    assertThrows(
        IllegalArgumentException.class,
        () -> CodexAppServerProtocol.parseLine("{\"id\":\"4\"}", 4096));
  }

  @Test
  void boundedLineReaderEnforcesCapIncludingCarriageReturnsAndRecoversAlignment() throws Exception {
    try (var reader =
        new BoundedLineReader(
            new StringReader("short\n" + "x".repeat(25) + "\n" + "\r".repeat(20) + "\nafter\r\n"),
            10)) {
      assertEquals("short", reader.readLine());
      assertThrows(BoundedLineReader.LineTooLongException.class, reader::readLine);
      assertThrows(BoundedLineReader.LineTooLongException.class, reader::readLine);
      assertEquals("after", reader.readLine());
      assertNull(reader.readLine());
    }
    assertThrows(
        IllegalArgumentException.class,
        () -> CodexAppServerProtocol.parseLine("{\"a\":\"" + "z".repeat(100) + "\"}", 32));
  }
}
