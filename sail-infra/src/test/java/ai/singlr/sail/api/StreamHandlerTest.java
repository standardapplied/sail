/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpServer;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.IOException;
import java.io.InputStreamReader;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.LongStream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

class StreamHandlerTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void authAndRoutingErrorsReturnExpectedStatuses() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var machine = fixture.machineToken("ci-bot", "admin");

      assertEquals(401, fixture.send("GET", "/v1/stream", null, null).statusCode());
      var machineRes = fixture.send("GET", "/v1/stream", machine, null);
      assertEquals(403, machineRes.statusCode());
      assertEquals("forbidden", errorCode(machineRes.body()));
      assertEquals(404, fixture.send("GET", "/v1/stream/extra", ada.token(), null).statusCode());
      var wrongMethod = fixture.send("POST", "/v1/stream", ada.token(), null);
      assertEquals(405, wrongMethod.statusCode());
      assertEquals("method_not_allowed", errorCode(wrongMethod.body()));
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void helloHeadersLiveDeliveryAndResumeWorkOverHttp() throws Exception {
    var saved = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T10:00:00Z"), ZoneOffset.UTC);
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofDays(30));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var meServerId =
          ((Map<?, ?>)
                  YamlUtil.parseMap(fixture.send("GET", "/v1/me", ada.token(), null).body())
                      .get("server"))
              .get("id")
              .toString();

      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "c1", "name", "app"))
                      .body())
              .get("id")
              .toString();
      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          ada.token(),
                          Map.of("client_id", "t1", "title", "Hi", "text", "first"))
                      .body())
              .get("id")
              .toString();
      var pos = fixture.stores().streamLog().position();

      try (var live = fixture.openStream("/v1/stream", ada.token())) {
        assertEquals(200, live.statusCode());
        assertEquals("text/event-stream; charset=utf-8", live.header("Content-Type").orElseThrow());
        assertEquals("no-cache", live.header("Cache-Control").orElseThrow());
        assertEquals("keep-alive", live.header("Connection").orElseThrow());
        assertEquals("no", live.header("X-Accel-Buffering").orElseThrow());
        var hello = live.nextFrame(WAIT);
        assertEquals("hello", hello.event());
        assertEquals("schema_version", hello.json().keySet().iterator().next());
        var streamId = (String) hello.json().get("stream_id");
        assertTrue(streamId != null && streamId.startsWith("str_"));
        assertEquals(
            Map.of(
                "schema_version",
                1,
                "server_id",
                meServerId,
                "stream_id",
                streamId,
                "cursor",
                (int) pos,
                "heartbeat_seconds",
                15),
            hello.json());
        var caughtUp = live.nextFrame(WAIT);
        assertEquals("live", caughtUp.event());
        assertEquals(null, caughtUp.id());
        assertEquals("schema_version", caughtUp.json().keySet().iterator().next());
        assertEquals(Map.of("schema_version", 1, "cursor", (int) pos), caughtUp.json());

        fixture.stores().hub().heartbeat();
        var hb = live.nextFrame(WAIT);
        assertEquals("keepalive", hb.comment());

        fixture.send(
            "POST",
            "/v1/threads/" + threadId + "/messages",
            ada.token(),
            Map.of("client_id", "m2", "text", "live msg", "when", "now"));
        var msgFrame = live.nextFrame(WAIT);
        assertEquals("change", msgFrame.event());
        assertEquals(Long.toString(pos + 1L), msgFrame.id());
        assertEquals("message.added", msgFrame.json().get("type"));
      }

      var latestPos = fixture.stores().streamLog().position();
      assertEquals(
          List.of(StreamLog.EventType.PERSON_CHANGED, StreamLog.EventType.PERSON_CHANGED),
          fixture.stores().streamLog().page(bob.id(), 0L, latestPos).stream()
              .map(StreamLog.Event::type)
              .toList());

      try (var resumed = fixture.openStream("/v1/stream?after=" + (latestPos - 2L), ada.token())) {
        var hello = resumed.nextFrame(WAIT);
        assertEquals("hello", hello.event());
        assertEquals((int) (latestPos - 2L), hello.json().get("cursor"));
        var f1 = resumed.nextFrame(WAIT);
        var f2 = resumed.nextFrame(WAIT);
        assertEquals(Long.toString(latestPos - 1L), f1.id());
        assertEquals(Long.toString(latestPos), f2.id());
        var replayEnded = resumed.nextFrame(WAIT);
        assertEquals("live", replayEnded.event(), "after the last replayed change");
        assertEquals(Map.of("schema_version", 1, "cursor", (int) latestPos), replayEnded.json());
      }

      try (var preferred =
          fixture.openStream("/v1/stream?after=0", ada.token(), Long.toString(latestPos - 1L))) {
        var hello = preferred.nextFrame(WAIT);
        assertEquals((int) (latestPos - 1L), hello.json().get("cursor"));
        var only = preferred.nextFrame(WAIT);
        assertEquals(Long.toString(latestPos), only.id());
      }
    } finally {
      DateTimeUtils.clock = saved;
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void malformedAheadAndTrimmedCursorsSendReset() throws Exception {
    var saved = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T10:00:00Z"), ZoneOffset.UTC);
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofDays(30));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture
          .stores()
          .threads()
          .createThread(
              ada.id(), ch.id(), "t1", "Hi", "first", ThreadStore.Visibility.CHANNEL, List.of());
      var latestPos = fixture.stores().streamLog().position();

      var malformedPaths =
          List.of(
              "/v1/stream?after=abc",
              "/v1/stream?after=-1",
              "/v1/stream?after=1.5",
              "/v1/stream?after=",
              "/v1/stream?after",
              "/v1/stream?after=99999999999999999999",
              "/v1/stream?after=" + (latestPos + 10L));
      for (var badPath : malformedPaths) {
        try (var s = fixture.openStream(badPath, ada.token())) {
          assertEquals(200, s.statusCode(), badPath);
          var hello = s.nextFrame(WAIT);
          assertEquals("hello", hello.event(), badPath);
          assertEquals((int) latestPos, hello.json().get("cursor"), badPath);
          var reset = s.nextFrame(WAIT);
          assertEquals("reset", reset.event(), badPath);
          assertEquals("schema_version", reset.json().keySet().iterator().next(), badPath);
          assertEquals(
              Map.of("schema_version", 1, "scope", "all", "cursor", (int) latestPos),
              reset.json(),
              badPath);
        }
      }

      try (var emptyHeader = fixture.openStream("/v1/stream?after=1", ada.token(), "")) {
        var hello = emptyHeader.nextFrame(WAIT);
        assertEquals((int) latestPos, hello.json().get("cursor"));
        var reset = emptyHeader.nextFrame(WAIT);
        assertEquals("reset", reset.event());
        assertEquals(
            Map.of("schema_version", 1, "scope", "all", "cursor", (int) latestPos), reset.json());
      }

      clock.advance(Duration.ofDays(12));
      assertEquals(
          (int) latestPos,
          fixture.stores().streamLog().trim(clock.instant().minus(MessagingLimits.STREAM_WINDOW)));
      try (var trimmed = fixture.openStream("/v1/stream?after=0", ada.token())) {
        var hello = trimmed.nextFrame(WAIT);
        assertEquals((int) latestPos, hello.json().get("cursor"));
        var reset = trimmed.nextFrame(WAIT);
        assertEquals("reset", reset.event());
        assertEquals(
            Map.of("schema_version", 1, "scope", "all", "cursor", (int) latestPos), reset.json());
      }
    } finally {
      DateTimeUtils.clock = saved;
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void trimRepeatsWhileBatchesComeBackFullWithInjectedClock() throws Exception {
    var saved = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-01T00:00:00Z"), ZoneOffset.UTC);
    var clock = new ManualClock(Instant.parse("2026-12-10T00:00:00Z"), Duration.ofHours(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      var old = Instant.parse("2026-12-01T00:00:00Z");
      var recent = Instant.parse("2026-12-09T00:00:00Z");
      fixture
          .db()
          .transaction(
              () -> {
                for (var i = 0; i < MessagingLimits.STREAM_TRIM_BATCH + 120; i++) {
                  fixture
                      .db()
                      .execute(
                          "INSERT INTO stream_events"
                              + " (channel_id, thread_id, person_id, type, payload, at)"
                              + " VALUES (?, NULL, NULL, ?, '{}', ?)",
                          ch.id(),
                          StreamLog.EventType.MEMBER_CHANGED.wire(),
                          old);
                }
                for (var i = 0; i < 3; i++) {
                  fixture
                      .db()
                      .execute(
                          "INSERT INTO stream_events"
                              + " (channel_id, thread_id, person_id, type, payload, at)"
                              + " VALUES (?, NULL, NULL, ?, '{}', ?)",
                          ch.id(),
                          StreamLog.EventType.MEMBER_CHANGED.wire(),
                          recent);
                }
              });

      try (var handler =
          new StreamHandler(
              fixture.stores(), TestAuth.sessions(fixture.db()), new RateLimitGate())) {
        var deleted = handler.trim();
        assertEquals(MessagingLimits.STREAM_TRIM_BATCH + 122, deleted);
      }
      assertEquals(
          3L,
          fixture
              .db()
              .queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0))
              .orElseThrow());
    } finally {
      DateTimeUtils.clock = saved;
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void lapseTaskClaimsRepeatsWhileBatchesComeBackFullWithInjectedClock() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      var total = MessagingLimits.TASK_LAPSE_BATCH + 7;
      for (var i = 0; i < total; i++) {
        var thread =
            fixture
                .stores()
                .threads()
                .createThread(
                    ada.id(),
                    ch.id(),
                    "t-" + i,
                    "T" + i,
                    "hi",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value();
        fixture
            .stores()
            .tasks()
            .put(ada.id(), thread.id(), new TaskStore.Change(null, null, null, null, null, null));
        fixture
            .stores()
            .tasks()
            .claim(ada.id(), thread.id(), "cl-" + i, false, TaskStore.Claimer.AGENT);
      }
      clock.advance(MessagingLimits.TASK_CLAIM_LAPSE);
      try (var handler =
          new StreamHandler(
              fixture.stores(), TestAuth.sessions(fixture.db()), new RateLimitGate())) {
        assertEquals(total, handler.lapseTaskClaims());
        assertEquals(0, handler.lapseTaskClaims());
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void wakeInboxSnoozesRepeatsWhileBatchesComeBackFullWithInjectedClock() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-12T10:00:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      var total = MessagingLimits.INBOX_WAKE_BATCH + 7;
      var until = new InboxItem.Until(clock.instant().plusSeconds(60));
      for (var i = 0; i < total; i++) {
        var thread =
            fixture
                .stores()
                .threads()
                .createThread(
                    ada.id(),
                    ch.id(),
                    "t-" + i,
                    "T" + i,
                    "hi",
                    ThreadStore.Visibility.CHANNEL,
                    List.of(bob.id()))
                .value();
        var item =
            fixture.stores().inbox().page(bob.id(), null, 1).value().items().stream()
                .filter(each -> each.threadId().equals(thread.id()))
                .findFirst()
                .orElseThrow();
        fixture.stores().inbox().snooze(bob.id(), item.id(), until);
      }
      clock.advance(Duration.ofSeconds(60));
      try (var handler =
          new StreamHandler(
              fixture.stores(), TestAuth.sessions(fixture.db()), new RateLimitGate())) {
        assertEquals(total, handler.wakeInboxSnoozes());
        assertEquals(0, handler.wakeInboxSnoozes());
      }
      assertEquals((long) total, fixture.stores().channels().me(bob.id()).value().inboxOpen());
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void connectionLimitsReturn429AndReleaseSlotsOnDisconnect() throws Exception {
    var hub =
        new StreamHub(
            new StreamHub.Limits(
                2, 3, MessagingLimits.STREAM_QUEUE_MAX, MessagingLimits.STREAM_WORDS_MAX));
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture = MessagingServerFixture.start(new RateLimitGate(), hub, clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var adaSecondToken = fixture.tokens().create("tok-ada-2", "member", ada.id(), null).token();
      var bob = fixture.addPerson("bob", "Bob", "member");
      var carol = fixture.addPerson("carol", "Carol", "member");

      try (var s1 = fixture.openStream("/v1/stream", adaSecondToken);
          var s2 = fixture.openStream("/v1/stream", ada.token());
          var s3 = fixture.openStream("/v1/stream", bob.token())) {
        s1.live(WAIT);
        s2.live(WAIT);

        var overPerson = fixture.send("GET", "/v1/stream", ada.token(), null);
        assertEquals(429, overPerson.statusCode());
        assertEquals("rate_limited", errorCode(overPerson.body()));
        assertEquals(
            "Too many open streams for this person (limit 2).", errorMessage(overPerson.body()));

        s3.live(WAIT);

        var overTotal = fixture.send("GET", "/v1/stream", carol.token(), null);
        assertEquals(429, overTotal.statusCode());
        assertEquals("rate_limited", errorCode(overTotal.body()));
        assertEquals(
            "Too many open streams on this server (limit 3).", errorMessage(overTotal.body()));

        fixture.tokens().revoke("tok-ada-2");
        s1.awaitEnd(WAIT);

        try (var replacement = fixture.openStream("/v1/stream", ada.token())) {
          assertEquals(200, replacement.statusCode());
          replacement.live(WAIT);
        }
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void rateLimitGateAppliesToStream() throws Exception {
    try (var fixture =
        MessagingServerFixture.start(new RateLimitGate(new RateLimiter(1, 0d, () -> 0L)))) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      try (var first = fixture.openStream("/v1/stream", ada.token())) {
        assertEquals(200, first.statusCode());
        first.live(WAIT);
        var second = fixture.send("GET", "/v1/stream", ada.token(), null);
        assertEquals(429, second.statusCode());
        assertEquals("rate_limited", errorCode(second.body()));
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aRevokeAndARemovalAnotherProcessWroteEndOpenStreamsAtNextRecheckWithoutErrorFrame()
      throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var carol = fixture.addPerson("carol", "Carol", "member");
      var dave = fixture.addPerson("dave", "Dave", "member");
      var carolSession = fixture.sessions().create(carol.id(), Duration.ofHours(1)).token();

      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      fixture.stores().channels().addMember(ada.id(), ch.id(), carol.id());
      fixture.stores().channels().addMember(ada.id(), ch.id(), dave.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(), ch.id(), "t1", "Work", "hi", ThreadStore.Visibility.CHANNEL, List.of())
              .value();

      try (var bobTokenStream = fixture.openStream("/v1/stream", bob.token());
          var carolSessionStream = fixture.openStream("/v1/stream", carolSession);
          var daveTokenStream = fixture.openStream("/v1/stream", dave.token());
          var adaStream = fixture.openStream("/v1/stream", ada.token())) {
        bobTokenStream.live(WAIT);
        carolSessionStream.live(WAIT);
        daveTokenStream.live(WAIT);
        adaStream.live(WAIT);

        fixture.db().execute("DELETE FROM api_tokens WHERE name = 'tok-bob'");
        removeAsAnotherProcessWould(fixture, carol.id());
        removeAsAnotherProcessWould(fixture, dave.id());
        clock.advance(Duration.ofSeconds(2));

        fixture
            .stores()
            .messages()
            .postMessage(
                ada.id(),
                thread.id(),
                "m-secret",
                "after revoke",
                ThreadMessages.ReplyWhen.NOW,
                List.of());

        bobTokenStream.awaitEnd(WAIT);
        carolSessionStream.awaitEnd(WAIT);
        daveTokenStream.awaitEnd(WAIT);
        var adaGot = adaStream.nextFrame(WAIT);
        assertEquals("change", adaGot.event());
        assertEquals("message.added", adaGot.json().get("type"));
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void hostTokenOperatorStreamEndsWhenItsPersonIsRemovedAndAtNextRecheckWhenReplaced()
      throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock, "ada")) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      fixture.addPerson("bob", "Bob", "admin");
      var hostToken = fixture.tokens().create(HostToken.NAME, "admin").token();

      try (var s1 = fixture.openStream("/v1/stream", hostToken)) {
        s1.live(WAIT);
        fixture.fdes().remove(ada.id());
        s1.awaitEnd(WAIT);
      }

      var ada2 = fixture.addPerson("ada", "Ada Two", "admin");
      try (var s2 = fixture.openStream("/v1/stream", hostToken)) {
        s2.live(WAIT);
        removeAsAnotherProcessWould(fixture, ada2.id());
        fixture.addPinnedPerson("fde_ada_three", "ada", "Ada Three", "admin");
        clock.advance(Duration.ofSeconds(2));
        fixture.stores().hub().heartbeat();
        s2.awaitEnd(WAIT);
      }
    }
  }

  /**
   * A removal the server's own connection did not commit: the hub is told nothing, so the stream's
   * recheck is what ends it.
   */
  private static void removeAsAnotherProcessWould(MessagingServerFixture fixture, String fdeId) {
    fixture.db().execute("DELETE FROM api_tokens WHERE fde_id = ?", fdeId);
    fixture.db().execute("DELETE FROM fdes WHERE id = ?", fdeId);
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aPersonRemovedMidStreamIsSentNothingCommittedAfterAndTheOthersAreToldTheyLeft()
      throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var carol = fixture.addPerson("carol", "Carol", "member");
      var bobSession = fixture.sessions().create(bob.id(), Duration.ofHours(1)).token();
      var carolSession = fixture.sessions().create(carol.id(), Duration.ofHours(1)).token();
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      fixture.stores().channels().addMember(ada.id(), ch.id(), carol.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(), ch.id(), "t1", "Work", "hi", ThreadStore.Visibility.CHANNEL, List.of())
              .value();

      try (var adaStream = fixture.openStream("/v1/stream", ada.token());
          var bobByToken = fixture.openStream("/v1/stream", bob.token());
          var bobBySession = fixture.openStream("/v1/stream", bobSession);
          var carolByToken = fixture.openStream("/v1/stream", carol.token());
          var carolBySession = fixture.openStream("/v1/stream", carolSession)) {
        for (var stream :
            List.of(adaStream, bobByToken, bobBySession, carolByToken, carolBySession)) {
          stream.live(WAIT);
        }

        fixture.fdes().remove(bob.id());
        for (var i = 0; i < 20; i++) {
          fixture
              .stores()
              .messages()
              .postMessage(
                  ada.id(),
                  thread.id(),
                  "m" + i,
                  "secret",
                  ThreadMessages.ReplyWhen.NOW,
                  List.of());
        }

        bobByToken.awaitEnd(WAIT);
        bobBySession.awaitEnd(WAIT);
        for (var stream : List.of(adaStream, carolByToken, carolBySession)) {
          var left = stream.nextFrame(WAIT);
          assertEquals("member.changed", left.json().get("type"));
          assertEquals(
              Map.of(
                  "channel_id",
                  ch.id(),
                  "kind",
                  "person",
                  "id",
                  bob.id(),
                  "name",
                  "Bob",
                  "handle",
                  "bob",
                  "left",
                  true),
              left.json().get("object"));
          var personLeft = stream.nextFrame(WAIT);
          assertEquals("person.changed", personLeft.json().get("type"));
          assertEquals(
              Map.of(
                  "person",
                  Map.of(
                      "id", bob.id(),
                      "name", "Bob",
                      "handle", "bob",
                      "role", "member",
                      "active", false)),
              personLeft.json().get("object"));
          for (var i = 0; i < 20; i++) {
            assertEquals("message.added", stream.nextFrame(WAIT).json().get("type"));
          }
        }

        fixture.tokens().revoke("tok-carol");
        fixture
            .stores()
            .messages()
            .postMessage(
                ada.id(),
                thread.id(),
                "last",
                "for carol",
                ThreadMessages.ReplyWhen.NOW,
                List.of());

        carolByToken.awaitEnd(WAIT);
        assertEquals("message.added", carolBySession.nextFrame(WAIT).json().get("type"));
        assertEquals("message.added", adaStream.nextFrame(WAIT).json().get("type"));
        for (var gone : List.of(carol.token(), bobSession)) {
          var refused = fixture.send("GET", "/v1/stream", gone, null);
          assertEquals(403, refused.statusCode());
          assertEquals("invalid_bearer_token", errorCode(refused.body()));
        }
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aCredentialRevokedBetweenAuthenticationAndRegistrationIsRefusedBeforeTheFirstByte()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var real = TestAuth.sessions(fixture.db());
      var asked = new AtomicInteger();
      ApiAuth revokedAfterTheFirstAsk =
          exchange -> {
            if (asked.incrementAndGet() == 2) {
              fixture.tokens().revoke("tok-ada");
            }
            real.require(exchange);
          };
      var handler =
          new StreamHandler(fixture.stores(), revokedAfterTheFirstAsk, new RateLimitGate());
      var probeServer = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 8);
      probeServer.createContext("/v1/stream", handler);
      try (var pool = Executors.newVirtualThreadPerTaskExecutor();
          var client = HttpClient.newHttpClient()) {
        probeServer.setExecutor(pool);
        probeServer.start();
        try {
          var response =
              client.send(
                  HttpRequest.newBuilder(
                          URI.create(
                              "http://127.0.0.1:"
                                  + probeServer.getAddress().getPort()
                                  + "/v1/stream"))
                      .header("Authorization", "Bearer " + ada.token())
                      .build(),
                  HttpResponse.BodyHandlers.ofString());

          assertEquals(403, response.statusCode());
          assertEquals("invalid_bearer_token", errorCode(response.body()));
          assertEquals(2, asked.get());
          assertEquals(0, fixture.stores().hub().personIndexSize(), "its registration is undone");
        } finally {
          probeServer.stop(0);
        }
      }
    }
  }

  /**
   * A replay page that holds nothing for its reader is an empty batch, and the handler writes it as
   * it writes any other. The JDK's chunked response stream sends no chunk for a zero-length write;
   * if it ever sent one, that chunk would be the terminating one and the stream would end
   * mid-replay.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void aReplayPageThatHoldsNothingForItsReaderPutsNoChunkOnTheWire() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var startAfterPeople = fixture.stores().streamLog().position();
      var adaCh = fixture.stores().channels().createChannel(ada.id(), "c-ada", "ada-ch").value();
      var at = DateTimeUtils.now();
      fixture
          .db()
          .transaction(
              () -> {
                for (var i = 0; i < MessagingLimits.STREAM_PAGE * 3; i++) {
                  fixture
                      .db()
                      .execute(
                          "INSERT INTO stream_events"
                              + " (channel_id, thread_id, person_id, type, payload, at)"
                              + " VALUES (?, NULL, NULL, ?, '{}', ?)",
                          adaCh.id(),
                          StreamLog.EventType.MEMBER_CHANGED.wire(),
                          at);
                }
              });

      try (var socket = new Socket()) {
        socket.setSoTimeout((int) WAIT.toMillis());
        socket.connect(new InetSocketAddress("127.0.0.1", fixture.port()), 5_000);
        var request =
            "GET /v1/stream?after="
                + startAfterPeople
                + " HTTP/1.1\r\n"
                + "Host: 127.0.0.1\r\n"
                + "Connection: close\r\n"
                + "Authorization: Bearer "
                + bob.token()
                + "\r\n\r\n";
        socket.getOutputStream().write(request.getBytes(StandardCharsets.UTF_8));
        socket.getOutputStream().flush();
        var in = new DataInputStream(socket.getInputStream());
        assertEquals("HTTP/1.1 200 OK", line(in));
        var headers = new ArrayList<String>();
        for (var header = line(in); !header.isEmpty(); header = line(in)) {
          headers.add(header.toLowerCase(Locale.ROOT));
        }
        assertTrue(headers.contains("transfer-encoding: chunked"), headers.toString());

        var hello = chunk(in);
        assertTrue(hello.startsWith("event: hello\n"), hello);
        var replayEnded = chunk(in);
        assertTrue(
            replayEnded.startsWith("event: live\ndata: "),
            "the empty pages between hello and the replay's end put nothing on the wire: "
                + replayEnded);
        var channel =
            fixture.stores().channels().createChannel(bob.id(), "c-bob", "bob-ch").value();
        var live = chunk(in);
        assertTrue(
            live.startsWith("event: change\nid: " + fixture.stores().streamLog().position() + "\n"),
            live);
        assertTrue(live.contains(channel.id()), live);

        fixture.tokens().revoke("tok-bob");
        assertEquals("", chunk(in), "the stream ends with the terminating chunk, and only then");
        assertEquals(-1, in.read());
      }
    }
  }

  /** One CRLF-ended line of an HTTP response, without its ending. */
  private static String line(DataInputStream in) throws IOException {
    var bytes = new ByteArrayOutputStream();
    for (var b = in.readUnsignedByte(); b != '\n'; b = in.readUnsignedByte()) {
      bytes.write(b);
    }
    var text = bytes.toString(StandardCharsets.UTF_8);
    assertTrue(text.endsWith("\r"), text);
    return text.substring(0, text.length() - 1);
  }

  /** The next chunk of a chunked body as the wire carries it; empty for the terminating chunk. */
  private static String chunk(DataInputStream in) throws IOException {
    var data = new byte[Integer.parseInt(line(in), 16)];
    in.readFully(data);
    assertEquals("", line(in));
    return new String(data, StandardCharsets.UTF_8);
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void runtimeExceptionAfterHeadersLogsClosesCleanlyAndReleasesSlot() throws Exception {
    var hub = new StreamHub(new StreamHub.Limits(1, 1, 16, 16));
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture = MessagingServerFixture.start(new RateLimitGate(), hub, clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture
          .db()
          .execute(
              "INSERT INTO stream_events (channel_id, thread_id, person_id, type, payload, at)"
                  + " VALUES (?, NULL, NULL, 'not.an.event', '{}', ?)",
              ch.id(),
              DateTimeUtils.now());
      var afterBad = fixture.stores().streamLog().position();

      var escaped = new AtomicReference<Throwable>();
      var finished = new CountDownLatch(1);
      var rawHandler =
          new StreamHandler(fixture.stores(), TestAuth.sessions(fixture.db()), new RateLimitGate());
      var probeServer = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 8);
      probeServer.createContext(
          "/v1/stream",
          exchange -> {
            try {
              rawHandler.handle(exchange);
            } catch (Throwable t) {
              escaped.set(t);
              throw t;
            } finally {
              finished.countDown();
            }
          });
      try (var pool = Executors.newVirtualThreadPerTaskExecutor()) {
        probeServer.setExecutor(pool);
        probeServer.start();
        try {
          try (var socket = new Socket()) {
            socket.setSoTimeout(10_000);
            socket.connect(
                new InetSocketAddress("127.0.0.1", probeServer.getAddress().getPort()), 5_000);
            var request =
                "GET /v1/stream?after=0 HTTP/1.1\r\n"
                    + "Host: 127.0.0.1\r\n"
                    + "Connection: close\r\n"
                    + "Authorization: Bearer "
                    + ada.token()
                    + "\r\n\r\n";
            socket.getOutputStream().write(request.getBytes(StandardCharsets.UTF_8));
            socket.getOutputStream().flush();

            var in =
                new BufferedReader(
                    new InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));
            var status = in.readLine();
            assertEquals("HTTP/1.1 200 OK", status);
            String line;
            while ((line = in.readLine()) != null && !line.equals("event: hello")) {}
            assertEquals("event: hello", line);
            assertTrue(in.readLine().startsWith("data: "));
            assertEquals("", in.readLine());
            while (in.readLine() != null) {}
          }
          assertTrue(finished.await(5, TimeUnit.SECONDS));
          assertNull(
              escaped.get(),
              "RuntimeException after 200 headers must not reach ApiExchange error writer");

          try (var nextStream = fixture.openStream("/v1/stream?after=" + afterBad, ada.token())) {
            assertEquals(200, nextStream.statusCode());
            nextStream.live(WAIT);
          }
        } finally {
          rawHandler.close();
          probeServer.stop(0);
        }
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void revokedCredentialMidReplayAcrossEmptyPagesEndsStreamBeforeReplayFinishes() throws Exception {
    var t0 = Instant.parse("2026-12-08T10:00:00Z");
    var calls = new AtomicInteger();
    var revokeHook = new AtomicReference<Runnable>();
    InstantSource steppingClock =
        () -> {
          var n = calls.incrementAndGet();
          if (n >= 3) {
            var hook = revokeHook.getAndSet(null);
            if (hook != null) {
              hook.run();
            }
            return t0.plusSeconds(2);
          }
          return t0;
        };
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), steppingClock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var adaCh = fixture.stores().channels().createChannel(ada.id(), "c-ada", "ada-ch").value();
      var at = DateTimeUtils.now();
      fixture
          .db()
          .transaction(
              () -> {
                for (var i = 0; i < MessagingLimits.STREAM_PAGE * 4; i++) {
                  fixture
                      .db()
                      .execute(
                          "INSERT INTO stream_events"
                              + " (channel_id, thread_id, person_id, type, payload, at)"
                              + " VALUES (?, NULL, NULL, ?, '{}', ?)",
                          adaCh.id(),
                          StreamLog.EventType.MEMBER_CHANGED.wire(),
                          at);
                }
              });
      fixture.stores().channels().createChannel(bob.id(), "c-bob", "bob-ch");
      revokeHook.set(() -> fixture.db().execute("DELETE FROM api_tokens WHERE name = 'tok-bob'"));

      try (var stream = fixture.openStream("/v1/stream?after=0", bob.token())) {
        assertEquals(200, stream.statusCode());
        assertEquals("hello", stream.nextFrame(WAIT).event());
        stream.awaitEnd(WAIT);
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void slowClientOverflowsAndEndsWhileFastClientReceivesEveryEvent() throws Exception {
    var hub =
        new StreamHub(
            new StreamHub.Limits(
                MessagingLimits.STREAMS_PER_PERSON_MAX,
                MessagingLimits.STREAMS_MAX,
                4,
                MessagingLimits.STREAM_WORDS_MAX));
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture = MessagingServerFixture.start(new RateLimitGate(), hub, clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(),
                  ch.id(),
                  "t1",
                  "Flood",
                  "start",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();

      try (var slowSocket = new Socket();
          var fast = fixture.openStream("/v1/stream", ada.token())) {
        slowSocket.setReceiveBufferSize(4_096);
        slowSocket.setSoTimeout(10_000);
        slowSocket.connect(new InetSocketAddress("127.0.0.1", fixture.port()), 5_000);
        var request =
            "GET /v1/stream HTTP/1.1\r\n"
                + "Host: 127.0.0.1\r\n"
                + "Connection: close\r\n"
                + "Authorization: Bearer "
                + bob.token()
                + "\r\n\r\n";
        slowSocket.getOutputStream().write(request.getBytes(StandardCharsets.UTF_8));
        slowSocket.getOutputStream().flush();

        var slowIn =
            new BufferedReader(
                new InputStreamReader(slowSocket.getInputStream(), StandardCharsets.UTF_8));
        var line = slowIn.readLine();
        assertEquals("HTTP/1.1 200 OK", line);
        while ((line = slowIn.readLine()) != null && !line.equals("event: hello")) {}
        assertEquals("event: hello", line);
        assertTrue(slowIn.readLine().startsWith("data: "));
        assertEquals("", slowIn.readLine());
        while ((line = slowIn.readLine()) != null && !line.equals("event: live")) {}
        assertEquals("event: live", line);
        assertTrue(slowIn.readLine().startsWith("data: "));
        assertEquals("", slowIn.readLine());

        fast.live(WAIT);

        var beforePos = fixture.stores().streamLog().position();
        var total = 400;
        var bigText = "x".repeat(15_000);
        var fastSeqs = new ArrayList<Long>(total);
        for (var i = 0; i < total; i++) {
          fixture
              .stores()
              .messages()
              .postMessage(
                  ada.id(),
                  thread.id(),
                  "f-" + i,
                  bigText,
                  ThreadMessages.ReplyWhen.NOW,
                  List.of());
          var frame = fast.nextFrame(WAIT);
          assertEquals("change", frame.event());
          fastSeqs.add(Long.parseLong(frame.id()));
        }
        var afterPos = fixture.stores().streamLog().position();
        assertEquals(beforePos + total, afterPos);
        assertEquals(LongStream.rangeClosed(beforePos + 1L, afterPos).boxed().toList(), fastSeqs);
        assertEquals(1, hub.personIndexSize(), "slow client overflowed and left fan-out indexes");

        while (slowIn.readLine() != null) {}
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void serverCloseEndsOpenStreamsCleanly() throws Exception {
    var fixture = MessagingServerFixture.start();
    var ada = fixture.addPerson("ada", "Ada", "member");
    var stream = fixture.openStream("/v1/stream", ada.token());
    try {
      stream.live(WAIT);
      fixture.server().close();
      stream.awaitEnd(WAIT);
    } finally {
      stream.close();
      fixture.close();
    }
  }

  @Test
  @Timeout(value = 60, unit = TimeUnit.SECONDS)
  void concurrentHttpClientsConnectingDuringBurstReceiveGaplessOrderedSeqs() throws Exception {
    var count = 2_000;
    var hub =
        new StreamHub(
            new StreamHub.Limits(
                MessagingLimits.STREAMS_PER_PERSON_MAX,
                MessagingLimits.STREAMS_MAX,
                count,
                MessagingLimits.STREAM_WORDS_MAX));
    try (var fixture =
        MessagingServerFixture.start(new RateLimitGate(), hub, InstantSource.system())) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(),
                  ch.id(),
                  "t1",
                  "Burst",
                  "init",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();

      var startCursor = fixture.stores().streamLog().position();
      var expectedLast = startCursor + count;
      var ready = new CountDownLatch(1);
      var go = new CountDownLatch(1);

      try (var pool = Executors.newVirtualThreadPerTaskExecutor()) {
        var writer =
            pool.submit(
                () -> {
                  ready.countDown();
                  go.await();
                  for (var i = 0; i < count; i++) {
                    fixture
                        .stores()
                        .messages()
                        .postMessage(
                            ada.id(),
                            thread.id(),
                            "b-" + i,
                            "msg " + i,
                            ThreadMessages.ReplyWhen.NOW,
                            List.of());
                  }
                  return null;
                });

        assertTrue(ready.await(5, TimeUnit.SECONDS));
        go.countDown();

        var readers = new ArrayList<Future<List<Long>>>();
        for (var r = 0; r < 6; r++) {
          var cursor = startCursor;
          readers.add(
              pool.submit(
                  () -> {
                    var seen = new ArrayList<Long>();
                    try (var s = fixture.openStream("/v1/stream?after=" + cursor, bob.token())) {
                      assertEquals("hello", s.nextFrame(WAIT).event());
                      while (seen.isEmpty() || seen.getLast() < expectedLast) {
                        var frame = s.nextFrame(WAIT);
                        assertFalse(frame.eof(), "stream ended early at " + seen.size());
                        if ("change".equals(frame.event())) {
                          seen.add(Long.parseLong(frame.id()));
                        }
                      }
                    }
                    return seen;
                  }));
        }

        writer.get(30, TimeUnit.SECONDS);
        var expected = LongStream.rangeClosed(startCursor + 1L, expectedLast).boxed().toList();
        for (var reader : readers) {
          assertEquals(expected, reader.get(30, TimeUnit.SECONDS));
        }
      }
    }
  }

  /**
   * A client whose open registers just before a burst larger than {@code queueMax} commits (before
   * {@code hello} and the first replay step run) catches up from the log instead of ending with an
   * early EOF at zero changes.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void clientConnectingDuringBurstLargerThanQueueMaxCatchesUpOverHttpWithoutEarlyEof()
      throws Exception {
    var hub =
        new StreamHub(
            new StreamHub.Limits(
                MessagingLimits.STREAMS_PER_PERSON_MAX,
                MessagingLimits.STREAMS_MAX,
                4,
                MessagingLimits.STREAM_WORDS_MAX));
    try (var fixture =
        MessagingServerFixture.start(new RateLimitGate(), hub, InstantSource.system())) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(),
                  ch.id(),
                  "t1",
                  "Burst",
                  "init",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var startCursor = fixture.stores().streamLog().position();
      var burst = 20;

      var real = TestAuth.sessions(fixture.db());
      var asked = new AtomicInteger();
      ApiAuth burstBetweenOpenAndHello =
          exchange -> {
            if (asked.incrementAndGet() == 2) {
              for (var i = 0; i < burst; i++) {
                fixture
                    .stores()
                    .messages()
                    .postMessage(
                        ada.id(),
                        thread.id(),
                        "burst-" + i,
                        "msg " + i,
                        ThreadMessages.ReplyWhen.NOW,
                        List.of());
              }
            }
            real.require(exchange);
          };

      var handler =
          new StreamHandler(fixture.stores(), burstBetweenOpenAndHello, new RateLimitGate());
      var probeServer = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 8);
      probeServer.createContext("/v1/stream", handler);
      try (var pool = Executors.newVirtualThreadPerTaskExecutor();
          var client = HttpClient.newHttpClient()) {
        probeServer.setExecutor(pool);
        probeServer.start();
        try {
          var response =
              client.send(
                  HttpRequest.newBuilder(
                          URI.create(
                              "http://127.0.0.1:"
                                  + probeServer.getAddress().getPort()
                                  + "/v1/stream?after="
                                  + startCursor))
                      .header("Authorization", "Bearer " + bob.token())
                      .build(),
                  HttpResponse.BodyHandlers.ofInputStream());
          try (var stream = MessagingServerFixture.SseStream.of(response)) {
            assertEquals("hello", stream.nextFrame(WAIT).event());
            var seen = new ArrayList<Long>();
            while (seen.size() < burst) {
              var frame = stream.nextFrame(WAIT);
              assertFalse(frame.eof(), "stream ended early at " + seen.size());
              assertEquals("change", frame.event());
              seen.add(Long.parseLong(frame.id()));
            }
            assertEquals(
                LongStream.rangeClosed(startCursor + 1L, startCursor + burst).boxed().toList(),
                seen);
            var live = stream.nextFrame(WAIT);
            assertEquals("live", live.event());
            assertEquals((int) (startCursor + burst), live.json().get("cursor"));

            fixture
                .stores()
                .messages()
                .postMessage(
                    ada.id(),
                    thread.id(),
                    "after-live",
                    "live msg",
                    ThreadMessages.ReplyWhen.NOW,
                    List.of());
            var afterLive = stream.nextFrame(WAIT);
            assertEquals("change", afterLive.event());
            assertEquals(Long.toString(startCursor + burst + 1L), afterLive.id());
          }
        } finally {
          handler.close();
          probeServer.stop(0);
        }
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void wordsFrameReachesHttpStreamWithoutIdAfterEarlierChange() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(),
                  ch.id(),
                  "t1",
                  "Live",
                  "hello",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      try (var stream = fixture.openStream("/v1/stream", ada.token())) {
        stream.live(WAIT);

        fixture
            .stores()
            .messages()
            .postMessage(
                ada.id(), thread.id(), "m2", "prompt", ThreadMessages.ReplyWhen.NOW, List.of());
        var words = TurnWordsTest.unwindowed(fixture.stores(), thread.id(), "turn-1");
        words.say("thinking...");
        words.flush();

        var change = stream.nextFrame(WAIT);
        assertEquals("change", change.event());
        assertEquals("message.added", change.json().get("type"));

        var wordsFrame = stream.nextFrame(WAIT);
        assertEquals("words", wordsFrame.event());
        assertNull(wordsFrame.id(), "words frames carry no id line");
        assertEquals(
            Map.of(
                "schema_version",
                1,
                "thread_id",
                thread.id(),
                "agent",
                "claude-code",
                "turn_id",
                "turn-1",
                "index",
                0,
                "text",
                "thinking..."),
            wordsFrame.json());
      }
    }
  }

  /**
   * I17: a {@code terminal.sessions.changed} row written by another process (such as {@code
   * sail-pty-host}, which has no in-process reference to {@link StreamHub}) is relayed to the
   * owner's live stream alone, never to another person, and never duplicated for in-process writes.
   */
  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void externalTerminalSessionsChangedReachesOwnersLiveStreamAlone() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c-ext", "ext").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(),
                  ch.id(),
                  "t-ext",
                  "Terminal",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();

      // Unit-test forwardExternalTerminalSessions() directly without a background timer racing.
      try (var unitDb = ai.singlr.sail.store.Sqlite.openMemory()) {
        new ai.singlr.sail.store.SchemaManager(unitDb).migrate();
        var unitStores = MessagingRouter.Stores.open(unitDb);
        var uAda = unitStores.fdes().add("ada", "Ada", "ada@example.com", "member").id();
        var uBob = unitStores.fdes().add("bob", "Bob", "bob@example.com", "member").id();
        var uCh = unitStores.channels().createChannel(uAda, "c-u", "u").value();
        var uThread =
            unitStores
                .threads()
                .createThread(
                    uAda, uCh.id(), "t-u", "T", "hi", ThreadStore.Visibility.CHANNEL, List.of())
                .value();
        try (var handler =
            new StreamHandler(
                unitStores, TestAuth.sessions(unitDb, () -> "ada"), new RateLimitGate())) {
          assertEquals(0, handler.forwardExternalTerminalSessions(), "no-op with no connections");
          var adaConn =
              unitStores
                  .hub()
                  .open(unitStores.streamLog(), uAda, "c-ada", java.util.Optional.empty());
          var bobConn =
              unitStores
                  .hub()
                  .open(unitStores.streamLog(), uBob, "c-bob", java.util.Optional.empty());
          try {
            adaConn.connection().next();
            bobConn.connection().next();
            assertEquals(0, handler.forwardExternalTerminalSessions(), "no-op when caught up");
            var extLog = new StreamLog(unitDb, StreamLog.Listener.NONE);
            new ai.singlr.sail.store.TerminalSessionTitleStore(unitDb, extLog, unitStores.clock())
                .notifySessionsChanged(uAda, uThread.id());
            assertEquals(1, handler.forwardExternalTerminalSessions(), "relays external event");
            assertEquals(0, handler.forwardExternalTerminalSessions(), "no duplicate relay");
            assertTrue(adaConn.connection().pending());
            assertEquals(1, adaConn.connection().next().orElseThrow().size(), "drain external");
            assertFalse(bobConn.connection().pending(), "bob never receives ada's event");

            // In-process append records its seq so relay does not duplicate it.
            new ai.singlr.sail.store.TerminalSessionTitleStore(
                    unitDb, unitStores.streamLog(), unitStores.clock())
                .notifySessionsChanged(uAda, uThread.id());
            assertEquals(0, handler.forwardExternalTerminalSessions(), "in-process not duplicated");
            assertEquals(1, adaConn.connection().next().orElseThrow().size(), "drain in-process");

            // Race (a): external seq = N committed before in-process seq = N+1 (other event) and
            // seq = N+2 (in-process terminal.sessions.changed) — N must still be relayed without
            // duplicating N+2, and SSE id must stay monotonic (>= N+2).
            new ai.singlr.sail.store.TerminalSessionTitleStore(unitDb, extLog, unitStores.clock())
                .notifySessionsChanged(uAda, uThread.id());
            unitStores.channels().createChannel(uAda, "c-race", "race");
            new ai.singlr.sail.store.TerminalSessionTitleStore(
                    unitDb, unitStores.streamLog(), unitStores.clock())
                .notifySessionsChanged(uAda, uThread.id());
            var inProcessBatch = adaConn.connection().next().orElseThrow();
            var highestInProcessSeq = inProcessBatch.getLast().event().seq();
            assertEquals(
                1,
                handler.forwardExternalTerminalSessions(),
                "external N is relayed despite later in-process N+1 and N+2");
            assertEquals(0, handler.forwardExternalTerminalSessions(), "no rescan of trailing");
            var relayed = adaConn.connection().next().orElseThrow();
            assertEquals(1, relayed.size(), "in-process N+2 was not duplicated");
            var relayedFrame = new String(relayed.getFirst().frame(), StandardCharsets.UTF_8);
            assertTrue(
                relayedFrame.contains("id: " + highestInProcessSeq + "\n"),
                "SSE id must not regress below highest delivered seq: " + relayedFrame);
            assertTrue(relayedFrame.contains("terminal.sessions.changed"), relayedFrame);

            // Race (b): external seq = M committed while Client A is open, then Client B opens at
            // position == M before the 500 ms poll — Client A must still get M, Client B must not
            // receive a duplicate.
            new ai.singlr.sail.store.TerminalSessionTitleStore(unitDb, extLog, unitStores.clock())
                .notifySessionsChanged(uAda, uThread.id());
            var adaSecondConn =
                unitStores
                    .hub()
                    .open(unitStores.streamLog(), uAda, "c-ada-2", java.util.Optional.empty());
            try {
              adaSecondConn.connection().next(); // drain initial live frame at position == M
              assertEquals(
                  1,
                  handler.forwardExternalTerminalSessions(),
                  "opening Client B must not hide external M from Client A");
              assertTrue(adaConn.connection().pending(), "Client A receives external M");
              assertFalse(
                  adaSecondConn.connection().pending(),
                  "Client B opened at M and must not receive a duplicate");
              adaConn.connection().next();
            } finally {
              unitStores.hub().unregister(adaSecondConn.connection());
            }
          } finally {
            unitStores.hub().unregister(adaConn.connection());
            unitStores.hub().unregister(bobConn.connection());
          }
        }
      }

      // End-to-end live HTTP SSE pickup by SailApiServer's periodic StreamHandler pass.
      try (var adaStream = fixture.openStream("/v1/stream", ada.token());
          var bobStream = fixture.openStream("/v1/stream", bob.token())) {
        adaStream.live(WAIT);
        bobStream.live(WAIT);

        // Simulate sail-pty-host writing directly to SQLite without firing this process's
        // StreamHub.
        var externalLog = new StreamLog(fixture.db(), StreamLog.Listener.NONE);
        new ai.singlr.sail.store.TerminalSessionTitleStore(
                fixture.db(), externalLog, fixture.stores().clock())
            .notifySessionsChanged(ada.id(), thread.id());

        var frame = adaStream.nextFrame(WAIT);
        assertEquals("change", frame.event());
        assertEquals("terminal.sessions.changed", frame.json().get("type"));
        assertEquals(thread.id(), ((Map<?, ?>) frame.json().get("object")).get("thread_id"));

        // Bob receives a subsequent shared event directly — never ada's terminal.sessions.changed.
        fixture.stores().channels().createChannel(bob.id(), "c-bob", "bob-only");
        var bobFrame = bobStream.nextFrame(WAIT);
        assertEquals("channel.added", bobFrame.json().get("type"));
      }
    }
  }

  @SuppressWarnings("unchecked")
  private static String errorCode(String body) {
    return ((Map<String, Object>) YamlUtil.parseMap(body).get("error")).get("code").toString();
  }

  @SuppressWarnings("unchecked")
  private static String errorMessage(String body) {
    return ((Map<String, Object>) YamlUtil.parseMap(body).get("error")).get("message").toString();
  }
}
