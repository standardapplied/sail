/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.DatabaseCatalog;
import java.io.ByteArrayInputStream;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;

/**
 * Records Section X ({@code X2} plain {@code GET /v1/artifacts} paged list and {@code X3} {@code
 * GET /v1/threads?filter=unread} across two channels including a restricted thread) {@code
 * wire-next/} goldens for {@link WireGoldensTest}.
 */
final class XHomeCountsAndGoldens {

  private XHomeCountsAndGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      // Choose authorId < readerId lexicographically so ORDER BY member_id ASC on
      // thread_participants always emits [adaPin, bobPin] deterministically.
      var samFirst = bench.samId.compareTo(bench.adaId) < 0;
      var authorId = samFirst ? bench.samId : bench.adaId;
      var readerId = samFirst ? bench.adaId : bench.samId;
      recorder.pinId(authorId, adaPin);
      recorder.pinId(readerId, bobPin);
      var author = http.tokenFor(samFirst ? "sam" : "ada");
      var reader = http.tokenFor(samFirst ? "ada" : "sam");

      var ch1 =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          author,
                          Map.of("client_id", "x-ch1", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(ch1);
      http.send("POST", "/v1/channels/" + ch1 + "/members", author, Map.of("id", readerId));

      var ch2 =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          author,
                          Map.of("client_id", "x-ch2", "name", "design"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(ch2);
      http.send("POST", "/v1/channels/" + ch2 + "/members", author, Map.of("id", readerId));

      // X3: two unread threads across two channels — one channel thread in ch2, one restricted
      // thread in ch1 that reader was explicitly added to.
      var openThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch2 + "/threads",
                          author,
                          Map.of(
                              "client_id",
                              "x-t-open",
                              "title",
                              "Home tiles polish",
                              "text",
                              "Ready for review on iOS.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(openThread);

      var restrictedThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch1 + "/threads",
                          author,
                          Map.of(
                              "client_id",
                              "x-t-secret",
                              "title",
                              "Q1 board numbers",
                              "text",
                              "Confidential draft attached.",
                              "visibility",
                              "restricted",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(restrictedThread);
      assertEquals(
          200,
          http.send(
                  "POST",
                  "/v1/threads/" + restrictedThread + "/participants",
                  author,
                  Map.of("id", readerId))
              .statusCode());

      var unreadBody =
          recorder.record(
              http::send, "threads-unread", "GET", "/v1/threads?filter=unread", reader, null);
      @SuppressWarnings("unchecked")
      var unreadList = (List<Map<String, Object>>) unreadBody.get("threads");
      assertEquals(2, unreadList.size());
      assertTrue(
          unreadList.stream().anyMatch(t -> "restricted".equals(t.get("visibility"))),
          "threads-unread must include the restricted thread");

      // Mark both unread threads read -> empty unread list.
      assertEquals(
          200,
          http.send("POST", "/v1/threads/" + openThread + ":read", reader, Map.of("seq", 1))
              .statusCode());
      assertEquals(
          200,
          http.send("POST", "/v1/threads/" + restrictedThread + ":read", reader, Map.of("seq", 1))
              .statusCode());

      var emptyUnread =
          recorder.record(
              http::send, "threads-unread-empty", "GET", "/v1/threads?filter=unread", reader, null);
      assertEquals(List.of(), emptyUnread.get("threads"));
      assertFalse(emptyUnread.containsKey("next"));

      // X2: plain GET /v1/artifacts (newest first, no q=) paged across two pages.
      var clock =
          new ManualClock(java.time.Instant.parse("2026-11-27T09:00:00Z"), Duration.ofMinutes(1));
      var artifacts =
          new ArtifactStore(
              bench.stores.db(), new BlobStore(bench.stores.db()), bench.stores.streamLog(), clock);

      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Launch checklist",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "launch-checklist.md",
              ArtifactKinds.Scope.THREAD,
              ch2,
              openThread,
              authorId,
              authorId,
              "docs/launch-checklist.md",
              null,
              Map.of()),
          new ByteArrayInputStream("# Launch\nAll green.\n".getBytes(StandardCharsets.UTF_8)));

      clock.advance(Duration.ofSeconds(1));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Q1 revenue forecast",
              ArtifactKinds.Kind.SHEET,
              "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
              "q1-revenue.xlsx",
              ArtifactKinds.Scope.CHANNEL,
              ch1,
              null,
              authorId,
              authorId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("PK\u0003\u0004x-sheet".getBytes(StandardCharsets.UTF_8)));

      clock.advance(Duration.ofSeconds(1));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Company style guide",
              ArtifactKinds.Kind.PDF,
              "application/pdf",
              "style-guide.pdf",
              ArtifactKinds.Scope.COMPANY,
              null,
              null,
              authorId,
              authorId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("%PDF-1.7\nstyle".getBytes(StandardCharsets.UTF_8)));

      var page1 =
          recorder.record(
              http::send, "artifacts-first-page", "GET", "/v1/artifacts?limit=2", reader, null);
      @SuppressWarnings("unchecked")
      var page1Items = (List<Map<String, Object>>) page1.get("artifacts");
      assertEquals(2, page1Items.size());
      assertEquals("Company style guide", page1Items.get(0).get("title"));
      assertEquals("Q1 revenue forecast", page1Items.get(1).get("title"));
      var nextCursor = (String) page1.get("next_cursor");
      assertNotNull(nextCursor, "first page must return next_cursor");

      var encodedCursor = URLEncoder.encode(nextCursor, StandardCharsets.UTF_8);
      var page2 =
          recorder.record(
              http::send,
              "artifacts-next-page",
              "GET",
              "/v1/artifacts?limit=2&cursor=" + encodedCursor,
              reader,
              null);
      @SuppressWarnings("unchecked")
      var page2Items = (List<Map<String, Object>>) page2.get("artifacts");
      assertEquals(1, page2Items.size());
      assertEquals("Launch checklist", page2Items.getFirst().get("title"));
      assertFalse(page2.containsKey("next_cursor"));
    }
  }
}
