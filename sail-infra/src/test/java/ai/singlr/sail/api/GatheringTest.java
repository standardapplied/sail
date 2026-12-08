/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

class GatheringTest {

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void piecesWithinWindowMergeAndDeliverWhenDelayReleases() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var entered = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    var delivered = new CountDownLatch(1);
    var threadName = new AtomicReference<String>();
    var out = new CopyOnWriteArrayList<String>();
    var gathering =
        new Gathering<String>(
            new Object(),
            "sail-test-gather",
            clock::instant,
            duration -> {
              assertEquals(LiveMembers.DELTA_WINDOW, duration);
              threadName.set(Thread.currentThread().getName());
              entered.countDown();
              release.await();
            },
            (a, b) -> Optional.of(a + b),
            piece -> {
              out.add(piece);
              delivered.countDown();
            });

    gathering.take("hel");
    assertTrue(entered.await(5, TimeUnit.SECONDS));
    clock.advance(LiveMembers.DELTA_WINDOW.minusMillis(1));
    gathering.take("lo");
    assertEquals(List.of(), out);

    release.countDown();
    assertTrue(delivered.await(5, TimeUnit.SECONDS));
    assertEquals(List.of("hello"), out);
    assertEquals("sail-test-gather", threadName.get());
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void windowExpiryRefusedJoinAndExplicitFlushDeliverPromptly() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var release = new CountDownLatch(1);
    var out = new CopyOnWriteArrayList<String>();
    var gathering =
        new Gathering<String>(
            new Object(),
            "sail-test-split",
            clock::instant,
            duration -> release.await(),
            (a, b) -> b.equals("!") ? Optional.empty() : Optional.of(a + b),
            out::add);

    gathering.take("a");
    gathering.take("b");
    assertEquals(List.of(), out);

    gathering.take("!");
    assertEquals(List.of("ab"), out);

    clock.advance(LiveMembers.DELTA_WINDOW);
    gathering.take("c");
    assertEquals(List.of("ab", "!"), out);

    gathering.flush();
    gathering.flush();
    assertEquals(List.of("ab", "!", "c"), out);

    release.countDown();
  }

  @Test
  @Timeout(value = 10, unit = TimeUnit.SECONDS)
  void interruptedDelayStopsWithoutFlushing() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var interrupted = new CountDownLatch(1);
    var out = new CopyOnWriteArrayList<String>();
    var gathering =
        new Gathering<String>(
            new Object(),
            "sail-test-interrupt",
            clock::instant,
            duration -> {
              try {
                throw new InterruptedException("stop");
              } finally {
                interrupted.countDown();
              }
            },
            (a, b) -> Optional.of(a + b),
            out::add);

    gathering.take("held");
    assertTrue(interrupted.await(5, TimeUnit.SECONDS));
    assertEquals(List.of(), out);

    gathering.flush();
    assertEquals(List.of("held"), out);
  }
}
