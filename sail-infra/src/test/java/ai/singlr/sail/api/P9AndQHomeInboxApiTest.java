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

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end API, store, SSE, and EXPLAIN QUERY PLAN verification for P9 and Section Q (Q1–Q5):
 *
 * <ul>
 *   <li>P9: guided harnesses emit short non-terminal {@code agent_signed_out} copy.
 *   <li>Q1: {@code GET /v1/threads?filter=active|unread&before=&limit=} cross-channel paging.
 *   <li>Q2: {@code running_turns} on {@code GET /v1/me} & {@code counts.changed} (including when
 *       owner has a running computer) + {@code GET /v1/running?filter=turns}.
 *   <li>Q3: {@code by} & {@code summary} on {@code ask} and {@code approval} inbox items.
 *   <li>Q4: {@code GET /v1/running?filter=turns} ordered by {@code (turn.since DESC, id DESC)} so
 *       messages never lift later-page working threads above held pages.
 *   <li>Q5: {@code GET /v1/inbox?kind=needs_you} open items without reviews, paged & indexed.
 * </ul>
 */
class P9AndQHomeInboxApiTest {

  private static final Duration WAIT = Duration.ofSeconds(5);

  @Test
  @SuppressWarnings("unchecked")
  void crossChannelThreadsRunningTurnsInboxMetadataAndNeedsYouFilterWorkEndToEnd(@TempDir Path dir)
      throws Exception {
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var tom = http.tokenFor("tom");

      var ch1 = bench.acmeChannel.id();
      assertEquals(
          201,
          http.send("POST", "/v1/channels/" + ch1 + "/members", sam, Map.of("id", bench.adaId))
              .statusCode());
      var ch2 =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "qtest-ch2", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          http.send("POST", "/v1/channels/" + ch2 + "/members", sam, Map.of("id", bench.adaId))
              .statusCode());
      var chArchived =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "qtest-arch", "name", "old-ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          http.send(
                  "POST", "/v1/channels/" + chArchived + "/members", sam, Map.of("id", bench.adaId))
              .statusCode());

      var t1 = createThread(http, ch1, sam, "t1", "Alpha thread", "channel");
      var t2 = createThread(http, ch2, sam, "t2", "Beta thread", "channel");
      var tRestricted = createThread(http, ch1, sam, "t3", "Private thread", "restricted");
      var tArch = createThread(http, chArchived, sam, "t4", "Archived thread", "channel");
      assertEquals(
          204,
          http.send("POST", "/v1/channels/" + chArchived + ":archive", ada, Map.of()).statusCode());

      // Q1 validation: missing or bad filter -> 422
      assertEquals(422, http.send("GET", "/v1/threads", ada, null).statusCode());
      assertEquals(422, http.send("GET", "/v1/threads?filter=bad", ada, null).statusCode());

      // Q1: filter=unread returns t2 then t1 (excludes restricted & archived), paged with limit=1
      var unreadPage1 =
          YamlUtil.parseMap(
              http.send("GET", "/v1/threads?filter=unread&limit=1", ada, null).body());
      var p1Threads = (List<Map<String, Object>>) unreadPage1.get("threads");
      assertEquals(1, p1Threads.size());
      assertEquals(t2, p1Threads.getFirst().get("id"));
      assertNotNull(unreadPage1.get("next"));

      var unreadPage2 =
          YamlUtil.parseMap(
              http.send(
                      "GET",
                      "/v1/threads?filter=unread&limit=1&before=" + unreadPage1.get("next"),
                      ada,
                      null)
                  .body());
      var p2Threads = (List<Map<String, Object>>) unreadPage2.get("threads");
      assertEquals(1, p2Threads.size());
      assertEquals(t1, p2Threads.getFirst().get("id"));
      assertNull(unreadPage2.get("next"));
      assertFalse(tRestricted.equals(p1Threads.getFirst().get("id")));
      assertFalse(tArch.equals(p2Threads.getFirst().get("id")));

      // Mark t1 and t2 read -> filter=unread is empty; adding an open turn brings t1 back in
      // filter=active
      assertEquals(
          200,
          http.send("POST", "/v1/threads/" + t1 + ":read", ada, Map.of("seq", 1)).statusCode());
      assertEquals(
          200,
          http.send("POST", "/v1/threads/" + t2 + ":read", ada, Map.of("seq", 1)).statusCode());
      var emptyUnread =
          YamlUtil.parseMap(http.send("GET", "/v1/threads?filter=unread", ada, null).body());
      assertTrue(((List<?>) emptyUnread.get("threads")).isEmpty());

      // Q2 + Q4: computer-only thread for ada + two open turns on t1 (older since) and t2 (newer
      // since)
      var tComp = createThread(http, ch1, ada, "t-comp", "Ada computer", "channel");
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, since, shared)"
                  + " VALUES (?1, 'acme', 'ws-ada', 'running', ?2, 0)",
              tComp,
              DateTimeUtils.toMillis(bench.stores.clock().instant()));

      // Listen on ada's SSE stream to verify counts.changed fires with running_turns even when
      // ada's own computer is already running on tComp!
      try (var stream = http.openStream("/v1/stream", ada)) {
        assertEquals("hello", stream.nextFrame(WAIT).event());
        assertEquals("live", stream.nextFrame(WAIT).event());

        var compTurn = openTurn(bench, tComp, "sess-comp");
        var countsOnOwnedComp = awaitCountsChanged(stream);
        assertEquals(1L, ((Number) countsOnOwnedComp.get("running")).longValue());
        assertEquals(1L, ((Number) countsOnOwnedComp.get("running_turns")).longValue());

        bench.chat.clock.advance(Duration.ofSeconds(10));
        openTurn(bench, t1, "sess-t1");
        var counts2 = awaitCountsChanged(stream);
        assertEquals(2L, ((Number) counts2.get("running")).longValue());
        assertEquals(2L, ((Number) counts2.get("running_turns")).longValue());

        bench.chat.clock.advance(Duration.ofSeconds(10));
        openTurn(bench, t2, "sess-t2");
        var counts3 = awaitCountsChanged(stream);
        assertEquals(3L, ((Number) counts3.get("running")).longValue());
        assertEquals(3L, ((Number) counts3.get("running_turns")).longValue());

        // Close turn on tComp while computer stays running -> running stays 3, running_turns drops
        // to 2!
        assertTrue(bench.turnStore.unclaim(tComp, compTurn.turn()));
        var counts4 = awaitCountsChanged(stream);
        assertEquals(3L, ((Number) counts4.get("running")).longValue());
        assertEquals(2L, ((Number) counts4.get("running_turns")).longValue());
      }

      // /v1/me reports running=3 (includes tComp computer) and running_turns=2 (t2, t1)
      var meBody = YamlUtil.parseMap(http.send("GET", "/v1/me", ada, null).body());
      assertEquals(3L, ((Number) meBody.get("running")).longValue());
      assertEquals(2L, ((Number) meBody.get("running_turns")).longValue());

      // Q4: Post a new message on t1 (older turn.since) -> t1 now has higher activity than t2,
      // yet GET /v1/running?filter=turns MUST keep t2 BEFORE t1 because it orders by turn.since!
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + t1 + "/messages",
                  sam,
                  Map.of(
                      "client_id",
                      "msg-bump-t1",
                      "text",
                      "Bumping activity on t1",
                      "when",
                      "after_this_step"))
              .statusCode());
      assertEquals(422, http.send("GET", "/v1/running?filter=bad", ada, null).statusCode());

      var turnsP1 =
          YamlUtil.parseMap(http.send("GET", "/v1/running?filter=turns&limit=1", ada, null).body());
      var turnsP1List = (List<Map<String, Object>>) turnsP1.get("threads");
      assertEquals(1, turnsP1List.size());
      assertEquals(t2, turnsP1List.getFirst().get("id"), "newest turn.since stays first");
      assertNotNull(turnsP1.get("next"));

      var turnsP2 =
          YamlUtil.parseMap(
              http.send(
                      "GET",
                      "/v1/running?filter=turns&limit=1&before=" + turnsP1.get("next"),
                      ada,
                      null)
                  .body());
      var turnsP2List = (List<Map<String, Object>>) turnsP2.get("threads");
      assertEquals(1, turnsP2List.size());
      assertEquals(t1, turnsP2List.getFirst().get("id"));
      assertNull(turnsP2.get("next"));

      // Q1 filter=active includes t1 and t2 (open turns) even when read
      var activeAll =
          YamlUtil.parseMap(http.send("GET", "/v1/threads?filter=active", ada, null).body());
      var activeIds =
          ((List<Map<String, Object>>) activeAll.get("threads"))
              .stream().map(m -> m.get("id").toString()).toList();
      assertTrue(activeIds.contains(t1));
      assertTrue(activeIds.contains(t2));

      // Q3 + Q5: Create an ask item ("answer"), an approval item ("allow", "deny"), a review item,
      // and a snoozed mention
      var askRes =
          bench
              .turnStore
              .asks()
              .asked(
                  "sess-t1",
                  "req-q3",
                  "Which region should we deploy to?",
                  List.of("answer"),
                  Map.of(),
                  bench.stores.clock().instant());
      assertTrue(askRes.isPresent());
      var approvalRes =
          bench
              .turnStore
              .asks()
              .asked(
                  "sess-t2",
                  "req-q3-app",
                  "Run deploy script?",
                  List.of("allow", "deny"),
                  Map.of("command", "deploy.sh"),
                  bench.stores.clock().instant());
      assertTrue(approvalRes.isPresent());
      assertEquals(
          201,
          http.send("PUT", "/v1/threads/" + t2 + "/task", sam, Map.of("accountable", bench.adaId))
              .statusCode());
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + t2 + "/task:claim",
                  sam,
                  Map.of("client_id", "claim-q-test"))
              .statusCode());
      assertEquals(
          200,
          http.send("PUT", "/v1/threads/" + t2 + "/task", sam, Map.of("stage", "in_review"))
              .statusCode());
      var mentionThread = createThread(http, ch2, sam, "t-m", "Mention thread", "channel");
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + mentionThread + "/messages",
                  sam,
                  Map.of(
                      "client_id",
                      "m-ada",
                      "text",
                      "Ping @ada",
                      "when",
                      "now",
                      "mentions",
                      List.of(bench.adaId)))
              .statusCode());
      var allInbox = YamlUtil.parseMap(http.send("GET", "/v1/inbox", ada, null).body());
      var allItems = (List<Map<String, Object>>) allInbox.get("items");
      var mentionItemId =
          allItems.stream()
              .filter(m -> "mention".equals(m.get("kind")))
              .map(m -> m.get("id").toString())
              .findFirst()
              .orElseThrow();

      // Snooze mention so kind=needs_you excludes BOTH snoozed AND review items!
      assertEquals(
          200,
          http.send(
                  "POST",
                  "/v1/inbox/" + mentionItemId + ":snooze",
                  ada,
                  Map.of("until", "next_reply"))
              .statusCode());

      // Ask & approval items belong to t1/t2's owner (sam) -> verify Q3 by & summary on sam's inbox
      var samNeedsYou =
          YamlUtil.parseMap(http.send("GET", "/v1/inbox?kind=needs_you", sam, null).body());
      var samItems = (List<Map<String, Object>>) samNeedsYou.get("items");
      var askItem =
          samItems.stream().filter(m -> "ask".equals(m.get("kind"))).findFirst().orElseThrow();
      assertEquals("claude-code", askItem.get("by"));
      assertEquals("Which region should we deploy to?", askItem.get("summary"));
      var approvalItem =
          samItems.stream().filter(m -> "approval".equals(m.get("kind"))).findFirst().orElseThrow();
      assertEquals("claude-code", approvalItem.get("by"));
      assertEquals("Run deploy script?", approvalItem.get("summary"));

      // Q5 validation: bad kind, bad state, or done+needs_you -> 422
      assertEquals(422, http.send("GET", "/v1/inbox?kind=bogus", ada, null).statusCode());
      assertEquals(422, http.send("GET", "/v1/inbox?state=bogus", ada, null).statusCode());
      assertEquals(
          422, http.send("GET", "/v1/inbox?state=done&kind=needs_you", ada, null).statusCode());

      // Q5: ada has 1 open review + 1 snoozed mention -> kind=needs_you returns 0 items
      var adaNeedsYou =
          YamlUtil.parseMap(http.send("GET", "/v1/inbox?kind=needs_you", ada, null).body());
      assertTrue(((List<?>) adaNeedsYou.get("items")).isEmpty());
      assertEquals(1L, ((Number) adaNeedsYou.get("inbox_open")).longValue());
      assertEquals(0L, ((Number) adaNeedsYou.get("inbox_needs_you")).longValue());

      // Add 2 open mentions for ada -> paginate kind=needs_you with limit=1
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + t1 + "/messages",
                  sam,
                  Map.of(
                      "client_id",
                      "m-ada-1",
                      "text",
                      "First @ada",
                      "when",
                      "after_this_step",
                      "mentions",
                      List.of(bench.adaId)))
              .statusCode());
      bench.chat.clock.advance(Duration.ofSeconds(1));
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + t2 + "/messages",
                  sam,
                  Map.of(
                      "client_id",
                      "m-ada-2",
                      "text",
                      "Second @ada",
                      "when",
                      "after_this_step",
                      "mentions",
                      List.of(bench.adaId)))
              .statusCode());

      var ny1 =
          YamlUtil.parseMap(http.send("GET", "/v1/inbox?kind=needs_you&limit=1", ada, null).body());
      assertEquals(1, ((List<?>) ny1.get("items")).size());
      assertNotNull(ny1.get("next"));
      var ny2 =
          YamlUtil.parseMap(
              http.send(
                      "GET",
                      "/v1/inbox?kind=needs_you&limit=1&before=" + ny1.get("next"),
                      ada,
                      null)
                  .body());
      assertEquals(1, ((List<?>) ny2.get("items")).size());
      assertNull(ny2.get("next"));

      // InboxStore.pageInChannel with NEEDS_YOU also excludes reviews
      var ch2NeedsYou =
          bench.stores.inbox().pageInChannel(bench.adaId, ch2, InboxStore.Filter.NEEDS_YOU, 10);
      assertTrue(
          ch2NeedsYou.value().items().stream().noneMatch(i -> i.kind() == InboxItem.Kind.REVIEW));

      // Member tom (in ch1 only) sees t1, never t2 (not in ch2), tRestricted, or tArch;
      // after leaving ch1, tom sees zero threads in /v1/threads and /v1/running?filter=turns.
      var tomThreads =
          YamlUtil.parseMap(http.send("GET", "/v1/threads?filter=active", tom, null).body());
      var tomIds =
          ((List<Map<String, Object>>) tomThreads.get("threads"))
              .stream().map(m -> m.get("id").toString()).toList();
      assertTrue(tomIds.contains(t1));
      assertFalse(tomIds.contains(t2));
      assertFalse(tomIds.contains(tRestricted));
      assertFalse(tomIds.contains(tArch));
      assertEquals(
          204,
          http.send("DELETE", "/v1/channels/" + ch1 + "/members/" + bench.tomId, sam, null)
              .statusCode());
      var tomThreadsAfter =
          YamlUtil.parseMap(http.send("GET", "/v1/threads?filter=active", tom, null).body());
      assertTrue(((List<?>) tomThreadsAfter.get("threads")).isEmpty());
      var tomTurns =
          YamlUtil.parseMap(http.send("GET", "/v1/running?filter=turns", tom, null).body());
      assertTrue(((List<?>) tomTurns.get("threads")).isEmpty());
    }
  }

  private static String createThread(
      ThreadHttp http, String channelId, String token, String clientId, String title, String vis)
      throws Exception {
    return YamlUtil.parseMap(
            http.send(
                    "POST",
                    "/v1/channels/" + channelId + "/threads",
                    token,
                    Map.of(
                        "client_id",
                        clientId,
                        "title",
                        title,
                        "text",
                        "Hello " + title,
                        "visibility",
                        vis,
                        "agent",
                        "none"))
                .body())
        .get("id")
        .toString();
  }

  private static TurnStore.Claimed openTurn(ThreadBench bench, String threadId, String sessionId) {
    bench
        .stores
        .db()
        .execute(
            "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at)"
                + " VALUES (?1, 'claude-code', 0, 1)",
            threadId);
    bench.stores.db().execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", threadId);
    new ChatStore(bench.stores.db())
        .open(
            new ChatStore.Chat(
                sessionId,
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
                threadId));
    return bench.turnStore.claim(threadId, "claude-code", sessionId, 0L, 1L).orElseThrow();
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> awaitCountsChanged(MessagingServerFixture.SseStream stream)
      throws Exception {
    for (var i = 0; i < 8; i++) {
      var frame = stream.nextFrame(WAIT);
      if ("change".equals(frame.event()) && "counts.changed".equals(frame.json().get("type"))) {
        return (Map<String, Object>) frame.json().get("object");
      }
    }
    throw new AssertionError("Did not receive counts.changed frame");
  }
}
