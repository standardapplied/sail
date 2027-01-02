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
import java.util.List;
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
    var clock = new ManualClock(AT, Duration.ofMinutes(20));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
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

      // --- AA1-AA8 phone gaps appended strictly below so existing wire/ goldens never shift ---

      // 6. AA6: exact raw read preserving trailing newline verbatim (compare with #4 sliced read).
      recorder.record(
          fixture::send,
          "knowledge-file-read-raw",
          "GET",
          "/v1/knowledge/" + fileId + "?raw=true",
          bob.token(),
          null);

      // 7. AA1: revision history newest-first (rev 2 by Bob, rev 1 by Ada).
      recorder.record(
          fixture::send,
          "knowledge-revisions",
          "GET",
          "/v1/knowledge/" + fileId + "/revisions",
          bob.token(),
          null);

      // 8. AA7: surgical old_text/new_text edit (rev 2 -> 3) + not-found and not-unique refusals.
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-edited",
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
              2,
              "old_text",
              "- Offer annual billing on Team.",
              "new_text",
              "- Offer annual billing on Team and Enterprise.",
              "summary",
              "Expand annual billing"));
      recorder.record(
          fixture::send,
          "refusal-knowledge-edit-not-found",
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
              3,
              "old_text",
              "nonexistent line",
              "new_text",
              "replacement"));
      recorder.record(
          fixture::send,
          "refusal-knowledge-edit-not-unique",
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
              3,
              "old_text",
              "- ",
              "new_text",
              "* "));

      // 9. AA2: rename, soft-delete, restore from trash ({}), and restore to revision 1.
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-renamed",
          "PATCH",
          "/v1/knowledge/" + fileId,
          ada.token(),
          Map.of("path", "archive/decisions.md", "expected_revision", 3));
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-deleted",
          "DELETE",
          "/v1/knowledge/" + fileId,
          ada.token(),
          null);
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-restored-trash",
          "POST",
          "/v1/knowledge/" + fileId + ":restore",
          ada.token(),
          Map.of());
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-restored-revision",
          "POST",
          "/v1/knowledge/" + fileId + ":restore",
          ada.token(),
          Map.of("revision", 1, "expected_revision", 4));

      // 10. AA4: bad path segment & unsupported extension refusals on PUT /v1/knowledge/file.
      recorder.record(
          fixture::send,
          "refusal-knowledge-bad-path",
          "PUT",
          "/v1/knowledge/file",
          bob.token(),
          Map.of(
              "scope",
              "company",
              "path",
              "../escape.md",
              "expected_revision",
              0,
              "content",
              "nope\n"));
      recorder.record(
          fixture::send,
          "refusal-knowledge-bad-extension",
          "PUT",
          "/v1/knowledge/file",
          bob.token(),
          Map.of(
              "scope", "company", "path", "deck.pdf", "expected_revision", 0, "content", "nope\n"));

      // 11. AA8: CSV row append with id_column (skipped_duplicates), without id_column, and
      // mismatched column count refusal.
      clock.advance(Duration.ofMinutes(1));
      var csvCreate =
          fixture.send(
              "POST",
              "/v1/knowledge/file:append",
              bob.token(),
              Map.of(
                  "scope",
                  "channel",
                  "channel_id",
                  channelId,
                  "path",
                  "leads.csv",
                  "create_if_missing",
                  true,
                  "rows",
                  List.of(List.of("id", "name"), List.of("1", "Acme")),
                  "summary",
                  "Seed leads"));
      assertEquals(201, csvCreate.statusCode(), csvCreate.body());
      @SuppressWarnings("unchecked")
      var csvFile = (Map<String, Object>) YamlUtil.parseMap(csvCreate.body()).get("file");
      recorder.canonicalId(csvFile.get("id").toString());

      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-appended-rows",
          "POST",
          "/v1/knowledge/file:append",
          bob.token(),
          Map.of(
              "scope",
              "channel",
              "channel_id",
              channelId,
              "path",
              "leads.csv",
              "id_column",
              "id",
              "rows",
              List.of(List.of("1", "Acme"), List.of("2", "Globex")),
              "summary",
              "Add Globex lead"));
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-appended-rows-plain",
          "POST",
          "/v1/knowledge/file:append",
          bob.token(),
          Map.of(
              "scope",
              "channel",
              "channel_id",
              channelId,
              "path",
              "leads.csv",
              "rows",
              List.of(List.of("3", "Initech")),
              "summary",
              "Add Initech lead"));
      recorder.record(
          fixture::send,
          "refusal-knowledge-append-bad-columns",
          "POST",
          "/v1/knowledge/file:append",
          bob.token(),
          Map.of(
              "scope",
              "channel",
              "channel_id",
              channelId,
              "path",
              "leads.csv",
              "rows",
              List.of(List.of("4", "Umbrella", "extra-col"))));

      // 12. AA3 & AA5: seed company root + nested folders (including protected policies/) and a
      // personal note, then record depth=1 folder listing and /v1/knowledge/counts.
      clock.advance(Duration.ofMinutes(1));
      var compRoot =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "company",
                  "path",
                  "handbook.md",
                  "expected_revision",
                  0,
                  "content",
                  "# Company Handbook\n"));
      assertEquals(201, compRoot.statusCode(), compRoot.body());
      @SuppressWarnings("unchecked")
      var compRootFile = (Map<String, Object>) YamlUtil.parseMap(compRoot.body()).get("file");
      recorder.canonicalId(compRootFile.get("id").toString());

      var compPolicy =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "company",
                  "path",
                  "policies/refunds.md",
                  "expected_revision",
                  0,
                  "content",
                  "Refunds require approval.\n"));
      assertEquals(201, compPolicy.statusCode(), compPolicy.body());
      var compPlaybook =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "company",
                  "path",
                  "playbooks/onboarding.md",
                  "expected_revision",
                  0,
                  "content",
                  "Welcome aboard.\n"));
      assertEquals(201, compPlaybook.statusCode(), compPlaybook.body());
      var bobNote =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              bob.token(),
              Map.of(
                  "scope",
                  "person",
                  "path",
                  "notes.md",
                  "expected_revision",
                  0,
                  "content",
                  "Personal scratchpad.\n"));
      assertEquals(201, bobNote.statusCode(), bobNote.body());

      recorder.record(
          fixture::send,
          "knowledge-list-depth1",
          "GET",
          "/v1/knowledge?scope=company&depth=1",
          bob.token(),
          null);
      recorder.record(
          fixture::send, "knowledge-counts", "GET", "/v1/knowledge/counts", bob.token(), null);

      // --- Knowledge Slice 2 goldens appended strictly below so earlier goldens never shift ---

      // 13. Global search scope=knowledge (BM25 + snippet + match ranges + channel metadata).
      recorder.record(
          fixture::send,
          "search-knowledge",
          "GET",
          "/v1/search?q=Globex&scope=knowledge",
          bob.token(),
          null);

      // 14. Cross-channel knowledge_read routine grant (POST /v1/routines/{id}/grants).
      clock.advance(Duration.ofMinutes(1));
      var opsRes =
          fixture.send(
              "POST", "/v1/channels", ada.token(), Map.of("client_id", "ch-ops-k2", "name", "ops"));
      assertEquals(201, opsRes.statusCode(), opsRes.body());
      var opsId = YamlUtil.parseMap(opsRes.body()).get("id").toString();
      recorder.canonicalId(opsId);
      var routineRes =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug",
                  "ops-analyst",
                  "name",
                  "Ops Analyst",
                  "trigger_kind",
                  "manual",
                  "thread_mode",
                  "new_thread",
                  "channel_id",
                  opsId,
                  "agent",
                  "claude-code",
                  "prompt",
                  "Review sales pipeline notes."));
      assertEquals(201, routineRes.statusCode(), routineRes.body());
      var routineId = YamlUtil.parseMap(routineRes.body()).get("id").toString();
      recorder.canonicalId(routineId);
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "routine-grant-knowledge-read",
          "POST",
          "/v1/routines/" + routineId + "/grants",
          ada.token(),
          Map.of("channel_id", channelId, "action", "knowledge_read"));

      // --- AC1-AC7 Knowledge second-pass goldens appended strictly below so earlier goldens
      //     never shift ---

      // 15. AC1: Restore with stale expected_revision -> 409 conflict body.
      recorder.record(
          fixture::send,
          "refusal-knowledge-restore-conflict",
          "POST",
          "/v1/knowledge/" + fileId + ":restore",
          bob.token(),
          Map.of("revision", 1, "expected_revision", 1));

      // 16. AC3: First kept revision diff (from=0&to=1 -> added-file diff against /dev/null).
      recorder.record(
          fixture::send,
          "knowledge-diff-first",
          "GET",
          "/v1/knowledge/" + fileId + "/diff?from=0&to=1",
          bob.token(),
          null);

      // 17. AC4: Nested depth=1 listing with prefix=guides/ showing full paths from scope root.
      clock.advance(Duration.ofMinutes(1));
      var guideNested =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "company",
                  "path",
                  "guides/getting-started/install.md",
                  "expected_revision",
                  0,
                  "content",
                  "# Install\nRun sail.\n"));
      assertEquals(201, guideNested.statusCode(), guideNested.body());
      var guideOverview =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "company",
                  "path",
                  "guides/overview.md",
                  "expected_revision",
                  0,
                  "content",
                  "# Guides Overview\n"));
      assertEquals(201, guideOverview.statusCode(), guideOverview.body());
      var guideOverviewId =
          ((Map<?, ?>) YamlUtil.parseMap(guideOverview.body()).get("file")).get("id").toString();
      recorder.canonicalId(guideOverviewId);
      recorder.record(
          fixture::send,
          "knowledge-list-depth1-prefix",
          "GET",
          "/v1/knowledge?scope=company&prefix=guides/&depth=1",
          bob.token(),
          null);

      // 18. AC6: PATCH /v1/knowledge/{id} refusals (stale expected_revision + path already in use).
      recorder.record(
          fixture::send,
          "refusal-knowledge-rename-stale-revision",
          "PATCH",
          "/v1/knowledge/" + guideOverviewId,
          bob.token(),
          Map.of("path", "guides/renamed.md", "expected_revision", 99));
      recorder.record(
          fixture::send,
          "refusal-knowledge-rename-conflict",
          "PATCH",
          "/v1/knowledge/" + guideOverviewId,
          bob.token(),
          Map.of("path", "handbook.md", "expected_revision", 1));

      // 19. AC7: Append by immutable file id (POST /v1/knowledge/{id}:append).
      clock.advance(Duration.ofMinutes(1));
      var tableById =
          fixture.send(
              "PUT",
              "/v1/knowledge/file",
              ada.token(),
              Map.of(
                  "scope",
                  "company",
                  "path",
                  "guides/changelog.csv",
                  "expected_revision",
                  0,
                  "content",
                  "date,note\n2026-12-26,Initial\n"));
      assertEquals(201, tableById.statusCode(), tableById.body());
      var tableByIdId =
          ((Map<?, ?>) YamlUtil.parseMap(tableById.body()).get("file")).get("id").toString();
      recorder.canonicalId(tableByIdId);
      clock.advance(Duration.ofMinutes(1));
      recorder.record(
          fixture::send,
          "knowledge-file-appended-by-id",
          "POST",
          "/v1/knowledge/" + tableByIdId + ":append",
          bob.token(),
          Map.of(
              "rows",
              List.of(List.of("2026-12-27", "Added by file id")),
              "summary",
              "Append row by id"));

      // 20. AC2: Revision history containing both an agent-authored revision ("agent") and a
      //     person-authored revision ("person").
      clock.advance(Duration.ofMinutes(1));
      var agentStore =
          new ai.singlr.sail.store.KnowledgeStore(
              fixture.db(),
              new ai.singlr.sail.store.BlobStore(fixture.db()),
              fixture.stores().streamLog(),
              clock);
      agentStore.write(
          new ai.singlr.sail.store.KnowledgeTypes.WriteRequest(
              ai.singlr.sail.store.KnowledgePath.Scope.COMPANY,
              "",
              "",
              "guides/overview.md",
              1,
              "# Guides Overview\nUpdated by Ops Analyst.\n",
              null,
              null,
              "Add automated summary",
              null,
              routineId,
              false,
              false));
      recorder.record(
          fixture::send,
          "knowledge-revisions-with-agent",
          "GET",
          "/v1/knowledge/" + guideOverviewId + "/revisions",
          bob.token(),
          null);
    }
  }
}
