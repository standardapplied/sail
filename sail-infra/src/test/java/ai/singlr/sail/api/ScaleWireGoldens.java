/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Map;

/**
 * Deterministic wire-next golden recordings for Section K5c–K5g: typing ({@code event: typing}),
 * active thread filter ({@code GET /v1/channels/{c}/threads?filter=active}), personal {@code
 * counts.changed}, {@code GET /v1/running} paging, and FTS5 {@code GET /v1/search}.
 */
final class ScaleWireGoldens {

  private static final Duration WAIT = Duration.ofSeconds(10);

  private ScaleWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.adaId, bobPin);
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var opsCh = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));

      var tQuiet =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "th-k5g-quiet",
                              "title",
                              "Northwind onboarding checklist",
                              "text",
                              "Completed Northwind onboarding handoff.",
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
                              "th-k5g-active",
                              "title",
                              "Northwind Q4 renewal",
                              "text",
                              "Drafting Northwind pricing clause for review.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      // Pin deterministic canonical UUID order upfront so Map.of iteration order never swaps IDs.
      recorder.canonicalId(opsCh);
      recorder.canonicalId(tActive);
      recorder.canonicalId(tQuiet);

      assertEquals(
          200,
          http.send("POST", "/v1/threads/" + tQuiet + ":read", ada, Map.of("seq", 1)).statusCode());

      // K5d: GET /v1/channels/{c}/threads?filter=active
      recorder.record(
          http::send,
          "channel-threads-active",
          "GET",
          "/v1/channels/" + opsCh + "/threads?filter=active",
          ada,
          null);

      // K5c + K5e: stream-typing + stream-counts-changed
      try (var stream = http.openStream("/v1/stream?words=focused", ada)) {
        var streamId = stream.nextFrame(WAIT).json().get("stream_id").toString();
        assertEquals("live", stream.nextFrame(WAIT).event());
        assertEquals(
            204,
            http.send(
                    "PUT",
                    "/v1/stream/" + streamId + "/focus",
                    ada,
                    Map.of("thread_ids", List.of(tActive)))
                .statusCode());
        assertEquals(
            204,
            http.send("POST", "/v1/threads/" + tActive + "/typing", sam, Map.of()).statusCode());
        var typingFrame = stream.nextFrame(WAIT);
        assertEquals("typing", typingFrame.event());
        recorder.recordFrame("stream-typing", typingFrame);

        assertEquals(
            201,
            http.send(
                    "PUT",
                    "/v1/threads/" + tActive + "/task",
                    sam,
                    Map.of("accountable", bench.adaId))
                .statusCode());
        MessagingServerFixture.SseFrame countsFrame = null;
        for (var i = 0; i < 4; i++) {
          var next = stream.nextFrame(WAIT);
          if ("change".equals(next.event()) && "counts.changed".equals(next.json().get("type"))) {
            countsFrame = next;
            break;
          }
        }
        assertNotNull(countsFrame, "expected counts.changed frame");
        recorder.recordFrame("stream-counts-changed", countsFrame);
      }

      // K5f: GET /v1/running?limit=1 (paged with deterministic canonical next cursor)
      var chats = new ChatStore(bench.stores.db());
      for (var pair : List.of(Map.entry(tQuiet, "sess-g1"), Map.entry(tActive, "sess-g2"))) {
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
      var previewRun = YamlUtil.parseMap(http.send("GET", "/v1/running?limit=1", ada, null).body());
      pinBase64Cursor(recorder, previewRun.get("next").toString(), List.of(tQuiet, tActive));
      recorder.record(http::send, "running-paged", "GET", "/v1/running?limit=1", ada, null);

      // K5g: GET /v1/search?q=Northwind and GET /v1/search?q=Northwind&scope=messages&limit=1
      recorder.record(http::send, "search-all", "GET", "/v1/search?q=Northwind", ada, null);
      var previewSearch =
          YamlUtil.parseMap(
              http.send("GET", "/v1/search?q=Northwind&scope=messages&limit=1", ada, null).body());
      pinBase64Cursor(recorder, previewSearch.get("next").toString(), List.of(tQuiet, tActive));
      recorder.record(
          http::send,
          "search-messages-paged",
          "GET",
          "/v1/search?q=Northwind&scope=messages&limit=1",
          ada,
          null);
    }
  }

  /**
   * Appended at the tail of {@link WireGoldensTest} so N4/N5 canonical UUID allocations never shift
   * earlier {@code wire-next/} recordings.
   */
  static void recordPhoneRows(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.adaId, bobPin);
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");
      var opsCh = bench.acmeChannel.id();
      recorder.canonicalId(opsCh);
      http.send("POST", "/v1/channels/" + opsCh + "/members", sam, Map.of("id", bench.adaId));

      var tActive =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "n4-active",
                              "title",
                              "Northwind rollout",
                              "text",
                              "Deploying Northwind rollout.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(tActive);
      var session = ai.singlr.sail.common.Ids.newId().toString();
      bench.stores.db().execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", tActive);
      bench
          .stores
          .db()
          .execute(
              "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at, agent_kind)"
                  + " VALUES (?1, 'claude-code', 0, 1, 'harness')",
              tActive);
      new ChatStore(bench.stores.db())
          .open(
              new ChatStore.Chat(
                  session,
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
                  tActive));
      assertTrue(bench.turnStore.claim(tActive, "claude-code", session, 0L, 1L).isPresent());

      // N4: GET /v1/channels/{c}/threads?filter=needs_you,working (excludes unread-only threads)
      var tUnreadOnly =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + opsCh + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "n4-unread-only",
                              "title",
                              "Unread FYI",
                              "text",
                              "Unread note with no open turn or ask.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(tUnreadOnly);
      recorder.record(
          http::send,
          "channel-threads-needs-you-working",
          "GET",
          "/v1/channels/" + opsCh + "/threads?filter=needs_you,working",
          ada,
          null);

      // N5: GET /v1/threads/{t}/children carrying latest_artifact + thread with
      // computer.changed_files
      var child = bench.stores.threads().createChild(opsCh, tActive, "Write spec", bench.adaId);
      recorder.canonicalId(child.id());
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO artifacts"
                  + " (id, scope, channel_id, thread_id, owner_id, kind, title, filename,"
                  + "  mime_type, content_hash, size_bytes, created_by, created_at, updated_at)"
                  + " VALUES (?1, 'thread', ?2, ?3, ?4, 'doc', 'Spec', 'spec.md',"
                  + "  'text/markdown', '0000000000000000000000000000000000000000000000000000000000000000',"
                  + "  12, ?4, ?5, ?5)",
              ai.singlr.sail.common.Ids.newId().toString(),
              opsCh,
              child.id(),
              bench.adaId,
              bench.stores.clock().instant());
      recorder.record(
          http::send,
          "thread-children-latest-artifact",
          "GET",
          "/v1/threads/" + tActive + "/children?limit=50",
          ada,
          null);

      bench
          .stores
          .db()
          .execute(
              "INSERT OR IGNORE INTO channel_environments (channel_id, project) VALUES (?1, 'acme')",
              opsCh);
      bench.stores.computers().begin(bench.samId, tActive, List.of("t-active-ws"), 4, true);
      bench.stores.computers().ran(tActive, 1L, "v1");
      bench.stores.computers().setChangedFiles(tActive, 3);
      recorder.record(
          http::send, "thread-computer-changed-files", "GET", "/v1/threads/" + tActive, ada, null);
    }
  }

  /**
   * Appended at the tail of {@link WireGoldensTest} for R2 structured thing mentions ({@code refs}
   * on thread creation and message posts) so earlier {@code wire-next/} recordings stay untouched.
   */
  static void recordStructuredRefs(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    try (var bench =
            new ThreadBench(
                dir,
                duration -> {
                  throw new InterruptedException("golden flushes words synchronously");
                });
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.adaId, bobPin);
      var sam = http.tokenFor("sam");
      var opsCh = bench.acmeChannel.id();
      recorder.canonicalId(opsCh);

      var createBody =
          Map.<String, Object>of(
              "client_id",
              "r2-golden-thread",
              "title",
              "Review Q1 model",
              "text",
              "Please review the Q1 model and rollout spec.",
              "visibility",
              "channel",
              "agent",
              "none",
              "refs",
              List.of(
                  Map.of("kind", "file", "id", "src/App.java", "label", "App.java"),
                  Map.of("kind", "skill", "id", "office-tools", "label", "Office Tools")));
      var created =
          recorder.record(
              http::send,
              "message-refs-create-thread",
              "POST",
              "/v1/channels/" + opsCh + "/threads",
              sam,
              createBody);
      var threadId = created.get("id").toString();
      recorder.canonicalId(threadId);
      recorder.record(
          http::send,
          "message-refs-post",
          "POST",
          "/v1/threads/" + threadId + "/messages",
          sam,
          Map.of(
              "client_id",
              "r2-golden-post",
              "text",
              "Cross-check against the baseline thread.",
              "when",
              "after_this_step",
              "refs",
              List.of(
                  Map.of("kind", "thread", "id", threadId, "label", "Review Q1 model"),
                  Map.of("kind", "artifact", "id", "art_q1_model", "label", "q1-model.xlsx"))));
      recorder.record(
          http::send,
          "message-refs-list",
          "GET",
          "/v1/threads/" + threadId + "/messages",
          sam,
          null);
    }
  }

  private static void pinBase64Cursor(
      WireGoldensTest.Recorder recorder, String token, List<String> uuids) {
    var decoded = new String(Base64.getUrlDecoder().decode(token), StandardCharsets.US_ASCII);
    var canonical = decoded;
    for (var id : uuids) {
      canonical = canonical.replace(id, recorder.canonicalId(id));
    }
    var reencoded =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString(canonical.getBytes(StandardCharsets.US_ASCII));
    recorder.pinId(token, reencoded);
  }
}
