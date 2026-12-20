/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ChatStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end HTTP + SSE tests for K5c–K5g: focused typing ({@code POST /v1/threads/{t}/typing} +
 * {@code event: typing}), active thread filter ({@code GET
 * /v1/channels/{c}/threads?filter=active}), personal {@code counts.changed} stream events, {@code
 * GET /v1/running} cursor paging, and FTS5 visibility-filtered {@code GET /v1/search}.
 */
class ScaleAndSearchApiTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void typingActiveFilterRunningPagingCountsChangedAndSearchWorkEndToEnd() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var tom = http.tokenFor("tom");
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));

      // Create a private channel owned by tom (sam & ada are NOT members).
      var secretCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          tom,
                          Map.of("client_id", "ch-k5-sec", "name", "secret"))
                      .body())
              .get("id")
              .toString();

      // Create threads in #ops + #secret.
      var tQuiet =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-k5-quiet",
                              "title",
                              "Northwind archived notes",
                              "text",
                              "All done with Northwind kickoff.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var tActive =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-k5-active",
                              "title",
                              "Northwind Q4 renewal",
                              "text",
                              "Drafting Northwind pricing clause.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var tRestricted =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-k5-restricted",
                              "title",
                              "Northwind executive salary",
                              "text",
                              "Confidential Northwind bonus.",
                              "visibility",
                              "restricted",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var tSecret =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + secretCh + "/threads",
                          tom,
                          Map.of(
                              "client_id",
                              "th-k5-secret",
                              "title",
                              "Northwind secret roadmap",
                              "text",
                              "Top secret Northwind plan.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      // Mark tQuiet read for ada; leave tActive unread for ada!
      assertEquals(
          200,
          http.send("POST", "/v1/threads/" + tQuiet + ":read", ada, Map.of("seq", 1)).statusCode());

      // K5c: Typing — focused other viewer receives event: typing; sender, unfocused, and
      // ?words=all
      // viewers do NOT; non-member ada on secretCh gets 404; invalid query/body gets 422.
      assertEquals(
          404, http.send("POST", "/v1/threads/" + tSecret + "/typing", ada, Map.of()).statusCode());
      assertEquals(
          404,
          http.send("POST", "/v1/threads/" + tRestricted + "/typing", ada, Map.of()).statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/threads/" + tActive + "/typing?x=1", sam, Map.of()).statusCode());
      assertEquals(
          422,
          http.send("POST", "/v1/threads/" + tActive + "/typing", sam, Map.of("bad", 1))
              .statusCode());
      // No focused subscribers yet -> still 204 with zero fan-out.
      assertEquals(
          204, http.send("POST", "/v1/threads/" + tActive + "/typing", sam, Map.of()).statusCode());

      try (var adaFocused = http.openStream("/v1/stream?words=focused", ada);
          var samFocused = http.openStream("/v1/stream?words=focused", sam);
          var adaAll = http.openStream("/v1/stream?words=all", ada)) {
        var adaStreamId = adaFocused.nextFrame(WAIT).json().get("stream_id").toString();
        var samStreamId = samFocused.nextFrame(WAIT).json().get("stream_id").toString();
        assertEquals("live", adaFocused.nextFrame(WAIT).event());
        assertEquals("live", samFocused.nextFrame(WAIT).event());
        adaAll.live(WAIT);

        assertEquals(
            204,
            http.send(
                    "PUT",
                    "/v1/stream/" + adaStreamId + "/focus",
                    ada,
                    Map.of("thread_ids", List.of(tActive)))
                .statusCode());
        assertEquals(
            204,
            http.send(
                    "PUT",
                    "/v1/stream/" + samStreamId + "/focus",
                    sam,
                    Map.of("thread_ids", List.of(tActive)))
                .statusCode());

        assertEquals(
            204,
            http.send("POST", "/v1/threads/" + tActive + "/typing", sam, Map.of()).statusCode());

        var typingFrame = adaFocused.nextFrame(WAIT);
        assertEquals("typing", typingFrame.event());
        assertNull(typingFrame.id(), "event: typing is ephemeral with no id");
        assertEquals(tActive, typingFrame.json().get("thread_id"));
        assertEquals(bench.samId, typingFrame.json().get("person_id"));
        assertNotNull(typingFrame.json().get("expires_at"));

        // Trigger a durable event so we can verify neither samFocused nor adaAll received typing!
        var taskPut =
            http.send(
                "PUT", "/v1/threads/" + tActive + "/task", sam, Map.of("accountable", bench.adaId));
        assertEquals(201, taskPut.statusCode(), taskPut.body());

        // K5e: adaFocused receives task.changed + personal counts.changed { running: 0, tasks_open:
        // 1 }!
        var sawCountsForAda = false;
        for (var i = 0; i < 4; i++) {
          var frame = adaFocused.nextFrame(WAIT);
          if ("change".equals(frame.event()) && "counts.changed".equals(frame.json().get("type"))) {
            var obj = (Map<String, Object>) frame.json().get("object");
            assertEquals(0, ((Number) obj.get("running")).intValue());
            assertEquals(1, ((Number) obj.get("tasks_open")).intValue());
            sawCountsForAda = true;
            break;
          }
        }
        assertTrue(sawCountsForAda, "ada receives personal counts.changed when assigned a task");

        // Verify samFocused's next frame is task.changed (never its own typing!).
        var samNext = samFocused.nextFrame(WAIT);
        assertEquals("change", samNext.event(), "sender must never receive its own typing event");
        var adaAllNext = adaAll.nextFrame(WAIT);
        assertEquals("change", adaAllNext.event(), "?words=all stream must not receive typing");
      }

      // K5d: GET /v1/channels/{c}/threads?filter=active returns ONLY tActive for ada (not tQuiet),
      // and rejects unknown filter with 422.
      assertEquals(
          422,
          http.send("GET", "/v1/channels/" + opsCh + "/threads?filter=bogus", ada, null)
              .statusCode());
      var activeResp =
          http.send("GET", "/v1/channels/" + opsCh + "/threads?filter=active", ada, null);
      assertEquals(200, activeResp.statusCode(), activeResp.body());
      var activeThreads =
          (List<Map<String, Object>>) YamlUtil.parseMap(activeResp.body()).get("threads");
      assertEquals(
          List.of(tActive), activeThreads.stream().map(t -> t.get("id").toString()).toList());

      // K5f: GET /v1/running?limit=1&before=... paginates across 2 open turns cleanly.
      var chats = new ChatStore(bench.stores.db());
      for (var pair : List.of(Map.entry(tQuiet, "sess-r1"), Map.entry(tActive, "sess-r2"))) {
        bench
            .stores
            .db()
            .execute(
                "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
                    + " VALUES (?1, 'claude-code', 0, 1)",
                pair.getKey());
        bench
            .stores
            .db()
            .execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", pair.getKey());
        chats.open(
            new ChatStore.Chat(
                pair.getValue(),
                bench.samId,
                "acme",
                "main",
                "claude-code",
                "default",
                false,
                null,
                false,
                false,
                0L,
                bench.stores.clock().instant(),
                null,
                pair.getKey()));
        assertTrue(
            bench
                .turnStore
                .claim(pair.getKey(), "claude-code", pair.getValue(), 0L, 1L)
                .isPresent());
      }
      var run1 = http.send("GET", "/v1/running?limit=1", ada, null);
      assertEquals(200, run1.statusCode(), run1.body());
      var run1Body = YamlUtil.parseMap(run1.body());
      var run1Threads = (List<Map<String, Object>>) run1Body.get("threads");
      assertEquals(1, run1Threads.size());
      var runNext = run1Body.get("next").toString();
      var run2 = http.send("GET", "/v1/running?limit=1&before=" + runNext, ada, null);
      assertEquals(200, run2.statusCode(), run2.body());
      var run2Body = YamlUtil.parseMap(run2.body());
      var run2Threads = (List<Map<String, Object>>) run2Body.get("threads");
      assertEquals(1, run2Threads.size());
      assertNull(run2Body.get("next"));
      assertFalse(run1Threads.getFirst().get("id").equals(run2Threads.getFirst().get("id")));
      assertEquals(422, http.send("GET", "/v1/running?before=bad", ada, null).statusCode());

      // K5g: GET /v1/search across scopes with visibility enforcement & paging.
      var searchAll = http.send("GET", "/v1/search?q=Northwind", ada, null);
      assertEquals(200, searchAll.statusCode(), searchAll.body());
      var searchBody = YamlUtil.parseMap(searchAll.body());
      assertEquals("Northwind", searchBody.get("query"));
      var searchMsgs = (List<Map<String, Object>>) searchBody.get("messages");
      var searchThreads = (List<Map<String, Object>>) searchBody.get("threads");
      assertEquals(2, searchMsgs.size(), "ada sees only channel-visible #ops messages");
      assertEquals(2, searchThreads.size(), "ada sees only channel-visible #ops threads");
      assertTrue(
          searchMsgs.stream()
              .allMatch(
                  m -> m.get("id").toString().equals(m.get("thread_id") + "." + m.get("seq"))),
          "message hit id must be canonical <thread_id>.<seq>");
      assertTrue(
          searchMsgs.stream()
              .noneMatch(
                  m ->
                      m.get("text").toString().contains("Confidential")
                          || m.get("text").toString().contains("Top secret")));

      // Paging scope=messages with limit=1.
      var msgP1 = http.send("GET", "/v1/search?q=Northwind&scope=messages&limit=1", ada, null);
      assertEquals(200, msgP1.statusCode(), msgP1.body());
      var msgP1Body = YamlUtil.parseMap(msgP1.body());
      assertEquals(1, ((List<?>) msgP1Body.get("messages")).size());
      assertNotNull(msgP1Body.get("next"));
      var msgP2 =
          http.send(
              "GET",
              "/v1/search?q=Northwind&scope=messages&limit=1&before=" + msgP1Body.get("next"),
              ada,
              null);
      assertEquals(200, msgP2.statusCode(), msgP2.body());
      var msgP2Body = YamlUtil.parseMap(msgP2.body());
      assertEquals(1, ((List<?>) msgP2Body.get("messages")).size());
      assertNull(msgP2Body.get("next"));

      // Scope=people finds Sam.
      var peopleResp =
          http.send("GET", "/v1/search?q=sam&scope=people&channel_id=" + opsCh, ada, null);
      assertEquals(200, peopleResp.statusCode(), peopleResp.body());
      var people = (List<Map<String, Object>>) YamlUtil.parseMap(peopleResp.body()).get("people");
      assertEquals(1, people.size());
      assertEquals(bench.samId, people.getFirst().get("id"));

      // Refusals: inaccessible channel -> 404; short q, bad limit, unknown param, bad scope -> 422.
      assertEquals(
          404,
          http.send("GET", "/v1/search?q=Northwind&channel_id=" + secretCh, ada, null)
              .statusCode());
      assertEquals(422, http.send("GET", "/v1/search?q=a", ada, null).statusCode());
      assertEquals(422, http.send("GET", "/v1/search?q=ab&limit=nope", ada, null).statusCode());
      assertEquals(422, http.send("GET", "/v1/search?q=ab&limit=51", ada, null).statusCode());
      assertEquals(422, http.send("GET", "/v1/search?q=ab&scope=bad", ada, null).statusCode());
      assertEquals(422, http.send("GET", "/v1/search?q=ab&extra=1", ada, null).statusCode());
    }
  }
}
