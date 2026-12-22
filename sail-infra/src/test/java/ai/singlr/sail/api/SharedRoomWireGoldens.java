/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/**
 * Records the K1 + K5a/K5b shared-room wire goldens under {@code wire-next/} for {@link
 * WireGoldensTest}.
 */
final class SharedRoomWireGoldens {

  private static final Instant START = Instant.parse("2026-11-12T09:00:00.000Z");
  private static final Duration WAIT = Duration.ofSeconds(10);

  private SharedRoomWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      Actor.run(
          Actor.system(),
          () -> new ProjectStore(fixture.db()).upsert(DefaultCompanyTemplate.definition()));
      DefaultCompanyTemplate.register(fixture.db(), DefaultCompanyTemplate.PROJECT, "v1");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");

      var channelId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-k1-g", "name", "shared"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-k1-g",
                              "title",
                              "Ship shared room",
                              "text",
                              "Kick off",
                              "agent",
                              "claude-code"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/threads/" + threadId + "/agents", ada.token(), Map.of("id", "codex"));

      // K1a: non-director comment with directed: false
      recorder.record(
          fixture::send,
          "message-posted-comment",
          "POST",
          "/v1/threads/" + threadId + "/messages",
          bob.token(),
          Map.of(
              "client_id",
              "msg-comment-1",
              "text",
              "Could Close sit apart from Files?",
              "when",
              "after_this_step"));

      // K1b + K1c: open turn for claude-code, queue codex, run-now and remove
      var chats = new ChatStore(fixture.db());
      var turnStore = new TurnStore(fixture.db(), fixture.stores().streamLog());
      var chatId = UUID.randomUUID().toString();
      chats.open(
          new ChatStore.Chat(
              chatId,
              ada.id(),
              "app",
              "ws-k1",
              "claude-code",
              "default",
              true,
              null,
              false,
              false,
              0L,
              START,
              null,
              threadId));
      var waiting = turnStore.waiting(threadId).orElseThrow();
      turnStore
          .claim(
              threadId,
              "claude-code",
              chatId,
              waiting.agentHanded(),
              waiting.messages().getLast().seq())
          .orElseThrow();
      fixture.send(
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "msg-codex-q",
              "text",
              "<@codex> review when ready",
              "when",
              "after_this_step",
              "mentions",
              List.of("codex")));

      recorder.record(
          fixture::send,
          "thread-queue-run-now",
          "POST",
          "/v1/threads/" + threadId + "/queue/codex:run-now",
          ada.token(),
          Map.of("client_id", "q-rn-1"));
      recorder.record(
          fixture::send,
          "thread-queue-removed",
          "DELETE",
          "/v1/threads/" + threadId + "/queue/codex?client_id=q-rm-1",
          ada.token(),
          null);

      // K1e + K1f + K1g: child thread + spawn note + paged children with children_count/running
      var child =
          fixture
              .stores()
              .threads()
              .createChildWithAgent(channelId, threadId, "Drive steps", ada.id(), "claude-code");
      var childChat = UUID.randomUUID().toString();
      chats.open(
          new ChatStore.Chat(
              childChat,
              ada.id(),
              "app",
              "ws-k1c",
              "claude-code",
              "default",
              true,
              null,
              false,
              false,
              0L,
              START,
              null,
              child.id()));
      turnStore.claimProactive(child.id(), "claude-code", childChat, "wake-g1", null).orElseThrow();

      recorder.record(
          fixture::send,
          "thread-children",
          "GET",
          "/v1/threads/" + threadId + "/children?limit=50",
          ada.token(),
          null);

      // K5a: after_seq and around_seq message cursors (also shows K1g subthread_spawned note)
      recorder.record(
          fixture::send,
          "thread-messages-after",
          "GET",
          "/v1/threads/" + threadId + "/messages?after_seq=1&limit=50",
          ada.token(),
          null);
      recorder.record(
          fixture::send,
          "thread-messages-around",
          "GET",
          "/v1/threads/" + threadId + "/messages?around_seq=3&limit=50",
          ada.token(),
          null);

      // K5b: focused words stream focus update
      try (var stream = fixture.openStream("/v1/stream?words=focused", ada.token())) {
        var hello = stream.nextFrame(WAIT);
        var streamId = hello.json().get("stream_id").toString();
        recorder.pinId(streamId, "str_00000000000000000000000000000002");
        recorder.record(
            fixture::send,
            "stream-focus-set",
            "PUT",
            "/v1/stream/" + streamId + "/focus",
            ada.token(),
            Map.of("thread_ids", List.of(threadId)));
      }

      // M6.1: PUT /focus on a words=all stream sets active viewing without narrowing words
      try (var stream = fixture.openStream("/v1/stream?words=all", ada.token())) {
        var hello = stream.nextFrame(WAIT);
        var streamId = hello.json().get("stream_id").toString();
        recorder.pinId(streamId, "str_00000000000000000000000000000003");
        recorder.record(
            fixture::send,
            "stream-focus-words-all",
            "PUT",
            "/v1/stream/" + streamId + "/focus",
            ada.token(),
            Map.of("thread_ids", List.of(threadId)));
      }
    }
  }
}
