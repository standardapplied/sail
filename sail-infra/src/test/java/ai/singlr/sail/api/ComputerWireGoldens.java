/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;

/**
 * Records a thread's own computer's HTTP and stream golden examples for {@link WireGoldensTest}
 * (V5b): its owner's start, answered at once and again, read while it starts and once it failed,
 * the four states its event tells, and the refusals of a start: another person, a channel with no
 * Environment, the owner's running cap; and a files ticket's refusals while the thread has no
 * computer and once it is stopped.
 */
final class ComputerWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(10);
  private static final String WHY =
      "Incus could not clone the channel's template: the storage pool is full.";

  private ComputerWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      bench.computers.readiness = new ComputerMaker.Ready("v4");
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());
        var thread = thread(bench, "th-computer");
        live.nextFrame(WAIT);
        live.nextFrame(WAIT);

        bench.executor.hold();
        recorder.record(http::send, "thread-computer-start", "POST", start(thread), sam, null);
        recorder.recordFrame("stream-computer-changed-starting", changed(live));
        recorder.record(http::send, "thread-computer-starting", "GET", computer(thread), sam, null);
        recorder.record(
            http::send, "thread-computer-start-again", "POST", start(thread), sam, null);
        recorder.record(
            http::send, "refusal-computer-start-not-owner", "POST", start(thread), tom, null);
        bench.executor.release();
        bench.executor.quiesce();
        recorder.recordFrame("stream-computer-changed-running", changed(live));

        var failing = thread(bench, "th-computer-failing");
        live.nextFrame(WAIT);
        live.nextFrame(WAIT);
        bench.computers.failure = new IllegalArgumentException(WHY);
        http.send("POST", start(failing), sam, null);
        bench.executor.quiesce();
        assertEquals("computer.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
        recorder.recordFrame("stream-computer-changed-failed", changed(live));
        recorder.record(http::send, "thread-computer-failed", "GET", computer(failing), sam, null);
        bench.computers.failure = null;

        bench.computers.running.remove(
            new ComputerMaker.Place("acme", ComputerRules.nameOf(thread)));
        var lifecycle =
            new ComputerLifecycle(
                bench.stores.computers(),
                bench.computers,
                new ComputerStarts(
                    bench.stores.computers(),
                    bench.computers,
                    bench.computers.machines().people(),
                    ComputerRules.RUNNING_CAP,
                    bench.executor,
                    woken -> {}),
                bench.chat.clock);
        lifecycle.sweep();
        lifecycle.sweep();
        recorder.recordFrame("stream-computer-changed-none", changed(live));
      }

      bench.computers.projects.remove("acme");
      recorder.record(
          http::send,
          "refusal-computer-start-no-environment",
          "POST",
          start(thread(bench, "th-computer-unset")),
          sam,
          null);
      bench.computers.projects.add("acme");
      var running = new ArrayList<String>();
      for (var i = 0; i < ComputerRules.RUNNING_CAP; i++) {
        running.add(thread(bench, "th-computer-" + i));
        http.send("POST", start(running.getLast()), sam, null);
      }
      var over = thread(bench, "th-computer-over");
      recorder.record(
          http::send, "refusal-computer-start-over-cap", "POST", start(over), sam, null);
      recorder.record(
          http::send, "refusal-thread-files-no-computer", "POST", files(over), sam, null);
      bench.executor.quiesce();
      bench
          .stores
          .computers()
          .moved(running.getFirst(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
      recorder.record(
          http::send, "refusal-thread-files-stopped", "POST", files(running.getFirst()), sam, null);
    }
  }

  private static MessagingServerFixture.SseFrame changed(MessagingServerFixture.SseStream live)
      throws Exception {
    var frame = live.nextFrame(WAIT);
    assertEquals("computer.changed", frame.json().get("type"), YamlUtil.dumpJson(frame.json()));
    return frame;
  }

  private static String thread(ThreadBench bench, String clientId) {
    return bench
        .stores
        .threads()
        .createThread(
            bench.samId,
            bench.acmeChannel.id(),
            clientId,
            "Build check",
            "Run the tests.",
            ThreadStore.Visibility.CHANNEL,
            List.of())
        .value()
        .id();
  }

  private static String start(String thread) {
    return "/v1/threads/" + thread + "/computer:start";
  }

  private static String files(String thread) {
    return "/v1/threads/" + thread + "/files:ticket";
  }

  private static String computer(String thread) {
    return "/v1/threads/" + thread + "/computer";
  }
}
