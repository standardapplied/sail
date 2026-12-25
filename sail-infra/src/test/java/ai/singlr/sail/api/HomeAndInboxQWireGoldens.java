/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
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
 * Records Section Q ({@code Q1} cross-channel threads, {@code Q2/Q4} turns-only running paged by
 * {@code (turn.since DESC, id DESC)}, and {@code Q5} {@code GET /v1/inbox?kind=needs_you}) {@code
 * wire-next/} goldens for {@link WireGoldensTest}.
 */
final class HomeAndInboxQWireGoldens {

  private HomeAndInboxQWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    try (var bench = new ThreadBench(dir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      recorder.pinId(
          new DatabaseCatalog(bench.stores.db()).id(), "00000000000000000000000000000001");
      recorder.pinId(bench.samId, adaPin);
      recorder.pinId(bench.adaId, bobPin);
      var sam = http.tokenFor("sam");
      var ada = http.tokenFor("ada");

      var ch1 = bench.acmeChannel.id();
      recorder.canonicalId(ch1);
      http.send("POST", "/v1/channels/" + ch1 + "/members", sam, Map.of("id", bench.adaId));

      var ch2 =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "q-ch2", "name", "finance"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(ch2);
      http.send("POST", "/v1/channels/" + ch2 + "/members", sam, Map.of("id", bench.adaId));

      // Two active threads across two channels
      var t1 =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch1 + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "q-t1",
                              "title",
                              "Launch readiness",
                              "text",
                              "Checking launch checklist.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      var t2 =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch2 + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "q-t2",
                              "title",
                              "Q1 close review",
                              "text",
                              "Please review @ada",
                              "visibility",
                              "channel",
                              "agent",
                              "none",
                              "mentions",
                              List.of(bench.adaId)))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(t1);
      recorder.canonicalId(t2);

      // Add a task in review for ada (excluded by kind=needs_you) so inbox-needs-you proves
      // filtering
      assertEquals(
          201,
          http.send("PUT", "/v1/threads/" + t1 + "/task", sam, Map.of("accountable", bench.adaId))
              .statusCode());
      assertEquals(
          201,
          http.send(
                  "POST",
                  "/v1/threads/" + t1 + "/task:claim",
                  sam,
                  Map.of("client_id", "claim-q-golden"))
              .statusCode());
      assertEquals(
          200,
          http.send("PUT", "/v1/threads/" + t1 + "/task", sam, Map.of("stage", "in_review"))
              .statusCode());

      // Q1: GET /v1/threads?filter=active&limit=1
      var previewAll =
          YamlUtil.parseMap(
              http.send("GET", "/v1/threads?filter=active&limit=1", ada, null).body());
      pinCursor(recorder, previewAll.get("next").toString(), List.of(t1, t2));
      recorder.record(
          http::send, "threads-all-active", "GET", "/v1/threads?filter=active&limit=1", ada, null);

      // Q2/Q4: GET /v1/running?filter=turns&limit=1 (two open turns + one computer-only thread)
      var tComp =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch1 + "/threads",
                          ada,
                          Map.of(
                              "client_id",
                              "q-comp",
                              "title",
                              "Idle sandbox",
                              "text",
                              "Computer only.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      recorder.canonicalId(tComp);
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, since, shared)"
                  + " VALUES (?1, 'acme', 'ws-idle', 'running', ?2, 0)",
              tComp,
              DateTimeUtils.toMillis(bench.stores.clock().instant()));

      var chats = new ChatStore(bench.stores.db());
      for (var entry : List.of(Map.entry(t1, "sess-q1"), Map.entry(t2, "sess-q2"))) {
        bench.chat.clock.advance(Duration.ofSeconds(5));
        bench
            .stores
            .db()
            .execute(
                "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
                    + " VALUES (?1, 'claude-code', 0, 1)",
                entry.getKey());
        bench
            .stores
            .db()
            .execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", entry.getKey());
        chats.open(
            new ChatStore.Chat(
                entry.getValue(),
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
                entry.getKey()));
        assertTrue(
            bench
                .turnStore
                .claim(entry.getKey(), "claude-code", entry.getValue(), 0L, 1L)
                .isPresent());
      }
      var previewTurns =
          YamlUtil.parseMap(http.send("GET", "/v1/running?filter=turns&limit=1", ada, null).body());
      pinCursor(recorder, previewTurns.get("next").toString(), List.of(t1, t2));
      recorder.record(
          http::send, "running-turns-paged", "GET", "/v1/running?filter=turns&limit=1", ada, null);

      // Q5: GET /v1/inbox?kind=needs_you (includes open mention, excludes in_review task)
      recorder.record(http::send, "inbox-needs-you", "GET", "/v1/inbox?kind=needs_you", ada, null);
    }
  }

  private static void pinCursor(
      WireGoldensTest.Recorder recorder, String realToken, List<String> realIds) {
    var decoded = new String(Base64.getUrlDecoder().decode(realToken), StandardCharsets.US_ASCII);
    var canonical = decoded;
    for (var id : realIds) {
      canonical = canonical.replace(id, recorder.canonicalId(id));
    }
    var canonicalToken =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString(canonical.getBytes(StandardCharsets.US_ASCII));
    recorder.pinId(realToken, canonicalToken);
  }
}
