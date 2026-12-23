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
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.ThreadQueue;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.TurnStore;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import org.junit.jupiter.api.Test;

final class SharedRoomWireApiTest {

  private static final Duration WAIT = Duration.ofSeconds(5);

  @Test
  void directedFlagQueueControlsMentionExpansionSubthreadsAndMessageCursorsWorkEndToEnd()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var db = fixture.db();
      var stores = fixture.stores();
      Actor.run(
          Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
      DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");

      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var channel =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels",
                              ada.token(),
                              Map.of("client_id", "ch-k1", "name", "k1-room"))
                          .body())
                  .get("id");
      fixture.send(
          "POST", "/v1/channels/" + channel + "/members", ada.token(), Map.of("id", bob.id()));

      // Human-only thread: non-director post has no directed:false, mentioning offered agent DOES
      var humanOnly =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels/" + channel + "/threads",
                              ada.token(),
                              Map.of(
                                  "client_id",
                                  "th-human",
                                  "title",
                                  "Human only",
                                  "text",
                                  "Hi team",
                                  "agent",
                                  "none"))
                          .body())
                  .get("id");
      var bobHuman =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/threads/" + humanOnly + "/messages",
                      bob.token(),
                      Map.of("client_id", "hm-1", "text", "Hello", "when", "after_this_step"))
                  .body());
      assertFalse(bobHuman.containsKey("directed"));
      var bobMentionedAgent =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/threads/" + humanOnly + "/messages",
                      bob.token(),
                      Map.of(
                          "client_id",
                          "hm-2",
                          "text",
                          "<@claude-code> help",
                          "when",
                          "after_this_step",
                          "mentions",
                          List.of("claude-code")))
                  .body());
      assertEquals(Boolean.FALSE, bobMentionedAgent.get("directed"));

      // Single-agent thread: K1d agents[] always present, K1a directed:false immutable after
      // /direct
      var threadRes =
          fixture.send(
              "POST",
              "/v1/channels/" + channel + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "th-shared",
                  "title",
                  "Shared Room",
                  "text",
                  "Kick off",
                  "agent",
                  "claude-code"));
      var threadBody = YamlUtil.parseMap(threadRes.body());
      var threadId = (String) threadBody.get("id");
      assertNotNull(threadBody.get("agent"));
      @SuppressWarnings("unchecked")
      var initialAgents = (List<Map<String, Object>>) threadBody.get("agents");
      assertEquals(1, initialAgents.size());
      assertEquals("claude-code", initialAgents.getFirst().get("id"));

      var bobComment =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/threads/" + threadId + "/messages",
                      bob.token(),
                      Map.of(
                          "client_id",
                          "c-1",
                          "text",
                          "Comment before direct change",
                          "when",
                          "after_this_step"))
                  .body());
      assertEquals(Boolean.FALSE, bobComment.get("directed"));

      fixture.send(
          "PUT",
          "/v1/threads/" + threadId + "/direct",
          ada.token(),
          Map.of("direct", "participants"));
      var bobDirected =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/threads/" + threadId + "/messages",
                      bob.token(),
                      Map.of("client_id", "c-2", "text", "Now directed", "when", "after_this_step"))
                  .body());
      assertFalse(bobDirected.containsKey("directed"));

      // Verify historical comment stays directed:false when reading messages
      @SuppressWarnings("unchecked")
      var msgsAfterDirect =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      fixture
                          .send("GET", "/v1/threads/" + threadId + "/messages", ada.token(), null)
                          .body())
                  .get("messages");
      var commentRow =
          msgsAfterDirect.stream()
              .filter(m -> "c-1".equals(m.get("client_id")))
              .findFirst()
              .orElseThrow();
      assertEquals(Boolean.FALSE, commentRow.get("directed"));

      // K1h: <@id> mention expansion (mentioned expanded, unmentioned left verbatim, survives
      // rename)
      fixture.send(
          "POST", "/v1/threads/" + threadId + "/agents", ada.token(), Map.of("id", "codex"));
      fixture.send(
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "m-expand",
              "text",
              "Ask <@" + bob.id() + "> and <@codex> but keep <@raw_token>",
              "when",
              "after_this_step",
              "mentions",
              List.of(bob.id(), "codex")));
      var chats = new ChatStore(db);
      var turnStore = new TurnStore(db, stores.streamLog());
      var waitingBeforeRename = turnStore.waiting(threadId).orElseThrow();
      // Claim claude-code first so codex becomes next waiting
      var claudeSession = openChat(chats, ada.id(), "claude-code", threadId);
      var claudeClaimed =
          turnStore
              .claim(
                  threadId,
                  "claude-code",
                  claudeSession,
                  waitingBeforeRename.agentHanded(),
                  waitingBeforeRename.messages().getLast().seq())
              .orElseThrow();

      // K1b: while claude-code's turn is open, queue shows codex waiting on m-expand
      var detailWhileOpen =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + threadId, ada.token(), null).body());
      @SuppressWarnings("unchecked")
      var queueList = (List<Map<String, Object>>) detailWhileOpen.get("queue");
      assertNotNull(queueList);
      assertEquals(1, queueList.size());
      assertEquals("codex", queueList.getFirst().get("agent"));
      assertEquals(ada.id(), queueList.getFirst().get("author"));

      // Also verify queue appears on channel thread list
      @SuppressWarnings("unchecked")
      var chThreads =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      fixture
                          .send("GET", "/v1/channels/" + channel + "/threads", ada.token(), null)
                          .body())
                  .get("threads");
      var listedShared =
          chThreads.stream().filter(t -> threadId.equals(t.get("id"))).findFirst().orElseThrow();
      assertNotNull(listedShared.get("queue"));

      // Queue another message for claude-code behind codex so queue has 2 entries
      fixture.send(
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "m-claude-next",
              "text",
              "Follow up for Claude",
              "when",
              "after_this_step",
              "mentions",
              List.of("claude-code")));

      // K1c: POST :run-now validation & authorization
      assertEquals(
          422,
          fixture
              .send(
                  "POST", "/v1/threads/" + threadId + "/queue/codex:run-now", ada.token(), Map.of())
              .statusCode());
      assertEquals(
          404,
          fixture
              .send(
                  "POST",
                  "/v1/threads/" + threadId + "/queue/antigravity:run-now",
                  ada.token(),
                  Map.of("client_id", "rn-missing"))
              .statusCode());
      // Switch direct back to owner so bob cannot run-now or removeQueued
      fixture.send(
          "PUT", "/v1/threads/" + threadId + "/direct", ada.token(), Map.of("direct", "owner"));
      assertEquals(
          403,
          fixture
              .send(
                  "POST",
                  "/v1/threads/" + threadId + "/queue/codex:run-now",
                  bob.token(),
                  Map.of("client_id", "rn-bob"))
              .statusCode());
      assertEquals(
          403,
          fixture
              .send(
                  "DELETE",
                  "/v1/threads/" + threadId + "/queue/codex?client_id=del-bob",
                  bob.token(),
                  null)
              .statusCode());

      // Ada runs codex now -> interrupts open claude-code turn, idempotent on replay, 409 conflict
      var runNowRes =
          fixture.send(
              "POST",
              "/v1/threads/" + threadId + "/queue/codex:run-now",
              ada.token(),
              Map.of("client_id", "rn-1"));
      assertEquals(200, runNowRes.statusCode(), runNowRes.body());
      var replayRes =
          fixture.send(
              "POST",
              "/v1/threads/" + threadId + "/queue/codex:run-now",
              ada.token(),
              Map.of("client_id", "rn-1"));
      assertEquals(200, replayRes.statusCode());
      var queueStore = new ThreadQueue(db, stores.streamLog());
      var directRunNow = queueStore.runNow(ada.id(), threadId, "codex", "rn-direct");
      assertFalse(directRunNow.replayed());
      assertTrue(directRunNow.interruptOpenTurn());
      var directReplay = queueStore.runNow(ada.id(), threadId, "codex", "rn-direct");
      assertTrue(directReplay.replayed());
      assertFalse(directReplay.interruptOpenTurn(), "replay must not re-interrupt");
      assertEquals(
          409,
          fixture
              .send(
                  "POST",
                  "/v1/threads/" + threadId + "/queue/claude-code:run-now",
                  ada.token(),
                  Map.of("client_id", "rn-1"))
              .statusCode());

      // Close claude-code's turn, rename Bob, verify TurnStore picks codex with expanded NEW name
      turnStore.closedDirectTurn(
          claudeClaimed.threadId(),
          claudeClaimed.turn(),
          null,
          claudeSession,
          "done",
          0L,
          null,
          Instant.now());
      db.execute("UPDATE fdes SET display_name = 'Robert' WHERE id = ?1", bob.id());
      var codexWaiting = turnStore.waiting(threadId).orElseThrow();
      assertEquals("codex", codexWaiting.agent());
      var expandedMsg =
          codexWaiting.messages().stream()
              .filter(m -> m.text().contains("@bob (Robert)"))
              .findFirst()
              .orElseThrow();
      assertTrue(expandedMsg.text().contains("@codex (Codex CLI)"), expandedMsg.text());
      assertTrue(expandedMsg.text().contains("<@raw_token>"), expandedMsg.text());

      // K1c: DELETE /queue/{agent} via JSON body + replay + conflict + query param
      var delRes =
          fixture.send(
              "DELETE",
              "/v1/threads/" + threadId + "/queue/codex",
              ada.token(),
              Map.of("client_id", "dq-1"));
      assertEquals(200, delRes.statusCode(), delRes.body());
      var delReplay =
          fixture.send(
              "DELETE",
              "/v1/threads/" + threadId + "/queue/codex?client_id=dq-1",
              ada.token(),
              null);
      assertEquals(200, delReplay.statusCode());
      assertEquals(
          409,
          fixture
              .send(
                  "DELETE",
                  "/v1/threads/" + threadId + "/queue/claude-code?client_id=dq-1",
                  ada.token(),
                  null)
              .statusCode());
      assertEquals(
          404,
          fixture
              .send(
                  "DELETE",
                  "/v1/threads/" + threadId + "/queue/antigravity?client_id=dq-missing",
                  ada.token(),
                  null)
              .statusCode());
      // Remove claude-code from queue too so queue becomes empty
      var delClaude =
          fixture.send(
              "DELETE",
              "/v1/threads/" + threadId + "/queue/claude-code?client_id=dq-2",
              ada.token(),
              null);
      assertEquals(200, delClaude.statusCode());
      assertFalse(YamlUtil.parseMap(delClaude.body()).containsKey("queue"));

      // K1e + K1f + K1g: Sub-threads, spawn note, children_running, parent thread.changed, paging
      var child1 =
          stores
              .threads()
              .createChildWithAgent(channel, threadId, "Sub 1", ada.id(), "claude-code");
      var child2 =
          stores.threads().createChildWithAgent(channel, threadId, "Sub 2", ada.id(), "codex");
      var grand =
          stores.threads().createChildWithAgent(channel, child1.id(), "Sub 1a", ada.id(), "codex");
      assertNotNull(grand);

      // Verify spawn note on parent thread (K1g)
      @SuppressWarnings("unchecked")
      var parentMsgs =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      fixture
                          .send("GET", "/v1/threads/" + threadId + "/messages", ada.token(), null)
                          .body())
                  .get("messages");
      assertTrue(
          parentMsgs.stream()
              .anyMatch(
                  m ->
                      "note".equals(m.get("kind"))
                          && "subthread_spawned".equals(m.get("reason"))
                          && child1.id().equals(m.get("child_thread_id"))
                          && "Sub 1".equals(m.get("child_title"))
                          && "claude-code".equals(m.get("child_agent"))),
          "parent thread must hold structured subthread_spawned note");

      // Open turn on child1 -> parent shows children_count=2, children_running=1
      var child1Session = openChat(chats, ada.id(), "claude-code", child1.id());
      var child1Claim =
          turnStore
              .claimProactive(child1.id(), "claude-code", child1Session, "wake-1", null)
              .orElseThrow();
      var parentDetailRunning =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + threadId, ada.token(), null).body());
      assertEquals(2, ((Number) parentDetailRunning.get("children_count")).intValue());
      assertEquals(1, ((Number) parentDetailRunning.get("children_running")).intValue());

      // Paged GET /v1/threads/{t}/children returns "threads" + grandchild counts + next cursor
      var page1Res =
          fixture.send("GET", "/v1/threads/" + threadId + "/children?limit=1", ada.token(), null);
      assertEquals(200, page1Res.statusCode(), page1Res.body());
      var page1 = YamlUtil.parseMap(page1Res.body());
      @SuppressWarnings("unchecked")
      var page1Threads = (List<Map<String, Object>>) page1.get("threads");
      assertEquals(1, page1Threads.size());
      var nextToken = (String) page1.get("next");
      assertNotNull(nextToken);

      var page2Res =
          fixture.send(
              "GET",
              "/v1/threads/" + threadId + "/children?limit=1&before=" + nextToken,
              ada.token(),
              null);
      assertEquals(200, page2Res.statusCode(), page2Res.body());
      var page2 = YamlUtil.parseMap(page2Res.body());
      @SuppressWarnings("unchecked")
      var page2Threads = (List<Map<String, Object>>) page2.get("threads");
      assertEquals(1, page2Threads.size());
      assertNull(page2.get("next"));
      var child1View =
          child1.id().equals(page1Threads.getFirst().get("id"))
              ? page1Threads.getFirst()
              : page2Threads.getFirst();
      assertEquals(1, ((Number) child1View.get("children_count")).intValue());

      // Closing child1 turn clears children_running; done/reopen child emits parent thread.changed
      turnStore.closedDirectTurn(
          child1Claim.threadId(),
          child1Claim.turn(),
          null,
          child1Session,
          "done",
          0L,
          null,
          Instant.now());
      var parentAfterClose =
          YamlUtil.parseMap(
              fixture.send("GET", "/v1/threads/" + threadId, ada.token(), null).body());
      assertEquals(2, ((Number) parentAfterClose.get("children_count")).intValue());
      assertFalse(parentAfterClose.containsKey("children_running"));
      var posBeforeDone = stores.streamLog().position();
      stores.threads().doneThread(ada.id(), child2.id());
      stores.threads().reopenThread(ada.id(), child2.id());
      assertTrue(stores.streamLog().position() > posBeforeDone + 2);

      // K5a: after_seq & around_seq on GET /v1/threads/{t}/messages
      var cursorThread =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels/" + channel + "/threads",
                              ada.token(),
                              Map.of(
                                  "client_id",
                                  "th-cur",
                                  "title",
                                  "Cursors",
                                  "text",
                                  "msg 1",
                                  "agent",
                                  "none"))
                          .body())
                  .get("id");
      for (int i = 2; i <= 10; i++) {
        fixture.send(
            "POST",
            "/v1/threads/" + cursorThread + "/messages",
            ada.token(),
            Map.of("client_id", "mc-" + i, "text", "msg " + i, "when", "after_this_step"));
      }
      assertEquals(
          List.of(6, 5, 4),
          seqsOf(
              fixture
                  .send(
                      "GET",
                      "/v1/threads/" + cursorThread + "/messages?after_seq=3&limit=3",
                      ada.token(),
                      null)
                  .body()));
      assertEquals(
          List.of(7, 6, 5, 4, 3),
          seqsOf(
              fixture
                  .send(
                      "GET",
                      "/v1/threads/" + cursorThread + "/messages?around_seq=5&limit=5",
                      ada.token(),
                      null)
                  .body()));
      assertEquals(
          List.of(4, 3, 2, 1),
          seqsOf(
              fixture
                  .send(
                      "GET",
                      "/v1/threads/" + cursorThread + "/messages?around_seq=1&limit=4",
                      ada.token(),
                      null)
                  .body()));
      assertEquals(
          List.of(10, 9, 8, 7),
          seqsOf(
              fixture
                  .send(
                      "GET",
                      "/v1/threads/" + cursorThread + "/messages?around_seq=10&limit=4",
                      ada.token(),
                      null)
                  .body()));
      assertEquals(
          422,
          fixture
              .send(
                  "GET",
                  "/v1/threads/" + cursorThread + "/messages?before_seq=5&after_seq=2",
                  ada.token(),
                  null)
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "GET",
                  "/v1/threads/" + cursorThread + "/messages?after_seq=abc",
                  ada.token(),
                  null)
              .statusCode());
      assertEquals(
          422,
          fixture
              .send(
                  "GET",
                  "/v1/threads/" + cursorThread + "/messages?around_seq=0",
                  ada.token(),
                  null)
              .statusCode());
    }
  }

  @Test
  void focusedWordsStreamDeliversOnlyFocusedThreadsSkipsDbReadsAndEnforcesOwnership()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var stores = fixture.stores();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var viewer = stores.fdes().add("view", "View", "view@example.com", "viewer");
      var viewerToken =
          new TokenStore(fixture.db()).create("tok-view", "viewer", viewer.id(), null).token();

      var channel =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels",
                              ada.token(),
                              Map.of("client_id", "ch-f", "name", "focus-room"))
                          .body())
                  .get("id");
      fixture.send(
          "POST", "/v1/channels/" + channel + "/members", ada.token(), Map.of("id", bob.id()));
      fixture.send(
          "POST", "/v1/channels/" + channel + "/members", ada.token(), Map.of("id", viewer.id()));
      var t1 =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels/" + channel + "/threads",
                              ada.token(),
                              Map.of("client_id", "tf-1", "title", "T1", "text", "hi"))
                          .body())
                  .get("id");
      var t2 =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels/" + channel + "/threads",
                              ada.token(),
                              Map.of("client_id", "tf-2", "title", "T2", "text", "hi"))
                          .body())
                  .get("id");

      // Invalid words query param -> 422
      assertEquals(
          422, fixture.send("GET", "/v1/stream?words=bogus", ada.token(), null).statusCode());

      try (var focused = fixture.openStream("/v1/stream?words=focused", ada.token());
          var viewerStream = fixture.openStream("/v1/stream?words=focused", viewerToken)) {
        var hello = focused.nextFrame(WAIT);
        assertEquals("hello", hello.event());
        var streamId = (String) hello.json().get("stream_id");
        assertNotNull(streamId);
        assertEquals("live", focused.nextFrame(WAIT).event());

        var viewerHello = viewerStream.nextFrame(WAIT);
        var viewerStreamId = (String) viewerHello.json().get("stream_id");
        assertEquals("live", viewerStream.nextFrame(WAIT).event());

        // Viewer (read-only) CAN focus their own stream
        assertEquals(
            204,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + viewerStreamId + "/focus",
                    viewerToken,
                    Map.of("thread_ids", List.of()))
                .statusCode());

        // Validation & ownership errors
        assertEquals(
            404,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    bob.token(),
                    Map.of("thread_ids", List.of(t1)))
                .statusCode());
        assertEquals(
            404,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/str_missing/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of(t1)))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send("PUT", "/v1/stream/" + streamId + "/focus", ada.token(), Map.of())
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of(123)))
                .statusCode());
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    ada.token(),
                    Map.of(
                        "thread_ids",
                        List.of(
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString(),
                            UUID.randomUUID().toString())))
                .statusCode());

        // With empty focus on both streams, emitting words touches 0 DB statements and offers 0
        var beforeWordsOffered = stores.hub().wordsOffered();
        var wordsT2 = TurnWords.of(stores, t2, "claude-code", t2 + ".1");
        wordsT2.say("unfocused words");
        wordsT2.flush();
        assertEquals(beforeWordsOffered, stores.hub().wordsOffered());
        assertEquals("unfocused words", wordsT2.soFar().words());

        // Focus t1 -> words for t1 arrive; words for t2 are dropped
        assertEquals(
            204,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of(t1)))
                .statusCode());
        var wordsT1 = TurnWords.of(stores, t1, "claude-code", t1 + ".1");
        wordsT1.say("focused hello");
        wordsT1.flush();
        var wordsFrame = focused.nextFrame(WAIT);
        assertEquals("words", wordsFrame.event());
        assertEquals(t1, wordsFrame.json().get("thread_id"));
        assertEquals("focused hello", wordsFrame.json().get("text"));

        // Switch focus to t2 (removes t1 from focusedByThread)
        assertEquals(
            204,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of(t2)))
                .statusCode());
        assertFalse(stores.hub().isWordsWanted(t1));
        assertTrue(stores.hub().isWordsWanted(t2));
        // Clear focus on the closing stream so viewing assertions below are 100% deterministic.
        assertEquals(
            204,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of()))
                .statusCode());
      }

      // M6.1: PUT /focus on a ?words=all stream sets active viewing (push suppression + typing)
      // ONLY and NEVER narrows words=all to focused (even when thread_ids is set or cleared to []).
      try (var legacy = fixture.openStream("/v1/stream?words=all", ada.token())) {
        var hello = legacy.nextFrame(WAIT);
        var legacyStreamId = (String) hello.json().get("stream_id");
        assertEquals("live", legacy.nextFrame(WAIT).event());
        assertTrue(stores.hub().isWordsWanted(t1));
        assertFalse(stores.hub().isPersonViewingThread(ada.id(), t2));
        assertEquals(
            204,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + legacyStreamId + "/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of(t2)))
                .statusCode());
        assertTrue(stores.hub().isPersonViewingThread(ada.id(), t2));
        assertFalse(stores.hub().isPersonViewingThread(ada.id(), t1));
        assertTrue(stores.hub().isWordsWanted(t1), "words=all stream must keep receiving t1 words");
        assertTrue(stores.hub().isWordsWanted(t2));

        // Live words on non-focused t1 still arrive on the words=all stream.
        var allWords = TurnWords.of(stores, t1, "claude-code", t1 + ".99");
        allWords.say("still visible on words=all");
        allWords.flush();
        var frame = legacy.nextFrame(WAIT);
        assertEquals("words", frame.event());
        assertEquals(t1, frame.json().get("thread_id"));
        assertEquals("still visible on words=all", frame.json().get("text"));

        // Clearing viewing set to [] stops viewing suppression while still delivering all words.
        assertEquals(
            204,
            fixture
                .send(
                    "PUT",
                    "/v1/stream/" + legacyStreamId + "/focus",
                    ada.token(),
                    Map.of("thread_ids", List.of()))
                .statusCode());
        assertFalse(stores.hub().isPersonViewingThread(ada.id(), t2));
        assertTrue(stores.hub().isWordsWanted(t1));
      }

      // Changing focus purges already-queued unfocused words before drain
      var directConn =
          stores
              .hub()
              .open(stores.streamLog(), ada.id(), "cred-purge", Optional.empty(), true)
              .connection();
      try {
        while (directConn.pending()) {
          directConn.next();
        }
        assertTrue(stores.hub().setFocus(directConn.streamId(), ada.id(), Set.of(t1)));
        var queuedWords = TurnWords.of(stores, t1, "claude-code", t1 + ".2");
        queuedWords.say("stale words");
        queuedWords.flush();
        assertTrue(directConn.pending());
        assertTrue(stores.hub().setFocus(directConn.streamId(), ada.id(), Set.of(t2)));
        assertFalse(directConn.pending(), "unfocused queued words must be purged on focus change");
      } finally {
        stores.hub().unregister(directConn);
      }
    }
  }

  @Test
  void restrictedAndCrossChannelSubthreadsNeverLeakMetadataCountsOrTurnTiming() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var db = fixture.db();
      var stores = fixture.stores();
      Actor.run(
          Actor.system(), () -> new ProjectStore(db).upsert(DefaultCompanyTemplate.definition()));
      DefaultCompanyTemplate.register(db, DefaultCompanyTemplate.PROJECT, "v1");

      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var ch1 =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels",
                              ada.token(),
                              Map.of("client_id", "sec-ch1", "name", "ch-one"))
                          .body())
                  .get("id");
      var ch2 =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels",
                              ada.token(),
                              Map.of("client_id", "sec-ch2", "name", "ch-two"))
                          .body())
                  .get("id");
      fixture.send("POST", "/v1/channels/" + ch1 + "/members", ada.token(), Map.of("id", bob.id()));

      // 1. Restricted parent {Ada, Bob} -> restricted child C -> remove Bob from C
      var restrictedParent =
          (String)
              YamlUtil.parseMap(
                      fixture
                          .send(
                              "POST",
                              "/v1/channels/" + ch1 + "/threads",
                              ada.token(),
                              Map.of(
                                  "client_id",
                                  "sec-rp",
                                  "title",
                                  "Secret Parent",
                                  "text",
                                  "Top secret",
                                  "visibility",
                                  "restricted",
                                  "agent",
                                  "claude-code"))
                          .body())
                  .get("id");
      fixture.send(
          "POST",
          "/v1/threads/" + restrictedParent + "/participants",
          ada.token(),
          Map.of("id", bob.id()));
      var restrictedChild =
          stores
              .threads()
              .createChildWithAgent(
                  ch1, restrictedParent, "Narrowed Child", ada.id(), "claude-code");
      // Remove Bob from child C
      assertEquals(
          200,
          fixture
              .send(
                  "DELETE",
                  "/v1/threads/" + restrictedChild.id() + "/participants/" + bob.id(),
                  ada.token(),
                  null)
              .statusCode());

      // Open live connections for Ada and Bob; trigger turn open + close on narrowed child C
      var adaConn =
          stores
              .hub()
              .open(stores.streamLog(), ada.id(), "cred-ada-sec", Optional.empty(), false)
              .connection();
      var bobConn =
          stores
              .hub()
              .open(stores.streamLog(), bob.id(), "cred-bob-sec", Optional.empty(), false)
              .connection();
      try {
        while (adaConn.pending()) {
          adaConn.next();
        }
        while (bobConn.pending()) {
          bobConn.next();
        }
        var chats = new ChatStore(db);
        var turnStore = new TurnStore(db, stores.streamLog());
        var childChat = openChat(chats, ada.id(), "claude-code", restrictedChild.id());
        var opened =
            turnStore
                .claimProactive(restrictedChild.id(), "claude-code", childChat, "w-sec-1", null)
                .orElseThrow();
        turnStore.closedDirectTurn(
            opened.threadId(), opened.turn(), null, childChat, "done", 0L, null, Instant.now());

        // Bob must receive ZERO events on his stream (no timing leak, no count leak)
        assertFalse(
            bobConn.pending(),
            "removed child participant must receive zero parent events on child turns");
        var bobParentDetail =
            YamlUtil.parseMap(
                fixture.send("GET", "/v1/threads/" + restrictedParent, bob.token(), null).body());
        assertNull(bobParentDetail.get("children_count"));
        assertNull(bobParentDetail.get("children_running"));

        // Ada MUST receive personal parent updates with children_count=1 and children_running 1->0
        var adaSawRunning = false;
        var adaSawClosed = false;
        while (adaConn.pending()) {
          for (var delivery : adaConn.next().orElseThrow()) {
            if (delivery.event() == null || !restrictedParent.equals(delivery.event().threadId())) {
              continue;
            }
            @SuppressWarnings("unchecked")
            var obj =
                (Map<String, Object>) YamlUtil.parseMap(delivery.event().payload()).get("object");
            if (!Integer.valueOf(1).equals(obj.get("children_count"))) {
              continue;
            }
            adaSawRunning |= Integer.valueOf(1).equals(obj.get("children_running"));
            adaSawClosed |= obj.get("children_running") == null;
          }
        }
        assertTrue(adaSawRunning, "authorized viewer Ada must receive live children_running=1");
        assertTrue(
            adaSawClosed, "authorized viewer Ada must receive live children_running cleared");

        // 2. Cross-channel child spawn: parent in ch1 {Ada, Bob}, child in ch2 {Ada} only
        var openParent =
            (String)
                YamlUtil.parseMap(
                        fixture
                            .send(
                                "POST",
                                "/v1/channels/" + ch1 + "/threads",
                                ada.token(),
                                Map.of(
                                    "client_id",
                                    "sec-op",
                                    "title",
                                    "Open Parent",
                                    "text",
                                    "Root",
                                    "agent",
                                    "claude-code"))
                            .body())
                    .get("id");
        while (bobConn.pending()) {
          bobConn.next();
        }
        var crossChild =
            stores
                .threads()
                .createChildWithAgent(
                    ch2, openParent, "Classified Ch2 Work", ada.id(), "claude-code");
        var crossChat = openChat(chats, ada.id(), "claude-code", crossChild.id());
        turnStore
            .claimProactive(crossChild.id(), "claude-code", crossChat, "w-sec-2", null)
            .orElseThrow();

        // Bob must receive ZERO events (no spawn note, no parent thread.changed)
        assertFalse(
            bobConn.pending(), "non-member of ch2 must receive zero spawn notes or parent events");
        var bobParentMessages =
            fixture
                .send("GET", "/v1/threads/" + openParent + "/messages", bob.token(), null)
                .body();
        assertFalse(
            bobParentMessages.contains("Classified Ch2 Work"),
            "cross-channel child title must not leak into parent messages");
        assertFalse(
            bobParentMessages.contains("subthread_spawned"),
            "cross-channel spawn note must not leak into parent messages");
        var bobOpenParent =
            YamlUtil.parseMap(
                fixture.send("GET", "/v1/threads/" + openParent, bob.token(), null).body());
        assertNull(bobOpenParent.get("children_count"));
        assertNull(bobOpenParent.get("children_running"));

        // Ada sees cross-channel child in GET /v1/threads/{openParent}
        var adaOpenParent =
            YamlUtil.parseMap(
                fixture.send("GET", "/v1/threads/" + openParent, ada.token(), null).body());
        assertEquals(1, adaOpenParent.get("children_count"));
        assertEquals(1, adaOpenParent.get("children_running"));

        // 3. Repeated <@id> mention expansion stays bounded by TURN_TEXT_MAX
        var longName = "X".repeat(80);
        db.execute("UPDATE fdes SET display_name = ?1 WHERE id = ?2", longName, bob.id());
        var token = "<@" + bob.id() + ">";
        var repeated = token.repeat(MessagingLimits.TEXT_MAX / token.length());
        fixture.send(
            "POST",
            "/v1/threads/" + openParent + "/messages",
            ada.token(),
            Map.of(
                "client_id",
                "m-amp-1",
                "text",
                repeated,
                "when",
                "after_this_step",
                "mentions",
                List.of(bob.id())));
        var handed = turnStore.waiting(openParent).orElseThrow();
        var totalChars = handed.messages().stream().mapToInt(m -> m.text().length()).sum();
        assertTrue(
            totalChars <= MessagingLimits.TURN_TEXT_MAX,
            "expanded prompt must stay within TURN_TEXT_MAX, got " + totalChars);

        // 4. :run-now on idle agent with no open turn is a safe no-op (no stale priority_at)
        var queueStore = new ThreadQueue(db, stores.streamLog());
        var idleRunNow = queueStore.runNow(ada.id(), openParent, "claude-code", "rn-idle-1");
        assertFalse(idleRunNow.replayed());
        assertFalse(idleRunNow.interruptOpenTurn());
        var priorityAt =
            db.queryOne(
                    "SELECT COALESCE(priority_at, 0) FROM thread_agents"
                        + " WHERE thread_id = ?1 AND agent = ?2",
                    row -> row.integer(0),
                    openParent,
                    "claude-code")
                .orElseThrow();
        assertEquals(0L, priorityAt, "idle :run-now must not leave stale priority_at");
      } finally {
        stores.hub().unregister(adaConn);
        stores.hub().unregister(bobConn);
      }
    }
  }

  private static String openChat(
      ChatStore chats, String openerId, String harness, String threadId) {
    var id = UUID.randomUUID().toString();
    chats.open(
        new ChatStore.Chat(
            id,
            openerId,
            "app",
            "ws-" + id.substring(0, 6),
            harness,
            "default",
            true,
            null,
            false,
            false,
            0L,
            Instant.now(),
            null,
            threadId));
    return id;
  }

  private static List<Integer> seqsOf(String json) {
    @SuppressWarnings("unchecked")
    var list = (List<Map<String, Object>>) YamlUtil.parseMap(json).get("messages");
    return list.stream().map(m -> ((Number) m.get("seq")).intValue()).toList();
  }
}
