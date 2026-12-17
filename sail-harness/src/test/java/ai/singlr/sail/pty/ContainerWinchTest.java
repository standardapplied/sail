/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Assumptions;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ContainerWinchTest {

  @TempDir Path dir;

  @Test
  void commandUsesContainerPrefixAndWinchScript() throws Exception {
    var captured = new CopyOnWriteArrayList<List<String>>();
    var done = new CountDownLatch(1);
    var scripts =
        new FileScripts(
            command -> {
              captured.add(List.copyOf(command));
              return new ProcessBuilder("true").start();
            },
            new FileScripts.Place(
                container -> List.of("incus", "exec", container, "--"), Duration.ofSeconds(5)),
            "/home/dev");

    ContainerWinch.of(scripts, "acme-dev", "inst-42", ContainerCwdProbe.TIMEOUT, done::countDown)
        .run();
    assertTrue(done.await(5, TimeUnit.SECONDS), "winch command must finish cleanly");
    assertEquals(
        List.of(
            "incus",
            "exec",
            "acme-dev",
            "--",
            "sh",
            "-c",
            ContainerWinch.SCRIPT,
            "sail-winch",
            "inst-42"),
        captured.getFirst());
  }

  @Test
  void scriptGuardsAgainstSignalingPidZeroOneOrNegativeAndFallsBackToSid() throws Exception {
    var tailIndex = ContainerWinch.SCRIPT.indexOf("if [ -n \"$tpgid\" ]");
    assertTrue(tailIndex >= 0, "expected tpgid guard in ContainerWinch.SCRIPT");
    var tail = ContainerWinch.SCRIPT.substring(tailIndex);
    assertTrue(tail.contains("\"$tpgid\" -gt 1"), "must guard tpgid > 1: " + tail);
    assertTrue(tail.contains("\"$sid\" -gt 1"), "must guard sid > 1: " + tail);

    // Unsafe values (<= 1 or empty) must never invoke kill.
    assertEquals("", runMockedKillTail(tail, "0", "0"));
    assertEquals("", runMockedKillTail(tail, "1", "1"));
    assertEquals("", runMockedKillTail(tail, "-1", "1"));
    assertEquals("", runMockedKillTail(tail, "", ""));

    // Valid tpgid > 1 signals the foreground process group (-$tpgid) only.
    assertEquals("KILL:-WINCH -2468\n", runMockedKillTail(tail, "2468", "1357"));

    // Empty or <= 1 tpgid falls back to sid when sid > 1.
    assertEquals("KILL:-WINCH 1357\n", runMockedKillTail(tail, "", "1357"));
    assertEquals("KILL:-WINCH 1357\n", runMockedKillTail(tail, "1", "1357"));
  }

  @Test
  void scriptDeliversSigwinchToTaggedForegroundProcessGroupOnLinux() throws Exception {
    Assumptions.assumeTrue(
        System.getProperty("os.name", "").toLowerCase(Locale.ROOT).startsWith("linux"),
        "Linux /proc required");
    var localScripts =
        new FileScripts(
            command ->
                new ProcessBuilder(command).redirectError(ProcessBuilder.Redirect.DISCARD).start(),
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            dir.toString());
    var sessionId = "inst-winch-" + System.nanoTime();
    var files = SessionFiles.in(dir, "tagged-winch");
    var origin = new PtySession.Origin("tagged-winch", sessionId, "uday", "", "", List.of("sh"));
    var script =
        "pid=''; n=0;"
            + " trap 'kill \"$pid\" 2>/dev/null || :' EXIT;"
            + " trap 'kill \"$pid\" 2>/dev/null || :; exit 0' HUP TERM;"
            + " trap 'n=$((n+1)); printf \"WINCH:%d\\n\" \"$n\"' WINCH;"
            + " sleep 30 & pid=$!;"
            + " printf 'READY\\n';"
            + " while :; do wait \"$pid\" || :; kill \"$pid\" 2>/dev/null || :; sleep 30 & pid=$!; done";
    var argv = new ArrayList<>(PtyChildShim.onClassPath(files.exit()));
    argv.addAll(List.of("sh", "-c", script));
    try (var session =
        PtySession.start(
            origin,
            PtyEvents.NONE,
            argv,
            Map.of("TERM", "xterm-256color", ContainerCwdProbe.SESSION_ID_ENV, sessionId),
            dir.toRealPath(),
            files,
            64 * 1024,
            80,
            24,
            "test",
            SdNotify.NONE,
            CwdProbe.Tracking.NONE)) {
      var out = new StringBuilder();
      session.attach(
          msg -> {
            if (msg instanceof PtyMessage.Output(var seq, var bytes)) {
              synchronized (out) {
                out.append(new String(bytes, StandardCharsets.UTF_8));
              }
            }
          },
          true,
          "uday");
      awaitText(out, "READY");

      var done = new CountDownLatch(1);
      ContainerWinch.of(
              localScripts, "ignored-local", sessionId, ContainerCwdProbe.TIMEOUT, done::countDown)
          .run();
      awaitText(out, "WINCH:1");
      assertTrue(done.await(5, TimeUnit.SECONDS), "winch worker must finish and close pipes");
    }
  }

  @Test
  void concurrentTriggersCoalesceWhileInFlightAndResumeAfterCompletion() throws Exception {
    var launches = new AtomicInteger();
    var firstStarted = new CountDownLatch(1);
    var releaseFirst = new CountDownLatch(1);
    var firstDone = new CountDownLatch(1);
    var allDone = new CountDownLatch(2);
    var scripts =
        new FileScripts(
            command -> {
              var n = launches.incrementAndGet();
              if (n == 1) {
                firstStarted.countDown();
                try {
                  assertTrue(releaseFirst.await(5, TimeUnit.SECONDS));
                } catch (InterruptedException e) {
                  Thread.currentThread().interrupt();
                  throw new IOException("interrupted", e);
                }
              }
              return new ProcessBuilder("true").start();
            },
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            "/home/dev");

    var trigger =
        ContainerWinch.of(
            scripts,
            "acme",
            "inst-coalesce",
            ContainerCwdProbe.TIMEOUT,
            () -> {
              firstDone.countDown();
              allDone.countDown();
            });
    trigger.run();
    assertTrue(firstStarted.await(5, TimeUnit.SECONDS), "first trigger must start");

    // Rapid triggers while in flight must be coalesced into zero additional spawns.
    for (var i = 0; i < 8; i++) {
      trigger.run();
    }
    assertEquals(1, launches.get(), "in-flight trigger must coalesce overlapping calls");

    releaseFirst.countDown();
    assertTrue(firstDone.await(5, TimeUnit.SECONDS), "first trigger must complete");

    // Once the first trigger finishes and clears inFlight, a subsequent trigger runs.
    trigger.run();
    assertTrue(
        allDone.await(5, TimeUnit.SECONDS),
        "a new trigger must run and finish cleanly once the previous one finished");
    assertEquals(2, launches.get());
  }

  @Test
  void hangingWinchProcessTimesOutIsKilledAndClearsInFlight() throws Exception {
    var launches = new AtomicInteger();
    var firstDone = new CountDownLatch(1);
    var allDone = new CountDownLatch(2);
    var hungProcess = new CopyOnWriteArrayList<Process>();
    var scripts =
        new FileScripts(
            command -> {
              if (launches.incrementAndGet() == 1) {
                var proc = new ProcessBuilder("sleep", "30").start();
                hungProcess.add(proc);
                return proc;
              }
              return new ProcessBuilder("true").start();
            },
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            "/home/dev");

    var trigger =
        ContainerWinch.of(
            scripts,
            "acme",
            "inst-timeout",
            Duration.ofMillis(100),
            () -> {
              firstDone.countDown();
              allDone.countDown();
            });
    trigger.run();
    assertTrue(
        firstDone.await(5, TimeUnit.SECONDS), "hanging winch must time out and release inFlight");
    assertFalse(hungProcess.isEmpty());
    assertFalse(hungProcess.getFirst().isAlive(), "timed-out winch process must be killed");

    trigger.run();
    assertTrue(
        allDone.await(5, TimeUnit.SECONDS),
        "subsequent trigger must run and complete after timed-out winch");
    assertEquals(2, launches.get());
  }

  @Test
  void invalidOrBlankInputsReturnNoOpWithoutStartingProcesses() {
    var launches = new AtomicInteger();
    var scripts =
        new FileScripts(
            command -> {
              launches.incrementAndGet();
              return new ProcessBuilder("true").start();
            },
            new FileScripts.Place(container -> List.of(), Duration.ofSeconds(5)),
            "/home/dev");

    ContainerWinch.of(null, "acme", "inst-1").run();
    ContainerWinch.of(scripts, null, "inst-1").run();
    ContainerWinch.of(scripts, "   ", "inst-1").run();
    ContainerWinch.of(scripts, "acme", null).run();
    ContainerWinch.of(scripts, "acme", "").run();
    ContainerWinch.of(scripts, "acme", "bad=id").run();
    ContainerWinch.of(scripts, "acme", "bad\nid").run();

    assertEquals(0, launches.get(), "invalid inputs must never spawn a process");
  }

  private static String runMockedKillTail(String tail, String tpgid, String sid) throws Exception {
    var harness =
        "kill() { printf 'KILL:%s\\n' \"$*\"; return 0; }\n"
            + "tpgid='"
            + tpgid
            + "'\n"
            + "sid='"
            + sid
            + "'\n"
            + tail;
    var process = new ProcessBuilder("sh", "-c", harness).start();
    try (var stdin = process.getOutputStream();
        var stdout = process.getInputStream();
        var stderr = process.getErrorStream()) {
      stdin.close();
      var output = new String(stdout.readAllBytes(), StandardCharsets.UTF_8);
      assertTrue(process.waitFor(5, TimeUnit.SECONDS));
      return output;
    } finally {
      if (process.isAlive()) {
        process.destroyForcibly();
      }
    }
  }

  private static void awaitText(StringBuilder out, String marker) throws InterruptedException {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10);
    while (true) {
      synchronized (out) {
        if (out.toString().contains(marker)) {
          return;
        }
      }
      if (System.nanoTime() > deadline) {
        throw new AssertionError("timed out waiting for " + marker + "; got: " + out);
      }
      Thread.sleep(20);
    }
  }
}
