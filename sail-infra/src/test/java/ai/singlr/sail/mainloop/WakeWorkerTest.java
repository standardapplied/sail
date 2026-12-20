/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ClosesWhatItOpens;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.store.WakeStore.WakeStatus;
import ai.singlr.sail.traces.ColdTraceStore;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end tests for {@link WakeWorker}: precheck skips, proactive turns, fail-closed cold
 * traces, automatic {@code child_settled} parent wakes, transient backoff, 3-failure auto-pause
 * Inbox alerts, concurrent turn deferral, and clean {@link WakeWorker#close()}.
 */
class WakeWorkerTest {

  @TempDir Path tempDir;

  @Test
  void precheckSkipUsesZeroTurnsAndZeroColdTraces() {
    try (var env = new WakeEnv(tempDir.resolve("skip"))) {
      var routine =
          env.routines
              .create(
                  env.adaId,
                  new CreateSpec(
                      "queue-watch",
                      "Queue Watch",
                      "Zero-token precheck routine",
                      true,
                      TriggerKind.SCHEDULE,
                      "*/15 * * * *",
                      "UTC",
                      env.channelId,
                      env.adaId,
                      "claude-code",
                      "Check backlog",
                      ThreadMode.REUSE_THREAD,
                      200L,
                      ApprovalPolicy.AUTO,
                      "test -f /nonexistent",
                      true),
                  true)
              .value()
              .routine();
      var wake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.SCHEDULE,
                  "routine:" + routine.id(),
                  YamlUtil.dumpJson(Map.of("routine_id", routine.id())),
                  env.now.get(),
                  3)
              .wake();

      var executorCalls = new AtomicInteger();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.skip(1, "nothing changed"),
              ctx -> {
                executorCalls.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              "worker-skip")) {
        assertTrue(worker.processOne());
      }

      assertEquals(0, executorCalls.get(), "precheck skip must never invoke WakeExecutor");
      var stored = env.wakes.findById(wake.id()).orElseThrow();
      assertEquals(WakeStatus.SKIPPED_PRECHECK, stored.status());
      assertEquals("nothing changed", stored.lastError());
      assertEquals(
          0L,
          env.db.queryOne("SELECT COUNT(*) FROM thread_turns", row -> row.integer(0)).orElseThrow(),
          "precheck skip must open zero turns");
      try (var tracesDb = Sqlite.open(env.traces.tracesDir().resolve("traces.db"))) {
        assertEquals(
            0L,
            tracesDb.queryOne("SELECT COUNT(*) FROM traces", row -> row.integer(0)).orElseThrow(),
            "precheck skip must open zero cold traces");
      }
    }
  }

  @Test
  void happyPathClaimsProactiveTurnWritesFailClosedTraceAndEnqueuesChildSettledParentWake() {
    try (var env = new WakeEnv(tempDir.resolve("happy"))) {
      // Enable company RL opt-in so we can prove channel thread -> rl_eligible=true and
      // restricted thread -> rl_eligible=false (fail-closed!).
      env.catalog.updateSettings(false, null, null, true, env.streamLog, env.now::get);

      var child = env.threads.createChild(env.channelId, env.rootThreadId, "Sub-task", env.adaId);
      env.attachAgent(child.id(), "claude-code");

      var restrictedThread =
          env.threads
              .createThread(
                  env.adaId,
                  env.channelId,
                  "t-secret",
                  "Private Audit",
                  "Sensitive",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of(),
                  "claude-code")
              .value();

      var childWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  child.id(),
                  WakeStore.TriggerKind.MANUAL,
                  "child:" + child.id(),
                  YamlUtil.dumpJson(Map.of("model", "claude-sonnet-4-6")),
                  env.now.get(),
                  3)
              .wake();
      var restrictedWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  restrictedThread.id(),
                  WakeStore.TriggerKind.MANUAL,
                  "restricted:" + restrictedThread.id(),
                  "{}",
                  env.now.get().plusMillis(5),
                  3)
              .wake();
      env.now.set(env.now.get().plusMillis(5));

      var observedChildTurn = new AtomicReference<TurnStore.Claimed>();
      var observedChildTraceId = new AtomicReference<String>();
      var observedRestrictedTraceId = new AtomicReference<String>();

      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                if (ctx.wake().id().equals(childWake.id())) {
                  observedChildTurn.set(ctx.turn());
                  observedChildTraceId.set(ctx.trace().traceId());
                } else {
                  observedRestrictedTraceId.set(ctx.trace().traceId());
                }
                return WakeExecutor.WakeOutcome.done(1200L, 450L, 12_500L, "completed");
              },
              "worker-happy")) {
        assertTrue(worker.processOne());
        assertTrue(worker.processOne());
      }

      // Proactive turn claimed with wake_id and cleanly settled
      assertNotNull(observedChildTurn.get());
      assertTrue(observedChildTurn.get().proactive());
      assertEquals(childWake.id() + "#1", observedChildTurn.get().wakeId());
      assertFalse(env.threads.findShared(child.id()).orElseThrow().turnOpen());
      assertEquals(WakeStatus.DONE, env.wakes.findById(childWake.id()).orElseThrow().status());

      // Cold traces: channel thread is rl_eligible=true, restricted thread is rl_eligible=false
      var childTrace = env.traces.find(observedChildTraceId.get()).orElseThrow();
      assertEquals("done", childTrace.status());
      assertEquals(1200L, childTrace.tokensIn());
      assertEquals(450L, childTrace.tokensOut());
      assertEquals(12_500L, childTrace.costMicroUsd());
      assertEquals("completed", childTrace.taskOutcome());
      assertTrue(childTrace.rlEligible(), "opted-in channel thread trace is RL-eligible");

      var restrictedTrace = env.traces.find(observedRestrictedTraceId.get()).orElseThrow();
      assertFalse(
          restrictedTrace.rlEligible(),
          "restricted thread trace must remain fail-closed rl_eligible=false even with rlOptIn=true");

      // Automatic child_settled wake enqueued on parent thread (coalesced by parent + child id)
      var parentWakes = env.wakes.listByThread(env.rootThreadId);
      assertEquals(1, parentWakes.size());
      var settledWake = parentWakes.getFirst();
      assertEquals(WakeStore.TriggerKind.CHILD_SETTLED, settledWake.triggerKind());
      assertEquals(
          "child_settled:" + env.rootThreadId + ":" + child.id(), settledWake.coalesceKey());
      assertEquals(WakeStatus.PENDING, settledWake.status());
      assertTrue(settledWake.payloadJson().contains(child.id()));
    }
  }

  @Test
  void transientFailureBacksOffAndThreeHardFailuresAutoPauseWithInboxAlert() {
    try (var env = new WakeEnv(tempDir.resolve("failures"))) {
      var routine =
          env.routines
              .create(
                  env.adaId,
                  new CreateSpec(
                      "nightly-sync",
                      "Nightly Sync",
                      "Sync warehouse metrics",
                      true,
                      TriggerKind.SCHEDULE,
                      "0 2 * * *",
                      "UTC",
                      env.channelId,
                      env.adaId,
                      "claude-code",
                      "Run nightly sync",
                      ThreadMode.REUSE_THREAD,
                      300L,
                      ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();
      var payload = YamlUtil.dumpJson(Map.of("routine_id", routine.id()));

      // 1) Transient 429 failure -> unclaimed turn + 1m backoff
      var transientWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.SCHEDULE,
                  "t-retry",
                  payload,
                  env.now.get(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> WakeExecutor.WakeOutcome.transientFailure("HTTP 429 rate limit"),
              "worker-retry")) {
        assertTrue(worker.processOne());
      }
      var retried = env.wakes.findById(transientWake.id()).orElseThrow();
      assertEquals(WakeStatus.PENDING, retried.status());
      assertEquals(env.now.get().plus(Duration.ofMinutes(1)), retried.availableAt());
      assertFalse(env.threads.findShared(env.rootThreadId).orElseThrow().turnOpen());
      // Clear transient wake so subsequent hard failure wakes run deterministically
      env.db.execute("DELETE FROM agent_wakes WHERE id = ?1", transientWake.id());

      // 2) Three consecutive hard failures -> auto-pause routine & post Inbox alert for owner
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> WakeExecutor.WakeOutcome.hardFailure("Invalid API key"),
              "worker-hard")) {
        for (var i = 1; i <= 3; i++) {
          env.now.set(env.now.get().plusSeconds(5));
          var hw =
              env.wakes
                  .enqueue(
                      "claude-code",
                      env.rootThreadId,
                      WakeStore.TriggerKind.SCHEDULE,
                      null,
                      payload,
                      env.now.get(),
                      3)
                  .wake();
          assertTrue(worker.processOne());
          assertEquals(WakeStatus.DEAD_LETTER, env.wakes.findById(hw.id()).orElseThrow().status());
        }
      }

      var paused = env.routines.findById(routine.id()).orElseThrow();
      assertFalse(
          paused.enabled(), "routine must be auto-paused after 3 consecutive hard failures");
      assertEquals(3, paused.consecutiveFailures());
      assertEquals("Invalid API key", paused.pausedReason());

      var inbox = env.inbox.page(env.adaId, InboxStore.Filter.ACTIVE, null, 20).value();
      assertEquals(1, inbox.items().size(), "owner must receive an Inbox alert on auto-pause");
      assertEquals(
          "Nightly Sync paused after 3 failures: Invalid API key. Resume or inspect trace.",
          inbox.items().getFirst().text());
    }
  }

  @Test
  void concurrentTurnCollisionReschedulesAndBackgroundWorkerRenewsLeaseAndClosesCleanly()
      throws Exception {
    var before = ClosesWhatItOpens.baseline();
    try (var env = new WakeEnv(tempDir.resolve("concurrent"))) {
      // Open a blocking turn on rootThreadId
      var blockerSession = env.openSession(env.rootThreadId, "claude-code");
      var blockingTurn =
          env.turns
              .claimProactive(
                  env.rootThreadId, "claude-code", blockerSession, "external-wake", null)
              .orElseThrow();

      var wake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.MANUAL,
                  null,
                  "{}",
                  env.now.get(),
                  3)
              .wake();

      var execCalls = new AtomicInteger();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                execCalls.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              "worker-busy")) {
        assertTrue(worker.processOne());
      }
      assertEquals(0, execCalls.get());
      var rescheduled = env.wakes.findById(wake.id()).orElseThrow();
      assertEquals(WakeStatus.PENDING, rescheduled.status());
      assertEquals(0, rescheduled.attempt(), "busy-turn reschedule must not consume an attempt");
      assertEquals(
          env.now.get().plus(WakeWorker.DEFAULT_TURN_BUSY_BACKOFF), rescheduled.availableAt());

      // Release blocking turn, advance clock, and run background start() with fast heartbeat
      env.turns.unclaim(env.rootThreadId, blockingTurn.turn());
      env.now.set(rescheduled.availableAt());

      var executed = new CountDownLatch(1);
      var allowFinish = new CountDownLatch(1);
      var initialLeaseRef = new AtomicReference<Instant>();
      try (var bgWorker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                initialLeaseRef.set(ctx.wake().leaseUntil());
                env.now.set(env.now.get().plusSeconds(10));
                executed.countDown();
                try {
                  allowFinish.await(2, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
                return WakeExecutor.WakeOutcome.done();
              },
              "worker-bg",
              Duration.ofSeconds(60),
              Duration.ofMillis(40),
              Duration.ofMillis(20),
              Duration.ofSeconds(5),
              3)) {
        bgWorker.start();
        assertTrue(executed.await(3, TimeUnit.SECONDS), "background worker must claim due wake");
        var initialLease = initialLeaseRef.get();
        assertNotNull(initialLease);
        var renewed = false;
        var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
        while (System.nanoTime() < deadline) {
          var current = env.wakes.findById(wake.id()).orElseThrow().leaseUntil();
          if (current != null && current.isAfter(initialLease)) {
            renewed = true;
            break;
          }
          Thread.sleep(15);
        }
        assertTrue(renewed, "heartbeat virtual thread must extend lease_until");
        allowFinish.countDown();
        var doneDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
        while (System.nanoTime() < doneDeadline
            && env.wakes.findById(wake.id()).orElseThrow().status() != WakeStatus.DONE) {
          Thread.sleep(10);
        }
      }

      assertEquals(WakeStatus.DONE, env.wakes.findById(wake.id()).orElseThrow().status());
    }
    ClosesWhatItOpens.assertClosed("WakeWorker lifecycle and ColdTraceStore", before);
  }

  @Test
  void lostLeaseStaleWorkerCannotCloseNewerTurnResetFailuresOrEnqueueDuplicateChildSettled() {
    try (var env = new WakeEnv(tempDir.resolve("split-brain"))) {
      var routine =
          env.routines
              .create(
                  env.adaId,
                  new CreateSpec(
                      "guarded-routine",
                      "Guarded Routine",
                      "Tests lease fencing",
                      true,
                      TriggerKind.SCHEDULE,
                      "0 9 * * *",
                      "UTC",
                      env.channelId,
                      env.adaId,
                      "claude-code",
                      "Run",
                      ThreadMode.REUSE_THREAD,
                      100L,
                      ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();
      // Record 2 prior hard failures on the routine so we verify stale worker CANNOT reset them
      env.routines.recordHardFailure(routine.id(), "prior failure", 3);
      env.routines.recordHardFailure(routine.id(), "prior failure", 3);

      var child = env.threads.createChild(env.channelId, env.rootThreadId, "Child Task", env.adaId);
      env.attachAgent(child.id(), "claude-code");

      var wake =
          env.wakes
              .enqueue(
                  "claude-code",
                  child.id(),
                  WakeStore.TriggerKind.SCHEDULE,
                  "sb:1",
                  YamlUtil.dumpJson(Map.of("routine_id", routine.id())),
                  env.now.get(),
                  3)
              .wake();

      var takeoverTurnRef = new AtomicReference<TurnStore.Claimed>();
      try (var staleWorker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                // Simulate lease expiry + takeover by worker-2 mid-execution!
                var staleTurn = ctx.turn();
                env.turns.releaseTurn(staleTurn.threadId(), staleTurn.turn(), env.now.get());
                env.now.set(env.now.get().plusSeconds(120));
                var reclaimed =
                    env.wakes.claimNext("worker-2", Duration.ofSeconds(90)).orElseThrow();
                assertEquals(wake.id(), reclaimed.id());
                var newerTurn =
                    env.turns
                        .claimProactive(
                            child.id(),
                            "claude-code",
                            staleTurn.session(),
                            reclaimed.id() + "#" + reclaimed.attempt(),
                            null)
                        .orElseThrow();
                takeoverTurnRef.set(newerTurn);
                // Now stale worker finishes and returns DONE — all side effects must be fenced!
                return WakeExecutor.WakeOutcome.done(500L, 200L, 1000L, "stale-done");
              },
              "stale-worker")) {
        assertTrue(staleWorker.processOne());
      }

      // Takeover worker's newer turn MUST still be open!
      assertNotNull(takeoverTurnRef.get());
      assertTrue(
          env.threads.findShared(child.id()).orElseThrow().turnOpen(),
          "stale worker must never close takeover worker's newer turn");
      assertEquals(
          "worker-2",
          env.wakes.findById(wake.id()).orElseThrow().leaseOwner(),
          "stale worker must never overwrite takeover worker's running lease");
      assertEquals(
          2,
          env.routines.findById(routine.id()).orElseThrow().consecutiveFailures(),
          "stale worker must never reset routine consecutive_failures");
      assertEquals(
          List.of(),
          env.wakes.listByThread(env.rootThreadId),
          "stale worker must never enqueue child_settled on parent thread");
    }
  }

  @Test
  void lostLeaseWorkerReleasesItsOwnStillOpenTurnSoThreadNeverWedges() {
    try (var env = new WakeEnv(tempDir.resolve("lost-lease-release"))) {
      var wake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.MANUAL,
                  null,
                  "{}",
                  env.now.get(),
                  3)
              .wake();
      try (var staleWorker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                // Lease expires while staleWorker's own turn T1 is STILL open; worker-2 takes over
                // and reschedules because T1 is open.
                env.now.set(env.now.get().plusSeconds(120));
                try (var worker2 =
                    new WakeWorker(
                        env.stores,
                        cmd -> PrecheckRunner.PrecheckOutcome.wake(),
                        c -> WakeExecutor.WakeOutcome.done(1L, 1L, 1L, "ok"),
                        "worker-2")) {
                  assertTrue(worker2.processOne());
                }
                assertEquals(
                    WakeStatus.PENDING, env.wakes.findById(wake.id()).orElseThrow().status());
                // Now staleWorker finishes without its lease — it must release its own turn T1.
                return WakeExecutor.WakeOutcome.done(10L, 5L, 50L, "late-done");
              },
              "stale-worker")) {
        assertTrue(staleWorker.processOne());
      }

      assertFalse(
          env.threads.findShared(env.rootThreadId).orElseThrow().turnOpen(),
          "lost-lease worker must release its own open turn so the thread never wedges");
      // Next tick by worker-2 now claims and completes cleanly!
      env.now.set(env.now.get().plusSeconds(30));
      try (var worker2 =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              c -> WakeExecutor.WakeOutcome.done(10L, 5L, 50L, "recovered"),
              "worker-2")) {
        assertTrue(worker2.processOne());
      }
      assertEquals(WakeStatus.DONE, env.wakes.findById(wake.id()).orElseThrow().status());
    }
  }

  @Test
  void guardsRejectUntrustedPayloadPrecheckDisabledRoutinesPausedArchivedChannelsAndErrors() {
    try (var env = new WakeEnv(tempDir.resolve("guards"))) {
      // Constructor rejects heartbeatInterval >= leaseDuration
      assertThrows(
          IllegalArgumentException.class,
          () ->
              new WakeWorker(
                  env.stores,
                  cmd -> PrecheckRunner.PrecheckOutcome.wake(),
                  ctx -> WakeExecutor.WakeOutcome.done(),
                  "bad-cfg",
                  Duration.ofSeconds(10),
                  Duration.ofSeconds(10),
                  Duration.ofMillis(50),
                  Duration.ofSeconds(5),
                  3));

      // 1) Untrusted payload precheck_command is NEVER executed
      var precheckInvoked = new AtomicInteger();
      var injectedWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.WEBHOOK,
                  null,
                  YamlUtil.dumpJson(Map.of("precheck_command", "rm -rf /")),
                  env.now.get(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> {
                precheckInvoked.incrementAndGet();
                return PrecheckRunner.PrecheckOutcome.skip(1, "should not run");
              },
              ctx -> WakeExecutor.WakeOutcome.done(),
              "w-inject")) {
        assertTrue(worker.processOne());
      }
      assertEquals(
          0, precheckInvoked.get(), "untrusted payload precheck_command must never be executed");
      assertEquals(WakeStatus.DONE, env.wakes.findById(injectedWake.id()).orElseThrow().status());

      // 2) Disabled routine skips without running precheck or opening a turn
      var disabledRoutine =
          env.routines
              .create(
                  env.adaId,
                  new CreateSpec(
                      "disabled-r",
                      "Disabled",
                      "",
                      false,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      env.channelId,
                      env.adaId,
                      "claude-code",
                      "Run",
                      ThreadMode.REUSE_THREAD,
                      100L,
                      ApprovalPolicy.AUTO,
                      "echo should-not-run",
                      true),
                  true)
              .value()
              .routine();
      var disabledWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.SCHEDULE,
                  null,
                  YamlUtil.dumpJson(Map.of("routine_id", disabledRoutine.id())),
                  env.now.get(),
                  3)
              .wake();
      var execCalls = new AtomicInteger();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> {
                precheckInvoked.incrementAndGet();
                return PrecheckRunner.PrecheckOutcome.wake();
              },
              ctx -> {
                execCalls.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              "w-disabled")) {
        assertTrue(worker.processOne());
      }
      assertEquals(0, precheckInvoked.get());
      assertEquals(0, execCalls.get());
      assertEquals(
          WakeStatus.SKIPPED_PRECHECK,
          env.wakes.findById(disabledWake.id()).orElseThrow().status());

      // 3) Paused channel skips without opening a turn
      env.channels.updateChannel(env.adaId, env.channelId, false, null, true);
      var pausedWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.MANUAL,
                  null,
                  "{}",
                  env.now.get(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                execCalls.incrementAndGet();
                return WakeExecutor.WakeOutcome.done();
              },
              "w-paused")) {
        assertTrue(worker.processOne());
      }
      assertEquals(0, execCalls.get());
      assertEquals(
          WakeStatus.SKIPPED_PRECHECK, env.wakes.findById(pausedWake.id()).orElseThrow().status());
      env.channels.updateChannel(env.adaId, env.channelId, false, null, false);

      // 4) Unattached agent fails permanently WITHOUT creating an orphan chat_sessions row
      var sessionsBefore =
          env.db
              .queryOne("SELECT COUNT(*) FROM chat_sessions", row -> row.integer(0))
              .orElseThrow();
      var unattachedWake =
          env.wakes
              .enqueue(
                  "codex",
                  env.rootThreadId,
                  WakeStore.TriggerKind.MANUAL,
                  null,
                  "{}",
                  env.now.get(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> WakeExecutor.WakeOutcome.done(),
              "w-unattached")) {
        assertTrue(worker.processOne());
      }
      assertEquals(
          WakeStatus.DEAD_LETTER, env.wakes.findById(unattachedWake.id()).orElseThrow().status());
      assertEquals(
          sessionsBefore,
          env.db
              .queryOne("SELECT COUNT(*) FROM chat_sessions", row -> row.integer(0))
              .orElseThrow(),
          "unattached agent failure must not create an orphan chat_sessions row");

      // 5) Error thrown inside executor cleans up turn & dead-letters wake before re-throwing
      var errWake =
          env.wakes
              .enqueue(
                  "claude-code",
                  env.rootThreadId,
                  WakeStore.TriggerKind.MANUAL,
                  null,
                  "{}",
                  env.now.get(),
                  3)
              .wake();
      try (var worker =
          new WakeWorker(
              env.stores,
              cmd -> PrecheckRunner.PrecheckOutcome.wake(),
              ctx -> {
                throw new AssertionError("simulated fatal error");
              },
              "w-error")) {
        assertThrows(AssertionError.class, worker::processOne);
      }
      assertEquals(WakeStatus.DEAD_LETTER, env.wakes.findById(errWake.id()).orElseThrow().status());
      assertFalse(
          env.threads.findShared(env.rootThreadId).orElseThrow().turnOpen(),
          "turn must be released even when executor throws an Error");
    }
  }

  private static final class WakeEnv implements AutoCloseable {
    final AtomicReference<Instant> now =
        new AtomicReference<>(Instant.parse("2026-12-17T06:00:00Z"));
    final Sqlite db;
    final StreamLog streamLog;
    final ChannelStore channels;
    final WakeStore wakes;
    final RoutineStore routines;
    final ThreadStore threads;
    final TurnStore turns;
    final ChatStore chats;
    final DatabaseCatalog catalog;
    final ColdTraceStore traces;
    final InboxStore inbox;
    final WakeStores stores;
    final String adaId;
    final String channelId;
    final String rootThreadId;

    WakeEnv(Path dir) {
      try {
        Files.createDirectories(dir);
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
      this.db = Sqlite.open(dir.resolve("sail.db"));
      new SchemaManager(db).migrate();
      this.streamLog = new StreamLog(db, StreamLog.Listener.NONE);
      var fdes = new FdeStore(db);
      this.channels = new ChannelStore(db, streamLog);
      this.threads = new ThreadStore(db, streamLog);
      this.turns = new TurnStore(db, streamLog);
      this.chats = new ChatStore(db);
      this.catalog = new DatabaseCatalog(db);
      this.wakes = new WakeStore(db, now::get);
      this.routines = new RoutineStore(db, now::get);
      this.traces = new ColdTraceStore(dir.resolve("traces"), now::get);
      this.inbox = new InboxStore(db, streamLog, now::get);
      this.stores =
          new WakeStores(wakes, routines, threads, turns, chats, catalog, traces, inbox, now::get);

      this.adaId = fdes.add("ada", "Ada", "ada@standardapplied.com", "admin").id();
      Actor.run(
          Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
      DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");
      this.channelId = channels.createChannel(adaId, "ch-ops", "ops").value().id();
      this.rootThreadId =
          threads
              .createThread(
                  adaId,
                  channelId,
                  "t-root",
                  "Ops Desk",
                  "Initialized",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "claude-code")
              .value()
              .id();
    }

    void attachAgent(String threadId, String agent) {
      db.transaction(
          () -> {
            db.execute(
                "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at)"
                    + " VALUES (?1, ?2, 0, ?3)",
                threadId,
                agent,
                now.get().toEpochMilli());
            db.execute("UPDATE threads SET agent = ?1 WHERE id = ?2", agent, threadId);
          });
    }

    String openSession(String threadId, String harness) {
      var sessionId = "sess-" + threadId + "-" + harness;
      chats.open(
          new ChatStore.Chat(
              sessionId, adaId, "app", "main", harness, "default", false, null, false, false, 0L,
              now.get(), null, threadId));
      return sessionId;
    }

    @Override
    public void close() {
      traces.close();
      db.close();
    }
  }
}
