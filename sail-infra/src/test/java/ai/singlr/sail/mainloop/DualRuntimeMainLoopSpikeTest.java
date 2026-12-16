/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.EnumSource;

/**
 * Spike 2 end-to-end proof verifying the exact same proactive Main-Loop scenario across both
 * runtimes ({@link RuntimeKind#HELIOS} and {@link RuntimeKind#HARNESS}) over Sail's real SQLite
 * stores and the host-side scoped {@link SailCompanySocket} + {@code sail-company} CLI.
 */
class DualRuntimeMainLoopSpikeTest {

  @TempDir Path tempDir;
  private DualRuntimeSpikeWorld world;

  @BeforeEach
  void setUp() throws IOException {
    world = new DualRuntimeSpikeWorld(tempDir);
  }

  @AfterEach
  void tearDown() {
    if (world != null) {
      world.close();
    }
  }

  @ParameterizedTest
  @EnumSource(RuntimeKind.class)
  void fullProactiveMainLoopScenarioRunsIdenticallyAcrossBothRuntimes(RuntimeKind runtimeKind)
      throws Exception {
    var heliosObservedHistorySizes = new CopyOnWriteArrayList<Integer>();
    var transientFailureCounter = new AtomicInteger(0);

    var heliosRuntime =
        new HeliosAgentRuntime(
            req ->
                new DualRuntimeSpikeWorld.ScriptedScenarioModel(
                    world.restrictedChannelId,
                    world.otherThreadId,
                    heliosObservedHistorySizes,
                    transientFailureCounter),
            world.clock);
    var harnessRuntime =
        new HarnessAgentRuntime(
            req ->
                List.of(
                    "/usr/bin/env",
                    "TEST_RESTRICTED_CHANNEL=" + world.restrictedChannelId,
                    "TEST_OTHER_THREAD=" + world.otherThreadId,
                    world.harnessScriptPath.toAbsolutePath().toString()),
            world.clock);

    var coordinator =
        new MainLoopCoordinator(
            "company-sa",
            RuntimeKind.CompanyPolicy.defaults(),
            world.stores,
            world.chatStore,
            world.turnStore,
            world.traceStore,
            tempDir.resolve("run-" + runtimeKind.wire()),
            world.clock,
            heliosRuntime,
            harnessRuntime);

    var chiefOfStaff =
        new RuntimeKind.AgentProfile(
            "agent-cos",
            "chief-of-staff",
            "Chief of Staff",
            world.adaId,
            runtimeKind,
            runtimeKind == RuntimeKind.HELIOS ? "anthropic:claude-opus-5-5" : "claude-code",
            RuntimeKind.ApprovalPolicy.ASK_OUTBOUND,
            RuntimeKind.CloakMode.INHERIT,
            "You are Sail's proactive Chief of Staff.");

    // 1. Chief of Staff wakes on its Main Thread (parent == null, spawn_depth == 0)
    var rootLink = world.stores.hierarchy().linkOf(world.mainThreadId).orElseThrow();
    assertNull(rootLink.parentThreadId());
    assertEquals(0, rootLink.spawnDepth());

    var wake1 =
        coordinator.wake(
            chiefOfStaff,
            world.mainThreadId,
            "sess-cos-" + runtimeKind.wire(),
            "MORNING_WAKE",
            world.workspaceDir);
    assertEquals(AgentRuntime.Status.COMPLETED, wake1.status());
    assertEquals(1, wake1.spawnedThreadIds().size());
    var childThreadId = wake1.spawnedThreadIds().getFirst();

    // 2-3. Real Sail child Thread created with parent_thread_id == mainThreadId, spawn_depth == 1
    var childLink = world.stores.hierarchy().linkOf(childThreadId).orElseThrow();
    assertEquals(world.mainThreadId, childLink.parentThreadId());
    assertEquals(1, childLink.spawnDepth());
    var childThread = world.stores.threads().thread(world.adaId, childThreadId).value();
    assertTrue(childThread.title().contains("Q4 Usage Audit"));

    verifySpawnDepthAndCapInvariants(childThreadId);

    // 4. Child executes inside sandbox (zero popups), then hits ask_outbound -> Sail Inbox approval
    var childSessionId = "sess-child-" + runtimeKind.wire();
    var childRun1 =
        coordinator.wake(
            chiefOfStaff,
            childThreadId,
            childSessionId,
            "CHILD_EXEC:" + world.otherThreadId,
            world.workspaceDir);
    assertEquals(AgentRuntime.Status.WAITING_APPROVAL, childRun1.status());
    assertNotNull(childRun1.pendingApprovalRequestId());
    assertNotNull(childRun1.pendingAskSeq());

    var inboxBeforeApproval =
        world.stores.inbox().page(world.adaId, InboxStore.Filter.ACTIVE, null, 20).value();
    assertEquals(1, inboxBeforeApproval.items().size());
    var approvalItem = inboxBeforeApproval.items().getFirst();
    assertEquals(InboxItem.Kind.APPROVAL, approvalItem.kind());
    assertEquals(childThreadId, approvalItem.threadId());
    assertEquals(childRun1.pendingAskSeq(), approvalItem.message().seq());

    var otherMsgsBefore =
        world
            .stores
            .messages()
            .messages(world.adaId, world.otherThreadId, null, 20)
            .value()
            .messages();
    assertEquals(1, otherMsgsBefore.size(), "Cross-thread post must stay blocked until approved");

    // 5. Crash-restart resumption proof: approve in Sail Inbox & resume with brand-new session
    var historyCountBeforeResume =
        runtimeKind == RuntimeKind.HELIOS
            ? world.traceStore.load(childSessionId).history().size()
            : 0;
    if (runtimeKind == RuntimeKind.HELIOS) {
      assertTrue(historyCountBeforeResume >= 4, "Helios session history must be persisted");
    }

    var childRun2 =
        coordinator.approveAndResume(
            chiefOfStaff,
            childThreadId,
            childSessionId,
            childRun1.pendingApprovalRequestId(),
            childRun1.pendingAskSeq(),
            childRun1.traceId(),
            world.workspaceDir);
    assertEquals(AgentRuntime.Status.COMPLETED, childRun2.status());

    var inboxAfterApproval =
        world.stores.inbox().page(world.adaId, InboxStore.Filter.ACTIVE, null, 20).value();
    assertEquals(0, inboxAfterApproval.open());

    var otherMsgsAfter =
        world
            .stores
            .messages()
            .messages(world.adaId, world.otherThreadId, null, 20)
            .value()
            .messages();
    assertEquals(2, otherMsgsAfter.size());
    assertTrue(otherMsgsAfter.getFirst().text().contains("ANALYZED_ROWS=42"));

    if (runtimeKind == RuntimeKind.HELIOS) {
      assertTrue(
          heliosObservedHistorySizes.stream().anyMatch(size -> size > historyCountBeforeResume),
          "Resumed Helios AgentSession must receive full prior history");
      assertTrue(
          transientFailureCounter.get() >= 1,
          "Helios FaultTolerance must recover from transient failure");
    }

    // 6. Child completion triggers child_thread.settled wake on Chief of Staff's Main Thread
    var settledWake = coordinator.pollParentWake();
    assertNotNull(settledWake);
    assertEquals(world.mainThreadId, settledWake.parentThreadId());
    assertEquals(childThreadId, settledWake.childThreadId());

    var wake2 =
        coordinator.wake(
            chiefOfStaff,
            world.mainThreadId,
            "sess-cos-" + runtimeKind.wire(),
            "CHILD_SETTLED:" + settledWake.childThreadId(),
            world.workspaceDir);
    assertEquals(AgentRuntime.Status.COMPLETED, wake2.status());

    var mainMsgs =
        world
            .stores
            .messages()
            .messages(world.adaId, world.mainThreadId, null, 20)
            .value()
            .messages();
    assertTrue(
        mainMsgs.stream()
            .anyMatch(m -> m.text() != null && m.text().contains("Chief of Staff synthesis")));

    // 8. Cold RL-ready Trace Store proof + ZERO LLM bloat in sail.db
    assertEquals(0L, world.chatItemCount(), "sail.db must contain ZERO LLM prompt/tool bloat");
    var allTraces = world.traceStore.allTraces();
    assertEquals(4, allTraces.size());

    var exportNone = tempDir.resolve("export-none-" + runtimeKind.wire() + ".jsonl");
    assertEquals(0, world.traceStore.exportRlJsonl(exportNone));

    var resumedTrace = world.traceStore.findTrace(childRun2.traceId()).orElseThrow();
    assertEquals(Boolean.TRUE, resumedTrace.humanApproved());
    assertEquals("done", resumedTrace.taskOutcome());
    assertFalse(resumedTrace.rlEligible());
    assertTrue(Files.exists(Path.of(resumedTrace.filePath())));
    assertTrue(resumedTrace.filePath().endsWith(".jsonl.gz"));

    world.traceStore.setRlEligible(childRun2.traceId(), true);
    var exportOne = tempDir.resolve("export-one-" + runtimeKind.wire() + ".jsonl");
    assertEquals(1, world.traceStore.exportRlJsonl(exportOne));
    var exportedLines = Files.readAllLines(exportOne);
    assertEquals(1, exportedLines.size());
    var exportedRow = YamlUtil.parseJsonLine(exportedLines.getFirst(), 256 * 1024);
    assertEquals(childRun2.traceId(), exportedRow.get("trace_id"));
    assertEquals(Boolean.TRUE, exportedRow.get("human_approved"));
    assertEquals("done", exportedRow.get("task_outcome"));

    var totalUncompressed =
        allTraces.stream().mapToLong(ColdTraceSessionStore.TraceRecord::uncompressedBytes).sum();
    var totalCompressed =
        allTraces.stream().mapToLong(ColdTraceSessionStore.TraceRecord::compressedBytes).sum();
    var totalLatencyMs =
        allTraces.stream().mapToLong(ColdTraceSessionStore.TraceRecord::latencyMs).sum();
    System.out.printf(
        "[SPIKE-2 METRICS] runtime=%s runs=%d total_latency_ms=%d trace_raw_bytes=%d"
            + " trace_gz_bytes=%d ratio=%.2fx sail_db_bytes=%d traces_db_bytes=%d%n",
        runtimeKind,
        allTraces.size(),
        totalLatencyMs,
        totalUncompressed,
        totalCompressed,
        totalCompressed == 0 ? 1.0 : (double) totalUncompressed / totalCompressed,
        Files.size(world.sailDbPath),
        Files.size(tempDir.resolve("traces").resolve("traces.db")));
  }

  @Test
  void optInCloakRedactsPiiBeforeModelAndRestoresTransparentlyWithCompanyDefaultAndThreadOverride()
      throws Exception {
    var piiEmail = "alice.secret@stead.legal";
    var piiSsn = "123-45-6789";
    var piiPhone = "415-555-0199";
    var sensitivePrompt =
        "Draft summary for client email "
            + piiEmail
            + ", SSN "
            + piiSsn
            + ", phone "
            + piiPhone
            + ".";

    var seenOff = new CopyOnWriteArrayList<String>();
    var offResult =
        runCloakProbe(
            new RuntimeKind.CompanyPolicy(false, false), null, sensitivePrompt, seenOff, "t-off");
    assertFalse(offResult.cloaked());
    assertTrue(seenOff.stream().anyMatch(s -> s.contains(piiEmail) && s.contains(piiSsn)));

    var seenOverrideOn = new CopyOnWriteArrayList<String>();
    var overrideOnThreadId = createProbeThread("t-override-on", Boolean.TRUE);
    var overrideOnResult =
        runCloakProbeOnThread(
            new RuntimeKind.CompanyPolicy(false, false),
            overrideOnThreadId,
            sensitivePrompt,
            seenOverrideOn);
    assertTrue(overrideOnResult.cloaked());
    for (var observed : seenOverrideOn) {
      assertFalse(observed.contains(piiEmail), "Email leaked: " + observed);
      assertFalse(observed.contains(piiSsn), "SSN leaked: " + observed);
      assertFalse(observed.contains(piiPhone), "Phone leaked: " + observed);
    }
    var restoredMsg =
        world
            .stores
            .messages()
            .messages(world.adaId, overrideOnThreadId, null, 10)
            .value()
            .messages()
            .getFirst()
            .text();
    assertTrue(restoredMsg.contains(piiEmail));
    assertTrue(restoredMsg.contains(piiSsn));
    assertTrue(restoredMsg.contains(piiPhone));

    var seenCompanyOn = new CopyOnWriteArrayList<String>();
    var companyOnResult =
        runCloakProbe(
            new RuntimeKind.CompanyPolicy(true, false),
            null,
            sensitivePrompt,
            seenCompanyOn,
            "t-co-on");
    assertTrue(companyOnResult.cloaked());
    assertTrue(seenCompanyOn.stream().noneMatch(s -> s.contains(piiEmail) || s.contains(piiSsn)));
    assertTrue(companyOnResult.finalText().contains(piiEmail));

    var seenOverrideOff = new CopyOnWriteArrayList<String>();
    var overrideOffResult =
        runCloakProbe(
            new RuntimeKind.CompanyPolicy(true, false),
            Boolean.FALSE,
            sensitivePrompt,
            seenOverrideOff,
            "t-co-off");
    assertFalse(overrideOffResult.cloaked());
    assertTrue(seenOverrideOff.stream().anyMatch(s -> s.contains(piiEmail)));
  }

  private String createProbeThread(String clientId, Boolean cloakOverride) {
    var tid =
        world
            .stores
            .threads()
            .createThread(
                world.adaId,
                world.opsChannelId,
                clientId,
                "Cloak Probe " + clientId,
                "Probe",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    if (cloakOverride != null) {
      world.stores.hierarchy().setCloakOverride(tid, cloakOverride);
    }
    return tid;
  }

  private AgentRuntime.RunResult runCloakProbe(
      RuntimeKind.CompanyPolicy policy,
      Boolean threadOverride,
      String prompt,
      List<String> modelSeenTexts,
      String clientId)
      throws IOException {
    return runCloakProbeOnThread(
        policy, createProbeThread(clientId, threadOverride), prompt, modelSeenTexts);
  }

  private AgentRuntime.RunResult runCloakProbeOnThread(
      RuntimeKind.CompanyPolicy policy, String threadId, String prompt, List<String> modelSeenTexts)
      throws IOException {
    var helios =
        new HeliosAgentRuntime(
            req -> new DualRuntimeSpikeWorld.EchoingModel(modelSeenTexts), world.clock);
    var coordinator =
        new MainLoopCoordinator(
            "company-stead",
            policy,
            world.stores,
            world.chatStore,
            world.turnStore,
            world.traceStore,
            tempDir.resolve("cloak-" + threadId),
            world.clock,
            helios);
    var agent =
        new RuntimeKind.AgentProfile(
            "agent-counsel",
            "counsel",
            "Counsel",
            world.adaId,
            RuntimeKind.HELIOS,
            "anthropic:claude-opus-5-5",
            RuntimeKind.ApprovalPolicy.AUTO,
            RuntimeKind.CloakMode.INHERIT,
            "Summarize accurately.");
    return coordinator.wake(agent, threadId, "sess-" + threadId, prompt, world.workspaceDir);
  }

  private void verifySpawnDepthAndCapInvariants(String depth1ThreadId) {
    var depth1Actions =
        new SailCompanyActions(
            world.stores,
            new SailCompanyActions.Scope(
                depth1ThreadId,
                world.opsChannelId,
                world.adaId,
                "chief-of-staff",
                "chat-depth1",
                RuntimeKind.ApprovalPolicy.ASK_OUTBOUND,
                1,
                5),
            Set.of(),
            null);
    var grandchildResp =
        depth1Actions.execute(
            "spawn_thread", Map.of("title", "Grandchild", "prompt", "Depth 2 leaf work"));
    assertEquals(Boolean.TRUE, grandchildResp.get("ok"));
    @SuppressWarnings("unchecked")
    var grandchildData = (Map<String, Object>) grandchildResp.get("data");
    var grandchildId = String.valueOf(grandchildData.get("thread_id"));
    assertEquals(2, grandchildData.get("spawn_depth"));

    var depth2Actions =
        new SailCompanyActions(
            world.stores,
            new SailCompanyActions.Scope(
                grandchildId,
                world.opsChannelId,
                world.adaId,
                "chief-of-staff",
                "chat-depth2",
                RuntimeKind.ApprovalPolicy.ASK_OUTBOUND,
                2,
                5),
            Set.of(),
            null);
    var refusedDepth =
        depth2Actions.execute("spawn_thread", Map.of("title", "Too Deep", "prompt", "Should fail"));
    assertEquals(Boolean.FALSE, refusedDepth.get("ok"));
    assertTrue(String.valueOf(refusedDepth.get("error")).contains("Maximum spawn depth (2)"));

    for (int i = 0; i < 4; i++) {
      var okSpawn =
          depth1Actions.execute(
              "spawn_thread", Map.of("title", "Batch " + i, "prompt", "Work " + i));
      assertEquals(Boolean.TRUE, okSpawn.get("ok"));
    }
    var sixthSpawn =
        depth1Actions.execute("spawn_thread", Map.of("title", "Batch 6", "prompt", "Over cap"));
    assertEquals(Boolean.FALSE, sixthSpawn.get("ok"));
    assertTrue(String.valueOf(sixthSpawn.get("error")).contains("Per-run spawn cap (5)"));
  }
}
