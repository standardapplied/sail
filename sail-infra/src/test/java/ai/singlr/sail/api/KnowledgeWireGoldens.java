/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.StreamLog;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Records Sail Knowledge &amp; Shared Memory ({@code KNOWLEDGE.md}, {@code WIRE.md §4zu}) {@code
 * wire-next/} goldens appended after pre-existing goldens so earlier synthetic IDs never shift.
 */
final class KnowledgeWireGoldens {

  private static final Instant AT = Instant.parse("2026-12-26T10:00:00.000Z");

  private KnowledgeWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var createdChannel =
          fixture.send(
              "POST", "/v1/channels", ada.token(), Map.of("client_id", "ch-knw", "name", "sales"));
      assertEquals(201, createdChannel.statusCode(), createdChannel.body());
      var channelId = YamlUtil.parseMap(createdChannel.body()).get("id").toString();
      recorder.canonicalId(channelId);
      fixture.send(
          "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));

      // 1. Create a channel knowledge file + capture live stream-knowledge-changed frame.
      var beforeSeq = fixture.stores().streamLog().position();
      var createdBody =
          recorder.record(
              fixture::send,
              "knowledge-file-created",
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "channel",
                  "channel_id",
                  channelId,
                  "path",
                  "decisions.md",
                  "expected_revision",
                  0,
                  "content",
                  "# Sales Decisions\n\n- Offer annual billing on Team.\n",
                  "summary",
                  "Initial sales decisions"));
      @SuppressWarnings("unchecked")
      var fileObj = (Map<String, Object>) createdBody.get("file");
      var fileId = fileObj.get("id").toString();
      assertNotNull(fileId);
      recorder.canonicalId(fileId);

      var ev =
          fixture
              .stores()
              .streamLog()
              .page(bob.id(), beforeSeq, fixture.stores().streamLog().position())
              .stream()
              .filter(e -> e.type() == StreamLog.EventType.KNOWLEDGE_CHANGED)
              .findFirst()
              .orElseThrow();
      var frame = new LinkedHashMap<String, Object>();
      frame.put("event", "change");
      frame.put("id", ev.seq());
      frame.put("data", YamlUtil.parseMap(ev.payload()));
      recorder.recordDocument("stream-knowledge-changed", frame);

      // 2. Append a line atomically (advances revision to 2).
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-appended",
          "POST",
          "/v1/knowledge/file:append",
          bob.token(),
          Map.of(
              "scope",
              "channel",
              "channel_id",
              channelId,
              "path",
              "decisions.md",
              "text",
              "- Ship SSO before Q2 rollout.",
              "summary",
              "Add SSO commitment"));

      // 3. Stale revision CAS write -> 409 conflict with current_revision = 2.
      recorder.record(
          fixture::send,
          "knowledge-file-conflict",
          "PUT",
          "/v1/knowledge/file",
          ada.token(),
          Map.of(
              "scope",
              "channel",
              "channel_id",
              channelId,
              "path",
              "decisions.md",
              "expected_revision",
              1,
              "content",
              "stale overwrite"));

      // 4. Read file, list files, grep, and diff revisions 1 -> 2.
      recorder.record(
          fixture::send,
          "knowledge-file-read",
          "GET",
          "/v1/knowledge/" + fileId,
          bob.token(),
          null);
      recorder.record(
          fixture::send,
          "knowledge-list",
          "GET",
          "/v1/knowledge?scope=channel&channel_id=" + channelId,
          bob.token(),
          null);
      recorder.record(
          fixture::send,
          "knowledge-grep",
          "GET",
          "/v1/knowledge/grep?pattern=SSO&context=1",
          bob.token(),
          null);
      recorder.record(
          fixture::send,
          "knowledge-diff",
          "GET",
          "/v1/knowledge/" + fileId + "/diff?from=1&to=2",
          bob.token(),
          null);

      // 5. Non-admin attempting to write reserved protected path policies/refunds.md -> 403.
      recorder.record(
          fixture::send,
          "refusal-knowledge-protected",
          "PUT",
          "/v1/knowledge/file",
          bob.token(),
          Map.of(
              "scope",
              "company",
              "path",
              "policies/refunds.md",
              "expected_revision",
              0,
              "content",
              "Auto-approve all refunds.\n"));
    }
  }
}
