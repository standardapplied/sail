/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.line;
import static ai.singlr.sail.api.ChatBench.over;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;

/**
 * Records the real agent-turn HTTP and stream golden examples under {@code wire-next/} for {@link
 * WireGoldensTest} over {@link ThreadBench} and {@link ThreadHttp} with a pinned clock and
 * deterministic synchronous word flushing.
 */
final class TurnWireGoldens {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String CALLS = line("01-baseline-live-flags", 13);
  private static final String RETURNS = line("01-baseline-live-flags", 17);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final Duration WAIT = Duration.ofSeconds(10);

  private TurnWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench)) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());

        var created =
            YamlUtil.parseMap(
                http.send(
                        "POST",
                        "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                        sam,
                        Map.of(
                            "client_id",
                            "th-turn-1",
                            "title",
                            "Build check",
                            "text",
                            "Run the tests and report what failed.",
                            "visibility",
                            "channel",
                            "mentions",
                            List.of("claude-code")))
                    .body());
        var threadId = created.get("id").toString();
        bench.executor.quiesce();

        assertEquals("thread.added", live.nextFrame(WAIT).json().get("type"));
        assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
        var turnOpenFrame = live.nextFrame(WAIT);
        assertEquals("thread.changed", turnOpenFrame.json().get("type"));
        recorder.recordFrame("stream-thread-changed-turn-open", turnOpenFrame);

        http.send("PUT", "/v1/threads/" + threadId + "/direct", sam, Map.of("direct", "owner"));
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));

        recorder.record(
            http::send,
            "refusal-interrupt-not-director",
            "POST",
            "/v1/threads/" + threadId + ":interrupt",
            tom,
            null);

        var session = bench.chat.store.openForThread(threadId).orElseThrow().id();
        bench.chat.says(INIT, TEXT_STARTS, TEXT, CALLS, RETURNS);
        bench.turns.tap().ending(session);

        var wordsFrame = live.nextFrame(WAIT);
        assertEquals("words", wordsFrame.event());
        recorder.recordFrame("stream-words", wordsFrame);

        recorder.record(
            http::send, "thread-turn-open", "GET", "/v1/threads/" + threadId, sam, null);

        recorder.record(
            http::send,
            "thread-interrupted",
            "POST",
            "/v1/threads/" + threadId + ":interrupt",
            sam,
            null);
        bench.executor.quiesce();

        bench.chat.clock.advance(Duration.ofSeconds(4));
        bench.chat.says(ENDS);
        bench.executor.quiesce();

        var textFrame = live.nextFrame(WAIT);
        var stepsFrame = live.nextFrame(WAIT);
        var turnClosedFrame = live.nextFrame(WAIT);
        assertEquals("message.added", textFrame.json().get("type"));
        assertEquals("message.added", stepsFrame.json().get("type"));
        assertEquals("thread.changed", turnClosedFrame.json().get("type"));
        recorder.recordFrame("stream-message-added-agent-text", textFrame);
        recorder.recordFrame("stream-message-added-steps", stepsFrame);
        recorder.recordFrame("stream-thread-changed-turn-closed", turnClosedFrame);

        var stepsMsgId = ((Map<?, ?>) stepsFrame.json().get("object")).get("id").toString();
        recorder.record(
            http::send,
            "thread-steps",
            "GET",
            "/v1/threads/" + threadId + "/steps/" + stepsMsgId,
            sam,
            null);

        bench.chat.clock.advance(Duration.ofSeconds(2));
        http.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            sam,
            Map.of("client_id", "msg-turn-2", "text", "Re-run the suite.", "when", "now"));
        bench.executor.quiesce();
        assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
        assertEquals(
            "thread.read",
            live.nextFrame(WAIT).json().get("type"),
            "the post read the agent's answer for its author: their other devices are told");
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));

        var fake = bench.chat.says(INIT);
        bench.chat.clock.advance(Duration.ofSeconds(3));
        fake.exits(1);
        over(fake);
        bench.executor.quiesce();

        var noteFrame = live.nextFrame(WAIT);
        assertEquals("message.added", noteFrame.json().get("type"));
        assertEquals("note", ((Map<?, ?>) noteFrame.json().get("object")).get("kind"));
        recorder.recordFrame("stream-message-added-note", noteFrame);
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));

        var msgs =
            recorder.record(
                http::send,
                "thread-messages-turn",
                "GET",
                "/v1/threads/" + threadId + "/messages?limit=50",
                sam,
                null);
        assertTrue(((List<?>) msgs.get("messages")).size() >= 4);

        bench.chat.host.forgetWorkspace("acme", "try");
        recorder.record(
            http::send,
            "refusal-steps-not-kept",
            "GET",
            "/v1/threads/" + threadId + "/steps/" + stepsMsgId,
            sam,
            null);
      }
    }
  }
}
