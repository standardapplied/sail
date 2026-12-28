/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * Core store tests for K5d ({@link ActiveChannelThreads#activeThreads}), K5e ({@link
 * CountsChanged}), K5f ({@link ActiveChannelThreads#runningPage}), and K5g ({@link SearchStore}).
 */
class SearchAndScaleStoreTest {

  private static final Instant NOW = Instant.parse("2026-12-20T07:00:00Z");

  @Test
  void searchStoreIndexesEnforcesVisibilityPaginatesAndSanitizesFtsQueries() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var log = new StreamLog(db, StreamLog.Listener.NONE);
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada Lovelace", "ada@standardapplied.com", "admin").id();
      var bob = fdes.add("bob", "Bob Northwind", "bob@standardapplied.com", "member").id();
      var channels = new ChannelStore(db, log);
      var threads = new ThreadStore(db, log);
      var messages = new ThreadMessages(db, log);

      var ops = channels.createChannel(ada, "ch-ops", "ops").value().id();
      channels.addMember(ada, ops, bob);
      var secret = channels.createChannel(ada, "ch-sec", "secret").value().id();
      var archived = channels.createChannel(ada, "ch-arc", "archived").value().id();
      channels.addMember(ada, archived, bob);

      var pub1 =
          threads
              .createThread(
                  ada,
                  ops,
                  "th-pub-1",
                  "Northwind Q4 renewal",
                  "Drafting Northwind renewal pricing terms.",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      messages.postMessage(
          ada,
          pub1,
          "m-pub-2",
          "Updated Northwind clause for annual billing.",
          ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
          List.of());
      threads.createThread(
          ada,
          ops,
          "th-pub-2",
          "Northwind security review",
          "SOC2 report requested by Northwind legal.",
          ThreadStore.Visibility.CHANNEL,
          List.of());
      // Restricted thread in #ops without bob -> invisible to bob.
      threads.createThread(
          ada,
          ops,
          "th-res-1",
          "Northwind executive compensation",
          "Confidential Northwind bonus structure.",
          ThreadStore.Visibility.RESTRICTED,
          List.of());
      // Unjoined #secret channel -> invisible to bob.
      threads.createThread(
          ada,
          secret,
          "th-sec-1",
          "Northwind secret roadmap",
          "Secret Northwind acquisition target.",
          ThreadStore.Visibility.CHANNEL,
          List.of());
      // Archived channel -> invisible to everyone.
      threads.createThread(
          ada,
          archived,
          "th-arc-1",
          "Northwind legacy archive",
          "Old Northwind notes.",
          ThreadStore.Visibility.CHANNEL,
          List.of());
      channels.archiveChannel(ada, archived);

      // Bob searches across all scopes: sees only #ops channel-visible hits and Bob Northwind.
      var bobAll =
          SearchStore.search(db, log, bob, "Northwind", SearchStore.Scope.ALL, null, null, null)
              .value();
      assertEquals(3, bobAll.messages().size());
      assertEquals(2, bobAll.threads().size());
      assertEquals(1, bobAll.people().size());
      assertEquals(bob, bobAll.people().getFirst().id());
      assertTrue(
          bobAll.messages().stream()
              .noneMatch(
                  m ->
                      m.text().contains("Confidential")
                          || m.text().contains("acquisition")
                          || m.text().contains("Old")),
          "restricted, unjoined, and archived messages must never leak");
      assertTrue(
          bobAll.threads().stream()
              .noneMatch(
                  t ->
                      t.title().contains("compensation")
                          || t.title().contains("roadmap")
                          || t.title().contains("archive")),
          "restricted, unjoined, and archived threads must never leak");

      // Ada sees restricted and secret-channel threads, still never archived.
      var adaAll =
          SearchStore.search(db, log, ada, "Northwind", SearchStore.Scope.ALL, null, null, null)
              .value();
      assertEquals(5, adaAll.messages().size());
      assertEquals(4, adaAll.threads().size());

      // Scope=messages paging with limit=2 -> page 1 (2 hits + next) -> page 2 (1 hit, no next).
      var mPage1 =
          SearchStore.search(db, log, bob, "northw", SearchStore.Scope.MESSAGES, ops, 2, null)
              .value();
      assertEquals(2, mPage1.messages().size());
      assertTrue(mPage1.threads().isEmpty());
      assertTrue(mPage1.people().isEmpty());
      assertTrue(mPage1.next().isPresent());
      var mPage2 =
          SearchStore.search(
                  db, log, bob, "northw", SearchStore.Scope.MESSAGES, ops, 2, mPage1.next().get())
              .value();
      assertEquals(1, mPage2.messages().size());
      assertTrue(mPage2.next().isEmpty());
      var seenIds = new ArrayList<String>();
      mPage1.messages().forEach(m -> seenIds.add(m.id()));
      mPage2.messages().forEach(m -> seenIds.add(m.id()));
      assertEquals(
          3, seenIds.stream().distinct().count(), "no duplicate message hits across pages");

      // Scope=threads paging with limit=1 -> 2 distinct pages.
      var tPage1 =
          SearchStore.search(db, log, bob, "northwind", SearchStore.Scope.THREADS, ops, 1, null)
              .value();
      assertEquals(1, tPage1.threads().size());
      assertTrue(tPage1.next().isPresent());
      var tPage2 =
          SearchStore.search(
                  db, log, bob, "northwind", SearchStore.Scope.THREADS, ops, 1, tPage1.next().get())
              .value();
      assertEquals(1, tPage2.threads().size());
      assertTrue(tPage2.next().isEmpty());
      assertFalse(tPage1.threads().getFirst().id().equals(tPage2.threads().getFirst().id()));

      // Scope=people with channel_id filter.
      var peopleInOps =
          SearchStore.search(db, log, bob, "ada", SearchStore.Scope.PEOPLE, ops, 10, null).value();
      assertEquals(1, peopleInOps.people().size());
      assertEquals(ada, peopleInOps.people().getFirst().id());

      // Hostile FTS5 syntax characters never throw; punctuation-only returns empty safely.
      var hostile =
          SearchStore.search(
                  db, log, bob, "Northwind: (clause)* - ^", SearchStore.Scope.ALL, null, 10, null)
              .value();
      assertFalse(hostile.messages().isEmpty());
      var keywordSafe =
          SearchStore.search(
                  db, log, bob, "Northwind NOT OR NEAR", SearchStore.Scope.ALL, null, 10, null)
              .value();
      assertTrue(keywordSafe.messages().isEmpty());
      var punctOnly =
          SearchStore.search(db, log, bob, "!!!???", SearchStore.Scope.ALL, null, 10, null).value();
      assertTrue(punctOnly.messages().isEmpty());
      assertTrue(punctOnly.threads().isEmpty());

      // Validation & access refusals.
      assertThrows(
          MessagingNotFoundException.class,
          () ->
              SearchStore.search(
                  db, log, bob, "Northwind", SearchStore.Scope.ALL, secret, 10, null));
      assertThrows(
          IllegalArgumentException.class,
          () -> SearchStore.search(db, log, bob, "a", SearchStore.Scope.ALL, null, 10, null));
      assertThrows(
          IllegalArgumentException.class,
          () -> SearchStore.search(db, log, bob, "ab", SearchStore.Scope.ALL, null, 51, null));
      assertThrows(
          IllegalArgumentException.class,
          () -> SearchStore.search(db, log, bob, "ab", SearchStore.Scope.ALL, null, 10, "cursor"));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              SearchStore.search(db, log, bob, "ab", SearchStore.Scope.MESSAGES, null, 10, "bad"));
      assertThrows(
          IllegalArgumentException.class,
          () -> SearchStore.search(db, log, bob, "ab", SearchStore.Scope.THREADS, null, 10, "bad"));
      assertThrows(IllegalArgumentException.class, () -> SearchStore.Scope.parse("bogus"));

      // Updating thread title via SQL triggers keeps threads_fts in sync, and FTS5 stays clean
      // across UPDATE OF kind/text, DELETE, and VACUUM.
      db.execute("UPDATE threads SET title = 'Zebra migration' WHERE id = ?1", pub1);
      var renamed =
          SearchStore.search(db, log, bob, "zebra", SearchStore.Scope.THREADS, ops, 10, null)
              .value();
      assertEquals(
          List.of(pub1), renamed.threads().stream().map(SearchStore.ThreadHit::id).toList());

      // UPDATE OF kind ('text' -> 'note') removes from messages_fts cleanly; UPDATE OF text
      // re-indexes; DELETE removes map + FTS rows; FTS5 integrity-check passes after VACUUM.
      db.execute("UPDATE messages SET kind = 'note' WHERE thread_id = ?1 AND seq = 2", pub1);
      var afterKindNote =
          SearchStore.search(db, log, bob, "annual", SearchStore.Scope.MESSAGES, ops, 10, null)
              .value();
      assertTrue(afterKindNote.messages().isEmpty());
      db.execute(
          "UPDATE messages SET text = 'Cobalt updated terms' WHERE thread_id = ?1 AND seq = 1",
          pub1);
      var afterTextUpdate =
          SearchStore.search(db, log, bob, "cobalt", SearchStore.Scope.MESSAGES, ops, 10, null)
              .value();
      assertEquals(1, afterTextUpdate.messages().size());
      db.execute("DELETE FROM messages WHERE thread_id = ?1 AND seq = 1", pub1);
      var afterDelete =
          SearchStore.search(db, log, bob, "cobalt", SearchStore.Scope.MESSAGES, ops, 10, null)
              .value();
      assertTrue(afterDelete.messages().isEmpty());
      db.execute("VACUUM");
      db.execute("INSERT INTO threads_fts(threads_fts) VALUES('integrity-check')");
      db.execute("INSERT INTO messages_fts(messages_fts) VALUES('integrity-check')");

      // SearchQuery guards: NUL rejected, 1-codepoint emoji rejected, 1-char+punct skips FTS scan,
      // long snippet centers around match with ellipsis.
      assertThrows(
          IllegalArgumentException.class,
          () -> SearchStore.search(db, log, bob, "a\0", SearchStore.Scope.ALL, null, 10, null));
      assertThrows(
          IllegalArgumentException.class,
          () -> SearchStore.search(db, log, bob, "🚀", SearchStore.Scope.ALL, null, 10, null));
      assertEquals(null, SearchStore.toFtsQuery("a!"));
      var longText = "x ".repeat(120) + "NorthwindTargetWord " + "y ".repeat(120);
      var snippet = SearchQuery.snippet(longText, List.of("NorthwindTargetWord"));
      assertTrue(snippet.contains("NorthwindTargetWord"));
      assertTrue(snippet.startsWith("…") && snippet.endsWith("…"));

      // T5: SearchHighlights exact UTF-16 match ranges (diacritics, combining marks, longest
      // prefix, underscore splitting, surrogate pairs, diacritic snippet centering).
      var decomposed = "Cafe\u0301 cre\u0300me";
      var decomposedRanges = SearchQuery.matchRanges(decomposed, List.of("cafe", "CREME"));
      assertEquals(
          List.of("Cafe\u0301", "cre\u0300me"),
          decomposedRanges.stream()
              .map(r -> decomposed.substring(r.start(), r.start() + r.length()))
              .toList());
      var longestRanges = SearchQuery.matchRanges("Northwind", List.of("no", "northw"));
      assertEquals(List.of(new SearchStore.MatchRange(0, 6)), longestRanges);
      var underscoreRanges =
          SearchQuery.matchRanges("deploy_northwind renorthwind", List.of("deploy_north"));
      assertEquals(
          List.of(new SearchStore.MatchRange(0, 6), new SearchStore.MatchRange(7, 5)),
          underscoreRanges);
      var longDiacritic = "x ".repeat(120) + "CaféTargetWord " + "y ".repeat(120);
      assertTrue(SearchQuery.snippet(longDiacritic, List.of("cafe")).contains("CaféTargetWord"));

      // MAJOR-1 regressions: NFD decomposed queries stay intact (not split at combining marks),
      // while single-char + underscore ("a_"), "__", and 1-base-letter + mark ("e\u0301") never
      // bypass MIN_QUERY_CHARS.
      assertEquals(null, SearchStore.toFtsQuery("a_"));
      assertEquals(null, SearchStore.toFtsQuery("__"));
      assertEquals(null, SearchStore.toFtsQuery("e\u0301"));
      var nfdThread =
          threads
              .createThread(
                  ada,
                  ops,
                  "th-nfd",
                  "Résumé review",
                  "Updated résumé draft for Q4.",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      var nfdRes =
          SearchStore.search(
                  db, log, bob, "re\u0301sume\u0301", SearchStore.Scope.ALL, ops, 10, null)
              .value();
      assertEquals(
          List.of(nfdThread), nfdRes.threads().stream().map(SearchStore.ThreadHit::id).toList());
      assertEquals(1, nfdRes.messages().size());
      assertEquals(
          List.of("résumé"),
          nfdRes.messages().getFirst().matches().stream()
              .map(
                  r ->
                      nfdRes
                          .messages()
                          .getFirst()
                          .snippet()
                          .substring(r.start(), r.start() + r.length()))
              .toList());

      // MINOR-3: Directly exercise SearchArtifacts in sail-core (company + person + thread).
      var artifacts = new ArtifactStore(db, new BlobStore(db), log, () -> NOW);
      artifacts.publish(
          new ArtifactStore.PublishRequest(
              "Résumé handbook",
              ArtifactKinds.Kind.DOC,
              "text/markdown",
              "resume.md",
              ArtifactKinds.Scope.THREAD,
              ops,
              nfdThread,
              ada,
              ada,
              "docs/resume.md",
              null,
              Map.of()),
          new java.io.ByteArrayInputStream(
              "doc".getBytes(java.nio.charset.StandardCharsets.UTF_8)));
      var artRes =
          SearchStore.search(
                  db, log, bob, "re\u0301sume\u0301", SearchStore.Scope.ARTIFACTS, ops, 10, null)
              .value();
      assertEquals(1, artRes.artifacts().size());
      assertEquals(ops, artRes.artifacts().getFirst().channelId());
      assertEquals("ops", artRes.artifacts().getFirst().channelName());
      assertEquals(nfdThread, artRes.artifacts().getFirst().threadId());

      // T2: s3 artifact cursor strict round-trip and tamper rejection.
      var artId = "00000000-0000-7000-8000-0000000000aa";
      var encodedArt =
          SearchQuery.encodeArtifactCursor(
              new SearchQuery.ArtifactCursor(-123456L, 1700000L, artId));
      var decodedArt = SearchQuery.decodeArtifactCursor(encodedArt);
      assertEquals(-123456L, decodedArt.rankKey());
      assertEquals(1700000L, decodedArt.updatedAtMillis());
      assertEquals(artId, decodedArt.artifactId());
      assertThrows(
          IllegalArgumentException.class, () -> SearchQuery.decodeArtifactCursor("not-valid"));
      assertThrows(
          IllegalArgumentException.class, () -> SearchQuery.decodeArtifactCursor(encodedArt + "A"));

      // EXPLAIN QUERY PLAN: author LEFT JOINs and artifact visibility subqueries use indexed PK
      // lookups (zero table scans on fdes, routines, artifacts, channels, channel_members,
      // threads).
      var msgPlan =
          String.join(
              "\n",
              db.query(
                  "EXPLAIN QUERY PLAN "
                      + SearchStore.MESSAGES_BASE_QUERY_SQL
                      + " ORDER BY hits.rank_key ASC, m.at DESC, m.thread_id DESC, m.seq DESC"
                      + " LIMIT 21",
                  row -> row.text(3),
                  "\"northwind\"*",
                  bob));
      assertFalse(msgPlan.contains("SCAN f "), msgPlan);
      assertFalse(msgPlan.contains("SCAN r "), msgPlan);
      assertFalse(msgPlan.contains("SCAN m "), msgPlan);
      assertFalse(msgPlan.contains("AUTOMATIC"), msgPlan);

      var artPlan =
          String.join(
              "\n",
              db.query(
                  "EXPLAIN QUERY PLAN "
                      + SearchArtifacts.BASE_QUERY_SQL
                      + " ORDER BY hits.rank_key ASC, a.updated_at DESC, a.id DESC LIMIT 21",
                  row -> row.text(3),
                  "\"northwind\"*",
                  bob));
      assertFalse(artPlan.contains("SCAN a "), artPlan);
      assertFalse(artPlan.contains("SCAN fm"), artPlan);
      assertFalse(artPlan.contains("SCAN c "), artPlan);
      assertFalse(artPlan.contains("SCAN acm"), artPlan);
      assertFalse(artPlan.contains("SCAN cm"), artPlan);
      assertFalse(artPlan.contains("SCAN cc"), artPlan);
      assertFalse(artPlan.contains("SCAN t "), artPlan);
      assertFalse(artPlan.contains("SCAN tc"), artPlan);
      assertFalse(artPlan.contains("SCAN tm"), artPlan);
      assertFalse(artPlan.contains("SCAN p "), artPlan);
      assertFalse(artPlan.contains("AUTOMATIC"), artPlan);
    }
  }

  @Test
  @SuppressWarnings("unchecked")
  void activeFilterRunningPagingAndCountsChangedWorkEndToEndInCore() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var events = new ArrayList<StreamLog.Event>();
      var log = new StreamLog(db, (event, audience) -> events.add(event));
      var clock = new AtomicReference<>(NOW);
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada", null, "admin").id();
      var bob = fdes.add("bob", "Bob", null, "member").id();
      var channels = new ChannelStore(db, log);
      var threads = new ThreadStore(db, log);
      var messages = new ThreadMessages(db, log);
      var tasks = new TaskStore(db, log, clock::get);
      var computers = new ComputerStore(db, log, clock::get);
      var turns = new TurnStore(db, log);
      var chats = new ChatStore(db);

      var ch = channels.createChannel(ada, "ch-k5", "ops").value().id();
      channels.addMember(ada, ch, bob);

      // Quiet read thread (not active).
      var quiet =
          threads
              .createThread(
                  ada, ch, "th-quiet", "Quiet", "Done.", ThreadStore.Visibility.CHANNEL, List.of())
              .value()
              .id();
      // Unread thread (active for bob).
      var unread =
          threads
              .createThread(
                  ada,
                  ch,
                  "th-unread",
                  "Unread",
                  "New post.",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      // Task needing bob (active for bob even after reading).
      var needsBob =
          threads
              .createThread(
                  ada,
                  ch,
                  "th-needs",
                  "Needs Bob",
                  "Review.",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value()
              .id();
      // Open turn thread (active for both).
      var working =
          threads
              .createThread(
                  ada, ch, "th-work", "Working", "Go.", ThreadStore.Visibility.CHANNEL, List.of())
              .value()
              .id();
      db.execute(
          "INSERT INTO thread_agents (thread_id, agent, handed, joined_at) VALUES (?1, 'claude-code', 0, 1)",
          working);
      db.execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", working);
      chats.open(
          new ChatStore.Chat(
              "sess-work",
              ada,
              "acme",
              "main",
              "claude-code",
              "default",
              false,
              null,
              false,
              false,
              0L,
              NOW,
              null,
              working));

      // Mark quiet, needsBob, and working read for bob; leave unread unread for bob!
      channels.readThread(bob, quiet, 1L);
      channels.readThread(bob, needsBob, 1L);
      channels.readThread(bob, working, 1L);

      events.clear();
      // Put task accountable=ada, needs=bob -> ada gets counts.changed(running=0, tasks_open=1)!
      tasks.put(ada, needsBob, new TaskStore.Change(null, ada, bob, null, null, null));
      var adaTaskCounts = lastCountsFor(events, ada);
      assertEquals(0L, ((Number) adaTaskCounts.get("running")).longValue());
      assertEquals(1L, ((Number) adaTaskCounts.get("tasks_open")).longValue());

      // Bob claims task (claimant != accountable) -> bob gets counts.changed(running=0,
      // tasks_open=1)!
      events.clear();
      var claimed = tasks.claim(bob, needsBob, "cl-bob", false, TaskStore.Claimer.PERSON);
      var bobClaimCounts = lastCountsFor(events, bob);
      assertEquals(1L, ((Number) bobClaimCounts.get("tasks_open")).longValue());

      // Claim turn on working -> both ada and bob get counts.changed(running=1)!
      events.clear();
      assertTrue(turns.claim(working, "claude-code", "sess-work", 0L, 1L).isPresent());
      assertEquals(1L, ((Number) lastCountsFor(events, ada).get("running")).longValue());
      assertEquals(1L, ((Number) lastCountsFor(events, bob).get("running")).longValue());

      // Active filter for bob returns [working, needsBob, unread] (NOT quiet), paged cleanly!
      var activePage1 = ActiveChannelThreads.activeThreads(db, log, bob, ch, null, 2).value();
      assertEquals(2, activePage1.threads().size());
      assertTrue(activePage1.nextToken().isPresent());
      var activePage2 =
          ActiveChannelThreads.activeThreads(db, log, bob, ch, activePage1.nextToken().get(), 2)
              .value();
      assertEquals(1, activePage2.threads().size());
      assertTrue(activePage2.nextToken().isEmpty());
      var activeIds = new ArrayList<String>();
      activePage1.threads().forEach(t -> activeIds.add(t.id()));
      activePage2.threads().forEach(t -> activeIds.add(t.id()));
      assertEquals(3, activeIds.size());
      assertTrue(activeIds.containsAll(List.of(working, needsBob, unread)));
      assertFalse(activeIds.contains(quiet));

      // Start computer on quiet for ada -> ada gets counts.changed(running=2), runningPage pages 2
      // rows!
      db.execute(
          "INSERT INTO default_template (id, project, template_current) VALUES (1, 'acme', 'v1')");
      events.clear();
      computers.begin(ada, quiet, List.of("ws-1"), 4, true);
      assertEquals(2L, ((Number) lastCountsFor(events, ada).get("running")).longValue());

      var runPage1 = ActiveChannelThreads.runningPage(threads, ada, null, 1).value();
      assertEquals(1, runPage1.threads().size());
      assertTrue(runPage1.nextToken().isPresent());
      var runPage2 =
          ActiveChannelThreads.runningPage(threads, ada, runPage1.nextToken().get(), 1).value();
      assertEquals(1, runPage2.threads().size());
      assertTrue(runPage2.nextToken().isEmpty());
      assertFalse(runPage1.threads().getFirst().id().equals(runPage2.threads().getFirst().id()));

      // Release bob's claim -> bob tasks_open drops to 0.
      events.clear();
      tasks.release(bob, needsBob, claimed.token());
      assertEquals(0L, ((Number) lastCountsFor(events, bob).get("tasks_open")).longValue());

      // Fail ada's starting computer -> ada running drops to 1.
      events.clear();
      var job = computers.job(quiet).orElseThrow();
      computers.failed(quiet, job.attempt(), "boom", null);
      assertEquals(1L, ((Number) lastCountsFor(events, ada).get("running")).longValue());

      // MAJOR #3: Restricted thread owner with running computer re-added to participants gets
      // counts.changed!
      var restrictedComp =
          threads
              .createThread(
                  bob,
                  ch,
                  "th-res-comp",
                  "Private box",
                  "Start.",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of())
              .value()
              .id();
      threads.addParticipant(bob, restrictedComp, ada);
      computers.begin(bob, restrictedComp, List.of("ws-bob"), 4, true);
      channels.removeMember(ada, ch, bob);
      channels.addMember(ada, ch, bob);
      events.clear();
      threads.addParticipant(ada, restrictedComp, bob);
      assertEquals(2L, ((Number) lastCountsFor(events, bob).get("running")).longValue());

      // MINOR #6: Removed non-participant who was accountable on a restricted task gets NO
      // spurious counts.changed when the task is closed.
      var resTask =
          threads
              .createThread(
                  ada,
                  ch,
                  "th-res-task",
                  "Private task",
                  "Track.",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of())
              .value()
              .id();
      threads.addParticipant(ada, resTask, bob);
      tasks.put(ada, resTask, new TaskStore.Change(null, bob, null, null, null, null));
      threads.removeParticipant(ada, resTask, bob);
      events.clear();
      tasks.remove(ada, resTask);
      assertTrue(
          events.stream()
              .noneMatch(
                  e -> e.type() == StreamLog.EventType.COUNTS_CHANGED && bob.equals(e.personId())),
          "removed non-participant must not receive spurious counts.changed");

      // MAJOR #4: RoutineDeskThread.syncMetadataInTx owner change emits counts.changed when a
      // running computer changes owner!
      var deskThread =
          threads
              .createThread(
                  ada, ch, "th-desk", "Desk", "Init.", ThreadStore.Visibility.CHANNEL, List.of())
              .value()
              .id();
      computers.begin(ada, deskThread, List.of("ws-desk"), 4, true);
      events.clear();
      db.streamListener((event, audience) -> events.add(event));
      db.transaction(
          () -> {
            RoutineDeskThread.syncMetadataInTx(db, deskThread, "Desk 2", bob, NOW.plusSeconds(1));
            return null;
          });
      assertEquals(1L, ((Number) lastCountsFor(events, ada).get("running")).longValue());
      assertEquals(3L, ((Number) lastCountsFor(events, bob).get("running")).longValue());
    }
  }

  @Test
  void searchKnowledgeEnforcesVisibilityPaginationChannelFilterAndQueryPlan() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var streamLog = new StreamLog(db, StreamLog.Listener.NONE);
      var fdes = new FdeStore(db);
      var channels = new ChannelStore(db, streamLog);
      var blobs = new BlobStore(db);
      var knowledge = new KnowledgeStore(db, blobs, streamLog, () -> NOW);

      var ada = fdes.add("ada", "Ada", "ada@standardapplied.com", "admin").id();
      var bob = fdes.add("bob", "Bob", "bob@standardapplied.com", "member").id();
      var sales = channels.createChannel(ada, "ch-sales", "sales").value().id();
      channels.addMember(ada, sales, bob);
      var secret = channels.createChannel(ada, "ch-secret", "secret").value().id();

      knowledge.write(
          new KnowledgeTypes.WriteRequest(
              KnowledgePath.Scope.COMPANY,
              "",
              "",
              "policies/billing.md",
              0,
              "Annual billing for Aurora customers.\n",
              null,
              null,
              "company",
              null,
              ada,
              true,
              false));
      knowledge.write(
          new KnowledgeTypes.WriteRequest(
              KnowledgePath.Scope.CHANNEL,
              sales,
              "",
              "deals/aurora.md",
              0,
              "Aurora enterprise contract notes.\n",
              null,
              null,
              "sales",
              null,
              bob,
              false,
              false));
      knowledge.write(
          new KnowledgeTypes.WriteRequest(
              KnowledgePath.Scope.CHANNEL,
              secret,
              "",
              "board/aurora.md",
              0,
              "Aurora executive strategy.\n",
              null,
              null,
              "secret",
              null,
              ada,
              true,
              false));
      knowledge.write(
          new KnowledgeTypes.WriteRequest(
              KnowledgePath.Scope.PERSON,
              "",
              ada,
              "private-aurora.md",
              0,
              "Ada private Aurora scratchpad.\n",
              null,
              null,
              "ada",
              null,
              ada,
              true,
              false));
      var deleted =
          knowledge.write(
              new KnowledgeTypes.WriteRequest(
                  KnowledgePath.Scope.COMPANY,
                  "",
                  "",
                  "old-aurora.md",
                  0,
                  "Deleted Aurora doc.\n",
                  null,
                  null,
                  "del",
                  null,
                  ada,
                  true,
                  false));
      knowledge.softDelete(deleted.file().id(), null, ada, true);

      // Bob sees company + sales ONLY (never secret channel, Ada's person scope, or trashed).
      var bobAll =
          SearchStore.search(db, streamLog, bob, "Aurora", SearchStore.Scope.ALL, null, 20, null)
              .value();
      assertEquals(2, bobAll.knowledge().size());
      assertFalse(bobAll.more().knowledge());
      var bobPaths = bobAll.knowledge().stream().map(SearchStore.KnowledgeHit::path).toList();
      assertTrue(bobPaths.contains("policies/billing.md"));
      assertTrue(bobPaths.contains("deals/aurora.md"));

      // Channel-filtered search returns strictly channel-scoped files in that channel.
      var salesOnly =
          SearchStore.search(
                  db, streamLog, bob, "Aurora", SearchStore.Scope.KNOWLEDGE, sales, 20, null)
              .value();
      assertEquals(1, salesOnly.knowledge().size());
      assertEquals("deals/aurora.md", salesOnly.knowledge().getFirst().path());
      assertEquals(sales, salesOnly.knowledge().getFirst().channelId());
      assertEquals("sales", salesOnly.knowledge().getFirst().channelName());
      assertFalse(salesOnly.knowledge().getFirst().matches().isEmpty());

      // Keyset paging with scope=knowledge and limit=1 across Ada's 4 visible files.
      var seen = new ArrayList<String>();
      String cursor = null;
      for (var pageNum = 0; pageNum < 10; pageNum++) {
        var page =
            SearchStore.search(
                    db, streamLog, ada, "Aurora", SearchStore.Scope.KNOWLEDGE, null, 1, cursor)
                .value();
        assertEquals(1, page.knowledge().size());
        seen.add(page.knowledge().getFirst().id());
        if (page.next().isEmpty()) {
          assertFalse(page.more().knowledge());
          break;
        }
        assertTrue(page.more().knowledge());
        cursor = page.next().get();
      }
      assertEquals(4, seen.size());
      assertEquals(4, java.util.Set.copyOf(seen).size());

      // Invalid knowledge cursors rejected cleanly (malformed, wrong prefix, bad id, uppercase
      // UUID,
      // negative timestamp, cross-scope token).
      for (var badCursor :
          List.of(
              "not-valid",
              java.util.Base64.getUrlEncoder()
                  .withoutPadding()
                  .encodeToString("s3.1.1.00000000-0000-7000-8000-000000000001".getBytes()),
              java.util.Base64.getUrlEncoder().withoutPadding().encodeToString("s4.1.1".getBytes()),
              java.util.Base64.getUrlEncoder()
                  .withoutPadding()
                  .encodeToString("s4.1.1.bad_00000000-0000-7000-8000-000000000001".getBytes()),
              java.util.Base64.getUrlEncoder()
                  .withoutPadding()
                  .encodeToString("s4.1.-1.knw_00000000-0000-7000-8000-000000000001".getBytes()),
              java.util.Base64.getUrlEncoder()
                  .withoutPadding()
                  .encodeToString("s4.1.1.knw_00000000-0000-7000-8000-00000000000A".getBytes()))) {
        assertThrows(
            IllegalArgumentException.class,
            () ->
                SearchStore.search(
                    db,
                    streamLog,
                    ada,
                    "Aurora",
                    SearchStore.Scope.KNOWLEDGE,
                    null,
                    10,
                    badCursor));
      }

      // Left-member and archived-channel exclusion in knowledge search.
      db.execute(
          "UPDATE channel_members SET left_at = ?1 WHERE channel_id = ?2 AND member_id = ?3",
          NOW.toEpochMilli(),
          sales,
          bob);
      var bobAfterLeave =
          SearchStore.search(
                  db, streamLog, bob, "Aurora", SearchStore.Scope.KNOWLEDGE, null, 20, null)
              .value();
      assertEquals(1, bobAfterLeave.knowledge().size());
      assertEquals("policies/billing.md", bobAfterLeave.knowledge().getFirst().path());

      db.execute("UPDATE channels SET archived_at = ?1 WHERE id = ?2", NOW.toEpochMilli(), secret);
      var adaAfterArchive =
          SearchStore.search(
                  db, streamLog, ada, "Aurora", SearchStore.Scope.KNOWLEDGE, null, 20, null)
              .value();
      assertTrue(
          adaAfterArchive.knowledge().stream().noneMatch(h -> "board/aurora.md".equals(h.path())));

      // Non-vacuous EXPLAIN QUERY PLAN: verify zero base-table SCAN on aliased tables or AUTOMATIC.
      var plan =
          db.query(
              "EXPLAIN QUERY PLAN "
                  + SearchKnowledge.BASE_QUERY_SQL
                  + " ORDER BY hits.rank_key ASC, kf.updated_at DESC, kf.id DESC LIMIT ?3",
              r -> r.text(3),
              "\"aurora\"*",
              bob,
              20);
      assertTrue(
          plan.stream()
              .noneMatch(
                  line ->
                      line.contains("SCAN kf")
                          || line.contains("SCAN fm")
                          || line.contains("SCAN cm")
                          || line.contains("SCAN cc")
                          || line.contains("SCAN c ")
                          || line.contains("SCAN fu")
                          || line.contains("AUTOMATIC")),
          "Unexpected base-table scan or automatic index in SearchKnowledge: " + plan);
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> lastCountsFor(List<StreamLog.Event> events, String personId) {
    for (var i = events.size() - 1; i >= 0; i--) {
      var ev = events.get(i);
      if (ev.type() == StreamLog.EventType.COUNTS_CHANGED && personId.equals(ev.personId())) {
        return (Map<String, Object>) YamlUtil.parseMap(ev.payload()).get("object");
      }
    }
    throw new AssertionError("No counts.changed event found for " + personId);
  }
}
