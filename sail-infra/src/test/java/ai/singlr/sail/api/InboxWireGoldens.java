/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.PageToken;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * Records the inbox's HTTP and stream golden examples for {@link WireGoldensTest}, with a pinned
 * {@link ManualClock} and deterministic ids: a mention, a task that waits on its person and a
 * review, a page and the page after it, a snooze of each kind, a done and the refusal of another's.
 */
final class InboxWireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private InboxWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "member");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var channel =
          "/v1/channels/"
              + idOf(
                  fixture.send(
                      "POST",
                      "/v1/channels",
                      ada.token(),
                      Map.of("client_id", "ch-inbox", "name", "inbox")));
      fixture.send("POST", channel + "/members", ada.token(), Map.of("id", bob.id()));
      var shipping = thread(fixture, ada, channel, "th-inbox-1", "Ship the inbox");
      var copy = thread(fixture, ada, channel, "th-inbox-2", "Review the copy");

      try (var bobs = fixture.openStream("/v1/stream", bob.token());
          var adas = fixture.openStream("/v1/stream", ada.token())) {
        bobs.live(WAIT);
        adas.live(WAIT);

        fixture.send(
            "POST",
            "/v1/threads/" + shipping + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "msg-inbox-1",
                "text",
                "Bob, the inbox is ready to try.",
                "when",
                "now",
                "mentions",
                List.of(bob.id())));
        assertEquals("message.added", bobs.nextFrame(WAIT).json().get("type"));
        recorder.recordFrame("stream-inbox-added", next(bobs, "inbox.added"));

        fixture.send(
            "PUT", "/v1/threads/" + copy + "/task", ada.token(), Map.of("needs", bob.id()));
        assertEquals("task.changed", bobs.nextFrame(WAIT).json().get("type"));
        recorder.recordFrame("stream-inbox-added-waits", next(bobs, "inbox.added"));
        next(bobs, "channel.changed");

        var firstPage =
            YamlUtil.parseMap(fixture.send("GET", "/v1/inbox?limit=1", bob.token(), null).body());
        var last = itemsOf(firstPage).getLast();
        recorder.pinId(
            firstPage.get("next").toString(),
            PageToken.encodePosition(
                PageToken.Scope.INBOX,
                new PageToken.Position(
                    1L,
                    DateTimeUtils.toMillis(DateTimeUtils.parse(last.get("at").toString())),
                    recorder.canonicalId(last.get("id").toString()))));
        var page = recorder.record(fixture::send, "inbox", "GET", "/v1/inbox", bob.token(), null);
        recorder.record(
            fixture::send, "inbox-first-page", "GET", "/v1/inbox?limit=1", bob.token(), null);
        recorder.record(
            fixture::send,
            "inbox-next-page",
            "GET",
            "/v1/inbox?before=" + firstPage.get("next") + "&limit=1",
            bob.token(),
            null);

        var waits = "/v1/inbox/" + itemsOf(page).getFirst().get("id");
        var mention = "/v1/inbox/" + itemsOf(page).getLast().get("id");
        recorder.record(
            fixture::send,
            "inbox-snoozed",
            "POST",
            mention + ":snooze",
            bob.token(),
            Map.of("until", "2026-11-12T09:00:00.000Z"));
        recorder.recordFrame("stream-inbox-changed", next(bobs, "inbox.changed"));
        recorder.record(
            fixture::send,
            "inbox-snoozed-next-reply",
            "POST",
            waits + ":snooze",
            bob.token(),
            Map.of("until", "next_reply"));
        next(bobs, "inbox.changed");

        fixture.send(
            "POST",
            "/v1/threads/" + copy + "/messages",
            ada.token(),
            Map.of("client_id", "msg-inbox-2", "text", "Any thoughts?", "when", "now"));
        assertEquals("message.added", bobs.nextFrame(WAIT).json().get("type"));
        recorder.recordFrame("stream-inbox-changed-replied", next(bobs, "inbox.changed"));

        recorder.record(
            fixture::send, "refusal-inbox-not-yours", "POST", mention + ":done", ada.token(), null);
        recorder.record(fixture::send, "inbox-done", "POST", mention + ":done", bob.token(), null);
        recorder.recordFrame("stream-inbox-changed-done", next(bobs, "inbox.changed"));
        recorder.record(
            fixture::send, "inbox-done-page", "GET", "/v1/inbox?state=done", bob.token(), null);
        recorder.record(
            fixture::send, "inbox-reopened", "POST", mention + ":reopen", bob.token(), null);
        next(bobs, "inbox.changed");
        fixture.send("POST", "/v1/threads/" + shipping + ":read", bob.token(), Map.of("seq", 2));
        assertEquals("thread.read", bobs.nextFrame(WAIT).json().get("type"));
        recorder.recordFrame("stream-inbox-removed", next(bobs, "inbox.removed"));

        fixture.send("PUT", "/v1/threads/" + shipping + "/task", ada.token(), Map.of());
        fixture.send(
            "POST",
            "/v1/threads/" + shipping + "/task:claim",
            bob.token(),
            Map.of("client_id", "claim-inbox"));
        fixture.send(
            "PUT", "/v1/threads/" + shipping + "/task", bob.token(), Map.of("stage", "in_review"));
        recorder.recordFrame("stream-inbox-added-review", firstOfAnInbox(adas));

        fixture.send("POST", waits + ":done", bob.token(), null);
        fixture.send(
            "PUT", "/v1/threads/" + copy + "/task", ada.token(), Map.of("needs", "nobody"));
        recorder.record(
            fixture::send,
            "refusal-inbox-reopen-ended",
            "POST",
            waits + ":reopen",
            bob.token(),
            null);
      }
    }
  }

  /** The first {@code inbox.*} frame of {@code stream}, every frame before it a shared one. */
  private static MessagingServerFixture.SseFrame firstOfAnInbox(
      MessagingServerFixture.SseStream stream) throws InterruptedException {
    while (true) {
      var frame = stream.nextFrame(WAIT);
      var type = frame.json().get("type").toString();
      if (type.startsWith("inbox.")) {
        return frame;
      }
      assertTrue(List.of("message.added", "task.changed", "counts.changed").contains(type), type);
    }
  }

  private static MessagingServerFixture.SseFrame next(
      MessagingServerFixture.SseStream stream, String type) throws InterruptedException {
    var frame = stream.nextFrame(WAIT);
    assertEquals(type, frame.json().get("type"));
    return frame;
  }

  private static String thread(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller caller,
      String channel,
      String clientId,
      String title)
      throws Exception {
    return idOf(
        fixture.send(
            "POST",
            channel + "/threads",
            caller.token(),
            Map.of(
                "client_id",
                clientId,
                "title",
                title,
                "text",
                "Let's begin.",
                "visibility",
                "channel")));
  }

  private static String idOf(HttpResponse<String> response) {
    return YamlUtil.parseMap(response.body()).get("id").toString();
  }

  @SuppressWarnings("unchecked")
  private static List<Map<String, Object>> itemsOf(Map<String, Object> page) {
    return (List<Map<String, Object>>) page.get("items");
  }
}
