/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.HostOperations;
import ai.singlr.sail.api.HostPty;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import java.lang.reflect.Proxy;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;

class TerminalSessionsDebouncerTest {

  @Test
  void coalescesRapidUpdatesPerWorkspaceAndRunsDistinctWorkspacesIndependently() throws Exception {
    var emitted = new CopyOnWriteArrayList<String>();
    var bothDone = new CountDownLatch(2);
    try (var debouncer = new TerminalSessionsDebouncer(Duration.ofMillis(250))) {
      var wsA = new TerminalSessionsDebouncer.Key("acme", "ws-a", "sam");
      var wsB = new TerminalSessionsDebouncer.Key("acme", "ws-b", "sam");
      for (var i = 0; i < 6; i++) {
        var n = i;
        debouncer.schedule(
            wsA,
            () -> {
              emitted.add("a-" + n);
              bothDone.countDown();
            });
      }
      debouncer.schedule(
          wsB,
          () -> {
            emitted.add("b-0");
            bothDone.countDown();
          });
      assertTrue(bothDone.await(5, TimeUnit.SECONDS), "expected both workspaces to emit");
      Thread.sleep(300);
      assertEquals(2, emitted.size(), "burst on ws-a should coalesce to one emit: " + emitted);
      assertTrue(emitted.contains("a-5"), "trailing callback wins: " + emitted);
      assertTrue(emitted.contains("b-0"), emitted.toString());
    }

    // Continuous burst past 4x debounce still flushes instead of starving indefinitely.
    var flushed = new CountDownLatch(1);
    try (var debouncer = new TerminalSessionsDebouncer(Duration.ofMillis(30))) {
      var ws = new TerminalSessionsDebouncer.Key("acme", "ws-burst", "sam");
      var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
      while (flushed.getCount() > 0 && System.nanoTime() < deadline) {
        debouncer.schedule(ws, flushed::countDown);
        Thread.sleep(10);
      }
      assertEquals(0, flushed.getCount(), "continuous burst must flush at max-wait cap");
    }
  }

  @Test
  void swallowsFailuresAndCancelsPendingWorkOnClose() throws Exception {
    var calls = new AtomicInteger();
    var firstRan = new CountDownLatch(1);
    var secondDone = new CountDownLatch(1);
    try (var debouncer = new TerminalSessionsDebouncer(Duration.ofMillis(25))) {
      var key = new TerminalSessionsDebouncer.Key("acme", "ws-err", "sam");
      debouncer.schedule(
          key,
          () -> {
            calls.incrementAndGet();
            firstRan.countDown();
            throw new IllegalStateException("boom");
          });
      assertTrue(firstRan.await(5, TimeUnit.SECONDS), "first failing callback should run");
      assertEquals(1, calls.get());
      debouncer.schedule(
          key,
          () -> {
            calls.incrementAndGet();
            secondDone.countDown();
          });
      assertTrue(secondDone.await(5, TimeUnit.SECONDS), "subsequent schedule still runs");
      assertEquals(2, calls.get());
    }

    // Hold the worker inside an in-flight callback so the second callback is deterministically
    // queued before close(), eliminating any wall-clock race between schedule() and close().
    var afterClose = new AtomicInteger();
    var inFirst = new CountDownLatch(1);
    var releaseFirst = new CountDownLatch(1);
    var closed = new TerminalSessionsDebouncer(Duration.ofMillis(20));
    var key = new TerminalSessionsDebouncer.Key("acme", "ws-c", "sam");
    closed.schedule(
        key,
        () -> {
          inFirst.countDown();
          try {
            var unused = releaseFirst.await(5, TimeUnit.SECONDS);
          } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
          }
        });
    assertTrue(inFirst.await(5, TimeUnit.SECONDS), "first callback should enter");
    closed.schedule(key, afterClose::incrementAndGet);
    closed.close();
    closed.schedule(key, afterClose::incrementAndGet);
    releaseFirst.countDown();
    Thread.sleep(80);
    assertEquals(0, afterClose.get(), "closed debouncer must not emit pending or new callbacks");
  }

  @Test
  void ptyHostAccessDebouncesProgramChangesAndSkipsSignInTemplatesAndLocal() throws Exception {
    var notified = new CopyOnWriteArrayList<String>();
    var latch = new CountDownLatch(1);
    var pty =
        (HostPty)
            Proxy.newProxyInstance(
                HostPty.class.getClassLoader(),
                new Class<?>[] {HostPty.class},
                (proxy, method, args) -> {
                  if ("notifyTerminalSessionsChanged".equals(method.getName())) {
                    notified.add(args[0] + "/" + args[1] + "/" + args[2]);
                    latch.countDown();
                  }
                  return null;
                });
    var ops =
        (HostOperations)
            Proxy.newProxyInstance(
                HostOperations.class.getClassLoader(),
                new Class<?>[] {HostOperations.class},
                (proxy, method, args) -> "pty".equals(method.getName()) ? pty : null);

    try (var access =
        new PtyHostAccess(() -> ops, new TerminalSessionsDebouncer(Duration.ofMillis(35)))) {
      // Sign-in, local (blank project/workspace), and template workspaces must be skipped.
      access.programChanged(
          new PtySession.Origin(
              "s-sign",
              "i1",
              "sam",
              "acme",
              "",
              List.of("claude"),
              "ws-1",
              new PtyMessage.Agent("claude-code", "", true, true)));
      access.programChanged(new PtySession.Origin("s-local", "i2", "sam", "", "", List.of("bash")));
      access.programChanged(
          new PtySession.Origin(
              "s-tpl",
              "i3",
              "sam",
              "acme",
              "",
              List.of("bash"),
              PtyMessage.TEMPLATE_PLACE,
              PtyMessage.Agent.NONE));

      // Real Cloud thread workspace bursts coalesce to one notification.
      var real =
          new PtySession.Origin(
              "s-real", "i4", "sam", "acme", "", List.of("bash"), "th-42", PtyMessage.Agent.NONE);
      access.programChanged(real);
      access.programChanged(real);
      access.programChanged(real);

      assertTrue(latch.await(5, TimeUnit.SECONDS), "expected debounced notification");
      Thread.sleep(100);
      assertEquals(List.of("acme/th-42/sam"), notified);

      // Attention changes use the exact same debounce and workspace filter.
      notified.clear();
      access.attentionChanged(
          new PtySession.Origin(
              "s-sign",
              "i1",
              "sam",
              "acme",
              "",
              List.of("claude"),
              "ws-1",
              new PtyMessage.Agent("claude-code", "", true, true)));
      access.attentionChanged(
          new PtySession.Origin("s-local", "i2", "sam", "", "", List.of("bash")));
      access.attentionChanged(
          new PtySession.Origin(
              "s-tpl",
              "i3",
              "sam",
              "acme",
              "",
              List.of("bash"),
              PtyMessage.TEMPLATE_PLACE,
              PtyMessage.Agent.NONE));
      access.attentionChanged(real);
      access.attentionChanged(real);
      var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5);
      while (notified.isEmpty() && System.nanoTime() < deadline) {
        Thread.sleep(10);
      }
      Thread.sleep(100);
      assertEquals(List.of("acme/th-42/sam"), notified);
    }
  }
}
