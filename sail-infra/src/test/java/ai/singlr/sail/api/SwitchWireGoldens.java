/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerManager;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.store.Crossings;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SwitchStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Records what a person's app sees of the switch to channels (V8) for {@link WireGoldensTest}:
 * their workspace become their private thread, told on the stream to them alone ({@code
 * thread.added}, then {@code message.added} for Sail's note), and read back, the thread and its one
 * message.
 */
final class SwitchWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(10);

  private SwitchWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      HeldProjects.hold(bench.chat.db, "acme");
      Crossings.crossed(bench.chat.db, bench.chat.clock.instant());
      var sam = http.tokenFor("sam");
      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());
        var workspace =
            new BoxInstances.Instance(
                new ContainerManager.ContainerInfo(
                    "acme-try", new ContainerState.Running(null), null),
                "container",
                "tank",
                Map.of(
                    BoxInstances.PROJECT_KEY, "acme",
                    BoxInstances.WORKSPACE_KEY, "try",
                    BoxInstances.READY_KEY, "1762941601000",
                    BoxInstances.OWNER_KEY, "sam",
                    BoxInstances.OWNER_ID_KEY, bench.samId),
                "2026-11-01T08:00:00Z",
                null);
        new SwitchPass(
                new SwitchStore(bench.chat.db, bench.stores.streamLog(), bench.chat.clock),
                new ProjectStore(bench.chat.db),
                bench.stores.fdes(),
                bench.computers.machines().people(),
                new OneWorkspace(workspace),
                line -> {})
            .pass();
        var added = live.nextFrame(WAIT);
        while ("member.added".equals(added.json().get("type"))) {
          added = live.nextFrame(WAIT);
        }
        assertEquals("thread.added", added.json().get("type"));
        recorder.recordFrame("stream-switch-thread-added", added);
        var note = live.nextFrame(WAIT);
        assertEquals("message.added", note.json().get("type"));
        recorder.recordFrame("stream-switch-note-added", note);
        var thread = "/v1/threads/" + added.json().get("thread_id");
        recorder.record(http::send, "switch-thread", "GET", thread, sam, null);
        recorder.record(
            http::send, "switch-thread-messages", "GET", thread + "/messages?limit=50", sam, null);
      }
    }
  }

  /** A box holding one workspace, read the same each time. */
  private static final class OneWorkspace implements SwitchBox {

    private final BoxInstances.Instance workspace;

    OneWorkspace(BoxInstances.Instance workspace) {
      this.workspace = workspace;
    }

    @Override
    public List<BoxInstances.Instance> instances() {
      return List.of(workspace);
    }

    @Override
    public boolean underLock(String name, Held held) throws Exception {
      held.on(Optional.of(workspace));
      return true;
    }

    @Override
    public void unspec(String name) {
      throw new AssertionError("no spec workspace here");
    }
  }
}
