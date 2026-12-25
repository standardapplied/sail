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
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;

/**
 * Records Section T ({@code T1} author_name/author_kind, {@code T2} {@code scope=artifacts} &
 * artifacts in {@code scope=all}, {@code T3} per-kind {@code more}, {@code T4} {@code GET
 * /v1/artifacts?q=}, and {@code T5} exact UTF-16 match offsets) {@code wire-next/} goldens for
 * {@link WireGoldensTest}.
 */
final class SearchTWireGoldens {

  private SearchTWireGoldens() {}

  @SuppressWarnings("unchecked")
  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");

      var channelId = bench.acmeChannel.id();
      recorder.canonicalId(channelId);
      http.send("POST", "/v1/channels/" + channelId + "/members", sam, Map.of("id", bench.tomId));

      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + channelId + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "t-search-th-1",
                              "title",
                              "Northwind Q4 deliverables",
                              "text",
                              "Published Northwind Q4 executive pack for review.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      var clock = new ManualClock(bench.stores.clock().instant(), Duration.ofMinutes(1));
      var artifacts =
          new ArtifactStore(
              bench.stores.db(), new BlobStore(bench.stores.db()), bench.stores.streamLog(), clock);

      var first =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Northwind Q4 executive summary",
                      ArtifactKinds.Kind.DOC,
                      "text/markdown",
                      "northwind-q4-summary.md",
                      ArtifactKinds.Scope.THREAD,
                      channelId,
                      threadId,
                      bench.samId,
                      bench.samId,
                      "docs/northwind-q4-summary.md",
                      null,
                      Map.of()),
                  new ByteArrayInputStream(
                      "# Northwind Q4\nARR grew 22%.\n".getBytes(StandardCharsets.UTF_8)))
              .value();

      clock.advance(Duration.ofSeconds(1));
      var second =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Northwind Q4 board model",
                      ArtifactKinds.Kind.SHEET,
                      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                      "northwind-q4-model.xlsx",
                      ArtifactKinds.Scope.CHANNEL,
                      channelId,
                      null,
                      bench.samId,
                      bench.samId,
                      null,
                      "https://drive.google.com/file/d/northwind-q4-model",
                      Map.of()),
                  new ByteArrayInputStream(
                      "PK\u0003\u0004northwind-sheet".getBytes(StandardCharsets.UTF_8)))
              .value();

      // T4: GET /v1/artifacts?q=Northwind
      var artSearch =
          recorder.record(
              http::send, "artifacts-search", "GET", "/v1/artifacts?q=Northwind", sam, null);
      assertEquals(2, ((List<?>) artSearch.get("artifacts")).size());

      // T1 + T2 + T3 + T5: GET /v1/search?q=Northwind&limit=1 (more flags + artifacts in scope=all)
      var allBody =
          recorder.record(
              http::send,
              "search-all-with-artifacts",
              "GET",
              "/v1/search?q=Northwind&limit=1",
              sam,
              null);
      var more = (Map<String, Object>) allBody.get("more");
      assertEquals(Boolean.TRUE, more.get("artifacts"));
      assertEquals(Boolean.FALSE, more.get("threads"));
      assertFalse(((List<?>) allBody.get("artifacts")).isEmpty());

      // T2 + T5: GET /v1/search?q=Northwind&scope=artifacts&limit=1 (paged with pinned s3 cursor)
      var preview =
          YamlUtil.parseMap(
              http.send("GET", "/v1/search?q=Northwind&scope=artifacts&limit=1", sam, null).body());
      var next = (String) preview.get("next");
      assertNotNull(next, "first artifact search page must carry next cursor");
      ScaleWireGoldens.pinBase64Cursor(recorder, next, List.of(first.id(), second.id()));
      var pagedBody =
          recorder.record(
              http::send,
              "search-artifacts-paged",
              "GET",
              "/v1/search?q=Northwind&scope=artifacts&limit=1",
              sam,
              null);
      assertTrue(pagedBody.containsKey("next"));
    }
  }
}
