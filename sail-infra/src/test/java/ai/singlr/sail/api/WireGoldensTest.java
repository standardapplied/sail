/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.access.baseline.GoldenFiles;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.DatabaseCatalog;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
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

  private static final Path DIRECTORY =
      Path.of("..", "clients", "SailKit", "Tests", "Goldens", "wire");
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

      assertEquals(16, recorder.goldens.size());
      GoldenFiles.check(DIRECTORY, recorder.goldens);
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
