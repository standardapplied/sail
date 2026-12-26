/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.config.YamlUtil;
import java.time.Duration;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * End-to-end HTTP + SSE coverage for X1 ({@code unread_threads} on {@code GET /v1/me} and personal
 * {@code counts.changed} across channels, restricted threads, reads, posts, sub-threads, and
 * membership/archive changes).
 */
class XHomeCountsApiTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @Test
  void unreadThreadsCountMatchesUnreadListAndStaysLiveViaPersonalCountsChanged() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada Lovelace", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");

      var ch1 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "x1-c1", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      var ch2 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "x1-c2", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      fixture.send("POST", "/v1/channels/" + ch1 + "/members", ada.token(), Map.of("id", bob.id()));
      fixture.send("POST", "/v1/channels/" + ch2 + "/members", ada.token(), Map.of("id", bob.id()));

      assertEquals(0, meUnread(fixture, bob.token()));

      try (var bobStream = fixture.openStream("/v1/stream", bob.token())) {
        bobStream.live(WAIT);

        // 1. New channel thread in ch1 -> bob's unread_threads flips 0 -> 1 via counts.changed.
        var t1 =
            YamlUtil.parseMap(
                    fixture
                        .send(
                            "POST",
                            "/v1/channels/" + ch1 + "/threads",
                            ada.token(),
                            Map.of(
                                "client_id",
                                "x1-t1",
                                "title",
                                "Thread 1",
                                "text",
                                "First message",
                                "visibility",
                                "channel"))
                        .body())
                .get("id")
                .toString();
        assertEquals(1, nextCountsUnread(bobStream));
        assertEquals(1, meUnread(fixture, bob.token()));
        assertEquals(0, meUnread(fixture, ada.token()));

        // 2. Second message in already-unread t1 does NOT change bob's unread_threads count or emit
        // a spurious counts.changed (verified by checking the next frame is strictly message.added
        // followed by step 3's thread.changed/thread.added/counts.changed).
        fixture.send(
            "POST",
            "/v1/threads/" + t1 + "/messages",
            ada.token(),
            Map.of("client_id", "x1-m2", "text", "Second message", "when", "now"));
        assertEquals("message.added", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(1, meUnread(fixture, bob.token()));

        // 3. New restricted thread in ch2 -> invisible to bob until added; adding bob flips 1 -> 2.
        var tSecret =
            YamlUtil.parseMap(
                    fixture
                        .send(
                            "POST",
                            "/v1/channels/" + ch2 + "/threads",
                            ada.token(),
                            Map.of(
                                "client_id",
                                "x1-t2",
                                "title",
                                "Secret",
                                "text",
                                "Private note",
                                "visibility",
                                "restricted"))
                        .body())
                .get("id")
                .toString();
        assertEquals(1, meUnread(fixture, bob.token()));
        fixture.send(
            "POST",
            "/v1/threads/" + tSecret + "/participants",
            ada.token(),
            Map.of("id", bob.id()));
        assertEquals("thread.changed", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals("thread.added", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(2, expectCountsUnread(bobStream.nextFrame(WAIT)));
        assertEquals(2, meUnread(fixture, bob.token()));

        // 4. Partial read on t1 (seq 1 of 2) keeps unread_threads at 2 with no counts.changed.
        fixture.send("POST", "/v1/threads/" + t1 + ":read", bob.token(), Map.of("seq", 1));
        assertEquals("thread.read", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(2, meUnread(fixture, bob.token()));

        // 5. Full read on t1 (seq 2 of 2) flips 2 -> 1 via counts.changed right after thread.read.
        fixture.send("POST", "/v1/threads/" + t1 + ":read", bob.token(), Map.of("seq", 2));
        assertEquals("thread.read", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(1, expectCountsUnread(bobStream.nextFrame(WAIT)));
        assertEquals(1, meUnread(fixture, bob.token()));

        // 5b. Creating a sub-thread under read root t1 writes a spawn note onto t1 (flipping
        // unread_threads 1 -> 2 AFTER thread.changed); reading t1 restores 1, and posting/reading
        // inside the sub-thread itself never changes root unread_threads or emits counts.changed.
        var subId =
            fixture.stores().threads().createChild(ch1, t1, "Sub-thread check", ada.id()).id();
        assertEquals("thread.added", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals("message.added", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals("thread.changed", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(2, expectCountsUnread(bobStream.nextFrame(WAIT)));
        fixture.send("POST", "/v1/threads/" + t1 + ":read", bob.token(), Map.of("seq", 3));
        assertEquals("thread.read", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(1, expectCountsUnread(bobStream.nextFrame(WAIT)));
        fixture.send(
            "POST",
            "/v1/threads/" + subId + "/messages",
            ada.token(),
            Map.of("client_id", "x1-sub-m1", "text", "Sub-thread message", "when", "now"));
        assertEquals("message.added", bobStream.nextFrame(WAIT).json().get("type"));
        fixture.send("POST", "/v1/threads/" + subId + ":read", bob.token(), Map.of("seq", 1));
        assertEquals("thread.read", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(1, meUnread(fixture, bob.token()));

        // 6. Ada posts again in t1 (which bob just read!) -> bob flips 1 -> 2 via counts.changed.
        fixture.send(
            "POST",
            "/v1/threads/" + t1 + "/messages",
            ada.token(),
            Map.of("client_id", "x1-m3", "text", "Ping again", "when", "now"));
        assertEquals("message.added", bobStream.nextFrame(WAIT).json().get("type"));
        assertEquals(2, expectCountsUnread(bobStream.nextFrame(WAIT)));
        assertEquals(2, meUnread(fixture, bob.token()));

        // 7. Bob replies to unread tSecret -> bob's reply reads tSecret, flipping 2 -> 1.
        fixture.send(
            "POST",
            "/v1/threads/" + tSecret + "/messages",
            bob.token(),
            Map.of("client_id", "x1-m4", "text", "Got it", "when", "now"));
        assertEquals(1, nextCountsUnread(bobStream));
        assertEquals(1, meUnread(fixture, bob.token()));
        // Meanwhile ada's unread_threads flipped 0 -> 1.
        assertEquals(1, meUnread(fixture, ada.token()));

        // 8. Bob reads ch1 -> remaining unread thread t1 marked read, flipping 1 -> 0.
        fixture.send("POST", "/v1/channels/" + ch1 + ":read", bob.token(), Map.of());
        assertEquals(0, nextCountsUnread(bobStream));
        assertEquals(0, meUnread(fixture, bob.token()));

        // 9. New thread in ch1 then remove bob from ch1 -> bob flips 0 -> 1 then 1 -> 0.
        fixture.send(
            "POST",
            "/v1/channels/" + ch1 + "/threads",
            ada.token(),
            Map.of(
                "client_id",
                "x1-t-rm",
                "title",
                "Removed channel thread",
                "text",
                "Before removal.",
                "visibility",
                "channel"));
        assertEquals(1, nextCountsUnread(bobStream));
        assertEquals(
            204,
            fixture
                .send("DELETE", "/v1/channels/" + ch1 + "/members/" + bob.id(), ada.token(), null)
                .statusCode());
        assertEquals(0, nextCountsUnread(bobStream));
        assertEquals(0, meUnread(fixture, bob.token()));

        // 10. New thread in ch2 then archive ch2 -> bob flips 0 -> 1 then 1 -> 0.
        fixture.send(
            "POST",
            "/v1/channels/" + ch2 + "/threads",
            ada.token(),
            Map.of(
                "client_id",
                "x1-t3",
                "title",
                "Ops update",
                "text",
                "Deploying.",
                "visibility",
                "channel"));
        assertEquals(1, nextCountsUnread(bobStream));
        assertEquals(
            204,
            fixture
                .send("POST", "/v1/channels/" + ch2 + ":archive", ada.token(), null)
                .statusCode());
        assertEquals(0, nextCountsUnread(bobStream));
        assertEquals(0, meUnread(fixture, bob.token()));
      }
    }
  }

  private static int meUnread(MessagingServerFixture fixture, String token) throws Exception {
    var body = YamlUtil.parseMap(fixture.send("GET", "/v1/me", token, null).body());
    return ((Number) body.get("unread_threads")).intValue();
  }

  private static int expectCountsUnread(MessagingServerFixture.SseFrame frame) {
    assertEquals("counts.changed", frame.json().get("type"));
    @SuppressWarnings("unchecked")
    var obj = (Map<String, Object>) frame.json().get("object");
    assertNotNull(obj.get("unread_threads"), "counts.changed must include unread_threads");
    return ((Number) obj.get("unread_threads")).intValue();
  }

  private static int nextCountsUnread(MessagingServerFixture.SseStream stream) throws Exception {
    for (var i = 0; i < 20; i++) {
      var frame = stream.nextFrame(WAIT);
      if ("counts.changed".equals(frame.json().get("type"))) {
        return expectCountsUnread(frame);
      }
    }
    throw new AssertionError("Expected counts.changed frame within 20 stream frames");
  }
}
