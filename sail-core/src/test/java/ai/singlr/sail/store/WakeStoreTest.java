/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.WakeStore.FailureOutcome;
import ai.singlr.sail.store.WakeStore.TriggerKind;
import ai.singlr.sail.store.WakeStore.WakeStatus;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** Unit tests for {@link WakeStore} coalescing, leasing, recovery, and retry backoff invariants. */
class WakeStoreTest {

  private Sqlite db;
  private AtomicReference<Instant> now;
  private WakeStore wakes;
  private String thread1;
  private String thread2;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    now = new AtomicReference<>(Instant.parse("2026-12-17T06:00:00Z"));
    wakes = new WakeStore(db, now::get);

    var streamLog = new StreamLog(db, StreamLog.Listener.NONE);
    var fdes = new FdeStore(db);
    var channels = new ChannelStore(db, streamLog);
    var threads = new ThreadStore(db, streamLog);
    var adaId = fdes.add("ada", "Ada", "ada@standardapplied.com", "admin").id();
    var channelId = channels.createChannel(adaId, "ch-1", "ops").value().id();
    thread1 =
        threads
            .createThread(
                adaId,
                channelId,
                "t-1",
                "Thread 1",
                "Start",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
    thread2 =
        threads
            .createThread(
                adaId,
                channelId,
                "t-2",
                "Thread 2",
                "Start",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void burstEnqueuesCoalesceIntoSinglePendingWakeKeepingEarliestAvailableAt() {
    var base = now.get();
    var first =
        wakes.enqueue(
            "claude-code",
            thread1,
            TriggerKind.EVENT,
            "pr-burst:42",
            "{\"seq\":0}",
            base.plusSeconds(30),
            3);
    assertFalse(first.coalesced());

    for (var i = 1; i < 12; i++) {
      now.set(base.plusSeconds(i));
      var avail = i == 5 ? base.plusSeconds(5) : base.plusSeconds(60 + i);
      var res =
          wakes.enqueue(
              "claude-code",
              thread1,
              TriggerKind.EVENT,
              "pr-burst:42",
              "{\"seq\":" + i + "}",
              avail,
              3);
      assertTrue(res.coalesced(), "enqueue #" + i + " must coalesce into existing pending wake");
      assertEquals(first.wake().id(), res.wake().id());
    }

    var all = wakes.listByThread(thread1);
    assertEquals(1, all.size(), "12 burst enqueues must collapse into 1 pending wake");
    var stored = all.getFirst();
    assertEquals("{\"seq\":11}", stored.payloadJson(), "latest payload wins on coalesce");
    assertEquals(base.plusSeconds(5), stored.availableAt(), "earliest available_at is preserved");
    assertEquals(WakeStatus.PENDING, stored.status());
  }

  @Test
  void singleActiveRunningWakePerAgentInvariantAndLeaseRenewal() {
    var base = now.get();
    var a1 =
        wakes.enqueue("agent-a", thread1, TriggerKind.SCHEDULE, null, "{\"n\":1}", base, 3).wake();
    var a2 =
        wakes
            .enqueue(
                "agent-a", thread2, TriggerKind.SCHEDULE, null, "{\"n\":2}", base.plusMillis(10), 3)
            .wake();
    var b1 =
        wakes
            .enqueue(
                "agent-b", thread2, TriggerKind.MANUAL, null, "{\"n\":3}", base.plusMillis(20), 3)
            .wake();
    now.set(base.plusMillis(20));

    var claimedA1 = wakes.claimNext("worker-1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(a1.id(), claimedA1.id());
    assertEquals(WakeStatus.RUNNING, claimedA1.status());
    assertEquals(1, claimedA1.attempt());
    assertEquals("worker-1", claimedA1.leaseOwner());
    assertEquals(base.plusMillis(20).plusSeconds(60), claimedA1.leaseUntil());

    // agent-a already has a running wake -> worker-2 skips a2 and claims agent-b's wake instead!
    var claimedB1 = wakes.claimNext("worker-2", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(b1.id(), claimedB1.id());

    // No other agent is free -> claimNext returns empty even though a2 is due
    assertEquals(Optional.empty(), wakes.claimNext("worker-3", Duration.ofSeconds(60)));

    // Lease renewal works only for the current owner while running
    now.set(base.plusSeconds(25));
    assertFalse(wakes.renewLease(a1.id(), "wrong-worker", Duration.ofSeconds(60)));
    assertTrue(wakes.renewLease(a1.id(), "worker-1", Duration.ofSeconds(60)));
    assertEquals(base.plusSeconds(85), wakes.findById(a1.id()).orElseThrow().leaseUntil());

    // Completing a1 frees agent-a so a2 is immediately claimable
    assertFalse(wakes.markDone(a1.id(), "wrong-worker"));
    assertTrue(wakes.markDone(a1.id(), "worker-1"));
    var doneA1 = wakes.findById(a1.id()).orElseThrow();
    assertEquals(WakeStatus.DONE, doneA1.status());
    assertNull(doneA1.leaseOwner());
    assertNull(doneA1.leaseUntil());
    assertFalse(wakes.renewLease(a1.id(), "worker-1", Duration.ofSeconds(60)));

    var claimedA2 = wakes.claimNext("worker-1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(a2.id(), claimedA2.id());
  }

  @Test
  void expiredLeaseRecoversCleanlyIncludingWithCoalescePeer() {
    var base = now.get();
    var w1 =
        wakes
            .enqueue("agent-a", thread1, TriggerKind.SCHEDULE, "hb:1", "{\"v\":1}", base, 3)
            .wake();
    var claimed = wakes.claimNext("crashed-worker", Duration.ofSeconds(30)).orElseThrow();
    assertEquals(w1.id(), claimed.id());

    // Advance past lease expiry -> recovered back to pending and re-claimed by worker-2
    now.set(base.plusSeconds(31));
    var recovered = wakes.claimNext("worker-2", Duration.ofSeconds(30)).orElseThrow();
    assertEquals(w1.id(), recovered.id());
    assertEquals(2, recovered.attempt());
    assertEquals("worker-2", recovered.leaseOwner());

    // Now while w1 is running again, a new pending wake w2 arrives with the SAME coalesce_key.
    var w2 =
        wakes
            .enqueue("agent-a", thread1, TriggerKind.SCHEDULE, "hb:1", "{\"v\":2}", now.get(), 3)
            .wake();
    assertNotEquals(w1.id(), w2.id());

    // Worker-2 crashes too -> recovery must handle coalesce collision cleanly and claim w2!
    now.set(now.get().plusSeconds(35));
    var claimedW2 = wakes.claimNext("worker-3", Duration.ofSeconds(30)).orElseThrow();
    assertEquals(w2.id(), claimedW2.id());
    assertEquals(WakeStatus.FAILED, wakes.findById(w1.id()).orElseThrow().status());

    // Exhausted max_attempts on expired lease -> transitions directly to DEAD_LETTER (no infinite
    // loop!)
    assertTrue(wakes.markDone(claimedW2.id(), "worker-3"));
    var crashLoop =
        wakes.enqueue("agent-a", thread1, TriggerKind.MANUAL, null, "{}", now.get(), 2).wake();
    var c1 = wakes.claimNext("crash-1", Duration.ofSeconds(10)).orElseThrow();
    assertEquals(1, c1.attempt());
    now.set(now.get().plusSeconds(11));
    var c2 = wakes.claimNext("crash-2", Duration.ofSeconds(10)).orElseThrow();
    assertEquals(2, c2.attempt());
    now.set(now.get().plusSeconds(11));
    assertEquals(
        Optional.empty(),
        wakes.claimNext("crash-3", Duration.ofSeconds(10)),
        "expired lease at attempt >= max_attempts must dead-letter instead of re-claiming");
    var dead = wakes.findById(crashLoop.id()).orElseThrow();
    assertEquals(WakeStatus.DEAD_LETTER, dead.status());
    assertTrue(dead.lastError().contains("max attempts"));
  }

  @Test
  void transientFailuresFollowOneFiveFifteenBackoffAndHandleCoalesceCollisionOnRetry() {
    var base = now.get();
    var w =
        wakes
            .enqueue("agent-a", thread1, TriggerKind.WEBHOOK, "hook:1", "{\"v\":1}", base, 4)
            .wake();

    // Attempt 1 -> transient failure -> +1m
    var c1 = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(1, c1.attempt());
    var f1 = wakes.markFailed(c1.id(), "w1", "429 rate limited", true);
    assertEquals(FailureOutcome.RETRY_SCHEDULED, f1.outcome());
    assertEquals(base.plus(Duration.ofMinutes(1)), f1.nextAvailableAt());
    // Coalescing a new event into a pending wake in retry backoff preserves the backoff
    // available_at
    var coalescedInBackoff =
        wakes.enqueue("agent-a", thread1, TriggerKind.WEBHOOK, "hook:1", "{\"v\":2}", base, 4);
    assertTrue(coalescedInBackoff.coalesced());
    assertEquals(
        base.plus(Duration.ofMinutes(1)),
        coalescedInBackoff.wake().availableAt(),
        "coalescing into a retry-backoff wake must preserve its backoff window");
    assertEquals("{\"v\":2}", coalescedInBackoff.wake().payloadJson());
    assertEquals(Optional.empty(), wakes.claimNext("w1", Duration.ofSeconds(60)));

    // Attempt 2 at +1m -> transient failure -> +5m
    now.set(base.plus(Duration.ofMinutes(1)));
    var c2 = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(2, c2.attempt());
    var f2 = wakes.markFailed(c2.id(), "w1", "429 again", true);
    assertEquals(FailureOutcome.RETRY_SCHEDULED, f2.outcome());
    assertEquals(now.get().plus(Duration.ofMinutes(5)), f2.nextAvailableAt());

    // Attempt 3 at +6m -> transient failure -> +15m
    now.set(now.get().plus(Duration.ofMinutes(5)));
    var c3 = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(3, c3.attempt());
    var f3 = wakes.markFailed(c3.id(), "w1", "503 upstream", true);
    assertEquals(FailureOutcome.RETRY_SCHEDULED, f3.outcome());
    assertEquals(now.get().plus(Duration.ofMinutes(15)), f3.nextAvailableAt());

    // Attempt 4 (max_attempts=4) -> dead_letter
    now.set(now.get().plus(Duration.ofMinutes(15)));
    var c4 = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(4, c4.attempt());
    var f4 = wakes.markFailed(c4.id(), "w1", "503 still down", true);
    assertEquals(FailureOutcome.DEAD_LETTER, f4.outcome());
    assertNull(f4.nextAvailableAt());
    assertEquals(WakeStatus.DEAD_LETTER, wakes.findById(w.id()).orElseThrow().status());

    // Coalesce collision on transient retry: running wA fails transiently while pending wB shares
    // key
    var wA =
        wakes
            .enqueue("agent-a", thread1, TriggerKind.EVENT, "shared-key", "{\"a\":1}", now.get(), 3)
            .wake();
    var claimedA = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    var wB =
        wakes
            .enqueue("agent-a", thread1, TriggerKind.EVENT, "shared-key", "{\"b\":2}", now.get(), 3)
            .wake();
    assertNotEquals(wA.id(), wB.id());

    var collisionRetry = wakes.markFailed(claimedA.id(), "w1", "429 burst", true);
    assertEquals(FailureOutcome.RETRY_SCHEDULED, collisionRetry.outcome());
    assertEquals(now.get().plus(Duration.ofMinutes(1)), collisionRetry.nextAvailableAt());
    assertEquals(WakeStatus.FAILED, wakes.findById(wA.id()).orElseThrow().status());
    var pendingB = wakes.findById(wB.id()).orElseThrow();
    assertEquals(WakeStatus.PENDING, pendingB.status());
    assertEquals(now.get().plus(Duration.ofMinutes(1)), pendingB.availableAt());
  }

  @Test
  void hardFailureDeadLettersImmediatelyAndRescheduleAndSkipWorkCleanly() {
    var base = now.get();
    var hard = wakes.enqueue("agent-a", thread1, TriggerKind.MANUAL, null, "{}", base, 3).wake();
    var cHard = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    var res = wakes.markFailed(cHard.id(), "w1", "invalid credentials", false);
    assertEquals(FailureOutcome.DEAD_LETTER, res.outcome());
    assertEquals(WakeStatus.DEAD_LETTER, wakes.findById(hard.id()).orElseThrow().status());
    assertEquals(
        FailureOutcome.NOT_OWNED, wakes.markFailed(hard.id(), "w1", "late", false).outcome());

    // Reschedule restores attempt count so busy-thread deferrals don't consume retries
    var busy = wakes.enqueue("agent-a", thread1, TriggerKind.SCHEDULE, null, "{}", base, 3).wake();
    var cBusy = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    assertEquals(1, cBusy.attempt());
    assertTrue(wakes.reschedule(cBusy.id(), "w1", Duration.ofSeconds(15), "turn open"));
    var afterReschedule = wakes.findById(busy.id()).orElseThrow();
    assertEquals(WakeStatus.PENDING, afterReschedule.status());
    assertEquals(0, afterReschedule.attempt());
    assertEquals(base.plusSeconds(15), afterReschedule.availableAt());

    // Skip precheck marks skipped_precheck and releases lease
    now.set(base.plusSeconds(15));
    var cSkip = wakes.claimNext("w1", Duration.ofSeconds(60)).orElseThrow();
    assertTrue(wakes.markSkippedPrecheck(cSkip.id(), "w1", "exit=1 nothing new"));
    var skipped = wakes.findById(busy.id()).orElseThrow();
    assertEquals(WakeStatus.SKIPPED_PRECHECK, skipped.status());
    assertEquals("exit=1 nothing new", skipped.lastError());
    assertNull(skipped.leaseOwner());
  }
}
