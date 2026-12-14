/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.line;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Path;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end verification of Track B1 channel {@code default_agent}, {@code PATCH
 * /v1/channels/{c}}, {@code agent} on thread creation, and multi-agent thread turns
 * (1-turn-at-a-time serialization, mention-order routing, cross-agent context, zero autonomous
 * loops, warm sessions per harness, open-turn interrupt authorization, and surgical agent removal).
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class MultiAgentTurnsTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String ENDS = line("02b-relay-stdio", 138);

  @TempDir Path dir;
  private ThreadBench bench;

  @BeforeEach
  void setUp() {
    bench = new ThreadBench(dir);
    Acting.as(
        "sam",
        () ->
            new ProjectStore(bench.chat.db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: acme
                        agent:
                          type: claude-code
                          install: [claude-code, codex]
                        """)));
    bench
        .chat
        .fdes
        .logins()
        .store(bench.samId, Harnesses.of("codex"), "work", "api-key", "fake-codex-key");
  }

  @AfterEach
  void tearDown() {
    bench.close();
  }

  @Test
  void channelDefaultAgentPatchAndThreadCreationOptionsWorkEndToEnd() throws Exception {
    try (var http = new ThreadHttp(bench)) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

      var created =
          http.send(
              "POST",
              "/v1/channels",
              sam,
              Map.of("client_id", "ch-def", "name", "team", "default_agent", "claude-code"));
      assertEquals(201, created.statusCode(), created.body());
      var chBody = YamlUtil.parseMap(created.body());
      var channelId = chBody.get("id").toString();
      assertEquals("claude-code", chBody.get("default_agent"));

      var replay =
          http.send(
              "POST",
              "/v1/channels",
              sam,
              Map.of("client_id", "ch-def", "name", "team", "default_agent", "claude-code"));
      assertEquals(200, replay.statusCode());
      assertEquals(created.body(), replay.body());

      var conflict =
          http.send(
              "POST",
              "/v1/channels",
              sam,
              Map.of("client_id", "ch-def", "name", "team", "default_agent", "codex"));
      assertEquals(409, conflict.statusCode());

      var invalidDefault =
          http.send(
              "POST",
              "/v1/channels",
              sam,
              Map.of("client_id", "ch-bad", "name", "bad", "default_agent", "bogus-harness"));
      assertEquals(422, invalidDefault.statusCode());

      var createdNone =
          http.send(
              "POST",
              "/v1/channels",
              sam,
              Map.of("client_id", "ch-none", "name", "plain", "default_agent", "none"));
      assertEquals(201, createdNone.statusCode());
      assertFalse(YamlUtil.parseMap(createdNone.body()).containsKey("default_agent"));

      Acting.as(
          "sam",
          () ->
              new ProjectStore(bench.chat.db)
                  .upsert(
                      TestDefinitions.yaml(
                          """
                          name: team-proj
                          agent:
                            type: claude-code
                            install: [claude-code, codex]
                          """)));
      bench.stores.environments().link(channelId, "team-proj");
      var eventsBeforeNoop = bench.stores.streamLog().position();
      var noop =
          http.send(
              "PATCH", "/v1/channels/" + channelId, sam, Map.of("default_agent", "claude-code"));
      assertEquals(200, noop.statusCode());
      assertEquals(eventsBeforeNoop, bench.stores.streamLog().position(), "no-op writes no event");

      var unoffered =
          http.send(
              "PATCH", "/v1/channels/" + channelId, sam, Map.of("default_agent", "antigravity"));
      assertEquals(422, unoffered.statusCode());

      var emptyPatch = http.send("PATCH", "/v1/channels/" + channelId, sam, Map.of());
      assertEquals(422, emptyPatch.statusCode());

      var nonMember =
          http.send("PATCH", "/v1/channels/" + channelId, tom, Map.of("default_agent", "codex"));
      assertEquals(404, nonMember.statusCode());

      var changed =
          http.send("PATCH", "/v1/channels/" + channelId, sam, Map.of("default_agent", "codex"));
      assertEquals(200, changed.statusCode());
      assertEquals("codex", YamlUtil.parseMap(changed.body()).get("default_agent"));
      var lastEvent = lastStreamEvent(channelId);
      assertEquals(StreamLog.EventType.CHANNEL_CHANGED.wire(), lastEvent.get("type"));
      assertNull(lastEvent.get("person_id"), "shared channel.changed has no person_id");
      @SuppressWarnings("unchecked")
      var sharedObj =
          (Map<String, Object>) YamlUtil.parseMap((String) lastEvent.get("payload")).get("object");
      assertFalse(sharedObj.containsKey("unread"), "shared channel.changed omits unread");
      assertEquals("codex", sharedObj.get("default_agent"));

      var autoThread =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of("client_id", "th-auto", "title", "Auto", "text", "Hello"));
      assertEquals(201, autoThread.statusCode());
      @SuppressWarnings("unchecked")
      var autoAgent = (Map<String, Object>) YamlUtil.parseMap(autoThread.body()).get("agent");
      assertEquals("codex", autoAgent.get("id"));

      var autoReplay =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of("client_id", "th-auto", "title", "Auto", "text", "Hello"));
      assertEquals(200, autoReplay.statusCode());

      var autoConflictNone =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of("client_id", "th-auto", "title", "Auto", "text", "Hello", "agent", "none"));
      assertEquals(409, autoConflictNone.statusCode());

      var autoConflictExplicit =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "th-auto",
                  "title",
                  "Auto",
                  "text",
                  "Hello",
                  "agent",
                  "claude-code"));
      assertEquals(409, autoConflictExplicit.statusCode());

      var teamOnly =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id", "th-team", "title", "Team", "text", "Just humans", "agent", "none"));
      assertEquals(201, teamOnly.statusCode());
      assertFalse(YamlUtil.parseMap(teamOnly.body()).containsKey("agent"));

      var teamOnlyConflictNull =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of("client_id", "th-team", "title", "Team", "text", "Just humans"));
      assertEquals(409, teamOnlyConflictNull.statusCode());

      var teamOnlyConflict =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "th-team",
                  "title",
                  "Team",
                  "text",
                  "Just humans",
                  "agent",
                  "claude-code"));
      assertEquals(409, teamOnlyConflict.statusCode());

      var noneWithMention =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "th-bad-optout",
                  "title",
                  "Bad",
                  "text",
                  "Conflicting",
                  "agent",
                  "none",
                  "mentions",
                  List.of("claude-code")));
      assertEquals(422, noneWithMention.statusCode());

      var explicitOverride =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "th-explicit",
                  "title",
                  "Explicit",
                  "text",
                  "Use claude",
                  "agent",
                  "claude-code"));
      assertEquals(201, explicitOverride.statusCode());
      @SuppressWarnings("unchecked")
      var explicitAgent =
          (Map<String, Object>) YamlUtil.parseMap(explicitOverride.body()).get("agent");
      assertEquals("claude-code", explicitAgent.get("id"));

      var explicitConflictNull =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of("client_id", "th-explicit", "title", "Explicit", "text", "Use claude"));
      assertEquals(409, explicitConflictNull.statusCode());

      var mentionOverride =
          http.send(
              "POST",
              "/v1/channels/" + channelId + "/threads",
              sam,
              Map.of(
                  "client_id",
                  "th-both",
                  "title",
                  "Both",
                  "text",
                  "Both review",
                  "mentions",
                  List.of("claude-code", "codex")));
      assertEquals(201, mentionOverride.statusCode());
      var bothBody = YamlUtil.parseMap(mentionOverride.body());
      @SuppressWarnings("unchecked")
      var bothAgents = (List<Map<String, Object>>) bothBody.get("agents");
      assertEquals(2, bothAgents.size());
      assertEquals("claude-code", bothAgents.get(0).get("id"));
      assertEquals("codex", bothAgents.get(1).get("id"));
      @SuppressWarnings("unchecked")
      var bothActive = (Map<String, Object>) bothBody.get("agent");
      assertEquals("codex", bothActive.get("id"));

      var cleared =
          http.send("PATCH", "/v1/channels/" + channelId, sam, Map.of("default_agent", "none"));
      assertEquals(200, cleared.statusCode());
      assertFalse(YamlUtil.parseMap(cleared.body()).containsKey("default_agent"));
    }
  }

  @Test
  void multiAgentTurnsSerializeOneAtATimePassCrossAgentContextAndNeverLoopAutonomously() {
    var thread =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "th-multi",
                "Design review",
                "Compare approaches",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code", "codex"))
            .value();
    assertEquals(List.of("claude-code", "codex"), thread.agents());
    assertEquals("codex", thread.agent());

    var firstWaiting = bench.turnStore.waiting(thread.id()).orElseThrow();
    assertEquals(
        "claude-code", firstWaiting.agent(), "tie-breaks by mention order in target_agents");
    assertEquals(
        List.of(1L), firstWaiting.messages().stream().map(TurnStore.WaitingMessage::seq).toList());

    var claudeSession = openSession(UUID.randomUUID().toString(), thread.id(), "claude-code");
    var codexSession = openSession(UUID.randomUUID().toString(), thread.id(), "codex");
    assertTrue(
        ChatStore.ThreadSessions.openFor(bench.chat.store, thread.id(), "claude-code").isPresent());
    assertTrue(
        ChatStore.ThreadSessions.openFor(bench.chat.store, thread.id(), "codex").isPresent());

    var claudeClaim = bench.turnStore.claim(thread.id(), "claude-code", claudeSession, 0L, 1L);
    assertTrue(claudeClaim.isPresent());
    assertEquals(
        Optional.empty(),
        bench.turnStore.waiting(thread.id()),
        "at most one turn runs per thread at any instant");
    assertEquals(
        Optional.empty(),
        bench.turnStore.claim(thread.id(), "codex", codexSession, 0L, 1L),
        "second agent cannot claim while first agent turn is open");

    var t1 = Instant.parse("2026-12-10T10:00:01Z");
    var item1 = bench.chat.store.append(claudeSession, "message", "{\"text\":\"go\"}", t1);
    bench.turnStore.opened(claudeSession, item1, t1);
    bench.chat.store.append(
        claudeSession,
        "text",
        "{\"text\":\"Option A is simpler.\",\"new_paragraph\":false}",
        t1.plusSeconds(1));
    var end1 = bench.chat.store.append(claudeSession, "turn_ended", "{}", t1.plusSeconds(2));
    bench.turnStore.closed(claudeSession, end1, null, t1.plusSeconds(2), null);

    var secondWaiting = bench.turnStore.waiting(thread.id()).orElseThrow();
    assertEquals("codex", secondWaiting.agent());
    assertEquals(
        List.of(1L, 2L),
        secondWaiting.messages().stream().map(TurnStore.WaitingMessage::seq).toList(),
        "codex receives human post plus claude-code's reply as cross-agent context");
    assertEquals("sam", secondWaiting.messages().get(0).handle());
    assertEquals("claude-code", secondWaiting.messages().get(1).handle());
    assertEquals("Claude Code", secondWaiting.messages().get(1).authorName());
    assertEquals("Option A is simpler.", secondWaiting.messages().get(1).text());

    var codexClaim = bench.turnStore.claim(thread.id(), "codex", codexSession, 0L, 2L);
    assertTrue(codexClaim.isPresent());
    var t2 = t1.plusSeconds(5);
    var item2 = bench.chat.store.append(codexSession, "message", "{\"text\":\"go\"}", t2);
    bench.turnStore.opened(codexSession, item2, t2);
    bench.chat.store.append(
        codexSession,
        "text",
        "{\"text\":\"Agreed on Option A.\",\"new_paragraph\":false}",
        t2.plusSeconds(1));
    var end2 = bench.chat.store.append(codexSession, "turn_ended", "{}", t2.plusSeconds(2));
    bench.turnStore.closed(codexSession, end2, null, t2.plusSeconds(2), null);

    assertEquals(
        Optional.empty(),
        bench.turnStore.waiting(thread.id()),
        "agent replies never trigger another agent autonomously");

    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            thread.id(),
            "m-followup",
            "Ship Option A",
            ThreadMessages.ReplyWhen.NOW,
            List.of("claude-code"));
    assertEquals(
        "claude-code",
        bench.stores.threads().thread(bench.samId, thread.id()).value().agent(),
        "threads.agent updates to the last routed agent");

    var thirdWaiting = bench.turnStore.waiting(thread.id()).orElseThrow();
    assertEquals("claude-code", thirdWaiting.agent());
    assertEquals(
        List.of(3L, 4L),
        thirdWaiting.messages().stream().map(TurnStore.WaitingMessage::seq).toList(),
        "claude-code receives codex's prior reply and sam's follow-up, never its own seq 2");
    assertEquals("codex", thirdWaiting.messages().get(0).handle());
    assertEquals("Codex CLI", thirdWaiting.messages().get(0).authorName());
    assertEquals("Agreed on Option A.", thirdWaiting.messages().get(0).text());
    assertEquals("Ship Option A", thirdWaiting.messages().get(1).text());
  }

  @Test
  void interruptChecksOpenTurnAgentAndRemoveAgentSettlesOnlyRemovedAgent() throws Exception {
    try (var http = new ThreadHttp(bench)) {
      var thread =
          bench.createThread(
              bench.samId,
              bench.acmeChannel.id(),
              "th-perm",
              "Multi perm",
              "First for claude",
              List.of("claude-code"));
      bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
      bench.executor.quiesce();
      bench.chat.says(INIT, TEXT_STARTS, TEXT, ENDS);
      bench.executor.quiesce();
      var claudeSession =
          ChatStore.ThreadSessions.openFor(bench.chat.store, thread.id(), "claude-code")
              .orElseThrow()
              .id();

      bench.stores.agents().addAgent(bench.samId, thread.id(), "codex");
      var codexSession = openSession(UUID.randomUUID().toString(), thread.id(), "codex");

      bench
          .stores
          .messages()
          .postMessage(
              bench.samId,
              thread.id(),
              "m-codex",
              "Run codex",
              ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
              List.of("codex"));
      var codexTurn = bench.turnStore.claim(thread.id(), "codex", codexSession, 2L, 3L);
      assertTrue(codexTurn.isPresent());

      var tomRefused =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("tom"), null);
      assertEquals(
          403,
          tomRefused.statusCode(),
          "participant cannot interrupt codex open turn even with direct=participants");

      var t = Instant.parse("2026-12-10T11:00:00Z");
      var end = bench.chat.store.append(codexSession, "turn_ended", "{}", t);
      bench.turnStore.closed(codexSession, end, null, t, null);

      bench.post(
          bench.samId,
          thread.id(),
          "m-claude-open",
          "Now claude",
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of("claude-code"));
      bench.executor.quiesce();
      assertEquals(
          claudeSession,
          ChatStore.ThreadSessions.openFor(bench.chat.store, thread.id(), "claude-code")
              .orElseThrow()
              .id(),
          "claude-code reuses its warm session");
      assertTrue(
          bench.chat.processes.latest().written.stream()
              .anyMatch(line -> line.contains("Now claude")),
          "warm session receives follow-up");

      var tomAllowed =
          http.send(
              "POST", "/v1/threads/" + thread.id() + ":interrupt", http.tokenFor("tom"), null);
      assertEquals(200, tomAllowed.statusCode(), "participant can interrupt claude-code open turn");
      bench.chat.says(ENDS);
      bench.executor.quiesce();

      var removed =
          http.send(
              "DELETE", "/v1/threads/" + thread.id() + "/agents/codex", http.tokenFor("sam"), null);
      assertEquals(200, removed.statusCode());
      bench.executor.quiesce();
      var afterRemove = bench.stores.threads().thread(bench.samId, thread.id()).value();
      assertEquals("claude-code", afterRemove.agent());
      assertEquals(List.of("claude-code"), afterRemove.agents());
      assertTrue(
          bench.chat.store.find(codexSession).orElseThrow().ended(),
          "removed agent's session is ended");
      assertFalse(
          bench.chat.store.find(claudeSession).orElseThrow().ended(),
          "remaining agent's warm session stays open");

      var removedLast =
          http.send(
              "DELETE",
              "/v1/threads/" + thread.id() + "/agents/claude-code",
              http.tokenFor("sam"),
              null);
      assertEquals(200, removedLast.statusCode());
      bench.executor.quiesce();
      var emptyThread = bench.stores.threads().thread(bench.samId, thread.id()).value();
      assertNull(emptyThread.agent());
      assertEquals(List.of(), emptyThread.agents());
      assertTrue(bench.chat.store.find(claudeSession).orElseThrow().ended());
    }
  }

  @Test
  void nonOwnerMentioningOwnerOnlyAgentCannotHijackActiveThreadAgent() {
    var thread =
        bench
            .stores
            .threads()
            .createThread(
                bench.samId,
                bench.acmeChannel.id(),
                "th-no-hijack",
                "No hijack",
                "Initial for claude",
                ThreadStore.Visibility.CHANNEL,
                List.of("claude-code"))
            .value();
    bench.stores.agents().setDirect(bench.samId, thread.id(), ThreadAgents.Direct.PARTICIPANTS);
    bench.stores.agents().addAgent(bench.samId, thread.id(), "codex");
    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            thread.id(),
            "m-back-claude",
            "Stick with claude",
            ThreadMessages.ReplyWhen.NOW,
            List.of("claude-code"));
    assertEquals(
        "claude-code", bench.stores.threads().thread(bench.samId, thread.id()).value().agent());

    var seqBefore = bench.stores.streamLog().position();
    bench
        .stores
        .messages()
        .postMessage(
            bench.tomId,
            thread.id(),
            "m-tom-codex",
            "Hey codex run shell",
            ThreadMessages.ReplyWhen.NOW,
            List.of("codex"));
    assertEquals(
        "claude-code",
        bench.stores.threads().thread(bench.samId, thread.id()).value().agent(),
        "non-owner mentioning owner-only codex must not hijack threads.agent");
    var threadChangedAfterTom =
        bench.chat.db.query(
            "SELECT type FROM stream_events WHERE seq > ?1 AND type = 'thread.changed'",
            row -> row.text(0),
            seqBefore);
    assertEquals(
        List.of(), threadChangedAfterTom, "non-directable mention must not emit thread.changed");

    var claudeSession = openSession(UUID.randomUUID().toString(), thread.id(), "claude-code");
    var claim1 = bench.turnStore.claim(thread.id(), "claude-code", claudeSession, 0L, 2L);
    assertTrue(claim1.isPresent());
    var t = Instant.parse("2026-12-10T12:00:00Z");
    var end = bench.chat.store.append(claudeSession, "turn_ended", "{}", t);
    bench.turnStore.closed(claudeSession, end, null, t, null);
    assertEquals(
        Optional.empty(),
        bench.turnStore.waiting(thread.id()),
        "tom's @codex message must trigger neither codex nor claude-code");

    bench
        .stores
        .messages()
        .postMessage(
            bench.samId,
            thread.id(),
            "m-sam-unmentioned",
            "Continue",
            ThreadMessages.ReplyWhen.NOW,
            List.of());
    var nextWaiting = bench.turnStore.waiting(thread.id()).orElseThrow();
    assertEquals(
        "claude-code",
        nextWaiting.agent(),
        "owner's next unmentioned reply must still route to claude-code");
  }

  private String openSession(String id, String threadId, String harness) {
    bench.chat.store.open(
        new ChatStore.Chat(
            id,
            bench.samId,
            "acme",
            ThreadBench.computerOf(threadId),
            harness,
            "default",
            false,
            null,
            false,
            false,
            0,
            bench.chat.clock.instant(),
            null,
            threadId));
    return id;
  }

  private Map<String, Object> lastStreamEvent(String channelId) {
    return bench
        .chat
        .db
        .queryOne(
            "SELECT type, person_id, payload FROM stream_events"
                + " WHERE channel_id = ?1 ORDER BY seq DESC LIMIT 1",
            row -> {
              var map = new LinkedHashMap<String, Object>();
              map.put("type", row.text(0));
              map.put("person_id", row.text(1));
              map.put("payload", row.text(2));
              return map;
            },
            channelId)
        .orElseThrow();
  }
}
