/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.UpdateSpec;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WakeStore;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class RoutineStoreTest {

  private Sqlite db;
  private AtomicReference<Instant> now;
  private InstantSource clock;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages messages;
  private ThreadAgents agents;
  private RoutineStore routines;
  private String adaId;
  private String bobId;
  private String channelId;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    now = new AtomicReference<>(Instant.parse("2026-06-08T07:55:00Z"));
    clock = now::get;
    fdes = new FdeStore(db);
    var streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
    messages = new ThreadMessages(db, streamLog);
    agents = new ThreadAgents(db, streamLog);
    routines = new RoutineStore(db, clock);
    adaId = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    bobId = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    Actor.run(
        Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
    DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");
    channelId = channels.createChannel(adaId, "ch-1", "ops").value().id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void threadModeDefaultsToReuseForContinuousAndNewForPerEvent() {
    var sched =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "daily-loop",
                    "Daily Loop",
                    "Continuous loop",
                    true,
                    TriggerKind.SCHEDULE,
                    "0 8 * * 1-5",
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Check blockers.",
                    null,
                    500L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    assertEquals(ThreadMode.REUSE_THREAD, sched.threadMode());
    assertNotNull(sched.threadId());

    var manual =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "ops-helper",
                    "Ops Helper",
                    "On-demand role",
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Assist.",
                    null,
                    500L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    assertEquals(ThreadMode.REUSE_THREAD, manual.threadMode());
    assertNotNull(manual.threadId());

    var webhook =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "hook-triage",
                    "Hook Triage",
                    "Per-webhook",
                    true,
                    TriggerKind.WEBHOOK,
                    null,
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Handle hook.",
                    null,
                    500L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();
    assertEquals(ThreadMode.NEW_THREAD, webhook.threadMode());
    assertNull(webhook.threadId());
  }

  @Test
  void crudDueClaimingConcurrencyOneAndWebhookSecretVerification() {
    var created =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "daily-triage",
                    "Daily Triage",
                    "Check issues",
                    true,
                    TriggerKind.SCHEDULE,
                    "0 8 * * 1-5",
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Summarize open issues.",
                    ThreadMode.REUSE_THREAD,
                    250L,
                    ApprovalPolicy.ASK_BLUEPRINT),
                true)
            .value();
    assertNull(created.webhookSecret());
    assertEquals(Instant.parse("2026-06-08T08:00:00Z"), created.routine().nextRunAt());
    assertEquals(List.of(), routines.listForPerson(bobId).value());
    assertThrows(
        MessagingConflictException.class,
        () ->
            routines.create(
                adaId,
                new CreateSpec(
                    "daily-triage",
                    "Dup",
                    null,
                    true,
                    TriggerKind.MANUAL,
                    null,
                    null,
                    channelId,
                    adaId,
                    "claude-code",
                    "Prompt",
                    null,
                    100L,
                    null),
                true));

    assertEquals(List.of(), routines.claimDue(Instant.parse("2026-06-08T07:59:00Z"), 4));
    var dueAt8 = Instant.parse("2026-06-08T08:00:00Z");
    var claimed = routines.claimDue(dueAt8, 4);
    assertEquals(1, claimed.size());
    assertEquals(RunStatus.RUNNING, claimed.getFirst().run().status());
    assertEquals(Instant.parse("2026-06-09T08:00:00Z"), claimed.getFirst().routine().nextRunAt());

    assertEquals(
        List.of(),
        routines.claimDue(dueAt8.plusSeconds(30), 4),
        "concurrency=1 skips routine while active run exists");
    assertEquals(
        Optional.empty(), routines.claimTriggered(created.routine().id(), "manual", false, dueAt8));

    routines.markWaitingApproval("not-attached");
    routines.completeRun(
        claimed.getFirst().run().id(), RunStatus.COMPLETED, 42L, "Done", null, dueAt8);

    assertThrows(
        IllegalArgumentException.class,
        () ->
            routines.update(
                adaId,
                created.routine().id(),
                new UpdateSpec(
                    null,
                    null,
                    null,
                    TriggerKind.WEBHOOK,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null),
                true),
        "switching non-webhook routine to webhook is refused");

    var updated =
        routines
            .update(
                adaId,
                created.routine().id(),
                new UpdateSpec(
                    "Updated Triage",
                    null,
                    false,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    100L,
                    ApprovalPolicy.AUTO),
                true)
            .value();
    assertEquals("Updated Triage", updated.name());
    assertFalse(updated.enabled());
    assertNull(updated.nextRunAt());

    var webhook =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "deploy-hook",
                    "Deploy Hook",
                    null,
                    true,
                    TriggerKind.WEBHOOK,
                    null,
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Check deploy",
                    ThreadMode.NEW_THREAD,
                    100L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value();
    assertNotNull(webhook.webhookSecret());
    assertTrue(webhook.routine().hasWebhookSecret());
    assertTrue(routines.hasWebhookRoutine(webhook.routine().id()));
    assertFalse(routines.hasWebhookRoutine("nonexistent"));
    assertTrue(routines.verifyWebhookSecret(webhook.routine().id(), webhook.webhookSecret()));
    assertFalse(routines.verifyWebhookSecret(webhook.routine().id(), "wrong-secret"));
    assertFalse(routines.verifyWebhookSecret(webhook.routine().id(), ""));
  }

  @Test
  void enforcesOwnerForgeryPreventionNonOwnerRefusalStaleRecoveryAndFdeDeletion() {
    channels.addMember(adaId, channelId, bobId);
    assertThrows(
        MessagingRefusedException.class,
        () ->
            routines.create(
                bobId,
                new CreateSpec(
                    "forged",
                    "Forged",
                    null,
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Prompt",
                    ThreadMode.NEW_THREAD,
                    100L,
                    ApprovalPolicy.AUTO),
                false),
        "non-admin cannot forge owner_id");

    var adaRoutine =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "ada-only",
                    "Ada Only",
                    null,
                    true,
                    TriggerKind.SCHEDULE,
                    "0 8 * * *",
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Prompt",
                    ThreadMode.NEW_THREAD,
                    100L,
                    ApprovalPolicy.AUTO),
                true)
            .value()
            .routine();

    assertThrows(
        MessagingRefusedException.class,
        () ->
            routines.update(
                bobId,
                adaRoutine.id(),
                new UpdateSpec(
                    "Hijacked",
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null,
                    null),
                false));
    assertThrows(
        MessagingRefusedException.class, () -> routines.delete(bobId, adaRoutine.id(), false));
    assertThrows(
        MessagingRefusedException.class,
        () -> routines.claimManual(bobId, adaRoutine.id(), false, now.get()));

    var claimed = routines.claimDue(Instant.parse("2026-06-08T08:00:00Z"), 4).getFirst();
    assertEquals(1, routines.recoverStaleRuns(Instant.parse("2026-06-08T08:01:00Z")));
    assertEquals(RunStatus.FAILED, routines.findRunById(claimed.run().id()).orElseThrow().status());

    var reclaimed = routines.claimDue(Instant.parse("2026-06-09T08:00:00Z"), 4).getFirst();
    assertEquals(RunStatus.RUNNING, reclaimed.run().status());
    var ttlNext = routines.claimDue(Instant.parse("2026-06-10T08:00:00Z"), 4);
    assertEquals(1, ttlNext.size(), "TTL reconciliation un-wedges expired active runs");
    assertEquals(
        RunStatus.FAILED, routines.findRunById(reclaimed.run().id()).orElseThrow().status());
    routines.completeRun(
        ttlNext.getFirst().run().id(),
        RunStatus.COMPLETED,
        0L,
        "ok",
        null,
        Instant.parse("2026-06-10T08:01:00Z"));

    var bobRoutine =
        routines
            .create(
                bobId,
                new CreateSpec(
                    "bob-owned",
                    "Bob Owned",
                    null,
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    bobId,
                    "claude-code",
                    "Check",
                    ThreadMode.NEW_THREAD,
                    100L,
                    ApprovalPolicy.AUTO),
                false)
            .value()
            .routine();
    db.execute("DELETE FROM fdes WHERE id = ?1", bobId);
    var afterDelete = routines.findForPerson(adaId, bobRoutine.id()).orElseThrow();
    assertNull(afterDelete.ownerId(), "deleting owner FDE sets routines.owner_id to NULL");
    var runner =
        new RoutineRunner(routines, threads, messages, agents, (tid, author, nowFlag) -> {}, clock);
    var orphanClaim = routines.claimManual(adaId, bobRoutine.id(), true, now.get()).orElseThrow();
    assertNull(runner.execute(orphanClaim, null));
    assertEquals(
        RunStatus.CANCELLED, routines.findRunById(orphanClaim.run().id()).orElseThrow().status());
  }

  @Test
  void runnerSkipsPausedChannelAndLeftOwnerAndReusesThreadAndTracksBudget() {
    var woke = new ArrayList<String>();
    var runner =
        new RoutineRunner(
            routines, threads, messages, agents, (tid, author, nowFlag) -> woke.add(tid), clock);
    var created =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "ops-check",
                    "Ops Check",
                    null,
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Check health",
                    ThreadMode.REUSE_THREAD,
                    50L,
                    ApprovalPolicy.ASK_OUTBOUND),
                true)
            .value()
            .routine();

    var firstClaim =
        routines.claimTriggered(created.id(), "manual", false, now.get()).orElseThrow();
    var firstThread = runner.execute(firstClaim, "{\"env\":\"prod\"}");
    assertNotNull(firstThread);
    assertEquals(List.of(firstThread), woke);
    assertTrue(routines.activeRunForThread(firstThread).isPresent());
    routines.markWaitingApproval(firstThread);
    assertEquals(
        RunStatus.WAITING_APPROVAL,
        routines.listRunsForPerson(adaId, created.id(), 5).getFirst().status());
    routines.markResumed(firstThread);
    assertEquals(
        Optional.of(50L),
        routines.finishTurnForThread(firstThread, 75L, null, true, now.get().plusSeconds(5)));
    assertEquals(
        RunStatus.BUDGET_EXCEEDED,
        routines.listRunsForPerson(adaId, created.id(), 5).getFirst().status());

    var secondClaim =
        routines
            .claimTriggered(created.id(), "manual", false, now.get().plusSeconds(10))
            .orElseThrow();
    var reusedThread = runner.execute(secondClaim, null);
    assertEquals(firstThread, reusedThread, "reuse_thread posts into existing thread");
    assertEquals(
        Optional.empty(),
        routines.finishTurnForThread(reusedThread, 10L, null, true, now.get().plusSeconds(15)));

    channels.updateChannel(adaId, channelId, false, null, true);
    var pausedClaim =
        routines
            .claimTriggered(created.id(), "manual", false, now.get().plusSeconds(20))
            .orElseThrow();
    assertNull(runner.execute(pausedClaim, null));
    var pausedRun = routines.listRunsForPerson(adaId, created.id(), 1).getFirst();
    assertEquals(RunStatus.CANCELLED, pausedRun.status());
    assertTrue(pausedRun.summary().contains("paused"));

    channels.updateChannel(adaId, channelId, false, null, false);
    channels.addMember(adaId, channelId, bobId);
    var bobRoutine =
        routines
            .create(
                bobId,
                new CreateSpec(
                    "bob-check",
                    "Bob Check",
                    null,
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    bobId,
                    "claude-code",
                    "Check",
                    ThreadMode.NEW_THREAD,
                    100L,
                    ApprovalPolicy.AUTO),
                false)
            .value()
            .routine();
    channels.removeMember(adaId, channelId, bobId);
    var leftClaim =
        routines
            .claimTriggered(bobRoutine.id(), "manual", false, now.get().plusSeconds(30))
            .orElseThrow();
    assertNull(runner.execute(leftClaim, null));
    var leftRun = routines.listRunsForPerson(adaId, bobRoutine.id(), 1).getFirst();
    assertEquals(RunStatus.CANCELLED, leftRun.status());
    assertTrue(leftRun.summary().contains("no longer"));
  }

  @Test
  void precheckSilentOnNoopAndThreeFailureAutoPauseLifecycle() {
    var created =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "heartbeat-precheck",
                    "Heartbeat Monitor",
                    "Checks queue depth",
                    true,
                    TriggerKind.SCHEDULE,
                    "*/15 * * * *",
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Report backlog spikes.",
                    ThreadMode.REUSE_THREAD,
                    200L,
                    ApprovalPolicy.AUTO,
                    "test -s /tmp/queue.flag",
                    false),
                true)
            .value()
            .routine();
    assertEquals("test -s /tmp/queue.flag", created.precheckCommand());
    assertFalse(created.silentOnNoop());
    assertEquals(0, created.consecutiveFailures());
    assertNull(created.pausedReason());

    // 1st and 2nd failures increment without auto-pausing
    var f1 = routines.recordHardFailure(created.id(), "upstream 500", 3).orElseThrow();
    assertEquals(1, f1.consecutiveFailures());
    assertFalse(f1.autoPaused());
    assertTrue(f1.routine().enabled());

    var f2 = routines.recordHardFailure(created.id(), "upstream 500", 3).orElseThrow();
    assertEquals(2, f2.consecutiveFailures());
    assertFalse(f2.autoPaused());
    assertTrue(f2.routine().enabled());

    // Success resets consecutive failures back to 0
    routines.recordRunSuccess(created.id());
    assertEquals(0, routines.findById(created.id()).orElseThrow().consecutiveFailures());

    // 3 consecutive failures auto-pause the routine
    assertFalse(
        routines.recordHardFailure(created.id(), "auth revoked", 3).orElseThrow().autoPaused());
    assertFalse(
        routines.recordHardFailure(created.id(), "auth revoked", 3).orElseThrow().autoPaused());
    var f3 = routines.recordHardFailure(created.id(), "auth revoked", 3).orElseThrow();
    assertEquals(3, f3.consecutiveFailures());
    assertTrue(f3.autoPaused());
    assertFalse(f3.routine().enabled());
    assertEquals("auth revoked", f3.routine().pausedReason());
    assertNull(f3.routine().nextRunAt());

    // 4th failure while already paused does not re-trigger autoPaused alert
    var f4 = routines.recordHardFailure(created.id(), "still broken", 3).orElseThrow();
    assertEquals(4, f4.consecutiveFailures());
    assertFalse(f4.autoPaused());

    // Re-enabling via update clears paused_reason and resets consecutive_failures
    var resumed =
        routines
            .update(
                adaId,
                created.id(),
                new UpdateSpec(
                    null, null, true, null, null, null, null, null, null, null, null, null, null,
                    null, true),
                true)
            .value();
    assertTrue(resumed.enabled());
    assertTrue(resumed.silentOnNoop());
    assertEquals(0, resumed.consecutiveFailures());
    assertNull(resumed.pausedReason());
    assertNotNull(resumed.nextRunAt());
  }

  @Test
  void routineRunnerInWakeModeEnqueuesDurableWakeWithoutSyntheticHumanMessages() {
    var wakes = new WakeStore(db, clock);
    var runner =
        new RoutineRunner(
            routines, threads, messages, agents, (tid, author, nowFlag) -> {}, wakes, clock);
    var created =
        routines
            .create(
                adaId,
                new CreateSpec(
                    "wake-briefing",
                    "Wake Briefing",
                    null,
                    true,
                    TriggerKind.SCHEDULE,
                    "0 8 * * *",
                    "UTC",
                    channelId,
                    adaId,
                    "claude-code",
                    "Morning check",
                    ThreadMode.REUSE_THREAD,
                    100L,
                    ApprovalPolicy.ASK_OUTBOUND,
                    "git status --porcelain",
                    true),
                true)
            .value()
            .routine();

    var firstClaim =
        routines.claimTriggered(created.id(), "schedule", false, now.get()).orElseThrow();
    var firstThreadId = runner.execute(firstClaim, null);
    assertNotNull(firstThreadId);
    var thread = threads.findShared(firstThreadId).orElseThrow();
    assertEquals(
        0L, thread.last().seq(), "proactive thread must not synthesize fake human messages");
    assertEquals(List.of("claude-code"), thread.agents());

    var firstWakes = wakes.listByThread(firstThreadId);
    assertEquals(1, firstWakes.size());
    assertEquals(WakeStore.TriggerKind.SCHEDULE, firstWakes.getFirst().triggerKind());
    var parsedPayload = YamlUtil.parseMap(firstWakes.getFirst().payloadJson());
    assertEquals(created.id(), parsedPayload.get("routine_id"));
    assertEquals(firstClaim.run().id(), parsedPayload.get("run_id"));

    routines.completeRun(
        firstClaim.run().id(), RunStatus.COMPLETED, 0L, "done", null, now.get().plusSeconds(5));
    var manualClaim =
        routines
            .claimTriggered(created.id(), "manual", false, now.get().plusSeconds(10))
            .orElseThrow();
    var reusedThreadId = runner.execute(manualClaim, "{\"event\":\"push\"}");
    assertEquals(firstThreadId, reusedThreadId);
    assertEquals(0L, threads.findShared(firstThreadId).orElseThrow().last().seq());
  }
}
