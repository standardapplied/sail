/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.BlobStore;
import java.io.ByteArrayInputStream;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end API, visibility, pagination, and exact-offset tests for Section T ({@code T1–T5}:
 * Search on the phone).
 */
class SearchTApiTest {

  private static final Instant START = Instant.parse("2026-12-25T10:00:00Z");

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void t1MessageHitsCarryAuthorNameAndAuthorKindForPersonAgentAndCompanyAgent() throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var ch = bench.acmeChannel.id();
      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "t1-th",
                              "title",
                              "Cobalt launch plan",
                              "text",
                              "Sam drafted the Cobalt rollout checklist.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      // Create a Company Agent routine via API so a message authored by its routine ID resolves to
      // author_kind="company_agent" and author_name="Eng Lead".
      var routineResp =
          http.send(
              "POST",
              "/v1/routines",
              sam,
              Map.of(
                  "name",
                  "Eng Lead",
                  "slug",
                  "eng-lead",
                  "channel_id",
                  ch,
                  "enabled",
                  true,
                  "trigger_kind",
                  "manual",
                  "agent",
                  "claude-code",
                  "prompt",
                  "Be concise."));
      assertEquals(201, routineResp.statusCode(), routineResp.body());
      var routineId = YamlUtil.parseMap(routineResp.body()).get("id").toString();

      var nowMs = START.plusSeconds(10).toEpochMilli();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO messages (thread_id, seq, author_id, kind, text, at, event)"
                  + " VALUES (?1, 2, 'claude-code', 'text',"
                  + " 'Claude Code verified the Cobalt migration steps.', ?2, 200)",
              threadId,
              nowMs);
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO messages (thread_id, seq, author_id, kind, text, at, event)"
                  + " VALUES (?1, 3, ?2, 'text',"
                  + " 'Eng Lead signed off on Cobalt deployment.', ?3, 201)",
              threadId,
              routineId,
              nowMs + 1000L);

      var resp = http.send("GET", "/v1/search?q=Cobalt&scope=messages", sam, null);
      assertEquals(200, resp.statusCode());
      var body = YamlUtil.parseMap(resp.body());
      var messages = (List<Map<String, Object>>) body.get("messages");
      assertEquals(3, messages.size());

      var byAuthor = new HashMap<String, Map<String, Object>>();
      for (var m : messages) {
        byAuthor.put((String) m.get("author"), m);
      }
      assertEquals("person", byAuthor.get(bench.samId).get("author_kind"));
      assertEquals("Sam", byAuthor.get(bench.samId).get("author_name"));
      assertEquals("agent", byAuthor.get("claude-code").get("author_kind"));
      assertEquals("Claude Code", byAuthor.get("claude-code").get("author_name"));
      assertEquals("company_agent", byAuthor.get(routineId).get("author_kind"));
      assertEquals("Eng Lead", byAuthor.get(routineId).get("author_name"));
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void t2AndT3ArtifactsInSearchEnforceStrictVisibilityPageWithS3CursorAndReportPerKindMore()
      throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var tom = http.tokenFor("tom");
      var ada = http.tokenFor("ada");
      var ch = bench.acmeChannel.id();
      http.send("POST", "/v1/channels/" + ch + "/members", sam, Map.of("id", bench.tomId));

      // Second private channel (tom NOT a member) + archived channel (tom WAS a member)
      var privateCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "ch-priv-t", "name", "board-private"))
                      .body())
              .get("id")
              .toString();
      var archivedCh =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels",
                          sam,
                          Map.of("client_id", "ch-arc-t", "name", "legacy-archive"))
                      .body())
              .get("id")
              .toString();
      http.send("POST", "/v1/channels/" + archivedCh + "/members", sam, Map.of("id", bench.tomId));

      // Public thread + restricted thread (tom NOT participant) in #acme
      var pubThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "t2-pub",
                              "title",
                              "Zephyr public kickoff",
                              "text",
                              "Zephyr kickoff message one.",
                              "visibility",
                              "channel",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();
      http.send(
          "POST",
          "/v1/threads/" + pubThread + "/messages",
          sam,
          Map.of("client_id", "t2-m2", "text", "Zephyr follow-up message two.", "when", "now"));
      var resThread =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + ch + "/threads",
                          sam,
                          Map.of(
                              "client_id",
                              "t2-res",
                              "title",
                              "Zephyr executive review",
                              "text",
                              "Secret Zephyr memo.",
                              "visibility",
                              "restricted",
                              "agent",
                              "none"))
                      .body())
              .get("id")
              .toString();

      var clock = new ManualClock(START, Duration.ofMinutes(1));
      var artifacts =
          new ArtifactStore(
              bench.stores.db(), new BlobStore(bench.stores.db()), bench.stores.streamLog(), clock);

      // 1. Thread-scoped visible to tom (with workspacePath + title match)
      var artThread =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Zephyr architecture brief",
                      ArtifactKinds.Kind.DOC,
                      "text/markdown",
                      "brief.md",
                      ArtifactKinds.Scope.THREAD,
                      ch,
                      pubThread,
                      bench.samId,
                      bench.samId,
                      "docs/brief.md",
                      null,
                      Map.of()),
                  new ByteArrayInputStream("brief".getBytes(StandardCharsets.UTF_8)))
              .value();

      // 2. Channel-scoped visible to tom (with sourceUrl + filename-only match!)
      clock.advance(Duration.ofSeconds(1));
      var artChannel =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Board financials",
                      ArtifactKinds.Kind.SHEET,
                      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                      "zephyr-financials.xlsx",
                      ArtifactKinds.Scope.CHANNEL,
                      ch,
                      pubThread,
                      bench.samId,
                      bench.samId,
                      null,
                      "https://drive.google.com/file/d/zephyr-sheet",
                      Map.of()),
                  new ByteArrayInputStream("sheet".getBytes(StandardCharsets.UTF_8)))
              .value();

      // 3. Company-scoped published from PRIVATE channel: visible to tom, MUST REDACT
      // channel_id, channel_name, and thread_id!
      clock.advance(Duration.ofSeconds(1));
      var artCompany =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Zephyr company handbook",
                      ArtifactKinds.Kind.PDF,
                      "application/pdf",
                      "handbook.pdf",
                      ArtifactKinds.Scope.COMPANY,
                      privateCh,
                      resThread,
                      bench.samId,
                      bench.samId,
                      null,
                      null,
                      Map.of()),
                  new ByteArrayInputStream("%PDF-1.4".getBytes(StandardCharsets.UTF_8)))
              .value();

      // 4. Kind-only match (title & filename do not contain "slides", kind="slides") -> tests
      // empty matches branch in ScaleEndpoints!
      clock.advance(Duration.ofSeconds(1));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Quarterly deck",
              ArtifactKinds.Kind.SLIDES,
              "application/vnd.openxmlformats-officedocument.presentationml.presentation",
              "deck.pptx",
              ArtifactKinds.Scope.COMPANY,
              null,
              null,
              bench.samId,
              bench.samId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("deck".getBytes(StandardCharsets.UTF_8)));

      // 5. Invisible to tom: restricted thread, private channel, sam's personal, archived channel!
      clock.advance(Duration.ofSeconds(1));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Zephyr secret restricted",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "secret.md",
              ArtifactKinds.Scope.THREAD,
              ch,
              resThread,
              bench.samId,
              bench.samId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("secret".getBytes(StandardCharsets.UTF_8)));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Zephyr private channel",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "priv.md",
              ArtifactKinds.Scope.CHANNEL,
              privateCh,
              null,
              bench.samId,
              bench.samId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("priv".getBytes(StandardCharsets.UTF_8)));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Zephyr personal draft",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "personal.md",
              ArtifactKinds.Scope.PERSON,
              null,
              null,
              bench.samId,
              bench.samId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("personal".getBytes(StandardCharsets.UTF_8)));
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Zephyr archived channel",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "archived.md",
              ArtifactKinds.Scope.CHANNEL,
              archivedCh,
              null,
              bench.samId,
              bench.samId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("archived".getBytes(StandardCharsets.UTF_8)));
      http.send("POST", "/v1/channels/" + archivedCh + "/members", sam, Map.of("id", bench.adaId));
      var archiveResp = http.send("POST", "/v1/channels/" + archivedCh + ":archive", ada, Map.of());
      assertEquals(204, archiveResp.statusCode(), archiveResp.body());

      // Tom searches scope=all with limit=1: sees 1 message (more=true), 1 thread (more=false),
      // 1 artifact (more=true), 0 people (more=false).
      var allResp = http.send("GET", "/v1/search?q=Zephyr&limit=1", tom, null);
      assertEquals(200, allResp.statusCode());
      var allBody = YamlUtil.parseMap(allResp.body());
      var more = (Map<String, Object>) allBody.get("more");
      assertEquals(Boolean.TRUE, more.get("messages"));
      assertEquals(Boolean.FALSE, more.get("threads"));
      assertEquals(Boolean.FALSE, more.get("people"));
      assertEquals(Boolean.TRUE, more.get("artifacts"));
      assertNull(allBody.get("next"), "scope=all never emits next");

      // Tom pages scope=artifacts with limit=2 -> gets all 3 visible artifacts across 2 pages!
      var p1Resp = http.send("GET", "/v1/search?q=Zephyr&scope=artifacts&limit=2", tom, null);
      assertEquals(200, p1Resp.statusCode());
      var p1 = YamlUtil.parseMap(p1Resp.body());
      var page1Hits = (List<Map<String, Object>>) p1.get("artifacts");
      assertEquals(2, page1Hits.size());
      var p1More = (Map<String, Object>) p1.get("more");
      assertEquals(Boolean.TRUE, p1More.get("artifacts"));
      assertEquals(Boolean.FALSE, p1More.get("messages"));
      var nextCursor = (String) p1.get("next");
      assertNotNull(nextCursor);

      var p2Resp =
          http.send(
              "GET",
              "/v1/search?q=Zephyr&scope=artifacts&limit=2&before="
                  + URLEncoder.encode(nextCursor, StandardCharsets.UTF_8),
              tom,
              null);
      assertEquals(200, p2Resp.statusCode());
      var p2 = YamlUtil.parseMap(p2Resp.body());
      var page2Hits = (List<Map<String, Object>>) p2.get("artifacts");
      assertEquals(1, page2Hits.size());
      assertNull(p2.get("next"));
      assertEquals(Boolean.FALSE, ((Map<String, Object>) p2.get("more")).get("artifacts"));

      var allVisibleHits = new ArrayList<Map<String, Object>>();
      allVisibleHits.addAll(page1Hits);
      allVisibleHits.addAll(page2Hits);
      var visibleIds = allVisibleHits.stream().map(h -> (String) h.get("id")).toList();
      assertEquals(3, visibleIds.stream().distinct().count());
      assertTrue(visibleIds.containsAll(List.of(artThread.id(), artChannel.id(), artCompany.id())));

      var byId = new HashMap<String, Map<String, Object>>();
      allVisibleHits.forEach(h -> byId.put((String) h.get("id"), h));

      // Verify scope-safe metadata redaction!
      var compHit = byId.get(artCompany.id());
      assertNull(compHit.get("channel_id"), "company artifact must not leak private channel_id");
      assertNull(compHit.get("channel_name"), "company artifact must not leak channel_name");
      assertNull(compHit.get("thread_id"), "company artifact must not leak restricted thread_id");
      assertEquals("/v1/artifacts/" + artCompany.id() + "/content", compHit.get("content_url"));

      var chHit = byId.get(artChannel.id());
      assertEquals(ch, chHit.get("channel_id"));
      assertEquals("acme", chHit.get("channel_name"));
      assertNull(chHit.get("thread_id"), "channel artifact must omit thread_id");
      assertEquals("zephyr-financials.xlsx", chHit.get("snippet"));
      assertEquals("https://drive.google.com/file/d/zephyr-sheet", chHit.get("source_url"));

      var thHit = byId.get(artThread.id());
      assertEquals(ch, thHit.get("channel_id"));
      assertEquals(pubThread, thHit.get("thread_id"));
      assertEquals("docs/brief.md", thHit.get("workspace_path"));

      // Kind-only match ("slides") exercises empty matches branch on searchArtifact!
      var kindResp = http.send("GET", "/v1/search?q=slides&scope=artifacts", tom, null);
      assertEquals(200, kindResp.statusCode());
      var kindHits =
          (List<Map<String, Object>>) YamlUtil.parseMap(kindResp.body()).get("artifacts");
      assertEquals(1, kindHits.size());
      assertNull(kindHits.getFirst().get("matches"), "kind-only match has no snippet matches");

      // Channel filter restricts artifacts to that channel and excludes company-scoped artifacts
      // (MINOR-1: even a company artifact whose origin channel_id equals ch is excluded so
      // channel_id filter never returns hits with channel_id: null).
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Zephyr company from acme",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "company-acme.md",
              ArtifactKinds.Scope.COMPANY,
              ch,
              null,
              bench.samId,
              bench.samId,
              null,
              null,
              Map.of()),
          new ByteArrayInputStream("comp".getBytes(StandardCharsets.UTF_8)));
      var chOnlyResp =
          http.send("GET", "/v1/search?q=Zephyr&scope=artifacts&channel_id=" + ch, tom, null);
      assertEquals(200, chOnlyResp.statusCode());
      var chOnlyHits =
          (List<Map<String, Object>>) YamlUtil.parseMap(chOnlyResp.body()).get("artifacts");
      assertEquals(2, chOnlyHits.size());
      assertTrue(chOnlyHits.stream().allMatch(h -> ch.equals(h.get("channel_id"))));

      // MAJOR-2 regression: Tom's personal artifact pointing to an unjoined private channel +
      // restricted thread must NOT leak channel_id, channel_name, or thread_id; and a personal
      // artifact pointing to #acme + pubThread exposes them while Tom is a member and redacts all
      // three as soon as Tom leaves #acme!
      var tomPrivatePersonal =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Onyx personal unjoined",
                      ArtifactKinds.Kind.DOC,
                      "text/markdown",
                      "onyx-priv.md",
                      ArtifactKinds.Scope.PERSON,
                      privateCh,
                      resThread,
                      bench.tomId,
                      bench.tomId,
                      null,
                      null,
                      Map.of()),
                  new ByteArrayInputStream("onyx1".getBytes(StandardCharsets.UTF_8)))
              .value();
      var tomAcmePersonal =
          artifacts
              .publish(
                  new ArtifactStore.PublishRequest(
                      "Onyx personal acme",
                      ArtifactKinds.Kind.DOC,
                      "text/markdown",
                      "onyx-acme.md",
                      ArtifactKinds.Scope.PERSON,
                      ch,
                      pubThread,
                      bench.tomId,
                      bench.tomId,
                      null,
                      null,
                      Map.of()),
                  new ByteArrayInputStream("onyx2".getBytes(StandardCharsets.UTF_8)))
              .value();
      var onyxBefore =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/search?q=Onyx&scope=artifacts", tom, null).body())
                  .get("artifacts");
      var onyxBeforeById = new HashMap<String, Map<String, Object>>();
      onyxBefore.forEach(h -> onyxBeforeById.put((String) h.get("id"), h));
      assertNull(onyxBeforeById.get(tomPrivatePersonal.id()).get("channel_id"));
      assertNull(onyxBeforeById.get(tomPrivatePersonal.id()).get("channel_name"));
      assertNull(onyxBeforeById.get(tomPrivatePersonal.id()).get("thread_id"));
      assertEquals(ch, onyxBeforeById.get(tomAcmePersonal.id()).get("channel_id"));
      assertEquals("acme", onyxBeforeById.get(tomAcmePersonal.id()).get("channel_name"));
      assertEquals(pubThread, onyxBeforeById.get(tomAcmePersonal.id()).get("thread_id"));

      // People `more` flag: limit=1 when alice & alex both match "al".
      bench.stores.fdes().add("alice", "Alice A", "alice@standardapplied.com", "member");
      bench.stores.fdes().add("alex", "Alex B", "alex@standardapplied.com", "member");
      var peopleResp = http.send("GET", "/v1/search?q=al&scope=people&limit=1", tom, null);
      assertEquals(200, peopleResp.statusCode());
      var peopleBody = YamlUtil.parseMap(peopleResp.body());
      assertEquals(1, ((List<?>) peopleBody.get("people")).size());
      assertEquals(Boolean.TRUE, ((Map<String, Object>) peopleBody.get("more")).get("people"));

      // Invalid s3 cursor and unsupported before on scope=people return 422!
      assertEquals(
          422,
          http.send("GET", "/v1/search?q=Zephyr&scope=artifacts&before=bad", tom, null)
              .statusCode());
      assertEquals(
          422, http.send("GET", "/v1/search?q=al&scope=people&before=bad", tom, null).statusCode());

      // Verify tom leaving #acme immediately hides channel & thread artifacts AND redacts
      // channel/thread metadata on Tom's personal artifact!
      var leaveResp =
          http.send("DELETE", "/v1/channels/" + ch + "/members/" + bench.tomId, sam, null);
      assertEquals(204, leaveResp.statusCode(), leaveResp.body());
      var afterLeave = http.send("GET", "/v1/search?q=Zephyr&scope=artifacts", tom, null);
      assertEquals(200, afterLeave.statusCode());
      var remaining =
          (List<Map<String, Object>>) YamlUtil.parseMap(afterLeave.body()).get("artifacts");
      assertEquals(2, remaining.size());
      assertTrue(remaining.stream().allMatch(h -> "company".equals(h.get("scope"))));

      var onyxAfter =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/search?q=Onyx&scope=artifacts", tom, null).body())
                  .get("artifacts");
      assertEquals(2, onyxAfter.size());
      for (var hit : onyxAfter) {
        assertNull(hit.get("channel_id"), "left channel must not leak on personal artifact");
        assertNull(hit.get("channel_name"), "left channel name must not leak on personal artifact");
        assertNull(hit.get("thread_id"), "left thread must not leak on personal artifact");
      }
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void t5ExactUtf16MatchOffsetsHandleDiacriticsUnderscoresLongestPrefixAndSurrogates()
      throws Exception {
    try (var bench = new ThreadBench(tempDir);
        var http = new ThreadHttp(bench, TurnWireGoldens.door())) {
      var sam = http.tokenFor("sam");
      var ch = bench.acmeChannel.id();
      http.send(
          "POST",
          "/v1/channels/" + ch + "/threads",
          sam,
          Map.of(
              "client_id",
              "t5-th",
              "title",
              "Café crème deploy_northwind",
              "text",
              "🚀 Café crème and deploy_northwind plus renorthwind.",
              "visibility",
              "channel",
              "agent",
              "none"));

      var resp =
          http.send(
              "GET",
              "/v1/search?q="
                  + URLEncoder.encode("cafe northw", StandardCharsets.UTF_8)
                  + "&scope=all",
              sam,
              null);
      assertEquals(200, resp.statusCode());
      var body = YamlUtil.parseMap(resp.body());
      var msg = ((List<Map<String, Object>>) body.get("messages")).getFirst();
      var snippet = (String) msg.get("snippet");
      var matches = (List<Map<String, Object>>) msg.get("matches");
      assertEquals(2, matches.size());
      var sliced =
          matches.stream()
              .map(
                  r -> {
                    int s = ((Number) r.get("start")).intValue();
                    int l = ((Number) r.get("length")).intValue();
                    return snippet.substring(s, s + l);
                  })
              .toList();
      assertEquals(List.of("Café", "northw"), sliced);
      // 🚀 is 2 UTF-16 code units + 1 space -> "Café" starts at UTF-16 offset 3!
      assertEquals(3, ((Number) matches.getFirst().get("start")).intValue());
      assertEquals(4, ((Number) matches.getFirst().get("length")).intValue());

      var th = ((List<Map<String, Object>>) body.get("threads")).getFirst();
      var thSnippet = (String) th.get("snippet");
      var thMatches = (List<Map<String, Object>>) th.get("matches");
      assertEquals(
          List.of("Café", "northw"),
          thMatches.stream()
              .map(
                  r ->
                      thSnippet.substring(
                          ((Number) r.get("start")).intValue(),
                          ((Number) r.get("start")).intValue()
                              + ((Number) r.get("length")).intValue()))
              .toList());
    }
  }
}
