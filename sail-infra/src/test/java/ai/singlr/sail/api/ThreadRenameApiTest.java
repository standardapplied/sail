/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** End-to-end HTTP and SSE verification for {@code PATCH /v1/threads/{t}} (P1). */
class ThreadRenameApiTest {

  private static final Instant START = Instant.parse("2026-12-24T12:00:00Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private Clock savedClock;

  @BeforeEach
  void pinClock() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
  }

  @AfterEach
  void restoreClock() {
    DateTimeUtils.clock = savedClock;
  }

  @Test
  @SuppressWarnings("unchecked")
  void patchThreadRenamesClearsRefusesAndStreamsThreadAndInboxChanged() throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var admin = fixture.addPerson("ada", "Ada Admin", "admin");
      var creator = fixture.addPerson("carl", "Carl Creator", "member");
      var owner = fixture.addPerson("owen", "Owen", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var outsider = fixture.addPerson("out", "Outsider", "member");
      var viewer = fixture.addPerson("val", "Val Viewer", "viewer");

      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          creator.token(),
                          Map.of("client_id", "ch-p1-api", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chId + "/members",
                  creator.token(),
                  Map.of("id", owner.id()))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chId + "/members",
                  creator.token(),
                  Map.of("id", bob.id()))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chId + "/members",
                  creator.token(),
                  Map.of("id", admin.id()))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + chId + "/members",
                  creator.token(),
                  Map.of("id", viewer.id()))
              .statusCode());

      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          owner.token(),
                          Map.of(
                              "client_id",
                              "th-p1-api-1",
                              "title",
                              "Draft notes",
                              "text",
                              "Check with Bob.",
                              "visibility",
                              "channel",
                              "mentions",
                              List.of(bob.id())))
                      .body())
              .get("id")
              .toString();
      // Put a task so GET and PATCH parity includes top-level resolved people.
      assertEquals(
          201,
          fixture
              .send("PUT", "/v1/threads/" + threadId + "/task", owner.token(), Map.of())
              .statusCode());

      // Validation refusals (422), visibility (404), and write/role refusals (403).
      assertEquals(
          422,
          fixture.send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of()).statusCode());
      assertEquals(
          422,
          fixture
              .send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("client_id", "c1"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("title", 42))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("title", "bad\0title"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PATCH",
                  "/v1/threads/" + threadId,
                  owner.token(),
                  Map.of("title", "Ok", "client_id", "bad space"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PATCH",
                  "/v1/threads/" + threadId,
                  owner.token(),
                  Map.of("title", "Ok", "extra", true))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PATCH",
                  "/v1/threads/" + threadId + "?unknown=1",
                  owner.token(),
                  Map.of("title", "Ok"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PATCH",
                  "/v1/threads/" + threadId,
                  owner.token(),
                  Map.of("title", "x".repeat(201), "client_id", "c-long"))
              .statusCode());
      var bobForbidden =
          fixture.send(
              "PATCH",
              "/v1/threads/" + threadId,
              bob.token(),
              Map.of("title", "Bob's title", "client_id", "c-bob"));
      assertEquals(403, bobForbidden.statusCode());
      assertEquals(
          "Only the thread's owner, channel creator, or an admin can rename this thread.",
          ((Map<String, Object>) YamlUtil.parseMap(bobForbidden.body()).get("error"))
              .get("message"));
      assertEquals(
          403,
          fixture
              .send(
                  "PATCH",
                  "/v1/threads/" + threadId,
                  viewer.token(),
                  Map.of("title", "Viewer title"))
              .statusCode());
      assertEquals(
          404,
          fixture
              .send(
                  "PATCH", "/v1/threads/" + threadId, outsider.token(), Map.of("title", "Outsider"))
              .statusCode());
      // Restricted thread invisible to company admin returns 404 (no existence oracle).
      var privThreadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          owner.token(),
                          Map.of(
                              "client_id",
                              "th-p1-priv",
                              "title",
                              "Secret",
                              "text",
                              "Private.",
                              "visibility",
                              "restricted"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          404,
          fixture
              .send(
                  "PATCH",
                  "/v1/threads/" + privThreadId,
                  admin.token(),
                  Map.of("title", "Admin peek"))
              .statusCode());

      // Live rename emits thread.changed + inbox.changed for Bob's open mention item, and PATCH
      // body matches GET /v1/threads/{t} identically.
      try (var live = fixture.openStream("/v1/stream", bob.token())) {
        live.live(WAIT);

        var patched =
            fixture.send(
                "PATCH",
                "/v1/threads/" + threadId,
                owner.token(),
                Map.of("title", "Launch checklist", "client_id", "rename-1"));
        assertEquals(200, patched.statusCode(), patched.body());
        assertTrue(patched.headers().firstValue("Seq").isPresent());

        var got = fixture.send("GET", "/v1/threads/" + threadId, owner.token(), null);
        assertEquals(200, got.statusCode());
        assertEquals(YamlUtil.parseMap(got.body()), YamlUtil.parseMap(patched.body()));

        Map<String, Object> threadChanged = null;
        Map<String, Object> inboxChanged = null;
        for (int i = 0; i < 4 && (threadChanged == null || inboxChanged == null); i++) {
          var frame = live.nextFrame(WAIT).json();
          if ("thread.changed".equals(frame.get("type"))) {
            threadChanged = frame;
          } else if ("inbox.changed".equals(frame.get("type"))) {
            inboxChanged = frame;
          }
        }
        assertNotNull(threadChanged, "expected thread.changed");
        assertEquals(
            "Launch checklist", ((Map<String, Object>) threadChanged.get("object")).get("title"));
        assertNotNull(inboxChanged, "expected inbox.changed");
        assertEquals(
            "Launch checklist",
            ((Map<String, Object>) inboxChanged.get("object")).get("thread_title"));
      }

      // Idempotent no-op via HTTP preserves exact Seq header.
      var seqBeforeNoop =
          fixture
              .send("GET", "/v1/threads/" + threadId, owner.token(), null)
              .headers()
              .firstValue("Seq")
              .orElseThrow();
      var noopResp =
          fixture.send(
              "PATCH",
              "/v1/threads/" + threadId,
              owner.token(),
              Map.of("title", "Launch checklist", "client_id", "rename-noop"));
      assertEquals(200, noopResp.statusCode());
      assertEquals(seqBeforeNoop, noopResp.headers().firstValue("Seq").orElseThrow());

      // Channel creator may rename; explicit client_id: null is accepted.
      var creatorBody = new LinkedHashMap<String, Object>();
      creatorBody.put("title", "Creator title");
      creatorBody.put("client_id", null);
      var byCreator =
          fixture.send("PATCH", "/v1/threads/" + threadId, creator.token(), creatorBody);
      assertEquals(200, byCreator.statusCode(), byCreator.body());
      assertEquals("Creator title", YamlUtil.parseMap(byCreator.body()).get("title"));

      // Clearing title via "", "   ", and null resets back to untitled "".
      var clearedEmpty =
          fixture.send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("title", ""));
      assertEquals(200, clearedEmpty.statusCode());
      assertEquals("", YamlUtil.parseMap(clearedEmpty.body()).get("title"));

      assertEquals(
          200,
          fixture
              .send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("title", "Temp"))
              .statusCode());
      var clearedBlank =
          fixture.send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("title", "   "));
      assertEquals(200, clearedBlank.statusCode());
      assertEquals("", YamlUtil.parseMap(clearedBlank.body()).get("title"));

      assertEquals(
          200,
          fixture
              .send("PATCH", "/v1/threads/" + threadId, owner.token(), Map.of("title", "Temp 2"))
              .statusCode());
      var clearBody = new LinkedHashMap<String, Object>();
      clearBody.put("title", null);
      var cleared = fixture.send("PATCH", "/v1/threads/" + threadId, admin.token(), clearBody);
      assertEquals(200, cleared.statusCode(), cleared.body());
      assertEquals("", YamlUtil.parseMap(cleared.body()).get("title"));

      // Routine desk thread refuses PATCH with 409 conflict.
      var routineResp =
          fixture.send(
              "POST",
              "/v1/routines",
              admin.token(),
              Map.of(
                  "slug",
                  "p1-desk",
                  "name",
                  "Ops Chief",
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
                  "Review ops.",
                  "thread_mode",
                  "reuse_thread"));
      assertEquals(201, routineResp.statusCode(), routineResp.body());
      var deskId = YamlUtil.parseMap(routineResp.body()).get("thread_id").toString();
      var deskResp =
          fixture.send(
              "PATCH",
              "/v1/threads/" + deskId,
              admin.token(),
              Map.of("title", "Custom desk", "client_id", "rename-desk"));
      assertEquals(409, deskResp.statusCode(), deskResp.body());
    }
  }
}
