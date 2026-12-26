/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/** End-to-end HTTP + SSE tests for I19 (needs-you) and I20 (channel menu writes + thread done). */
class NeedsYouAndChannelMenuApiTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @Test
  void needsYouCountsAndChannelMenuWritesWorkOverHttpAndStream() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-16T10:00:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var admin = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      var c1 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "ch-1", "name", "zeta"))
                      .body())
              .get("id")
              .toString();
      var c2 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "ch-2", "name", "alpha"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/channels/" + c1 + "/members", admin.token(), Map.of("id", bob.id()));
      fixture.send(
          "POST", "/v1/channels/" + c2 + "/members", admin.token(), Map.of("id", bob.id()));

      var t1 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + c1 + "/threads",
                          admin.token(),
                          Map.of(
                              "client_id",
                              "th-1",
                              "title",
                              "Launch",
                              "text",
                              "Check this @bob",
                              "visibility",
                              "channel",
                              "mentions",
                              List.of(bob.id())))
                      .body())
              .get("id")
              .toString();

      try (var bobs = fixture.openStream("/v1/stream", bob.token())) {
        bobs.live(WAIT);

        // Verify GET /v1/me carries inbox_needs_you and channel.needs_you, notifications, pinned
        var me1 = YamlUtil.parseMap(fixture.send("GET", "/v1/me", bob.token(), null).body());
        assertEquals(1, me1.get("inbox_open"));
        assertEquals(1, me1.get("inbox_needs_you"));
        @SuppressWarnings("unchecked")
        var channels1 = (List<Map<String, Object>>) me1.get("channels");
        assertEquals(List.of("alpha", "zeta"), channels1.stream().map(c -> c.get("name")).toList());
        assertEquals(false, channels1.get(1).get("needs_you"));
        assertEquals("all", channels1.get(1).get("notifications"));
        assertEquals(false, channels1.get(1).get("pinned"));

        // PUT /v1/channels/{c}/pin orders pinned first and emits personal channel.changed
        var pinned =
            fixture.send("PUT", "/v1/channels/" + c1 + "/pin", bob.token(), Map.of("pinned", true));
        assertEquals(200, pinned.statusCode());
        assertEquals(true, YamlUtil.parseMap(pinned.body()).get("pinned"));
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));

        var mePinned = YamlUtil.parseMap(fixture.send("GET", "/v1/me", bob.token(), null).body());
        @SuppressWarnings("unchecked")
        var pinnedList = (List<Map<String, Object>>) mePinned.get("channels");
        assertEquals(
            List.of("zeta", "alpha"), pinnedList.stream().map(c -> c.get("name")).toList());

        // PUT /v1/channels/{c}/notifications updates level and emits personal channel.changed
        var notif =
            fixture.send(
                "PUT",
                "/v1/channels/" + c1 + "/notifications",
                bob.token(),
                Map.of("level", "none"));
        assertEquals(200, notif.statusCode());
        assertEquals("none", YamlUtil.parseMap(notif.body()).get("notifications"));
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));

        // PATCH /v1/channels/{c} rename emits shared channel.changed and refuses conflict with 409
        var renamed =
            fixture.send("PATCH", "/v1/channels/" + c1, admin.token(), Map.of("name", "ops"));
        assertEquals(200, renamed.statusCode());
        assertEquals("ops", YamlUtil.parseMap(renamed.body()).get("name"));
        var renameFrame = bobs.nextFrame(WAIT).json();
        assertEquals("channel.changed", renameFrame.get("type"));
        @SuppressWarnings("unchecked")
        var renameObj = (Map<String, Object>) renameFrame.get("object");
        assertEquals("ops", renameObj.get("name"));
        assertFalse(renameObj.containsKey("unread"));

        var conflict =
            fixture.send("PATCH", "/v1/channels/" + c1, admin.token(), Map.of("name", "alpha"));
        assertEquals(409, conflict.statusCode());

        // Task needs bob flips channel.needs_you -> true via personal channel.changed
        fixture.send(
            "PUT", "/v1/threads/" + t1 + "/task", admin.token(), Map.of("needs", bob.id()));
        assertEquals("task.changed", bobs.nextFrame(WAIT).json().get("type"));
        var inboxAdded = bobs.nextFrame(WAIT).json();
        assertEquals("inbox.added", inboxAdded.get("type"));
        @SuppressWarnings("unchecked")
        var inboxObj = (Map<String, Object>) inboxAdded.get("object");
        assertEquals(2, inboxObj.get("inbox_open"));
        assertEquals(2, inboxObj.get("inbox_needs_you"));
        var needsFrame = bobs.nextFrame(WAIT).json();
        assertEquals("channel.changed", needsFrame.get("type"));
        @SuppressWarnings("unchecked")
        var needsObj = (Map<String, Object>) needsFrame.get("object");
        assertEquals(true, needsObj.get("needs_you"));

        // Mark all read with empty body clears unread, drops mention, flips waits item unread=false
        var readAll = fixture.send("POST", "/v1/channels/" + c1 + ":read", bob.token(), Map.of());
        assertEquals(200, readAll.statusCode());
        var readAllBody = YamlUtil.parseMap(readAll.body());
        assertEquals(false, readAllBody.get("unread"));
        assertEquals(true, readAllBody.get("needs_you"));
        assertTrue(readAllBody.containsKey("read_up_to"));
        assertEquals("channel.changed", bobs.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.removed", bobs.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", bobs.nextFrame(WAIT).json().get("type"));

        var inboxAfterRead =
            YamlUtil.parseMap(fixture.send("GET", "/v1/inbox", bob.token(), null).body());
        assertEquals(1, inboxAfterRead.get("inbox_open"));
        assertEquals(1, inboxAfterRead.get("inbox_needs_you"));
        @SuppressWarnings("unchecked")
        var itemsAfterRead = (List<Map<String, Object>>) inboxAfterRead.get("items");
        assertEquals(1, itemsAfterRead.size());
        assertEquals(false, itemsAfterRead.getFirst().get("unread"));

        // Person-level thread :done & :reopen
        var doneResp = fixture.send("POST", "/v1/threads/" + t1 + ":done", bob.token(), null);
        assertEquals(200, doneResp.statusCode());
        assertEquals(true, YamlUtil.parseMap(doneResp.body()).get("done"));
        assertEquals("thread.changed", bobs.nextFrame(WAIT).json().get("type"));
        // Admin still sees done absent
        var adminThread =
            YamlUtil.parseMap(fixture.send("GET", "/v1/threads/" + t1, admin.token(), null).body());
        assertFalse(adminThread.containsKey("done"));

        var reopenResp = fixture.send("POST", "/v1/threads/" + t1 + ":reopen", bob.token(), null);
        assertEquals(200, reopenResp.statusCode());
        assertFalse(YamlUtil.parseMap(reopenResp.body()).containsKey("done"));
        assertEquals("thread.changed", bobs.nextFrame(WAIT).json().get("type"));

        // Non-admin refused 403 on :archive
        var nonAdminArchive =
            fixture.send("POST", "/v1/channels/" + c1 + ":archive", bob.token(), null);
        assertEquals(403, nonAdminArchive.statusCode());

        // Caller leaves channel via POST :leave
        var leaveResp = fixture.send("POST", "/v1/channels/" + c1 + ":leave", bob.token(), null);
        assertEquals(204, leaveResp.statusCode());
        assertEquals("channel.removed", bobs.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.removed", bobs.nextFrame(WAIT).json().get("type"));

        // Last member cannot leave (409)
        var lastLeave = fixture.send("POST", "/v1/channels/" + c1 + ":leave", admin.token(), null);
        assertEquals(409, lastLeave.statusCode());

        // Admin archives channel (204), re-archiving returns 404, name can be reused
        var archiveResp =
            fixture.send("POST", "/v1/channels/" + c1 + ":archive", admin.token(), null);
        assertEquals(204, archiveResp.statusCode());
        assertEquals(
            404,
            fixture
                .send("POST", "/v1/channels/" + c1 + ":archive", admin.token(), null)
                .statusCode());
        assertEquals(
            201,
            fixture
                .send(
                    "POST",
                    "/v1/channels",
                    admin.token(),
                    Map.of("client_id", "ch-reused", "name", "ops"))
                .statusCode());
      }
    }
  }

  @Test
  void channelMenuAndThreadDoneRejectInvalidPayloadsWith422() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var admin = fixture.addPerson("ada", "Ada", "admin");
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          admin.token(),
                          Map.of("client_id", "c-val", "name", "val"))
                      .body())
              .get("id")
              .toString();
      var thId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          admin.token(),
                          Map.of(
                              "client_id",
                              "t-val",
                              "title",
                              "Val",
                              "text",
                              "hi",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();

      assertEquals(
          422, fixture.send("PATCH", "/v1/channels/" + chId, admin.token(), Map.of()).statusCode());
      assertEquals(
          422,
          fixture
              .send("PATCH", "/v1/channels/" + chId, admin.token(), Map.of("name", "BAD NAME"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/notifications",
                  admin.token(),
                  Map.of("level", "loud"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/notifications",
                  admin.token(),
                  Map.of("level", 1))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("PUT", "/v1/channels/" + chId + "/pin", admin.token(), Map.of("pinned", "yes"))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + chId + "/pin",
                  admin.token(),
                  Map.of("pinned", true, "extra", 1))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("POST", "/v1/channels/" + chId + ":archive", admin.token(), Map.of("extra", 1))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("POST", "/v1/channels/" + chId + ":leave", admin.token(), Map.of("extra", 1))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("POST", "/v1/threads/" + thId + ":done", admin.token(), Map.of("extra", 1))
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("POST", "/v1/threads/" + thId + ":reopen", admin.token(), Map.of("extra", 1))
              .statusCode());
    }
  }
}
