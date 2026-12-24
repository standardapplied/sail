/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.config.YamlUtil;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Records Section P (P1) {@code wire-next/} goldens for {@link WireGoldensTest}: {@code PATCH
 * /v1/threads/{t}} rename, live {@code thread.changed}, clearing title back to untitled, and {@code
 * 403}/{@code 409}/{@code 422} refusals.
 */
final class ThreadRenameWireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private ThreadRenameWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-p1-golden", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST", "/v1/channels/" + chId + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());

      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-p1-golden",
                              "title",
                              "Launch checklist",
                              "text",
                              "Ready to ship.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();

      try (var live = fixture.openStream("/v1/stream", bob.token())) {
        live.live(WAIT);

        recorder.record(
            fixture::send,
            "thread-renamed",
            "PATCH",
            "/v1/threads/" + threadId,
            ada.token(),
            Map.of("title", "Launch checklist v2", "client_id", "rename-1"));

        MessagingServerFixture.SseFrame threadChanged = null;
        for (int i = 0; i < 4; i++) {
          var frame = live.nextFrame(WAIT);
          if ("thread.changed".equals(frame.json().get("type"))) {
            threadChanged = frame;
            break;
          }
        }
        assertNotNull(threadChanged, "expected thread.changed frame after rename");
        recorder.recordFrame("stream-thread-changed-renamed", threadChanged);
      }

      var clearBody = new LinkedHashMap<String, Object>();
      clearBody.put("title", null);
      clearBody.put("client_id", "rename-2");
      recorder.record(
          fixture::send,
          "thread-title-cleared",
          "PATCH",
          "/v1/threads/" + threadId,
          ada.token(),
          clearBody);

      recorder.record(
          fixture::send,
          "refusal-thread-rename-forbidden",
          "PATCH",
          "/v1/threads/" + threadId,
          bob.token(),
          Map.of("title", "Bob rename", "client_id", "rename-3"));

      recorder.record(
          fixture::send,
          "refusal-thread-rename-too-long",
          "PATCH",
          "/v1/threads/" + threadId,
          ada.token(),
          Map.of("title", "a".repeat(201), "client_id", "rename-4"));

      var routineResp =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug",
                  "p1-chief",
                  "name",
                  "Chief of Staff",
                  "trigger_kind",
                  "schedule",
                  "schedule_cron",
                  "0 9 * * 1-5",
                  "timezone",
                  "UTC",
                  "channel_id",
                  chId,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Check deals.",
                  "thread_mode",
                  "reuse_thread"));
      assertEquals(201, routineResp.statusCode(), routineResp.body());
      var deskId = YamlUtil.parseMap(routineResp.body()).get("thread_id").toString();

      recorder.record(
          fixture::send,
          "refusal-thread-rename-desk",
          "PATCH",
          "/v1/threads/" + deskId,
          ada.token(),
          Map.of("title", "Custom desk", "client_id", "rename-5"));
    }
  }
}
