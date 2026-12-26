/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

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
import java.util.Map;

/**
 * Records Section R ({@code R1} {@code artifact_published} thread note, {@code R2} artifact list /
 * get / delete / 403 / {@code artifact.published} goldens, and {@code R3} {@code artifact.deleted}
 * event) {@code wire-next/} goldens for {@link WireGoldensTest}.
 */
final class ArtifactsWireGoldens {

  private ArtifactsWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    var wait = Duration.ofSeconds(10);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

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
                              "r-artifacts-th-1",
                              "title",
                              "Q1 financial pack",
                              "text",
                              "Publishing the Q1 deliverables.",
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

      try (var live = http.openStream("/v1/stream", sam)) {
        live.live(wait);

        // Publish first artifact (doc) — emits message.added (artifact_published note) +
        // artifact.published
        var first =
            artifacts
                .publish(
                    new ArtifactStore.PublishRequest(
                        "Q1 executive summary",
                        ArtifactKinds.Kind.DOC,
                        "text/markdown",
                        "q1-summary.md",
                        ArtifactKinds.Scope.THREAD,
                        channelId,
                        threadId,
                        bench.samId,
                        bench.samId,
                        "docs/q1-summary.md",
                        null,
                        Map.of()),
                    new ByteArrayInputStream(
                        "# Q1 Summary\nRevenue grew 22%.\n".getBytes(StandardCharsets.UTF_8)))
                .value();

        var noteFrame = nextOfType(live, "message.added", wait);
        recorder.recordFrame("stream-message-added-artifact-published", noteFrame);

        var publishedFrame = nextOfType(live, "artifact.published", wait);
        recorder.recordFrame("stream-artifact-published", publishedFrame);

        // Advance clock by 1 second so second artifact sorts deterministically first
        clock.advance(Duration.ofSeconds(1));
        var second =
            artifacts
                .publish(
                    new ArtifactStore.PublishRequest(
                        "Q1 model",
                        ArtifactKinds.Kind.SHEET,
                        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                        "q1-model.xlsx",
                        ArtifactKinds.Scope.THREAD,
                        channelId,
                        threadId,
                        bench.samId,
                        bench.samId,
                        "models/q1-model.xlsx",
                        null,
                        Map.of()),
                    new ByteArrayInputStream(
                        "PK\u0003\u0004q1-sheet-bytes".getBytes(StandardCharsets.UTF_8)))
                .value();

        nextOfType(live, "message.added", wait);
        nextOfType(live, "artifact.published", wait);

        var page1 =
            recorder.record(
                http::send,
                "thread-artifacts-first-page",
                "GET",
                "/v1/threads/" + threadId + "/artifacts?limit=1",
                sam,
                null);
        var nextCursor = (String) page1.get("next_cursor");
        assertNotNull(nextCursor, "first page must return next_cursor");
        var encodedCursor = URLEncoder.encode(nextCursor, StandardCharsets.UTF_8);

        recorder.record(
            http::send,
            "thread-artifacts-next-page",
            "GET",
            "/v1/threads/" + threadId + "/artifacts?limit=1&cursor=" + encodedCursor,
            sam,
            null);

        recorder.record(
            http::send, "artifact-get", "GET", "/v1/artifacts/" + second.id(), sam, null);

        // Non-owner member (tom) delete -> 403 refusal
        var refused =
            recorder.record(
                http::send,
                "refusal-artifact-delete-forbidden",
                "DELETE",
                "/v1/artifacts/" + second.id(),
                tom,
                null);
        assertNotNull(refused.get("error"), "non-owner member delete must be refused with 403");

        // Owner (sam) delete -> 204 with Seq + artifact.deleted stream frame
        recorder.record(
            http::send, "artifact-deleted", "DELETE", "/v1/artifacts/" + second.id(), sam, null);

        var deletedFrame = nextOfType(live, "artifact.deleted", wait);
        assertEquals("artifact.deleted", deletedFrame.json().get("type"));
        recorder.recordFrame("stream-artifact-deleted", deletedFrame);

        assertNotNull(first.id());
      }
    }
  }

  /**
   * Records R1 (Sandboxed Interactive HTML Widgets) {@code wire-next/} goldens in an isolated
   * fixture appended after all pre-existing goldens so earlier golden UUIDs stay byte-identical.
   */
  static void recordWidgets(
      Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    Files.createDirectories(dir);
    var wait = Duration.ofSeconds(10);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.tomId, bobPin);
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");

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
                              "r1-widgets-th-1",
                              "title",
                              "Q1 pricing workbench",
                              "text",
                              "Interactive calculator widget.",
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

      try (var live = http.openStream("/v1/stream", sam)) {
        live.live(wait);

        var widget =
            artifacts
                .publish(
                    new ArtifactStore.PublishRequest(
                        "Q1 pricing calculator",
                        ArtifactKinds.Kind.WIDGET,
                        "text/html; charset=utf-8",
                        "pricing-calc.html",
                        ArtifactKinds.Scope.THREAD,
                        channelId,
                        threadId,
                        bench.samId,
                        bench.samId,
                        "widgets/pricing-calc.html",
                        null,
                        Map.of()),
                    new ByteArrayInputStream(
                        "<!doctype html><html><body><h1>Pricing</h1></body></html>"
                            .getBytes(StandardCharsets.UTF_8)))
                .value();
        nextOfType(live, "message.added", wait);
        nextOfType(live, "artifact.published", wait);

        recorder.record(
            http::send,
            "widget-state-get",
            "GET",
            "/v1/artifacts/" + widget.id() + "/state",
            sam,
            null);

        recorder.record(
            http::send,
            "widget-state-put",
            "PUT",
            "/v1/artifacts/" + widget.id() + "/state",
            sam,
            Map.of("expected_version", 0, "state", Map.of("seats", 25, "tier", "enterprise")));

        var widgetStateFrame = nextOfType(live, "widget.state.changed", wait);
        assertEquals("widget.state.changed", widgetStateFrame.json().get("type"));
        recorder.recordFrame("stream-widget-state-changed", widgetStateFrame);

        recorder.record(
            http::send,
            "widget-state-conflict",
            "PUT",
            "/v1/artifacts/" + widget.id() + "/state",
            tom,
            Map.of("expected_version", 0, "patch", Map.of("seats", 50)));

        recorder.record(
            http::send,
            "widget-action",
            "POST",
            "/v1/artifacts/" + widget.id() + ":action",
            sam,
            Map.of(
                "client_id",
                "r1-widget-act-1",
                "action",
                "submit_quote",
                "text",
                "Submitted Q1 quote for 25 seats",
                "payload",
                Map.of("seats", 25, "tier", "enterprise")));

        var actionNoteFrame = nextOfType(live, "message.added", wait);
        recorder.recordFrame("stream-message-added-widget-action", actionNoteFrame);
      }
    }
  }

  private static MessagingServerFixture.SseFrame nextOfType(
      MessagingServerFixture.SseStream stream, String type, Duration wait) throws Exception {
    for (var i = 0; i < 16; i++) {
      var frame = stream.nextFrame(wait);
      if (type.equals(frame.json().get("type"))) {
        return frame;
      }
    }
    throw new AssertionError("Did not receive SSE frame of type " + type);
  }
}
