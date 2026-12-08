/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.baseline.GoldenFiles;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.StreamLog;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.regex.Pattern;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Recorded HTTP examples for the messaging wire contract ({@code WIRE.md} section 6), stored under
 * {@code clients/SailKit/Tests/Goldens/wire/} in {@code ClientGoldensTest}'s JSON format. Re-record
 * on deliberate wire changes with {@code -Dsail.access.baseline=record}.
 */
class WireGoldensTest {

  private static final Path GOLDENS = Path.of("..", "clients", "SailKit", "Tests", "Goldens");

  /** The examples the kit makes or decodes today: its own test holds this folder to them. */
  private static final Path DIRECTORY = GOLDENS.resolve("wire");

  /**
   * The examples the kit does not know yet. The pull request that teaches the kit one moves its
   * file into {@code wire} and its name into {@link #KIT_KNOWS}.
   */
  private static final Path NEXT = GOLDENS.resolve("wire-next");

  /**
   * Examples the kit reads from {@code wire/}. {@code wire/} holds these as the kit reads them
   * until the kit's test reads {@code activity}; the pull request that teaches the kit moves the
   * {@code wire-next/} copy over the {@code wire/} one and deletes this stripping.
   */
  private static final Set<String> KIT_KNOWS =
      Set.of(
          "channel-created.json",
          "channel-member-added.json",
          "channel-member-removed.json",
          "channel-members.json",
          "channel-read.json",
          "channel-threads.json",
          "me.json",
          "message-posted-again.json",
          "message-posted.json",
          "refusal-client-id-reused.json",
          "refusal-not-found.json",
          "thread-created.json",
          "thread-messages.json",
          "thread-participant-added.json",
          "thread-participant-removed.json",
          "thread-read.json");

  private static final Instant AT = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Pattern UUID =
      Pattern.compile("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}");
  private static final String ADA_ID = "fde_00000000000000000000000000000001";
  private static final String BOB_ID = "fde_00000000000000000000000000000002";
  private static final String SERVER_ID = "00000000000000000000000000000001";

  private Clock savedClock;

  @BeforeEach
  void pinClock() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
  }

  @AfterEach
  void restoreClock() {
    DateTimeUtils.clock = savedClock;
  }

  @Test
  void theMessagingRoutesAnswerAsTheWireGoldensSay() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPinnedPerson(ADA_ID, "ada", "Ada Lovelace", "member");
      var bob = fixture.addPinnedPerson(BOB_ID, "bob", "Bob", "member");
      var recorder = new Recorder(fixture, new DatabaseCatalog(fixture.db()).id());

      var ch =
          recorder.record(
              "channel-created",
              "POST",
              "/v1/channels",
              ada.token(),
              Map.of("client_id", "ch-app", "name", "app"));
      var channelId = ch.get("id").toString();

      recorder.record(
          "channel-member-added",
          "POST",
          "/v1/channels/" + channelId + "/members",
          ada.token(),
          Map.of("id", bob.id()));
      recorder.record(
          "channel-members", "GET", "/v1/channels/" + channelId + "/members", ada.token(), null);

      var thread =
          recorder.record(
              "thread-created",
              "POST",
              "/v1/channels/" + channelId + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "th-1",
                  "title",
                  "Launch checklist",
                  "text",
                  "Ready to ship.",
                  "visibility",
                  "channel"));
      var threadId = thread.get("id").toString();

      recorder.record(
          "thread-participant-added",
          "POST",
          "/v1/threads/" + threadId + "/participants",
          ada.token(),
          Map.of("id", bob.id()));

      var msgBody =
          Map.<String, Object>of("client_id", "msg-2", "text", "Tests are green.", "when", "now");
      recorder.record(
          "message-posted", "POST", "/v1/threads/" + threadId + "/messages", ada.token(), msgBody);
      recorder.record(
          "message-posted-again",
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          msgBody);
      recorder.record(
          "refusal-client-id-reused",
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          Map.of("client_id", "msg-2", "text", "Different body.", "when", "now"));

      recorder.record(
          "thread-messages",
          "GET",
          "/v1/threads/" + threadId + "/messages?limit=50",
          bob.token(),
          null);
      recorder.record("me", "GET", "/v1/me", bob.token(), null);
      recorder.record(
          "channel-threads",
          "GET",
          "/v1/channels/" + channelId + "/threads?limit=50",
          bob.token(),
          null);
      recorder.record(
          "thread-read",
          "POST",
          "/v1/threads/" + threadId + ":read",
          bob.token(),
          Map.of("seq", 1));
      recorder.record("thread", "GET", "/v1/threads/" + threadId, bob.token(), null);
      recorder.record(
          "channel-read", "POST", "/v1/channels/" + channelId + ":read", bob.token(), null);

      recorder.record(
          "thread-participant-removed",
          "DELETE",
          "/v1/threads/" + threadId + "/participants/" + bob.id(),
          ada.token(),
          null);
      recorder.record(
          "channel-member-removed",
          "DELETE",
          "/v1/channels/" + channelId + "/members/" + bob.id(),
          ada.token(),
          null);
      recorder.record(
          "refusal-not-found", "GET", "/v1/channels/" + channelId + "/members", bob.token(), null);

      recordStreamFrames(fixture, recorder, ada, bob, channelId);

      fixture.send(
          "POST",
          "/v1/channels/" + channelId + "/threads",
          ada.token(),
          Map.of(
              "client_id",
              "th-2",
              "title",
              "Deploy notes",
              "text",
              "Tagged release.",
              "visibility",
              "channel"));
      var firstPage =
          recorder.record(
              "channel-threads-first-page",
              "GET",
              "/v1/channels/" + channelId + "/threads?limit=1",
              bob.token(),
              null);
      var nextToken = firstPage.get("next").toString();
      recorder.record(
          "channel-threads-next-page",
          "GET",
          "/v1/channels/" + channelId + "/threads?before=" + nextToken + "&limit=1",
          bob.token(),
          null);

      recordAgentExamples(fixture, recorder, ada, bob);

      var known = new TreeMap<String, String>();
      var next = new TreeMap<String, String>();
      recorder.goldens.forEach(
          (name, text) -> {
            if (KIT_KNOWS.contains(name)) {
              var stripped = withoutThreadActivity(text);
              known.put(name, stripped);
              if (!stripped.equals(text)) {
                next.put(name, text);
              }
            } else {
              next.put(name, text);
            }
          });
      assertEquals(KIT_KNOWS, known.keySet());
      assertEquals(32, next.size());
      GoldenFiles.check(DIRECTORY, known);
      GoldenFiles.check(NEXT, next);
    }
  }

  @SuppressWarnings("unchecked")
  private static String withoutThreadActivity(String json) {
    var exchange = YamlUtil.parseMap(json);
    var response = (Map<String, Object>) exchange.get("response");
    if (response == null || !(response.get("body") instanceof Map<?, ?> rawBody)) {
      return json;
    }
    var body = (Map<String, Object>) rawBody;
    var removed = body.remove("activity") != null;
    if (body.get("threads") instanceof List<?> threads) {
      for (var item : threads) {
        if (item instanceof Map<?, ?> thread && thread.remove("activity") != null) {
          removed = true;
        }
      }
    }
    return removed ? YamlUtil.dumpJsonPretty(exchange) + "\n" : json;
  }

  private static void recordAgentExamples(
      MessagingServerFixture fixture,
      Recorder recorder,
      MessagingServerFixture.Caller ada,
      MessagingServerFixture.Caller bob)
      throws Exception {
    var wait = Duration.ofSeconds(10);
    fixture.addProject("studio", List.of("claude-code", "codex", "antigravity"));
    var studio =
        YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels",
                    ada.token(),
                    Map.of("client_id", "ch-studio", "name", "studio"))
                .body());
    var studioId = studio.get("id").toString();
    fixture.send(
        "POST", "/v1/channels/" + studioId + "/members", ada.token(), Map.of("id", bob.id()));
    recorder.record(
        "channel-members-agents",
        "GET",
        "/v1/channels/" + studioId + "/members",
        ada.token(),
        null);

    recorder.record(
        "thread-created-agent",
        "POST",
        "/v1/channels/" + studioId + "/threads",
        ada.token(),
        Map.of(
            "client_id",
            "th-agent-1",
            "title",
            "Review build",
            "text",
            "Take a look at the failing test.",
            "visibility",
            "channel",
            "mentions",
            List.of("claude-code")));

    var plain =
        YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels/" + studioId + "/threads",
                    ada.token(),
                    Map.of(
                        "client_id",
                        "th-agent-2",
                        "title",
                        "Release check",
                        "text",
                        "Starting checks.",
                        "visibility",
                        "channel"))
                .body());
    var plainId = plain.get("id").toString();

    try (var live = fixture.openStream("/v1/stream", ada.token())) {
      live.nextFrame(wait);

      recorder.record(
          "message-posted-mentions",
          "POST",
          "/v1/threads/" + plainId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "msg-mentions",
              "text",
              "Check the build with Bob.",
              "when",
              "now",
              "mentions",
              List.of(bob.id(), "codex")));
      var messageAddedFrame = live.nextFrame(wait);
      var threadChangedFrame = live.nextFrame(wait);
      assertEquals("message.added", messageAddedFrame.json().get("type"));
      assertEquals("thread.changed", threadChangedFrame.json().get("type"));
      recorder.recordFrame("stream-message-added-mentions", messageAddedFrame);
      recorder.recordFrame("stream-thread-changed-agent", threadChangedFrame);

      recorder.record(
          "thread-messages-mentions",
          "GET",
          "/v1/threads/" + plainId + "/messages?limit=50",
          bob.token(),
          null);
      recorder.record(
          "thread-agent-removed",
          "DELETE",
          "/v1/threads/" + plainId + "/agents/codex",
          ada.token(),
          null);
      live.nextFrame(wait);

      recorder.record(
          "thread-agent-added",
          "POST",
          "/v1/threads/" + plainId + "/agents",
          ada.token(),
          Map.of("id", "claude-code"));
      live.nextFrame(wait);

      recorder.record(
          "thread-direct-set",
          "PUT",
          "/v1/threads/" + plainId + "/direct",
          ada.token(),
          Map.of("direct", "owner"));
      live.nextFrame(wait);

      recorder.record(
          "refusal-mention",
          "POST",
          "/v1/threads/" + plainId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "msg-bad-mention",
              "text",
              "Hello nobody.",
              "when",
              "now",
              "mentions",
              List.of("fde_unknown")));

      var words = TurnWordsTest.unwindowed(fixture.stores(), plainId, "turn-1");
      words.say("Checking the build.");
      words.flush();
      var wordsFrame = live.nextFrame(wait);
      assertEquals("words", wordsFrame.event());
      recorder.recordFrame("stream-words", wordsFrame);
    }
  }

  private static void recordStreamFrames(
      MessagingServerFixture fixture,
      Recorder recorder,
      MessagingServerFixture.Caller ada,
      MessagingServerFixture.Caller bob,
      String channelId)
      throws Exception {
    var wait = Duration.ofSeconds(10);
    var recorded = new LinkedHashMap<String, MessagingServerFixture.SseFrame>();

    try (var adaReplay = fixture.openStream("/v1/stream?after=0", ada.token());
        var bobReplay = fixture.openStream("/v1/stream?after=0", bob.token());
        var resetStream = fixture.openStream("/v1/stream?after=999999", ada.token())) {
      recorder.recordFrame("stream-hello", adaReplay.nextFrame(wait));
      resetStream.nextFrame(wait);
      recorder.recordFrame("stream-reset", resetStream.nextFrame(wait));

      var pos = fixture.stores().streamLog().position();
      collectUntil(adaReplay, pos, recorded, wait);

      bobReplay.nextFrame(wait);
      var bobRemoved = bobReplay.nextFrame(wait);
      recorded.putIfAbsent(bobRemoved.json().get("type").toString(), bobRemoved);

      fixture.send(
          "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
      var secret =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/channels/" + channelId + "/threads",
                      ada.token(),
                      Map.of(
                          "client_id",
                          "th-secret",
                          "title",
                          "Private sync",
                          "text",
                          "Restricted note.",
                          "visibility",
                          "restricted"))
                  .body());
      var secretId = secret.get("id").toString();
      fixture.send(
          "POST", "/v1/threads/" + secretId + "/participants", ada.token(), Map.of("id", bob.id()));
      fixture.send("POST", "/v1/threads/" + secretId + ":read", bob.token(), Map.of("seq", 1));
      fixture.send(
          "POST",
          "/v1/threads/" + secretId + "/messages",
          ada.token(),
          Map.of("client_id", "msg-s2", "text", "Second secret.", "when", "now"));
      fixture.send("POST", "/v1/channels/" + channelId + ":read", bob.token(), null);
      collectUntil(bobReplay, fixture.stores().streamLog().position(), recorded, wait);

      fixture.send(
          "DELETE", "/v1/threads/" + secretId + "/participants/" + bob.id(), ada.token(), null);
      collectUntil(bobReplay, fixture.stores().streamLog().position(), recorded, wait);
    }

    for (var type : StreamLog.EventType.values()) {
      var frame = recorded.get(type.wire());
      if (frame == null) {
        throw new AssertionError("Missing stream golden for " + type.wire());
      }
      recorder.recordFrame("stream-" + type.wire().replace('.', '-'), frame);
    }
    var personalThreadAdded = recorded.get("thread.added.personal");
    if (personalThreadAdded == null) {
      throw new AssertionError("Missing stream golden for thread.added (personal)");
    }
    recorder.recordFrame("stream-thread-added-personal", personalThreadAdded);

    for (var shared :
        List.of(
            "message.added", "thread.added", "thread.changed", "member.added", "member.changed")) {
      var object = objectOf(recorded.get(shared));
      assertFalse(object.containsKey("last_read_seq"), shared + " must omit last_read_seq");
      assertFalse(object.containsKey("unread"), shared + " must omit unread");
    }
    assertTrue(
        objectOf(personalThreadAdded).containsKey("last_read_seq"),
        "personal thread.added must carry last_read_seq");
    assertEquals(
        Boolean.FALSE,
        objectOf(recorded.get("channel.changed")).get("unread"),
        "channel-read channel.changed carries unread: false");
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(MessagingServerFixture.SseFrame frame) {
    return (Map<String, Object>) frame.json().get("object");
  }

  private static void collectUntil(
      MessagingServerFixture.SseStream stream,
      long targetSeq,
      Map<String, MessagingServerFixture.SseFrame> recorded,
      Duration wait)
      throws InterruptedException {
    while (true) {
      var frame = stream.nextFrame(wait);
      assertFalse(frame.eof(), "stream ended before seq " + targetSeq);
      if ("change".equals(frame.event())) {
        var type = frame.json().get("type").toString();
        if ("thread.added".equals(type) && objectOf(frame).containsKey("last_read_seq")) {
          recorded.putIfAbsent("thread.added.personal", frame);
        } else {
          recorded.putIfAbsent(type, frame);
        }
        if (Long.parseLong(frame.id()) >= targetSeq) {
          return;
        }
      }
    }
  }

  private static final class Recorder {

    private final MessagingServerFixture fixture;
    private final String realServerId;
    private final Map<String, String> uuids = new LinkedHashMap<>();
    private final TreeMap<String, String> goldens = new TreeMap<>();

    private Recorder(MessagingServerFixture fixture, String realServerId) {
      this.fixture = fixture;
      this.realServerId = realServerId;
    }

    private Map<String, Object> record(
        String name, String method, String path, String token, Map<String, Object> body)
        throws Exception {
      var response = fixture.send(method, path, token, body);
      var parsed =
          response.body().isEmpty() ? Map.<String, Object>of() : YamlUtil.parseMap(response.body());
      var request = new LinkedHashMap<String, Object>();
      request.put("method", method);
      request.put("path", path);
      if (body != null) {
        request.put("body", body);
      }
      var answer = new LinkedHashMap<String, Object>();
      answer.put("status", response.statusCode());
      response
          .headers()
          .firstValue(ChangeFeed.SEQ_HEADER)
          .ifPresent(seq -> answer.put("headers", Map.of("seq", seq)));
      if (!response.body().isEmpty()) {
        answer.put("body", parsed);
      }
      var exchange = Map.of("request", request, "response", answer);
      goldens.put(name + ".json", YamlUtil.dumpJsonPretty(canonical(exchange)) + "\n");
      return parsed;
    }

    private void recordFrame(String name, MessagingServerFixture.SseFrame frame) {
      var map = new LinkedHashMap<String, Object>();
      map.put("event", frame.event());
      if (frame.id() != null) {
        map.put("id", Long.parseLong(frame.id()));
      }
      map.put("data", frame.json());
      goldens.put(name + ".json", YamlUtil.dumpJsonPretty(canonical(map)) + "\n");
    }

    @SuppressWarnings("unchecked")
    private Object canonical(Object value) {
      return switch (value) {
        case String text -> rename(text);
        case Map<?, ?> map -> {
          var sorted = new TreeMap<String, Object>();
          ((Map<String, Object>) map).forEach((key, item) -> sorted.put(key, canonical(item)));
          yield sorted;
        }
        case List<?> list -> list.stream().map(this::canonical).toList();
        case null, default -> value;
      };
    }

    private String rename(String text) {
      var scrubbed = text.equals(realServerId) ? SERVER_ID : text;
      return UUID.matcher(scrubbed)
          .replaceAll(
              found ->
                  uuids.computeIfAbsent(
                      found.group(),
                      id -> String.format("00000000-0000-7000-8000-%012d", uuids.size() + 1)));
    }
  }
}
