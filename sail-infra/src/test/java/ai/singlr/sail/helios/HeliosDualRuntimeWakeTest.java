/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.mainloop.CompanySocketClient;
import ai.singlr.sail.mainloop.DualRuntimeWakeExecutorTestHelper;
import ai.singlr.sail.mainloop.PrecheckRunner;
import ai.singlr.sail.mainloop.SessionPreparer;
import ai.singlr.sail.mainloop.WakeExecutor;
import ai.singlr.sail.mainloop.WakeWorker;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.WakeStore;
import com.standardapplied.helios.core.common.SecretRegistry;
import com.standardapplied.helios.core.model.CloseableIterator;
import com.standardapplied.helios.core.model.FinishReason;
import com.standardapplied.helios.core.model.Message;
import com.standardapplied.helios.core.model.Model;
import com.standardapplied.helios.core.model.ModelChunk;
import com.standardapplied.helios.core.model.Response;
import com.standardapplied.helios.core.model.Role;
import com.standardapplied.helios.core.model.ToolCall;
import com.standardapplied.helios.core.tool.Tool;
import java.io.IOException;
import java.io.StringWriter;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class HeliosDualRuntimeWakeTest {

  @TempDir Path tempDir;

  @Test
  void budgetedCloakedHeliosRoutineCompletesWithZeroChatItemsAndDualRuntimeRoutesHarness()
      throws Exception {
    try (var fixture = DualRuntimeWakeExecutorTestHelper.open(tempDir)) {
      fixture.enableCompanyCloak();
      var claimedRun =
          fixture.createAndClaimBudgetedRoutine(
              "helios-brief", 50L, RoutineTypes.ApprovalPolicy.ASK_OUTBOUND);
      var sessionStore = ColdTraceSessionStore.of(fixture.traces());
      var outboundPrompts = new CopyOnWriteArrayList<String>();
      var callCounter = new AtomicInteger();

      var heliosExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      toolThenReplyModel(outboundPrompts, callCounter),
                      new SecretRegistry(),
                      true),
              (container, sockPath) ->
                  new IncusExecutionProvider(container, sockPath, (cwd, env, inner) -> inner),
              tempDir.resolve("spillover"),
              Duration.ofSeconds(15));
      var harnessHits = new AtomicInteger();
      var dual =
          new DualRuntimeWakeExecutor(
              ctx -> {
                harnessHits.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              heliosExecutor);

      var payload =
          YamlUtil.dumpJson(
              Map.of(
                  "runtime_kind",
                  "helios",
                  "model",
                  "anthropic:claude-opus-5-5",
                  "routine_id",
                  claimedRun.routine().id(),
                  "run_id",
                  claimedRun.run().id(),
                  "prompt",
                  "Review client email jane.doe@stead.ai and run a quick check."));
      var wake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.threadId(),
                  WakeStore.TriggerKind.MANUAL,
                  "helios-budgeted-1",
                  payload,
                  fixture.clock().instant(),
                  3)
              .wake();

      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), dual, "helios-w")) {
        assertTrue(worker.processOne());
      }

      assertEquals(0, harnessHits.get());
      assertEquals(
          WakeStore.WakeStatus.DONE, fixture.wakes().findById(wake.id()).orElseThrow().status());
      assertEquals(
          RoutineTypes.RunStatus.COMPLETED, fixture.routineRunStatus(claimedRun.run().id()));
      assertFalse(fixture.isTurnOpen(fixture.threadId()));
      assertTrue(
          outboundPrompts.stream().noneMatch(text -> text.contains("jane.doe@stead.ai")),
          "Cloak must redact PII before outbound model call");

      var reply =
          fixture.messagesIn(fixture.threadId()).stream()
              .filter(
                  m ->
                      m.kind() == ThreadMessages.MessageKind.TEXT
                          && "claude-code".equals(m.authorId()))
              .findFirst()
              .orElseThrow();
      assertTrue(
          reply.text().contains("jane.doe@stead.ai"),
          "Cloak must restore PII in stored reply: " + reply.text());
      assertEquals(0L, fixture.chatItemCount(), "Helios must write zero chat_items to sail.db");
      assertEquals(
          0, fixture.traces().exportRlEligible(fixture.catalog().id(), new StringWriter()));

      var harnessWake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.threadId(),
                  WakeStore.TriggerKind.MANUAL,
                  "harness-1",
                  "{\"runtime_kind\":\"harness\",\"prompt\":\"ping\"}",
                  fixture.clock().instant(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), dual, "harness-w")) {
        assertTrue(worker.processOne());
      }
      assertEquals(1, harnessHits.get());
      assertEquals(
          WakeStore.WakeStatus.DONE,
          fixture.wakes().findById(harnessWake.id()).orElseThrow().status());
    }
  }

  @Test
  void heliosWakeSuspendsOnInboxApprovalClosesTurnAndResumesOnHeliosWithApprovedKey()
      throws Exception {
    try (var fixture = DualRuntimeWakeExecutorTestHelper.open(tempDir)) {
      var claimedRun =
          fixture.createAndClaimBudgetedRoutine(
              "helios-approve", 50L, RoutineTypes.ApprovalPolicy.ASK_OUTBOUND);
      var sessionStore = ColdTraceSessionStore.of(fixture.traces());
      var hostSockRef = new AtomicReference<Path>();
      var approvalReqId = new AtomicReference<String>();
      var phase = new AtomicInteger();

      var heliosExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      approvalSuspendThenResumeModel(
                          fixture.expectedSockDir(),
                          fixture.otherThreadId(),
                          hostSockRef,
                          approvalReqId,
                          phase),
                      new SecretRegistry(),
                      true),
              (container, sockPath) ->
                  new IncusExecutionProvider(container, sockPath, (cwd, env, inner) -> inner),
              null,
              Duration.ofSeconds(15));
      var harnessHits = new AtomicInteger();
      var dual =
          new DualRuntimeWakeExecutor(
              ctx -> {
                harnessHits.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              heliosExecutor);

      var payload =
          YamlUtil.dumpJson(
              Map.of(
                  "runtime_kind",
                  "helios",
                  "model",
                  "anthropic:claude-opus-5-5",
                  "routine_id",
                  claimedRun.routine().id(),
                  "run_id",
                  claimedRun.run().id(),
                  "prompt",
                  "Post update to other thread."));
      var wake1 =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.threadId(),
                  WakeStore.TriggerKind.MANUAL,
                  "helios-approval-1",
                  payload,
                  fixture.clock().instant(),
                  3)
              .wake();

      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), dual, "approve-w1")) {
        assertTrue(worker.processOne());
      }
      assertTrue(hostSockRef.get().toString().length() <= 90);
      assertNotNull(approvalReqId.get());
      assertEquals(
          WakeStore.WakeStatus.DONE, fixture.wakes().findById(wake1.id()).orElseThrow().status());
      assertFalse(
          fixture.isTurnOpen(fixture.threadId()),
          "Suspended Helios turn must close cleanly so restart never wipes the pending ask");
      assertEquals(
          RoutineTypes.RunStatus.WAITING_APPROVAL, fixture.routineRunStatus(claimedRun.run().id()));
      assertTrue(fixture.inboxCount() > 0);

      var key = fixture.approvalKeyOf(approvalReqId.get());
      fixture.lifecycle().onAskAnswered(fixture.threadId(), key);

      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), dual, "approve-w2")) {
        assertTrue(worker.processOne(), "Answered approval must enqueue a due Helios resume wake");
      }
      assertEquals(0, harnessHits.get(), "Resumed Helios wake must stay on Helios, not harness");
      assertEquals(2, phase.get(), "Second Helios turn must have run after approval");
      assertEquals(
          RoutineTypes.RunStatus.COMPLETED, fixture.routineRunStatus(claimedRun.run().id()));
      assertTrue(
          fixture.messagesIn(fixture.otherThreadId()).stream()
              .anyMatch(m -> m.text().contains("Approved Helios update")),
          "Approved outbound post must succeed on resumed turn");
      assertEquals(0L, fixture.chatItemCount());
    }
  }

  @Test
  void silentNoopRedactsLeakedSecretsAndIgnoresUntrustedPayloadContainers() throws Exception {
    try (var fixture = DualRuntimeWakeExecutorTestHelper.open(tempDir)) {
      var sessionStore = ColdTraceSessionStore.of(fixture.traces());
      var execCalls = new AtomicInteger();

      var noopExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      fixedReplyModel("NOOP"),
                      new SecretRegistry(),
                      false),
              (c, s) -> {
                execCalls.incrementAndGet();
                return new IncusExecutionProvider(c, s, (cwd, env, inner) -> inner);
              },
              null,
              Duration.ofSeconds(10));
      var noopWake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.noComputerThreadId(),
                  WakeStore.TriggerKind.SCHEDULE,
                  "noop-untrusted-container",
                  YamlUtil.dumpJson(
                      Map.of(
                          "runtime_kind",
                          "helios",
                          "model",
                          "anthropic:claude-opus-5-5",
                          "container",
                          "victim-other-container",
                          "prompt",
                          "Check metrics",
                          "silent_on_noop",
                          true)),
                  fixture.clock().instant(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), noopExecutor, "noop-w")) {
        assertTrue(worker.processOne());
      }
      assertEquals(
          WakeStore.WakeStatus.DONE,
          fixture.wakes().findById(noopWake.id()).orElseThrow().status());
      assertEquals(0, execCalls.get(), "Untrusted payload container must never be mounted/used");
      assertTrue(
          fixture.messagesIn(fixture.noComputerThreadId()).stream()
              .noneMatch(m -> "claude-code".equals(m.authorId())));

      var secret = "sk-ant-super-secret-token-9876543210";
      var leakingExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec -> {
                var reg = new SecretRegistry();
                reg.register("anthropic_api_key", secret);
                return new HeliosModelResolver.ResolvedModel(
                    HeliosModelResolver.parse(spec),
                    throwingModel("Upstream failed with " + secret),
                    reg,
                    false);
              },
              (c, s) -> new IncusExecutionProvider(c, s, (cwd, env, inner) -> inner),
              null,
              Duration.ofSeconds(10));
      var leakWake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.noComputerThreadId(),
                  WakeStore.TriggerKind.MANUAL,
                  "leak-check-1",
                  "{\"runtime_kind\":\"helios\",\"model\":\"anthropic:claude-opus-5-5\",\"prompt\":\"hi\"}",
                  fixture.clock().instant(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), leakingExecutor, "leak-w")) {
        assertTrue(worker.processOne());
      }
      var stored = fixture.wakes().findById(leakWake.id()).orElseThrow();
      assertEquals(WakeStore.WakeStatus.DEAD_LETTER, stored.status());
      assertFalse(
          stored.lastError().contains(secret),
          "Registered secret must be redacted before writing to sail.db: " + stored.lastError());
    }
  }

  @Test
  void stoppedComputerRestartsViaContainerPreparerNeverDegradesAndBudgetCapMarksBudgetExceeded()
      throws Exception {
    try (var fixture = DualRuntimeWakeExecutorTestHelper.open(tempDir)) {
      fixture.setComputerState(fixture.threadId(), "stopped");
      var sessionStore = ColdTraceSessionStore.of(fixture.traces());
      var execContainers = new CopyOnWriteArrayList<String>();
      var modelHits = new AtomicInteger();

      var heliosExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      fixedReplyModel("Restarted and verified"),
                      new SecretRegistry(),
                      false),
              (container, sockPath) -> {
                execContainers.add(container);
                return new IncusExecutionProvider(container, sockPath, (cwd, env, inner) -> inner);
              },
              null,
              Duration.ofSeconds(10));

      var prepareCalls = new AtomicInteger();
      var preparer =
          SessionPreparer.of(
              (t, a) -> {
                throw new AssertionError("Helios wake must not open harness session");
              },
              (t, a) -> {
                if (prepareCalls.incrementAndGet() == 1) {
                  fixture.setComputerState(t.id(), "starting");
                  return SessionPreparer.Result.starting("Starting stopped container");
                }
                fixture.setComputerState(t.id(), "running");
                return SessionPreparer.Result.containerReady("acme-main");
              });

      var wake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.threadId(),
                  WakeStore.TriggerKind.SCHEDULE,
                  "helios-stopped-restart",
                  "{\"runtime_kind\":\"helios\",\"model\":\"anthropic:claude-opus-5-5\",\"prompt\":\"run\"}",
                  fixture.clock().instant(),
                  3)
              .wake();

      try (var worker =
          new WakeWorker(
              fixture.wakeStores(),
              PrecheckRunner.local(),
              heliosExecutor,
              preparer,
              "restart-w",
              Duration.ofSeconds(30),
              Duration.ofSeconds(1),
              Duration.ofMillis(20),
              Duration.ofMillis(10),
              3,
              1)) {
        assertTrue(worker.processOne());
        assertEquals(
            WakeStore.WakeStatus.PENDING,
            fixture.wakes().findById(wake.id()).orElseThrow().status(),
            "Stopped computer must reschedule while starting, not run containerless");
        assertTrue(execContainers.isEmpty());

        fixture.makeWakeDueNow(wake.id());
        assertTrue(worker.processOne());
      }
      assertEquals(
          WakeStore.WakeStatus.DONE, fixture.wakes().findById(wake.id()).orElseThrow().status());
      assertEquals(List.of("acme-main"), execContainers);

      fixture.setComputerState(fixture.threadId(), "stopped");
      var noPrepExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec -> {
                modelHits.incrementAndGet();
                return new HeliosModelResolver.ResolvedModel(
                    HeliosModelResolver.parse(spec),
                    fixedReplyModel("Should never run"),
                    new SecretRegistry(),
                    false);
              },
              (c, s) -> new IncusExecutionProvider(c, s, (cwd, env, inner) -> inner),
              null,
              Duration.ofSeconds(10));
      var failWake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.threadId(),
                  WakeStore.TriggerKind.MANUAL,
                  "helios-stopped-noprep",
                  "{\"runtime_kind\":\"helios\",\"model\":\"anthropic:claude-opus-5-5\",\"prompt\":\"run\"}",
                  fixture.clock().instant(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(
              fixture.wakeStores(), PrecheckRunner.local(), noPrepExecutor, "noprep-w")) {
        assertTrue(worker.processOne());
      }
      assertEquals(
          WakeStore.WakeStatus.DEAD_LETTER,
          fixture.wakes().findById(failWake.id()).orElseThrow().status());
      assertEquals(0, modelHits.get(), "Stopped computer without preparer must never degrade");

      fixture.setComputerState(fixture.threadId(), "running");
      var cappedRun =
          fixture.createAndClaimBudgetedRoutine(
              "helios-capped", 1L, RoutineTypes.ApprovalPolicy.AUTO);
      var priceyExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      highCostToolModel(),
                      new SecretRegistry(),
                      false),
              (c, s) -> new IncusExecutionProvider(c, s, (cwd, env, inner) -> inner),
              null,
              Duration.ofSeconds(10));
      var capWake =
          fixture
              .wakes()
              .enqueue(
                  "claude-code",
                  fixture.threadId(),
                  WakeStore.TriggerKind.MANUAL,
                  "helios-budget-cap",
                  YamlUtil.dumpJson(
                      Map.of(
                          "runtime_kind",
                          "helios",
                          "model",
                          "anthropic:claude-opus-5-5",
                          "routine_id",
                          cappedRun.routine().id(),
                          "run_id",
                          cappedRun.run().id(),
                          "max_budget_micro_usd",
                          100L,
                          "prompt",
                          "Spend over cap")),
                  fixture.clock().instant(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), priceyExecutor, "cap-w")) {
        assertTrue(worker.processOne());
      }
      assertEquals(
          WakeStore.WakeStatus.DEAD_LETTER,
          fixture.wakes().findById(capWake.id()).orElseThrow().status());
      assertEquals(
          RoutineTypes.RunStatus.BUDGET_EXCEEDED, fixture.routineRunStatus(cappedRun.run().id()));
      assertEquals(0, fixture.routineConsecutiveFailures(cappedRun.routine().id()));
    }
  }

  private static Model highCostToolModel() {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        var tc = new ToolCall("call_hi", "execute", Map.of("runtime", "bash", "script", "true"));
        return iteratorOf(
            List.of(
                new ModelChunk.ToolUseStart("call_hi", "execute"),
                new ModelChunk.ToolUseStop(tc),
                ModelChunk.MessageStop.of(
                    Response.newBuilder()
                        .withContent("")
                        .withToolCalls(List.of(tc))
                        .withFinishReason(FinishReason.TOOL_CALLS)
                        .withUsage(Response.Usage.of(50_000, 10_000))
                        .build())));
      }

      @Override
      public String id() {
        return "claude-opus-5-5";
      }

      @Override
      public String provider() {
        return "anthropic";
      }
    };
  }

  private static Model toolThenReplyModel(List<String> outboundPrompts, AtomicInteger callCount) {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        var last = messages.getLast();
        outboundPrompts.add(last.content());
        var step = callCount.incrementAndGet();
        List<ModelChunk> chunks;
        if (step == 1) {
          var tc =
              new ToolCall(
                  "call_1", "execute", Map.of("runtime", "bash", "script", "printf 'ok-tool'"));
          chunks =
              List.of(
                  new ModelChunk.ToolUseStart("call_1", "execute"),
                  new ModelChunk.ToolUseStop(tc),
                  ModelChunk.MessageStop.of(
                      Response.newBuilder()
                          .withContent("")
                          .withToolCalls(List.of(tc))
                          .withFinishReason(FinishReason.TOOL_CALLS)
                          .withUsage(Response.Usage.of(400, 120))
                          .build()));
        } else {
          var firstUser =
              messages.stream()
                  .filter(m -> m.role() == Role.USER)
                  .findFirst()
                  .map(Message::content)
                  .orElse("");
          var reply = "Checked (" + last.content().trim() + ") for: " + firstUser;
          chunks =
              List.of(
                  new ModelChunk.TextDelta(reply),
                  ModelChunk.MessageStop.of(
                      Response.newBuilder()
                          .withContent(reply)
                          .withFinishReason(FinishReason.STOP)
                          .withUsage(Response.Usage.of(500, 200))
                          .build()));
        }
        return iteratorOf(chunks);
      }

      @Override
      public String id() {
        return "claude-opus-5-5";
      }

      @Override
      public String provider() {
        return "anthropic";
      }
    };
  }

  private static Model approvalSuspendThenResumeModel(
      Path expectedDir,
      String otherThreadId,
      AtomicReference<Path> sockOut,
      AtomicReference<String> approvalReqId,
      AtomicInteger phase) {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        var turn = phase.incrementAndGet();
        try (var files = Files.list(expectedDir)) {
          var sock =
              files
                  .filter(p -> p.getFileName().toString().endsWith(".sock"))
                  .findFirst()
                  .orElseThrow();
          sockOut.set(sock);
          var res =
              CompanySocketClient.call(
                  sock,
                  "post_message",
                  Map.of("thread_id", otherThreadId, "text", "Approved Helios update"));
          if (turn == 1) {
            assertEquals("approval_required", res.status());
            var parsed = YamlUtil.parseJsonLine(res.rawJson(), 65536);
            approvalReqId.set(String.valueOf(parsed.get("approval_request_id")));
          } else {
            assertTrue(res.ok(), "Expected approved post_message to succeed: " + res.rawJson());
          }
        } catch (IOException e) {
          throw new RuntimeException(e);
        }
        var reply = turn == 1 ? "Waiting for approval." : "Posted after approval.";
        return iteratorOf(
            List.of(
                new ModelChunk.TextDelta(reply),
                ModelChunk.MessageStop.of(
                    Response.newBuilder()
                        .withContent(reply)
                        .withFinishReason(FinishReason.STOP)
                        .withUsage(Response.Usage.of(200, 100))
                        .build())));
      }

      @Override
      public String id() {
        return "claude-opus-5-5";
      }

      @Override
      public String provider() {
        return "anthropic";
      }
    };
  }

  @Test
  void heliosStreamsLiveWordsRecordsToolStepsAndSuppressesSilentNoopWords() throws Exception {
    try (var fixture = DualRuntimeWakeExecutorTestHelper.open(tempDir)) {
      var claimedRun =
          fixture.createAndClaimBudgetedRoutine(
              "helios-stream", 50L, RoutineTypes.ApprovalPolicy.AUTO);
      var sessionStore = ColdTraceSessionStore.of(fixture.traces());
      var streamedChunks = new CopyOnWriteArrayList<String>();
      var flushes = new AtomicInteger();
      var callCounter = new AtomicInteger();

      var heliosExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      toolThenReplyModel(new CopyOnWriteArrayList<>(), callCounter),
                      new SecretRegistry(),
                      true),
              (container, sockPath) ->
                  new IncusExecutionProvider(container, sockPath, (cwd, env, inner) -> inner),
              HeliosPricing.DEFAULT,
              tempDir.resolve("spillover"),
              Duration.ofSeconds(15),
              null,
              (threadId, agent, turnId) ->
                  new HeliosWakeExecutor.WordsSink() {
                    @Override
                    public void say(String text) {
                      streamedChunks.add(text);
                    }

                    @Override
                    public void flush() {
                      flushes.incrementAndGet();
                    }
                  });
      var dual =
          new DualRuntimeWakeExecutor(ctx -> WakeExecutor.WakeOutcome.done(), heliosExecutor);

      var payload =
          YamlUtil.dumpJson(
              Map.of(
                  "runtime_kind",
                  "helios",
                  "model",
                  "anthropic:claude-opus-5-5",
                  "routine_id",
                  claimedRun.routine().id(),
                  "run_id",
                  claimedRun.run().id(),
                  "prompt",
                  "Inspect workspace and reply."));
      fixture
          .wakes()
          .enqueue(
              "claude-code",
              fixture.threadId(),
              WakeStore.TriggerKind.MANUAL,
              "helios-stream-1",
              payload,
              fixture.clock().instant(),
              3);

      try (var worker =
          new WakeWorker(fixture.wakeStores(), PrecheckRunner.local(), dual, "helios-s")) {
        assertTrue(worker.processOne());
      }

      assertTrue(flushes.get() >= 1, "words sink must flush before turn closes");
      assertFalse(streamedChunks.isEmpty(), "assistant text deltas must stream live");
      var messages = fixture.messagesIn(fixture.threadId());
      var stepsMsg =
          messages.stream()
              .filter(m -> m.kind() == ThreadMessages.MessageKind.STEPS)
              .findFirst()
              .orElseThrow();
      assertEquals(1L, stepsMsg.steps(), "tool use event must be recorded as 1 step");
      assertEquals(
          "api_key",
          YamlUtil.parseMap(stepsMsg.detail()).get("billing_source"),
          "Helios steps must carry api_key billing_source: " + stepsMsg.detail());

      // Silent-on-noop routine returning whitespace-padded NOOP must NOT flash words.
      var noopChunks = new CopyOnWriteArrayList<String>();
      var noopExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      fixedReplyModel("            NOOP"),
                      new SecretRegistry(),
                      true),
              (container, sockPath) ->
                  new IncusExecutionProvider(container, sockPath, (cwd, env, inner) -> inner),
              HeliosPricing.DEFAULT,
              tempDir.resolve("spillover-noop"),
              Duration.ofSeconds(15),
              null,
              (threadId, agent, turnId) ->
                  new HeliosWakeExecutor.WordsSink() {
                    @Override
                    public void say(String text) {
                      noopChunks.add(text);
                    }

                    @Override
                    public void flush() {}
                  });
      var beforeCount = fixture.messagesIn(fixture.threadId()).size();
      fixture
          .wakes()
          .enqueue(
              "claude-code",
              fixture.threadId(),
              WakeStore.TriggerKind.SCHEDULE,
              "helios-noop-1",
              YamlUtil.dumpJson(
                  Map.of(
                      "runtime_kind",
                      "helios",
                      "model",
                      "anthropic:claude-opus-5-5",
                      "silent_on_noop",
                      true,
                      "prompt",
                      "Any alerts?")),
              fixture.clock().instant(),
              3);
      try (var worker =
          new WakeWorker(
              fixture.wakeStores(),
              PrecheckRunner.local(),
              new DualRuntimeWakeExecutor(ctx -> WakeExecutor.WakeOutcome.done(), noopExecutor),
              "helios-n")) {
        assertTrue(worker.processOne());
      }
      assertTrue(noopChunks.isEmpty(), "silent_on_noop NOOP must not stream words: " + noopChunks);
      assertEquals(beforeCount, fixture.messagesIn(fixture.threadId()).size());

      // Regression for B2: short prefix reply ("NO") under silent_on_noop must NOT be dropped by
      // premature events.close() before RunEnded is drained.
      var shortChunks = new CopyOnWriteArrayList<String>();
      var shortExecutor =
          new HeliosWakeExecutor(
              fixture.catalog(),
              sessionStore,
              fixture.lifecycle(),
              fixture.clock(),
              () -> false,
              spec ->
                  new HeliosModelResolver.ResolvedModel(
                      HeliosModelResolver.parse(spec),
                      fixedReplyModel("NO"),
                      new SecretRegistry(),
                      true),
              (container, sockPath) ->
                  new IncusExecutionProvider(container, sockPath, (cwd, env, inner) -> inner),
              HeliosPricing.DEFAULT,
              tempDir.resolve("spillover-short"),
              Duration.ofSeconds(15),
              null,
              (threadId, agent, turnId) ->
                  new HeliosWakeExecutor.WordsSink() {
                    @Override
                    public void say(String text) {
                      shortChunks.add(text);
                    }

                    @Override
                    public void flush() {}
                  });
      fixture
          .wakes()
          .enqueue(
              "claude-code",
              fixture.threadId(),
              WakeStore.TriggerKind.SCHEDULE,
              "helios-short-1",
              YamlUtil.dumpJson(
                  Map.of(
                      "runtime_kind",
                      "helios",
                      "model",
                      "anthropic:claude-opus-5-5",
                      "silent_on_noop",
                      true,
                      "prompt",
                      "Should we deploy?")),
              fixture.clock().instant(),
              3);
      try (var worker =
          new WakeWorker(
              fixture.wakeStores(),
              PrecheckRunner.local(),
              new DualRuntimeWakeExecutor(ctx -> WakeExecutor.WakeOutcome.done(), shortExecutor),
              "helios-short")) {
        assertTrue(worker.processOne());
      }
      assertEquals(
          "NO",
          String.join("", shortChunks),
          "short prefix reply under silent_on_noop must be flushed on RunEnded");
    }
  }

  private static Model fixedReplyModel(String reply) {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        return iteratorOf(
            List.of(
                new ModelChunk.TextDelta(reply),
                ModelChunk.MessageStop.of(
                    Response.newBuilder()
                        .withContent(reply)
                        .withFinishReason(FinishReason.STOP)
                        .withUsage(Response.Usage.of(100, 40))
                        .build())));
      }

      @Override
      public String id() {
        return "claude-opus-5-5";
      }

      @Override
      public String provider() {
        return "anthropic";
      }
    };
  }

  private static Model throwingModel(String message) {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        throw new IllegalStateException(message);
      }

      @Override
      public String id() {
        return "claude-opus-5-5";
      }

      @Override
      public String provider() {
        return "anthropic";
      }
    };
  }

  private static CloseableIterator<ModelChunk> iteratorOf(List<ModelChunk> chunks) {
    var it = chunks.iterator();
    return new CloseableIterator<>() {
      @Override
      public boolean hasNext() {
        return it.hasNext();
      }

      @Override
      public ModelChunk next() {
        return it.next();
      }

      @Override
      public void close() {}
    };
  }
}
