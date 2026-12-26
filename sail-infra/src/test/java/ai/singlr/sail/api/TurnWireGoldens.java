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
import ai.singlr.sail.pty.PtyMessage;
import java.net.InetSocketAddress;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;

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
  private static final String ASKS = line("02b-relay-stdio", 16);
  private static final String CANCELLABLE = line("04a-cancel-request-by-interrupt", 16);
  private static final String CANCELS = line("04a-cancel-request-by-interrupt", 20);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final Duration WAIT = Duration.ofSeconds(10);

  private TurnWireGoldens() {}

  /**
   * A terminal door whose host lists the owner's one shell in the thread's computer and answers
   * every ticket with one ticket, as the API answers it at a fixed address.
   */
  static SailApiServer.PrivateNetwork door() {
    return door(null);
  }

  static SailApiServer.PrivateNetwork door(String wsUrl) {
    var host =
        new TerminalTickets.Host() {
          @Override
          public PtyMessage ticket(
              String credential, PtyMessage.TicketAction action, String target, String workspace) {
            return new PtyMessage.Ticket("tkt-golden");
          }

          @Override
          public PtyMessage sessions(String credential) {
            return new PtyMessage.Sessions(
                List.of(
                    new PtyMessage.SessionInfo(
                        "app-shell",
                        "i-shell",
                        true,
                        0,
                        "",
                        "",
                        List.of("bash", "-l"),
                        "acme",
                        "try",
                        "sam",
                        0L,
                        null,
                        null)),
                null);
          }
        };
    return new SailApiServer.PrivateNetwork(
        Optional.empty(),
        Optional.of(new TerminalTickets(host, new InetSocketAddress("127.0.0.1", 7900), wsUrl)));
  }

  /**
   * Records a turn's examples in threads bound before V5 to sam's workspace {@code try}, which they
   * share (rule 9), so the cursors the kit and the drive hold stay as they were; a thread's own
   * computer is {@link ComputerWireGoldens}'.
   */
  static void record(Path dir, WireGoldensTest.Recorder recorder, String ownerPin, String otherPin)
      throws Exception {
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, door())) {
      recorder.pinId(bench.samId, ownerPin);
      recorder.pinId(bench.tomId, otherPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

      try (var live = http.openStream("/v1/stream", sam)) {
        assertEquals("hello", live.nextFrame(WAIT).event());
        assertEquals("live", live.nextFrame(WAIT).event());

        bench.executor.hold();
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
        bench.share(threadId, "try");
        bench.executor.release();

        assertEquals("thread.added", live.nextFrame(WAIT).json().get("type"));
        assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
        var turnOpenFrame = live.nextFrame(WAIT);
        assertEquals("thread.changed", turnOpenFrame.json().get("type"));
        recorder.recordFrame("stream-thread-changed-turn-open", turnOpenFrame);
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        recorder.record(
            http::send,
            "refusal-interrupt-not-director",
            "POST",
            "/v1/threads/" + threadId + ":interrupt",
            tom,
            null);

        var session = ThreadChatSessions.openOf(bench, threadId).id();
        bench.chat.says(INIT, TEXT_STARTS, TEXT, CALLS, RETURNS);
        bench.turns.tap().ending(session);

        var doingFrame = live.nextFrame(WAIT);
        assertEquals("thread.changed", doingFrame.json().get("type"));
        recorder.recordFrame("stream-thread-changed-turn-doing", doingFrame);

        var wordsFrame = live.nextFrame(WAIT);
        assertEquals("words", wordsFrame.event());
        recorder.recordFrame("stream-words", wordsFrame);

        recorder.record(
            http::send, "thread-turn-open", "GET", "/v1/threads/" + threadId, sam, null);
        recorder.record(
            http::send,
            "thread-computer",
            "GET",
            "/v1/threads/" + threadId + "/computer",
            sam,
            null);
        recorder.record(
            http::send,
            "refusal-thread-computer-not-owner",
            "GET",
            "/v1/threads/" + threadId + "/computer",
            tom,
            null);
        recorder.record(
            http::send,
            "thread-terminal-ticket",
            "POST",
            "/v1/threads/" + threadId + "/terminal:ticket",
            sam,
            Map.of());
        recorder.record(
            http::send,
            "thread-files-ticket",
            "POST",
            "/v1/threads/" + threadId + "/files:ticket",
            sam,
            null);
        recorder.record(
            http::send,
            "refusal-thread-files-not-owner",
            "POST",
            "/v1/threads/" + threadId + "/files:ticket",
            tom,
            null);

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
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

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
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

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
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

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

        recordAsks(bench, http, live, recorder, sam, tom);
      }
    }
  }

  private static void recordAsks(
      ThreadBench bench,
      ThreadHttp http,
      MessagingServerFixture.SseStream live,
      WireGoldensTest.Recorder recorder,
      String sam,
      String tom)
      throws Exception {
    bench.chat.clock.advance(Duration.ofSeconds(2));
    bench.executor.hold();
    var created =
        YamlUtil.parseMap(
            http.send(
                    "POST",
                    "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                    sam,
                    Map.of(
                        "client_id",
                        "th-ask-1",
                        "title",
                        "Stamp release",
                        "text",
                        "Write the release timestamp.",
                        "visibility",
                        "channel",
                        "mentions",
                        List.of("claude-code")))
                .body());
    var askThread = created.get("id").toString();
    bench.share(askThread, "try");
    bench.executor.release();
    assertEquals("thread.added", live.nextFrame(WAIT).json().get("type"));
    assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
    assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
    assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

    bench.chat.clock.advance(Duration.ofSeconds(1));
    bench.chat.says(INIT, ASKS);
    var askFrame = live.nextFrame(WAIT);
    assertEquals("message.added", askFrame.json().get("type"));
    recorder.recordFrame("stream-message-added-ask", askFrame);
    var askId = ((Map<?, ?>) askFrame.json().get("object")).get("id").toString();
    var askOpenedFrame = live.nextFrame(WAIT);
    assertEquals("thread.changed", askOpenedFrame.json().get("type"));
    recorder.recordFrame("stream-thread-changed-ask-opened", askOpenedFrame);
    var approvalFrame = live.nextFrame(WAIT);
    assertEquals("inbox.added", approvalFrame.json().get("type"));
    recorder.recordFrame("stream-inbox-added-approval", approvalFrame);
    assertEquals("channel.changed", live.nextFrame(WAIT).json().get("type"));
    assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));
    var inbox = recorder.record(http::send, "inbox-approval", "GET", "/v1/inbox", sam, null);
    var approval = (Map<?, ?>) ((List<?>) inbox.get("items")).getFirst();
    recorder.record(
        http::send,
        "refusal-inbox-done-ask",
        "POST",
        "/v1/inbox/" + approval.get("id") + ":done",
        sam,
        null);

    recorder.record(
        http::send,
        "channel-threads-ask",
        "GET",
        "/v1/channels/" + bench.acmeChannel.id() + "/threads?limit=50",
        sam,
        null);
    recorder.record(http::send, "thread-ask-open", "GET", "/v1/threads/" + askThread, sam, null);

    recorder.record(
        http::send,
        "refusal-answer-not-owner",
        "POST",
        "/v1/threads/" + askThread + "/messages/" + askId + ":answer",
        tom,
        Map.of("client_id", "ans-tom-1", "decision", "allow"));

    bench.chat.clock.advance(Duration.ofSeconds(2));
    recorder.record(
        http::send,
        "ask-answered",
        "POST",
        "/v1/threads/" + askThread + "/messages/" + askId + ":answer",
        sam,
        Map.of("client_id", "ans-sam-1", "decision", "allow"));

    var answerFrame = live.nextFrame(WAIT);
    var changedAnsweredFrame = live.nextFrame(WAIT);
    assertEquals("message.added", answerFrame.json().get("type"));
    assertEquals("message.changed", changedAnsweredFrame.json().get("type"));
    recorder.recordFrame("stream-message-added-answer", answerFrame);
    recorder.recordFrame("stream-message-changed-answered", changedAnsweredFrame);
    var askAnsweredFrame = live.nextFrame(WAIT);
    assertEquals("thread.changed", askAnsweredFrame.json().get("type"));
    recorder.recordFrame("stream-thread-changed-ask-answered", askAnsweredFrame);
    assertEquals("thread.read", live.nextFrame(WAIT).json().get("type"));
    assertEquals("inbox.removed", live.nextFrame(WAIT).json().get("type"));
    assertEquals("channel.changed", live.nextFrame(WAIT).json().get("type"));
    assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

    recorder.record(
        http::send,
        "refusal-answer-already",
        "POST",
        "/v1/threads/" + askThread + "/messages/" + askId + ":answer",
        sam,
        Map.of("client_id", "ans-sam-2", "decision", "allow"));

    bench.chat.clock.advance(Duration.ofSeconds(2));
    bench.chat.says(CANCELLABLE);
    assertEquals("message.added", live.nextFrame(WAIT).json().get("type"));
    assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));
    assertEquals("inbox.added", live.nextFrame(WAIT).json().get("type"));
    assertEquals("channel.changed", live.nextFrame(WAIT).json().get("type"));
    assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

    bench.chat.clock.advance(Duration.ofSeconds(1));
    bench.chat.says(CANCELS);
    var changedWithdrawnFrame = live.nextFrame(WAIT);
    assertEquals("message.changed", changedWithdrawnFrame.json().get("type"));
    recorder.recordFrame("stream-message-changed-withdrawn", changedWithdrawnFrame);
    assertEquals("inbox.removed", live.nextFrame(WAIT).json().get("type"));
    var askWithdrawnFrame = live.nextFrame(WAIT);
    assertEquals("thread.changed", askWithdrawnFrame.json().get("type"));
    recorder.recordFrame("stream-thread-changed-ask-withdrawn", askWithdrawnFrame);
    assertEquals("channel.changed", live.nextFrame(WAIT).json().get("type"));

    bench.chat.clock.advance(Duration.ofSeconds(1));
    bench.chat.says(ENDS);
    bench.executor.quiesce();
    assertEquals("thread.changed", live.nextFrame(WAIT).json().get("type"));

    var page =
        recorder.record(
            http::send,
            "thread-messages-ask",
            "GET",
            "/v1/threads/" + askThread + "/messages?limit=50",
            sam,
            null);
    assertEquals(4, ((List<?>) page.get("messages")).size());
  }
}
