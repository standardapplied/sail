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
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpServer;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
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
        assertEquals(
            Map.of(
                "schema_version",
                1,
                "server_id",
                meServerId,
                "cursor",
                (int) pos,
                "heartbeat_seconds",
                15),
            hello.json());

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
      assertEquals(0, fixture.stores().streamLog().page(bob.id(), 0L, latestPos).size());

      try (var resumed = fixture.openStream("/v1/stream?after=" + (latestPos - 2L), ada.token())) {
        var hello = resumed.nextFrame(WAIT);
        assertEquals("hello", hello.event());
        assertEquals((int) (latestPos - 2L), hello.json().get("cursor"));
        var f1 = resumed.nextFrame(WAIT);
        var f2 = resumed.nextFrame(WAIT);
        assertEquals(Long.toString(latestPos - 1L), f1.id());
        assertEquals(Long.toString(latestPos), f2.id());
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
          .createThread(ada.id(), ch.id(), "t1", "Hi", "first", ThreadStore.Visibility.CHANNEL);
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
        assertEquals(MessagingLimits.STREAM_TRIM_BATCH + 121, deleted);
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
  void connectionLimitsReturn429AndReleaseSlotsOnDisconnect() throws Exception {
    var hub = new StreamHub(new StreamHub.Limits(2, 3, MessagingLimits.STREAM_QUEUE_MAX));
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    try (var fixture = MessagingServerFixture.start(new RateLimitGate(), hub, clock)) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var adaSecondToken = fixture.tokens().create("tok-ada-2", "member", ada.id(), null).token();
      var bob = fixture.addPerson("bob", "Bob", "member");
      var carol = fixture.addPerson("carol", "Carol", "member");

      try (var s1 = fixture.openStream("/v1/stream", adaSecondToken);
          var s2 = fixture.openStream("/v1/stream", ada.token());
          var s3 = fixture.openStream("/v1/stream", bob.token())) {
        assertEquals("hello", s1.nextFrame(WAIT).event());
        assertEquals("hello", s2.nextFrame(WAIT).event());

        var overPerson = fixture.send("GET", "/v1/stream", ada.token(), null);
        assertEquals(429, overPerson.statusCode());
        assertEquals("rate_limited", errorCode(overPerson.body()));
        assertEquals(
            "Too many open streams for this person (limit 2).", errorMessage(overPerson.body()));

        assertEquals("hello", s3.nextFrame(WAIT).event());

        var overTotal = fixture.send("GET", "/v1/stream", carol.token(), null);
        assertEquals(429, overTotal.statusCode());
        assertEquals("rate_limited", errorCode(overTotal.body()));
        assertEquals(
            "Too many open streams on this server (limit 3).", errorMessage(overTotal.body()));

        fixture.tokens().revoke("tok-ada-2");
        clock.advance(Duration.ofSeconds(2));
        fixture.stores().hub().heartbeat();
        s1.awaitEnd(WAIT);

        try (var replacement = fixture.openStream("/v1/stream", ada.token())) {
          assertEquals(200, replacement.statusCode());
          assertEquals("hello", replacement.nextFrame(WAIT).event());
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
        assertEquals("hello", first.nextFrame(WAIT).event());
        var second = fixture.send("GET", "/v1/stream", ada.token(), null);
        assertEquals(429, second.statusCode());
        assertEquals("rate_limited", errorCode(second.body()));
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void revokedTokenAndRosterRemovalEndOpenStreamsAtNextRecheckWithoutErrorFrame() throws Exception {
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
              .createThread(ada.id(), ch.id(), "t1", "Work", "hi", ThreadStore.Visibility.CHANNEL)
              .value();

      try (var bobTokenStream = fixture.openStream("/v1/stream", bob.token());
          var carolSessionStream = fixture.openStream("/v1/stream", carolSession);
          var daveTokenStream = fixture.openStream("/v1/stream", dave.token());
          var adaStream = fixture.openStream("/v1/stream", ada.token())) {
        assertEquals("hello", bobTokenStream.nextFrame(WAIT).event());
        assertEquals("hello", carolSessionStream.nextFrame(WAIT).event());
        assertEquals("hello", daveTokenStream.nextFrame(WAIT).event());
        assertEquals("hello", adaStream.nextFrame(WAIT).event());

        fixture.tokens().revoke("tok-bob");
        fixture.fdes().remove(carol.id());
        fixture.fdes().remove(dave.id());
        clock.advance(Duration.ofSeconds(2));

        fixture
            .stores()
            .threads()
            .postMessage(
                ada.id(), thread.id(), "m-secret", "after revoke", ThreadStore.ReplyWhen.NOW);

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
  void hostTokenOperatorStreamEndsAtNextRecheckWhenPersonRemovedOrReplaced() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-08T10:00:00Z"), Duration.ofMinutes(1));
    var box = new SyncConfig(SyncConfig.ROLE_MAIN, null, "ada", "main");
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock, box)) {
      var ada = fixture.addPerson("ada", "Ada", "admin");
      fixture.addPerson("bob", "Bob", "admin");
      var hostToken = fixture.tokens().create(HostToken.NAME, "admin").token();

      try (var s1 = fixture.openStream("/v1/stream", hostToken)) {
        assertEquals("hello", s1.nextFrame(WAIT).event());
        fixture.fdes().remove(ada.id());
        clock.advance(Duration.ofSeconds(2));
        fixture.stores().hub().heartbeat();
        s1.awaitEnd(WAIT);
      }

      var ada2 = fixture.addPerson("ada", "Ada Two", "admin");
      try (var s2 = fixture.openStream("/v1/stream", hostToken)) {
        assertEquals("hello", s2.nextFrame(WAIT).event());
        fixture.fdes().remove(ada2.id());
        fixture.addPerson("ada", "Ada Three", "admin");
        clock.advance(Duration.ofSeconds(2));
        fixture.stores().hub().heartbeat();
        s2.awaitEnd(WAIT);
      }
    }
  }

  @Test
  @Timeout(value = 30, unit = TimeUnit.SECONDS)
  void runtimeExceptionAfterHeadersLogsClosesCleanlyAndReleasesSlot() throws Exception {
    var hub = new StreamHub(new StreamHub.Limits(1, 1, 16));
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
            assertEquals("hello", nextStream.nextFrame(WAIT).event());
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
      revokeHook.set(() -> fixture.tokens().revoke("tok-bob"));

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
                MessagingLimits.STREAMS_PER_PERSON_MAX, MessagingLimits.STREAMS_MAX, 4));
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
                  ada.id(), ch.id(), "t1", "Flood", "start", ThreadStore.Visibility.CHANNEL)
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

        assertEquals("hello", fast.nextFrame(WAIT).event());

        var beforePos = fixture.stores().streamLog().position();
        var total = 400;
        var bigText = "x".repeat(15_000);
        var fastSeqs = new ArrayList<Long>(total);
        for (var i = 0; i < total; i++) {
          fixture
              .stores()
              .threads()
              .postMessage(ada.id(), thread.id(), "f-" + i, bigText, ThreadStore.ReplyWhen.NOW);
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
      assertEquals("hello", stream.nextFrame(WAIT).event());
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
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch = fixture.stores().channels().createChannel(ada.id(), "c1", "app").value();
      fixture.stores().channels().addMember(ada.id(), ch.id(), bob.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  ada.id(), ch.id(), "t1", "Burst", "init", ThreadStore.Visibility.CHANNEL)
              .value();

      var startCursor = fixture.stores().streamLog().position();
      var count = 2_000;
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
                        .threads()
                        .postMessage(
                            ada.id(), thread.id(), "b-" + i, "msg " + i, ThreadStore.ReplyWhen.NOW);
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

  @SuppressWarnings("unchecked")
  private static String errorCode(String body) {
    return ((Map<String, Object>) YamlUtil.parseMap(body).get("error")).get("code").toString();
  }

  @SuppressWarnings("unchecked")
  private static String errorMessage(String body) {
    return ((Map<String, Object>) YamlUtil.parseMap(body).get("error")).get("message").toString();
  }
}
