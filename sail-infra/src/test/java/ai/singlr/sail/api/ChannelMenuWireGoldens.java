/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.config.YamlUtil;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;

/**
 * Records the I19/I20 channel-menu and person-level thread-done wire goldens under {@code
 * wire-next/} for {@link WireGoldensTest}.
 */
final class ChannelMenuWireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private ChannelMenuWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-menu-1", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/channels", ada.token(), Map.of("client_id", "ch-menu-2", "name", "taken"));
      fixture.send(
          "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-menu-1",
                              "title",
                              "On-call handoff",
                              "text",
                              "Passing the pager over.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();

      try (var bobs = fixture.openStream("/v1/stream", bob.token())) {
        bobs.live(WAIT);

        recorder.record(
            fixture::send,
            "channel-renamed",
            "PATCH",
            "/v1/channels/" + channelId,
            ada.token(),
            Map.of("name", "platform"));
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "refusal-channel-rename-taken",
            "PATCH",
            "/v1/channels/" + channelId,
            ada.token(),
            Map.of("name", "taken"));

        recorder.record(
            fixture::send,
            "channel-read-all",
            "POST",
            "/v1/channels/" + channelId + ":read",
            bob.token(),
            Map.of());
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", bobs.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "channel-notifications",
            "PUT",
            "/v1/channels/" + channelId + "/notifications",
            bob.token(),
            Map.of("level", "needs_you"));
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "channel-pinned",
            "PUT",
            "/v1/channels/" + channelId + "/pin",
            bob.token(),
            Map.of("pinned", true));
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "thread-done",
            "POST",
            "/v1/threads/" + threadId + ":done",
            bob.token(),
            null);
        assertEquals("thread.changed", bobs.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "thread-reopened",
            "POST",
            "/v1/threads/" + threadId + ":reopen",
            bob.token(),
            null);
        assertEquals("thread.changed", bobs.nextFrame(WAIT).json().get("type"));

        fixture.send(
            "PUT", "/v1/threads/" + threadId + "/task", ada.token(), Map.of("needs", bob.id()));
        assertEquals("task.changed", bobs.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.added", bobs.nextFrame(WAIT).json().get("type"));
        var needsYouFrame = bobs.nextFrame(WAIT);
        assertEquals("channel.changed", needsYouFrame.json().get("type"));
        recorder.recordFrame("stream-channel-changed-needs-you", needsYouFrame);

        recorder.record(
            fixture::send,
            "channel-left",
            "POST",
            "/v1/channels/" + channelId + ":leave",
            bob.token(),
            null);
        assertEquals("channel.removed", bobs.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "channel-archived",
            "POST",
            "/v1/channels/" + channelId + ":archive",
            ada.token(),
            null);
      }
    }
  }
}
