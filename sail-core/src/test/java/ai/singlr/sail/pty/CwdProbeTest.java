/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Duration;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

class CwdProbeTest {

  @Test
  void parseParentPidHandlesSpacesAndParenthesesInProcessName() {
    assertEquals(42L, CwdProbe.parseParentPid("100 (bash) S 42 100 100 34816 100 0"));
    assertEquals(
        777L, CwdProbe.parseParentPid("999 (my (weird) proc) name) S 777 999 100 34816 999 0"));
    assertEquals(-1L, CwdProbe.parseParentPid(null));
    assertEquals(-1L, CwdProbe.parseParentPid("100 no-parens"));
    assertEquals(-1L, CwdProbe.parseParentPid("100 (short) S"));
    assertEquals(-1L, CwdProbe.parseParentPid("100 (bad) S notanumber 1"));
  }

  @Test
  void isValidPathAcceptsLiveAbsolutePathsAndRejectsRelativeOrDeleted() {
    assertTrue(CwdProbe.isValidPath("/home/dev/workspace"));
    assertTrue(CwdProbe.isValidPath("/home/dev/my folder"));
    assertFalse(CwdProbe.isValidPath(null));
    assertFalse(CwdProbe.isValidPath(""));
    assertFalse(CwdProbe.isValidPath("relative/path"));
    assertFalse(CwdProbe.isValidPath("/tmp/gone (deleted)"));
  }

  @Test
  void watcherNeverPollsWhileIdleAndDebouncesAfterInput() throws Exception {
    var calls = new AtomicInteger();
    var seen = new CopyOnWriteArrayList<String>();
    var reported = new CountDownLatch(1);
    var watcher =
        new CwdWatcher(
            "idle-test",
            () -> {
              calls.incrementAndGet();
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace/sub", true));
            },
            "",
            Duration.ofMillis(40),
            Duration.ofMillis(80),
            () -> true,
            path -> {
              seen.add(path);
              reported.countDown();
            });
    try {
      for (var i = 0; i < 5; i++) {
        watcher.noteOutput();
      }
      Thread.sleep(100);
      assertEquals(0, calls.get(), "output without input must never trigger a probe");

      watcher.noteInput();
      watcher.noteOutput();
      watcher.noteOutput();
      assertTrue(reported.await(5, TimeUnit.SECONDS), "expected debounced probe after quiet");
      assertEquals(List.of("/home/dev/workspace/sub"), seen);
      assertEquals(1, calls.get());
    } finally {
      watcher.stop();
    }
  }

  @Test
  void watcherReprobesWhenForegroundCommandExitsAndPrintsPrompt() throws Exception {
    var reading = new AtomicReference<>(new CwdProbe.Reading("/home/dev/workspace", false));
    var calls = new AtomicInteger();
    var firstProbe = new CountDownLatch(1);
    var secondCwd = new CountDownLatch(1);
    var seen = new CopyOnWriteArrayList<String>();
    var watcher =
        new CwdWatcher(
            "fg-test",
            () -> {
              calls.incrementAndGet();
              firstProbe.countDown();
              return Optional.of(reading.get());
            },
            "",
            Duration.ofMillis(30),
            Duration.ofMillis(40),
            () -> true,
            path -> {
              seen.add(path);
              if (path.equals("/home/dev/workspace/after")) {
                secondCwd.countDown();
              }
            });
    try {
      watcher.noteInput();
      watcher.noteOutput();
      assertTrue(firstProbe.await(5, TimeUnit.SECONDS));
      Thread.sleep(120);
      assertEquals(1, calls.get(), "silent foreground command must not be polled");

      reading.set(new CwdProbe.Reading("/home/dev/workspace/after", true));
      watcher.noteOutput();
      assertTrue(secondCwd.await(5, TimeUnit.SECONDS));
      assertEquals("/home/dev/workspace/after", seen.getLast());
    } finally {
      watcher.stop();
    }
  }

  @Test
  void outputArrivingDuringInFlightProbeNeverLosesFollowUpCheck() throws Exception {
    var inProbe = new CountDownLatch(1);
    var releaseProbe = new CountDownLatch(1);
    var followUpSawNewCwd = new CountDownLatch(1);
    var calls = new AtomicInteger();
    var watcher =
        new CwdWatcher(
            "inflight-output-test",
            () -> {
              var n = calls.incrementAndGet();
              if (n == 1) {
                inProbe.countDown();
                try {
                  var unused = releaseProbe.await(5, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
                return Optional.of(new CwdProbe.Reading("/home/dev/workspace", false));
              }
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace/after-cd", true));
            },
            "",
            Duration.ofMillis(20),
            Duration.ofMillis(30),
            () -> true,
            path -> {
              if (path.equals("/home/dev/workspace/after-cd")) {
                followUpSawNewCwd.countDown();
              }
            });
    try {
      watcher.noteInput();
      assertTrue(inProbe.await(5, TimeUnit.SECONDS), "first probe entered");
      // Prompt output arrives while the first probe is still blocked in flight.
      watcher.noteOutput();
      releaseProbe.countDown();
      assertTrue(
          followUpSawNewCwd.await(5, TimeUnit.SECONDS),
          "follow-up probe must run automatically for output that arrived mid-probe");
      assertEquals(2, calls.get());
    } finally {
      watcher.stop();
    }
  }

  @Test
  void newInputImmediatelyShortensLongCooldownWait() throws Exception {
    var firstDone = new CountDownLatch(1);
    var secondDone = new CountDownLatch(1);
    var calls = new AtomicInteger();
    var watcher =
        new CwdWatcher(
            "cooldown-shorten-test",
            () -> {
              if (calls.incrementAndGet() == 1) {
                firstDone.countDown();
                return Optional.of(new CwdProbe.Reading("/home/dev/workspace", false));
              }
              secondDone.countDown();
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace/fast", true));
            },
            "",
            Duration.ofMillis(30),
            Duration.ofSeconds(10),
            () -> true,
            path -> {});
    try {
      watcher.noteInput();
      assertTrue(firstDone.await(5, TimeUnit.SECONDS));
      // Output arms a 10-second cooldown wait.
      watcher.noteOutput();
      Thread.sleep(60);
      var started = System.nanoTime();
      // Fresh input must wake lock.wait immediately instead of waiting out the 10s cooldown.
      watcher.noteInput();
      assertTrue(secondDone.await(2, TimeUnit.SECONDS), "new input must preempt cooldown wait");
      assertTrue(
          TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started) < 2_000,
          "new input must complete well before the 10s cooldown");
    } finally {
      watcher.stop();
    }
  }

  @Test
  void detachedWatcherSkipsProbingUntilSubscriberReattaches() throws Exception {
    var attached = new AtomicBoolean(false);
    var calls = new AtomicInteger();
    var reattachCwd = new CountDownLatch(1);
    var watcher =
        new CwdWatcher(
            "detached-test",
            () -> {
              calls.incrementAndGet();
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace/detached", true));
            },
            "",
            Duration.ofMillis(25),
            Duration.ofMillis(40),
            attached::get,
            path -> {
              if (path.equals("/home/dev/workspace/detached")) {
                reattachCwd.countDown();
              }
            });
    try {
      watcher.noteInput();
      for (var i = 0; i < 5; i++) {
        watcher.noteOutput();
        Thread.sleep(20);
      }
      Thread.sleep(80);
      assertEquals(0, calls.get(), "detached session must invoke probe 0 times");

      attached.set(true);
      watcher.noteAttach();
      assertTrue(reattachCwd.await(5, TimeUnit.SECONDS), "reattach must probe armed folder");
      assertEquals(1, calls.get());
    } finally {
      watcher.stop();
    }
  }

  @Test
  void watcherSerializesInFlightProbeAndStopsCleanly() throws Exception {
    var entered = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var concurrent = new AtomicInteger();
    var maxConcurrent = new AtomicInteger();
    var secondDone = new CountDownLatch(2);
    var watcher =
        new CwdWatcher(
            "serial-test",
            () -> {
              var active = concurrent.incrementAndGet();
              maxConcurrent.accumulateAndGet(active, Math::max);
              entered.countDown();
              try {
                var unused = release.await(5, TimeUnit.SECONDS);
              } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
              } finally {
                concurrent.decrementAndGet();
                secondDone.countDown();
              }
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace", true));
            },
            "",
            Duration.ofMillis(20),
            Duration.ofMillis(40),
            () -> true,
            path -> {});
    try {
      watcher.noteInput();
      assertTrue(entered.await(5, TimeUnit.SECONDS));
      watcher.noteInput();
      watcher.noteOutput();
      release.countDown();
      assertTrue(secondDone.await(5, TimeUnit.SECONDS));
      assertEquals(1, maxConcurrent.get(), "at most one probe may run in-flight per session");
    } finally {
      watcher.stop();
    }
  }

  @Test
  void transientEmptyProbeKeepsForegroundWatcherArmedAndBoundedRetriesStopWhenDead()
      throws Exception {
    var calls = new AtomicInteger();
    var recovered = new CountDownLatch(1);
    var watcher =
        new CwdWatcher(
            "transient-empty",
            () -> {
              var n = calls.incrementAndGet();
              if (n == 1) {
                return Optional.of(new CwdProbe.Reading("/home/dev/workspace", false));
              }
              if (n == 2) {
                return Optional.empty();
              }
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace/recovered", true));
            },
            "",
            Duration.ofMillis(20),
            Duration.ofMillis(30),
            () -> true,
            path -> {
              if (path.equals("/home/dev/workspace/recovered")) {
                recovered.countDown();
              }
            });
    try {
      watcher.noteInput();
      awaitCalls(calls, 1);
      // Output triggers probe #2 which transiently returns empty; watcher must stay armed.
      watcher.noteOutput();
      awaitCalls(calls, 2);
      // Next quiet output (e.g. shell prompt) triggers probe #3 and recovers cleanly.
      watcher.noteOutput();
      assertTrue(recovered.await(5, TimeUnit.SECONDS), "expected recovery after transient empty");
    } finally {
      watcher.stop();
    }

    // Transient empty read while lastInFront == true with mid-probe output also recovers cleanly.
    var frontCalls = new AtomicInteger();
    var frontInProbe = new CountDownLatch(1);
    var frontRelease = new CountDownLatch(1);
    var frontRecovered = new CountDownLatch(1);
    var frontWatcher =
        new CwdWatcher(
            "transient-empty-front",
            () -> {
              if (frontCalls.incrementAndGet() == 1) {
                frontInProbe.countDown();
                try {
                  var unused = frontRelease.await(5, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
                return Optional.empty();
              }
              return Optional.of(new CwdProbe.Reading("/home/dev/workspace/front-ok", true));
            },
            "",
            Duration.ofMillis(15),
            Duration.ofMillis(20),
            () -> true,
            path -> {
              if (path.equals("/home/dev/workspace/front-ok")) {
                frontRecovered.countDown();
              }
            });
    try {
      frontWatcher.noteInput();
      assertTrue(frontInProbe.await(5, TimeUnit.SECONDS), "first probe entered");
      frontWatcher.noteOutput();
      frontRelease.countDown();
      assertTrue(
          frontRecovered.await(5, TimeUnit.SECONDS),
          "transient empty probe with mid-probe output while lastInFront=true must recover");
    } finally {
      frontWatcher.stop();
    }

    // Permanently empty probe stops retrying after MAX_EMPTY_RETRIES consecutive empty reads,
    // even when output arrives mid-probe on the final exhausted retry.
    var deadCalls = new AtomicInteger();
    var finalRetry = 1 + CwdWatcher.MAX_EMPTY_RETRIES + 1;
    var inFinalProbe = new CountDownLatch(1);
    var releaseFinalProbe = new CountDownLatch(1);
    var dead =
        new CwdWatcher(
            "dead-probe",
            () -> {
              var n = deadCalls.incrementAndGet();
              if (n == 1) {
                return Optional.of(new CwdProbe.Reading("/home/dev/workspace", false));
              }
              if (n == finalRetry) {
                inFinalProbe.countDown();
                try {
                  var unused = releaseFinalProbe.await(5, TimeUnit.SECONDS);
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                }
              }
              return Optional.empty();
            },
            "",
            Duration.ofMillis(15),
            Duration.ofMillis(20),
            () -> true,
            path -> {});
    try {
      dead.noteInput();
      awaitCalls(deadCalls, 1);
      for (var i = 1; i <= CwdWatcher.MAX_EMPTY_RETRIES; i++) {
        dead.noteOutput();
        awaitCalls(deadCalls, 1 + i);
      }
      dead.noteOutput();
      assertTrue(inFinalProbe.await(5, TimeUnit.SECONDS), "final empty retry entered");
      // Output arriving while the final exhausted empty retry is in flight must not re-arm.
      dead.noteOutput();
      releaseFinalProbe.countDown();
      for (var i = 0; i < 3; i++) {
        dead.noteOutput();
        Thread.sleep(25);
      }
      Thread.sleep(60);
      assertEquals(finalRetry, deadCalls.get(), "dead probe must stop after bounded empty retries");
    } finally {
      dead.stop();
    }
  }

  private static void awaitCalls(AtomicInteger calls, int min) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
    while (calls.get() < min) {
      if (System.nanoTime() > deadline) {
        throw new AssertionError(
            "timed out waiting for " + min + " calls (got " + calls.get() + ")");
      }
      Thread.sleep(10);
    }
  }
}
