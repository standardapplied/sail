/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.PageToken;
import ai.singlr.sail.store.TaskStore;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * Records the tasks and board HTTP and stream golden examples for {@link WireGoldensTest}, which
 * places them in {@code wire/} (the kit reads them), with a pinned {@link ManualClock} and
 * deterministic ids.
 */
final class TaskWireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private TaskWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "member");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-board", "name", "board"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
      var t1 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-task-1",
                              "title",
                              "Ship board",
                              "text",
                              "Build tasks and the board.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      var t2 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-task-2",
                              "title",
                              "Wire tests",
                              "text",
                              "Verify wire goldens.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      assertTrue(t2.compareTo(t1) > 0, "t2 UUIDv7 sorts newer than t1");
      var startMillis = DateTimeUtils.toMillis(START);
      recorder.pinId(
          PageToken.encodePosition(
              PageToken.Scope.BOARD, new PageToken.Position(3L, startMillis, t2)),
          PageToken.encodePosition(
              PageToken.Scope.BOARD,
              new PageToken.Position(3L, startMillis, recorder.canonicalId(t2))));

      try (var live = fixture.openStream("/v1/stream", ada.token())) {
        live.live(WAIT);

        recorder.record(
            fixture::send,
            "task-put",
            "PUT",
            "/v1/threads/" + t1 + "/task",
            ada.token(),
            Map.of("limit", Map.of("usd", 5.0, "seconds", 3600)));
        var taskChangedFrame = live.nextFrame(WAIT);
        assertEquals("task.changed", taskChangedFrame.json().get("type"));
        recorder.recordFrame("stream-task-changed", taskChangedFrame);
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        fixture.send(
            "PUT", "/v1/threads/" + t2 + "/task", ada.token(), Map.of("waits_for", List.of(t1)));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        var boardPage1 =
            recorder.record(
                fixture::send,
                "board",
                "GET",
                "/v1/channels/" + channelId + "/board?limit=1",
                bob.token(),
                null);
        var nextToken = boardPage1.get("next").toString();
        recorder.record(
            fixture::send,
            "board-next-page",
            "GET",
            "/v1/channels/" + channelId + "/board?before=" + nextToken + "&limit=1",
            bob.token(),
            null);

        recorder.record(
            fixture::send,
            "refusal-task-move",
            "PUT",
            "/v1/threads/" + t1 + "/task",
            ada.token(),
            Map.of("stage", "in_review"));

        var claimed =
            recorder.record(
                fixture::send,
                "task-claimed",
                "POST",
                "/v1/threads/" + t1 + "/task:claim",
                bob.token(),
                Map.of("client_id", "claim-1"));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        var token = claimed.get("claim_token").toString();

        recorder.record(
            fixture::send,
            "task-claim-retried",
            "POST",
            "/v1/threads/" + t1 + "/task:claim",
            bob.token(),
            Map.of("client_id", "claim-1"));

        recorder.record(
            fixture::send,
            "refusal-task-claimed",
            "POST",
            "/v1/threads/" + t1 + "/task:claim",
            ada.token(),
            Map.of("client_id", "claim-2"));

        clock.advance(Duration.ofHours(1));
        recorder.record(
            fixture::send,
            "task-renewed",
            "POST",
            "/v1/threads/" + t1 + "/task:renew",
            bob.token(),
            Map.of("claim_token", token));

        recorder.record(
            fixture::send,
            "task-released",
            "POST",
            "/v1/threads/" + t1 + "/task:release",
            bob.token(),
            Map.of());
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "refusal-task-claim-lost",
            "POST",
            "/v1/threads/" + t1 + "/task:renew",
            bob.token(),
            Map.of("claim_token", token));

        fixture.send(
            "POST",
            "/v1/threads/" + t1 + "/task:claim",
            bob.token(),
            Map.of("client_id", "claim-3"));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "task-changed",
            "PUT",
            "/v1/threads/" + t1 + "/task",
            bob.token(),
            Map.of("stage", "in_review"));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.added", live.nextFrame(WAIT).json().get("type"));

        fixture.send("PUT", "/v1/threads/" + t1 + "/task", ada.token(), Map.of("stage", "ready"));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.removed", live.nextFrame(WAIT).json().get("type"));
        var tokenClaim =
            YamlUtil.parseMap(
                fixture
                    .send(
                        "POST",
                        "/v1/threads/" + t1 + "/task:claim",
                        bob.token(),
                        Map.of("client_id", "claim-4"))
                    .body());
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "task-changed-token",
            "PUT",
            "/v1/threads/" + t1 + "/task",
            bob.token(),
            Map.of("stage", "in_review", "claim_token", tokenClaim.get("claim_token").toString()));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.added", live.nextFrame(WAIT).json().get("type"));

        fixture.send("PUT", "/v1/threads/" + t1 + "/task", ada.token(), Map.of("stage", "done"));
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.removed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        fixture.stores().tasks().claim(bob.id(), t2, "claim-lapse", false, TaskStore.Claimer.AGENT);
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));

        clock.advance(MessagingLimits.TASK_CLAIM_LAPSE);
        assertEquals(1, fixture.stores().tasks().lapse());
        var lapseNoteFrame = live.nextFrame(WAIT);
        assertEquals("message.added", lapseNoteFrame.json().get("type"));
        recorder.recordFrame("stream-message-added-claim-lapsed", lapseNoteFrame);
        assertEquals("task.changed", live.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", live.nextFrame(WAIT).json().get("type"));

        recorder.record(
            fixture::send,
            "task-removed",
            "DELETE",
            "/v1/threads/" + t2 + "/task",
            ada.token(),
            null);
        var taskRemovedFrame = live.nextFrame(WAIT);
        assertEquals("task.removed", taskRemovedFrame.json().get("type"));
        recorder.recordFrame("stream-task-removed", taskRemovedFrame);
      }
    }
  }
}
