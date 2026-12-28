/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class KnowledgeStoreTest {

  private Sqlite db;
  private BlobStore blobs;
  private StreamLog streamLog;
  private KnowledgeStore store;
  private final List<StreamLog.Event> emitted = new ArrayList<>();
  private final AtomicReference<Instant> clock =
      new AtomicReference<>(Instant.parse("2026-12-26T10:00:00Z"));
  private String adaId;
  private String bobId;
  private String salesChannel;
  private String secretChannel;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    blobs = new BlobStore(db);
    streamLog = new StreamLog(db, (event, audience) -> emitted.add(event));
    store = new KnowledgeStore(db, blobs, streamLog, clock::get);

    var fdes = new FdeStore(db);
    adaId = fdes.add("ada", "Ada Lovelace", "ada@example.com", "admin").id();
    bobId = fdes.add("bob", "Bob Builder", "bob@example.com", "member").id();
    var channels = new ChannelStore(db, streamLog);
    salesChannel = channels.createChannel(adaId, "ch-sales", "sales").value().id();
    channels.addMember(adaId, salesChannel, bobId);
    secretChannel = channels.createChannel(adaId, "ch-secret", "secret").value().id();
    emitted.clear();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void pathValidationGlobAndReservedProtectedClassificationWorkCorrectly() {
    assertEquals("notes/acme.md", KnowledgePath.validatePath("notes/acme.md"));
    assertEquals("AGENTS.md", KnowledgePath.validatePath("AGENTS.md"));
    assertThrows(IllegalArgumentException.class, () -> KnowledgePath.validatePath("/etc/passwd"));
    assertThrows(IllegalArgumentException.class, () -> KnowledgePath.validatePath("../secret.md"));
    assertThrows(IllegalArgumentException.class, () -> KnowledgePath.validatePath("a/b.exe"));
    assertThrows(
        IllegalArgumentException.class, () -> KnowledgePath.validatePath(".git/config.txt"));
    // Reject Unicode bidi override spoofing characters.
    assertThrows(
        IllegalArgumentException.class, () -> KnowledgePath.validatePath("notes/\u202Edm.txt"));

    assertTrue(KnowledgePath.isReservedProtected("AGENTS.md"));
    assertTrue(KnowledgePath.isReservedProtected("sub/CLAUDE.md"));
    assertTrue(KnowledgePath.isReservedProtected("policies/refunds.md"));
    assertTrue(KnowledgePath.isReservedProtected(".sail/config.yaml"));
    assertFalse(KnowledgePath.isReservedProtected("notes/decisions.md"));

    assertTrue(KnowledgePath.matchesGlob("customers/acme.md", "*.md"));
    assertTrue(KnowledgePath.matchesGlob("customers/acme/notes.md", "customers/**/*.md"));
    assertFalse(KnowledgePath.matchesGlob("customers/acme.csv", "*.md"));
  }

  @Test
  void crudCasSurgicalEditAtomicAppendHistoryTrashAndBlobGcProtectionWork() {
    // Create company file
    var created =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "handbook.md",
                0,
                "# Handbook\n\nRule 1: Be kind.\n",
                null,
                null,
                "Initial handbook",
                null,
                adaId,
                true,
                false));
    assertTrue(created.created());
    assertEquals(1, created.file().revision());
    assertEquals("Ada Lovelace", created.file().createdByName());
    assertFalse(created.file().effectiveProtected());
    assertEquals(1, emitted.size());
    assertEquals(StreamLog.EventType.KNOWLEDGE_CHANGED, emitted.getFirst().type());

    // Duplicate create with expectedRevision = 0 -> RevisionConflictException
    var dup =
        assertThrows(
            KnowledgeTypes.RevisionConflictException.class,
            () ->
                store.write(
                    new KnowledgeTypes.WriteRequest(
                        KnowledgePath.Scope.COMPANY,
                        "",
                        "",
                        "handbook.md",
                        0,
                        "dup",
                        null,
                        null,
                        "",
                        null,
                        bobId,
                        false,
                        false)));
    assertEquals(1, dup.currentRevision());

    // Surgical edit at rev 1 -> rev 2
    clock.set(clock.get().plus(Duration.ofMinutes(1)));
    var edited =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "handbook.md",
                1,
                null,
                "Rule 1: Be kind.",
                "Rule 1: Be kind and fast.",
                "Update rule 1",
                null,
                bobId,
                false,
                false));
    assertFalse(edited.created());
    assertEquals(2, edited.file().revision());
    assertEquals("Bob Builder", edited.file().updatedByName());

    // Stale edit at rev 1 -> 409 conflict with rev 2 metadata
    var stale =
        assertThrows(
            KnowledgeTypes.RevisionConflictException.class,
            () ->
                store.write(
                    new KnowledgeTypes.WriteRequest(
                        KnowledgePath.Scope.COMPANY,
                        "",
                        "",
                        "handbook.md",
                        1,
                        "overwrite",
                        null,
                        null,
                        "",
                        null,
                        adaId,
                        true,
                        false)));
    assertEquals(2, stale.currentRevision());
    assertEquals(bobId, stale.updatedBy());

    // Admin marks file protected -> bumps revision to 3, and non-admin in-tx write/delete/restore
    // are atomically refused!
    var locked = store.updateMeta(created.file().id(), null, true, 2, adaId, true);
    assertEquals(3, locked.file().revision());
    assertTrue(locked.file().effectiveProtected());
    assertThrows(
        MessagingRefusedException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "handbook.md",
                    3,
                    "sneak",
                    null,
                    null,
                    "",
                    null,
                    bobId,
                    false,
                    false)));
    assertThrows(
        MessagingRefusedException.class,
        () -> store.softDelete(created.file().id(), null, bobId, false));

    // Revision history + blob GC retains ALL revision blobs!
    var revs = store.revisions(created.file().id());
    assertEquals(3, revs.size());
    assertEquals(3, revs.get(0).revision());
    assertEquals(1, revs.get(2).revision());
    assertEquals(0L, blobs.collectUnreferenced());
    assertEquals(
        "# Handbook\n\nRule 1: Be kind.\n",
        store.readRevisionContent(created.file().id(), 1).orElseThrow());

    // Restore historical revision 1 -> creates revision 4 with rev 1 content
    var reverted = store.restore(created.file().id(), 1, adaId, true);
    assertEquals(4, reverted.file().revision());
    var readBack =
        store
            .readById(
                KnowledgeTypes.AccessContext.forPerson(bobId),
                created.file().id(),
                1,
                50,
                KnowledgeTextOps.MAX_READ_CHARS,
                false)
            .orElseThrow();
    assertTrue(readBack.content().contains("Rule 1: Be kind."));

    // Atomic CSV append with RFC-4180 multiline quoted cells + intra-batch dedup on create
    var csv1 =
        store.append(
            new KnowledgeTypes.AppendRequest(
                KnowledgePath.Scope.CHANNEL,
                salesChannel,
                "",
                "leads.csv",
                null,
                List.of(
                    List.of("id", "company", "notes"),
                    List.of("L1", "Acme", "Line A\nLine B"),
                    List.of("L1", "Acme", "Intra-batch duplicate")),
                "id",
                true,
                "Seed leads",
                adaId,
                true));
    assertTrue(csv1.created());
    assertEquals(2, csv1.appendedLines());
    assertEquals(1, csv1.skippedDuplicates());

    // Subsequent append via raw CSV text also validates columns and deduplicates across multiline
    // rows!
    var csv2 =
        store.append(
            new KnowledgeTypes.AppendRequest(
                KnowledgePath.Scope.CHANNEL,
                salesChannel,
                "",
                "leads.csv",
                "L1,Acme,Dup\nL2,Globex,\"Quoted, cell\"\n",
                null,
                "id",
                false,
                "Add Globex",
                bobId,
                false));
    assertEquals(1, csv2.appendedLines());
    assertEquals(1, csv2.skippedDuplicates());
    assertEquals(2, csv2.file().revision());

    // Malformed CSV (unclosed quote / trailing garbage / both text & rows) rejected cleanly.
    assertThrows(
        IllegalArgumentException.class,
        () -> KnowledgeAppendOps.append("leads.csv", "", "\"unclosed", null, null));
    assertThrows(
        IllegalArgumentException.class,
        () -> KnowledgeAppendOps.append("leads.csv", "", "\"ok\"garbage", null, null));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            KnowledgeAppendOps.append("leads.csv", "", "a,b\n", List.of(List.of("a", "b")), null));

    // Strict JSONL validation rejects YAML barewords, arrays, scalars, and trailing tokens.
    assertThrows(
        IllegalArgumentException.class,
        () -> KnowledgeAppendOps.append("events.jsonl", "", "foo: bar\n", null, null));
    assertThrows(
        IllegalArgumentException.class,
        () -> KnowledgeAppendOps.append("events.jsonl", "", "[1, 2, 3]\n", null, null));
    assertThrows(
        IllegalArgumentException.class,
        () -> KnowledgeAppendOps.append("events.jsonl", "", "42\n", null, null));
    assertThrows(
        IllegalArgumentException.class,
        () -> KnowledgeAppendOps.append("events.jsonl", "", "{\"a\":1} trailing\n", null, null));
    var jsonlOk =
        KnowledgeAppendOps.append(
            "events.jsonl", "", "{\"id\":1,\"ok\":true,\"tags\":[\"x\"]}\n", null, null);
    assertEquals(1, jsonlOk.appendedLines());

    // Soft-delete hides from active list & FTS, restore brings back
    var deleted = store.softDelete(created.file().id(), null, adaId, true);
    assertNotNull(deleted.file().deletedAt());
    assertTrue(
        store
            .list(
                KnowledgeTypes.AccessContext.forPerson(adaId),
                new KnowledgeTypes.ListFilter(
                    KnowledgePath.Scope.COMPANY, "", "", "", "Handbook", false, 20, null))
            .files()
            .isEmpty());
    // Combining include_deleted=true with q is rejected (not silently ignored).
    assertThrows(
        IllegalArgumentException.class,
        () ->
            store.list(
                KnowledgeTypes.AccessContext.forPerson(adaId),
                new KnowledgeTypes.ListFilter(
                    KnowledgePath.Scope.COMPANY, "", "", "", "Handbook", true, 20, null)));
    var trashed =
        store.list(
            KnowledgeTypes.AccessContext.forPerson(adaId),
            new KnowledgeTypes.ListFilter(
                KnowledgePath.Scope.COMPANY, "", "", "", "", true, 20, null));
    assertEquals(1, trashed.files().size());

    var restored = store.restore(created.file().id(), null, adaId, true);
    assertEquals(null, restored.file().deletedAt());
    assertEquals(
        1,
        store
            .list(
                KnowledgeTypes.AccessContext.forPerson(bobId),
                new KnowledgeTypes.ListFilter(
                    KnowledgePath.Scope.COMPANY, "", "", "", "Handbook", false, 20, null))
            .files()
            .size());
  }

  @Test
  void scopeIsolationGrepQueryPlansShortQueriesAndVacuumIntoFtsIntegrity(@TempDir Path tempDir) {
    var f1 =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "policies/refunds.md",
                0,
                "All refunds require manager sign-off.\n",
                null,
                null,
                "",
                null,
                adaId,
                true,
                false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.CHANNEL,
            salesChannel,
            "",
            "notes/acme.md",
            0,
            "Acme wants SSO before rollout.\nTarget date: 2026-12-30.\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.CHANNEL,
            secretChannel,
            "",
            "notes/secret.md",
            0,
            "Secret SSO acquisition deal.\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.PERSON,
            "",
            adaId,
            "preferences.md",
            0,
            "Ada private SSO reminder.\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));

    // Single-char and punctuation-only FTS queries return empty safely (no NPE).
    assertTrue(
        store
            .list(
                KnowledgeTypes.AccessContext.forPerson(bobId),
                new KnowledgeTypes.ListFilter(null, "", "", "", "a", false, 20, null))
            .files()
            .isEmpty());
    assertTrue(
        store
            .list(
                KnowledgeTypes.AccessContext.forPerson(bobId),
                new KnowledgeTypes.ListFilter(null, "", "", "", "!!!", false, 20, null))
            .files()
            .isEmpty());

    // Bob sees company + salesChannel, NEVER secretChannel or Ada's person scope.
    var bobGrep =
        store.grep(
            KnowledgeTypes.AccessContext.forPerson(bobId),
            new KnowledgeTypes.GrepRequest("SSO", null, "", "", false, 1, 20));
    assertEquals(1, bobGrep.matches().size());
    assertEquals("notes/acme.md", bobGrep.matches().getFirst().path());
    assertEquals(List.of("Target date: 2026-12-30."), bobGrep.matches().getFirst().after());

    // Company agent restricted to salesChannel sees company + salesChannel ONLY (never Ada's person
    // scope or secretChannel, even though Ada is the actingPersonId!).
    var companyAgentCtx = KnowledgeTypes.AccessContext.forCompanyAgent(adaId, Set.of(salesChannel));
    var agentGrep =
        store.grep(
            companyAgentCtx, new KnowledgeTypes.GrepRequest("SSO", null, "", "", false, 0, 20));
    assertEquals(1, agentGrep.matches().size());
    assertEquals("notes/acme.md", agentGrep.matches().getFirst().path());
    assertTrue(
        store
            .list(
                companyAgentCtx,
                new KnowledgeTypes.ListFilter(
                    KnowledgePath.Scope.PERSON, "", "", "", "", false, 20, null))
            .files()
            .isEmpty());

    // Pathological backtracking regex aborts cleanly via budget without throwing or hanging.
    var evilBudget = new java.util.concurrent.atomic.AtomicInteger(100);
    var evilPattern = KnowledgeGrepOps.compilePattern("^(a|aa)+b", true);
    KnowledgeGrepOps.grepLines("a".repeat(30) + "c", "^(a|aa)+b", evilPattern, 0, 10, evilBudget);
    assertTrue(
        evilBudget.get() <= 0,
        "Regex budget must be exhausted cleanly on backtracking, remaining=" + evilBudget.get());

    // Verify FTS and per-scope query plans use indexes/PK lookups with zero base-table SCAN.
    var ftsPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT kf.id
            FROM knowledge_fts f
            JOIN knowledge_fts_map fm ON fm.fts_rowid = f.rowid
            JOIN knowledge_files kf ON kf.id = fm.file_id
            WHERE knowledge_fts MATCH 'sso*' AND kf.deleted_at IS NULL""",
            r -> r.text(3));
    assertTrue(
        ftsPlan.stream().noneMatch(p -> p.contains("SCAN knowledge_files")),
        "Unexpected table scan in FTS query: " + ftsPlan);

    var companyPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT kf.id FROM knowledge_files kf
            WHERE kf.scope = 'company' AND kf.channel_id = '' AND kf.deleted_at IS NULL
            ORDER BY kf.path ASC, kf.id ASC LIMIT 50""",
            r -> r.text(3));
    assertTrue(
        companyPlan.stream()
            .noneMatch(p -> p.contains("SCAN knowledge_files") || p.contains("TEMP B-TREE")),
        "Unexpected scan/temp-sort in company list: " + companyPlan);

    var personPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT kf.id FROM knowledge_files kf
            WHERE kf.scope = 'person' AND kf.owner_id = ?1 AND kf.deleted_at IS NULL
            ORDER BY kf.path ASC, kf.id ASC LIMIT 50""",
            r -> r.text(3),
            adaId);
    assertTrue(
        personPlan.stream()
            .noneMatch(p -> p.contains("SCAN knowledge_files") || p.contains("TEMP B-TREE")),
        "Unexpected scan/temp-sort in person list: " + personPlan);

    // VACUUM INTO safety (B2): delete an earlier row to force implicit rowid renumbering, then
    // VACUUM INTO a file DB and confirm FTS5 search still maps strictly to the right scope & file!
    store.softDelete(f1.file().id(), null, adaId, true);
    db.execute("DELETE FROM knowledge_files WHERE id = ?1", f1.file().id());
    var copyPath = tempDir.resolve("vacuumed.db");
    db.execute("VACUUM INTO ?", copyPath.toString());
    try (var copyDb = Sqlite.open(copyPath)) {
      var copyBlobs = new BlobStore(copyDb);
      var copyStream = new StreamLog(copyDb, (e, a) -> {});
      var copyStore = new KnowledgeStore(copyDb, copyBlobs, copyStream, clock::get);
      var bobHits =
          copyStore.list(
              KnowledgeTypes.AccessContext.forPerson(bobId),
              new KnowledgeTypes.ListFilter(null, "", "", "", "SSO", false, 20, null));
      assertEquals(1, bobHits.files().size());
      assertEquals("notes/acme.md", bobHits.files().getFirst().path());
      var adaPersonalHits =
          copyStore.list(
              KnowledgeTypes.AccessContext.forPerson(adaId),
              new KnowledgeTypes.ListFilter(
                  KnowledgePath.Scope.PERSON, "", "", "", "SSO", false, 20, null));
      assertEquals(1, adaPersonalHits.files().size());
      assertEquals("preferences.md", adaPersonalHits.files().getFirst().path());
    }
  }

  @Test
  void oneLevelTreeCountsAndRawReadPreservation() {
    var tree = new KnowledgeTree(db);
    var adaAccess = KnowledgeTypes.AccessContext.forPerson(adaId);
    var bobAccess = KnowledgeTypes.AccessContext.forPerson(bobId);

    // Populate company scope with root files, nested folders, reserved protected folder, and
    // prefix-boundary sibling ("docs-extra/x.md" must NEVER appear under prefix="docs").
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "readme.md",
            0,
            "Line 1\r\nLine 2\r\n",
            null,
            null,
            "crlf",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "zebra.md",
            0,
            "No trailing newline",
            null,
            null,
            "no-nl",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "empty.txt",
            0,
            "",
            null,
            null,
            "empty",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "policies/refunds.md",
            0,
            "Refunds\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "policies/hr/pto.md",
            0,
            "PTO\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "docs/CLAUDE.md",
            0,
            "Guide\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "docs/api/auth.md",
            0,
            "Auth\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "docs-extra/other.md",
            0,
            "Other\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    var trashed =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "docs/deleted.md",
                0,
                "gone\n",
                null,
                null,
                "",
                null,
                adaId,
                true,
                false));
    store.softDelete(trashed.file().id(), null, adaId, true);

    // Channel + secret channel + personal files for counts & visibility tests.
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.CHANNEL,
            salesChannel,
            "",
            "notes/q1.md",
            0,
            "Q1\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.CHANNEL,
            secretChannel,
            "",
            "board.md",
            0,
            "Secret\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.PERSON,
            "",
            adaId,
            "mine/todo.md",
            0,
            "Mine\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));

    // Root level of company scope with limit=2: returns all 3 folders + first 2 immediate files.
    var page1 = tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "", 2, null);
    assertEquals(3, page1.folders().size());
    assertEquals("docs", page1.folders().get(0).path());
    assertEquals(2, page1.folders().get(0).fileCount());
    assertFalse(page1.folders().get(0).isProtected());
    assertEquals("docs-extra", page1.folders().get(1).path());
    assertEquals(1, page1.folders().get(1).fileCount());
    assertEquals("policies", page1.folders().get(2).path());
    assertEquals(2, page1.folders().get(2).fileCount());
    assertTrue(page1.folders().get(2).isProtected());
    assertEquals(
        List.of("empty.txt", "readme.md"), page1.files().stream().map(f -> f.path()).toList());
    assertTrue(page1.nextCursor().isPresent());

    // Page 2 with cursor returns empty folders + remaining root file.
    var page2 =
        tree.listOneLevel(
            adaAccess, KnowledgePath.Scope.COMPANY, "", "", 2, page1.nextCursor().orElseThrow());
    assertTrue(page2.folders().isEmpty());
    assertEquals(List.of("zebra.md"), page2.files().stream().map(f -> f.path()).toList());
    assertTrue(page2.nextCursor().isEmpty());

    // Drilling into prefix="docs/" excludes "docs-extra/other.md" and trashed "docs/deleted.md".
    var docs = tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "docs/", 20, null);
    assertEquals(1, docs.folders().size());
    assertEquals("docs/api", docs.folders().getFirst().path());
    assertEquals(1, docs.folders().getFirst().fileCount());
    assertEquals(List.of("docs/CLAUDE.md"), docs.files().stream().map(f -> f.path()).toList());

    // Cross-prefix cursor returns empty cleanly.
    var badCursor =
        tree.listOneLevel(
            adaAccess,
            KnowledgePath.Scope.COMPANY,
            "",
            "docs",
            20,
            page1.nextCursor().orElseThrow());
    assertTrue(badCursor.folders().isEmpty());
    assertTrue(badCursor.files().isEmpty());

    // Visibility: Bob cannot see secretChannel; Company Agent cannot see person or secretChannel.
    assertTrue(
        tree.listOneLevel(bobAccess, KnowledgePath.Scope.CHANNEL, secretChannel, "", 20, null)
            .files()
            .isEmpty());
    var agentCtx = KnowledgeTypes.AccessContext.forCompanyAgent(adaId, Set.of(salesChannel));
    assertTrue(
        tree.listOneLevel(agentCtx, KnowledgePath.Scope.PERSON, "", "", 20, null)
            .folders()
            .isEmpty());
    assertTrue(
        tree.listOneLevel(agentCtx, KnowledgePath.Scope.CHANNEL, secretChannel, "", 20, null)
            .files()
            .isEmpty());

    // Counts across scopes (AA5).
    var adaCounts = tree.counts(adaAccess);
    assertEquals(8, adaCounts.company());
    assertEquals(1, adaCounts.person());
    assertEquals(2, adaCounts.channels().size());
    assertEquals(1, adaCounts.channels().get(salesChannel));
    assertEquals(1, adaCounts.channels().get(secretChannel));

    var bobCounts = tree.counts(bobAccess);
    assertEquals(8, bobCounts.company());
    assertEquals(0, bobCounts.person());
    assertEquals(Map.of(salesChannel, 1), bobCounts.channels());

    var agentCounts = tree.counts(agentCtx);
    assertEquals(8, agentCounts.company());
    assertEquals(0, agentCounts.person());
    assertEquals(Map.of(salesChannel, 1), agentCounts.channels());

    // Exact raw reads preserve CRLF, trailing newline, no trailing newline, and empty files (AA6).
    var crlfRaw =
        store.readByPathRaw(adaAccess, KnowledgePath.Scope.COMPANY, "", "readme.md").orElseThrow();
    assertEquals("Line 1\r\nLine 2\r\n", crlfRaw.content());
    assertTrue(crlfRaw.raw());
    assertEquals(true, crlfRaw.toWire().get("raw"));
    assertEquals(2, crlfRaw.totalLines());
    var crlfSliced =
        store
            .readByPath(adaAccess, KnowledgePath.Scope.COMPANY, "", "readme.md", 1, 100, 10_000)
            .orElseThrow();
    assertEquals("Line 1\nLine 2", crlfSliced.content());
    assertFalse(crlfSliced.raw());
    assertFalse(crlfSliced.toWire().containsKey("raw"));

    var emptyRaw =
        store.readByPathRaw(adaAccess, KnowledgePath.Scope.COMPANY, "", "empty.txt").orElseThrow();
    assertEquals("", emptyRaw.content());
    assertEquals(0, emptyRaw.endLine());
    assertEquals(0, emptyRaw.totalLines());
    assertTrue(emptyRaw.raw());

    // Verify covering index query plans for KnowledgeTree folder & counts queries (zero SCAN).
    var folderPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT substr(kf.path, 6, instr(substr(kf.path, 6), '/') - 1) AS child_dir,
                   COUNT(*) AS cnt
            FROM knowledge_files kf
            WHERE kf.scope = 'company' AND kf.channel_id = '' AND kf.deleted_at IS NULL
              AND kf.path >= 'docs/' AND kf.path < 'docs0'
              AND instr(substr(kf.path, 6), '/') > 0
            GROUP BY child_dir ORDER BY child_dir ASC LIMIT 500""",
            r -> r.text(3));
    assertTrue(
        folderPlan.stream().anyMatch(p -> p.contains("COVERING INDEX")),
        "Expected COVERING INDEX for one-level folder query: " + folderPlan);
    assertTrue(
        folderPlan.stream().noneMatch(p -> p.contains("SCAN knowledge_files")),
        "Unexpected base-table scan in folder query: " + folderPlan);

    var countsPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT COUNT(*) FROM knowledge_files
            WHERE scope = 'company' AND channel_id = '' AND deleted_at IS NULL""",
            r -> r.text(3));
    assertTrue(
        countsPlan.stream().anyMatch(p -> p.contains("COVERING INDEX")),
        "Expected COVERING INDEX for counts query: " + countsPlan);

    // Parameterized EXPLAIN QUERY PLAN checks for person counts, channel counts, and immediate
    // files (no base-table scan, no TEMP B-TREE for ORDER BY).
    var personCountsPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT COUNT(*) FROM knowledge_files
            WHERE scope = 'person' AND owner_id = ?1 AND deleted_at IS NULL""",
            r -> r.text(3),
            adaId);
    assertTrue(
        personCountsPlan.stream().anyMatch(p -> p.contains("COVERING INDEX")),
        "Expected COVERING INDEX for person counts: " + personCountsPlan);

    var channelCountsPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT kf.channel_id, COUNT(*) FROM knowledge_files kf
            WHERE kf.scope = 'channel' AND kf.deleted_at IS NULL
              AND kf.channel_id IN (
                SELECT cm.channel_id FROM channel_members cm
                JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL
                WHERE cm.member_id = ?1 AND cm.left_at IS NULL)
            GROUP BY kf.channel_id ORDER BY kf.channel_id ASC""",
            r -> r.text(3),
            adaId);
    assertTrue(
        channelCountsPlan.stream().noneMatch(p -> p.contains("SCAN knowledge_files")),
        "Unexpected base-table scan in channel counts: " + channelCountsPlan);

    var filesPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT kf.id FROM knowledge_files kf
            WHERE kf.scope = 'company' AND kf.channel_id = '' AND kf.deleted_at IS NULL
              AND kf.path >= ?1 AND kf.path < ?2
              AND instr(substr(kf.path, ?3), '/') = 0
            ORDER BY kf.path ASC, kf.id ASC LIMIT 51""",
            r -> r.text(3),
            "docs/",
            "docs0",
            6);
    assertTrue(
        filesPlan.stream()
            .noneMatch(p -> p.contains("SCAN knowledge_files") || p.contains("TEMP B-TREE")),
        "Unexpected scan/temp-sort in immediate files query: " + filesPlan);

    // Non-BMP emoji folder prefix regression (UTF-16 length vs SQLite Unicode code point offset).
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "\uD83D\uDCC1/a/x.md",
            0,
            "x\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "\uD83D\uDCC1/sub/deep.md",
            0,
            "deep\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "\uD83D\uDCC1\uD83D\uDCC1/a/bc.md",
            0,
            "bc\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "\uD83D\uDCC1\uD83D\uDCC1/root.md",
            0,
            "root\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));

    var emojiOne =
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "\uD83D\uDCC1", 20, null);
    assertEquals(
        List.of("\uD83D\uDCC1/a", "\uD83D\uDCC1/sub"),
        emojiOne.folders().stream().map(KnowledgeTypes.FolderSummary::path).toList());
    assertTrue(emojiOne.files().isEmpty());

    var emojiTwo =
        tree.listOneLevel(
            adaAccess, KnowledgePath.Scope.COMPANY, "", "\uD83D\uDCC1\uD83D\uDCC1", 20, null);
    assertEquals(
        List.of("\uD83D\uDCC1\uD83D\uDCC1/a"),
        emojiTwo.folders().stream().map(KnowledgeTypes.FolderSummary::path).toList());
    assertEquals(
        List.of("\uD83D\uDCC1\uD83D\uDCC1/root.md"),
        emojiTwo.files().stream().map(KnowledgeTypes.KnowledgeFile::path).toList());

    // Reserved protected directory (.sail/ and nested docs/.sail/) + foldersTruncated flag.
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            ".sail/rules.md",
            0,
            "rules\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "docs/.sail/local.md",
            0,
            "local\n",
            null,
            null,
            "",
            null,
            adaId,
            true,
            false));
    var docsProtected =
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "docs", 20, null);
    var sailSub =
        docsProtected.folders().stream()
            .filter(f -> f.path().equals("docs/.sail"))
            .findFirst()
            .orElseThrow();
    assertTrue(sailSub.isProtected());

    var truncatedFolders =
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "", 20, null, 2);
    assertEquals(2, truncatedFolders.folders().size());
    assertTrue(truncatedFolders.foldersTruncated());
    assertEquals(Boolean.TRUE, truncatedFolders.toWire().get("folders_truncated"));

    // Archived channel and left-member exclusion in listOneLevel & counts.
    db.execute(
        "UPDATE channel_members SET left_at = ?1 WHERE channel_id = ?2 AND member_id = ?3",
        clock.get().toEpochMilli(),
        salesChannel,
        bobId);
    assertTrue(
        tree.listOneLevel(bobAccess, KnowledgePath.Scope.CHANNEL, salesChannel, "", 20, null)
            .folders()
            .isEmpty());
    assertTrue(tree.counts(bobAccess).channels().isEmpty());

    db.execute(
        "UPDATE channels SET archived_at = ?1 WHERE id = ?2",
        clock.get().toEpochMilli(),
        secretChannel);
    assertTrue(
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.CHANNEL, secretChannel, "", 20, null)
            .files()
            .isEmpty());
    assertFalse(tree.counts(adaAccess).channels().containsKey(secretChannel));

    // readByIdRaw works for both active and soft-deleted files (includeDeleted=true).
    var deletedRaw = store.readByIdRaw(adaAccess, trashed.file().id(), true).orElseThrow();
    assertEquals("gone\n", deletedRaw.content());
    assertTrue(deletedRaw.raw());
    assertTrue(store.readByIdRaw(adaAccess, trashed.file().id(), false).isEmpty());

    // Invalid channel_id with person scope throws even for restricted company agents.
    assertThrows(
        IllegalArgumentException.class,
        () -> tree.listOneLevel(agentCtx, KnowledgePath.Scope.PERSON, salesChannel, "", 20, null));
  }

  @Test
  void acSecondPassRestoreCasAuthorKindKeysetCursorAndAppendById() {
    var tree = new KnowledgeTree(db);
    var adaAccess = KnowledgeTypes.AccessContext.forPerson(adaId);

    // Seed routine row so agent author resolution returns routine name + author_kind="agent".
    var nowMs = clock.get().toEpochMilli();
    db.execute(
        """
        INSERT INTO routines (
            id, slug, name, description, enabled, trigger_kind, timezone,
            channel_id, owner_id, agent, prompt, thread_mode,
            daily_budget_cents, approval_policy, created_by, created_at, updated_at)
        VALUES ('rtn_chief', 'chief', 'Chief of Staff', '', 1, 'manual', 'UTC',
                ?1, ?2, 'claude-code', 'help', 'reuse_thread', 500, 'ask_outbound', ?2, ?3, ?3)""",
        salesChannel,
        adaId,
        nowMs);

    // AC2: Person write, routine agent write, harness agent write -> exact author_kind & names.
    var created =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "history/notes.md",
                0,
                "v1\n",
                null,
                null,
                "person init",
                null,
                adaId,
                true,
                false));
    var fileId = created.file().id();
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "history/notes.md",
            1,
            "v2\n",
            null,
            null,
            "routine edit",
            null,
            "rtn_chief",
            true,
            false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "history/notes.md",
            2,
            "v3\n",
            null,
            null,
            "claude edit",
            null,
            "claude-code",
            true,
            false));
    var revs = store.revisions(fileId);
    assertEquals(3, revs.size());
    assertEquals("agent", revs.get(0).authorKind());
    assertEquals("Claude Code", revs.get(0).authorName());
    assertEquals("agent", revs.get(0).toWire().get("author_kind"));
    assertEquals("agent", revs.get(1).authorKind());
    assertEquals("Chief of Staff", revs.get(1).authorName());
    assertEquals("person", revs.get(2).authorKind());
    assertEquals("Ada Lovelace", revs.get(2).authorName());
    assertEquals("person", revs.get(2).toWire().get("author_kind"));

    // AC1: Restore with stale expectedRevision throws RevisionConflictException; matching succeeds.
    var conflict =
        assertThrows(
            KnowledgeTypes.RevisionConflictException.class,
            () -> store.restore(fileId, 1, 2, adaId, true));
    assertEquals(3, conflict.currentRevision());
    assertEquals("claude-code", conflict.updatedBy());
    assertEquals("Claude Code", conflict.updatedByName());

    var restored = store.restore(fileId, 1, 3, adaId, true);
    assertEquals(4, restored.file().revision());

    // AC1: Trash restore also enforces expectedRevision.
    store.softDelete(fileId, null, adaId, true);
    assertThrows(
        KnowledgeTypes.RevisionConflictException.class,
        () -> store.restore(fileId, null, 3, adaId, true));
    var unTrashed = store.restore(fileId, null, 4, adaId, true);
    assertNull(unTrashed.file().deletedAt());

    // AC7: Append by immutable id follows file across renames and ignores a new file at old path.
    var csv =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "tables/leads.csv",
                0,
                "id,name\n1,Acme\n",
                null,
                null,
                "init",
                null,
                adaId,
                false,
                false));
    var csvId = csv.file().id();
    store.updateMeta(csvId, "tables/customers.csv", null, 1, adaId, false);
    var decoy =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "tables/leads.csv",
                0,
                "id,name\n99,Decoy\n",
                null,
                null,
                "decoy",
                null,
                adaId,
                false,
                false));
    var byIdOut =
        store.append(
            KnowledgeTypes.AppendRequest.byId(
                csvId, null, List.of(List.of("2", "Globex")), "id", "by id", adaId, false));
    assertEquals(csvId, byIdOut.file().id());
    assertEquals("tables/customers.csv", byIdOut.file().path());
    assertEquals(1, byIdOut.appendedLines());
    assertEquals(
        "id,name\n99,Decoy\n",
        store.readByIdRaw(adaAccess, decoy.file().id(), false).orElseThrow().content());

    // AC5: Keyset cursor survives deletion and rename of the cursor file in BOTH depth=1 & flat.
    for (var name : List.of("a.md", "b.md", "c.md", "d.md")) {
      store.write(
          new KnowledgeTypes.WriteRequest(
              KnowledgePath.Scope.COMPANY,
              "",
              "",
              "cur/" + name,
              0,
              name + "\n",
              null,
              null,
              "",
              null,
              adaId,
              false,
              false));
    }
    var treeP1 = tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "cur/", 2, null);
    assertEquals(
        List.of("cur/a.md", "cur/b.md"), treeP1.files().stream().map(f -> f.path()).toList());
    var treeCursor = treeP1.nextCursor().orElseThrow();
    var flatP1 =
        store.list(
            adaAccess,
            new KnowledgeTypes.ListFilter(
                KnowledgePath.Scope.COMPANY, "", "cur", "", "", false, 2, null));
    assertEquals(
        List.of("cur/a.md", "cur/b.md"), flatP1.files().stream().map(f -> f.path()).toList());
    var flatCursor = flatP1.nextCursor().orElseThrow();

    // Soft-delete cur/b.md (the cursor file!) and verify both depth=1 and flat resume at cur/c.md.
    store.softDelete(treeP1.files().get(1).id(), null, adaId, false);
    var treeP2AfterDelete =
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "cur/", 2, treeCursor);
    assertEquals(
        List.of("cur/c.md", "cur/d.md"),
        treeP2AfterDelete.files().stream().map(f -> f.path()).toList());
    var flatP2AfterDelete =
        store.list(
            adaAccess,
            new KnowledgeTypes.ListFilter(
                KnowledgePath.Scope.COMPANY, "", "cur", "", "", false, 2, flatCursor));
    assertEquals(
        List.of("cur/c.md", "cur/d.md"),
        flatP2AfterDelete.files().stream().map(f -> f.path()).toList());

    // Rename cur/c.md away after grabbing a 1-item cursor at cur/c.md -> resumes at cur/d.md.
    var treeAtC =
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "cur/", 1, treeCursor);
    assertEquals(List.of("cur/c.md"), treeAtC.files().stream().map(f -> f.path()).toList());
    var cursorAtC = treeAtC.nextCursor().orElseThrow();
    store.updateMeta(treeAtC.files().getFirst().id(), "cur/z-renamed.md", null, 1, adaId, false);
    var treeAfterRename =
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "cur/", 10, cursorAtC);
    assertEquals(
        List.of("cur/d.md", "cur/z-renamed.md"),
        treeAfterRename.files().stream().map(f -> f.path()).toList());

    // Malformed, non-canonical, or cross-scope cursors return empty cleanly.
    var forgedEmptyChannelCursor =
        java.util.Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString(
                "k1\nchannel\n\na.md\nknw_1".getBytes(java.nio.charset.StandardCharsets.UTF_8));
    assertTrue(
        store
            .list(
                adaAccess,
                new KnowledgeTypes.ListFilter(
                    null, "", "", "", "", false, 10, forgedEmptyChannelCursor))
            .files()
            .isEmpty(),
        "forged channel cursor with empty channelId must return empty cleanly");
    assertTrue(
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.COMPANY, "", "cur/", 10, "not-base64!!!")
            .files()
            .isEmpty());
    assertTrue(
        tree.listOneLevel(adaAccess, KnowledgePath.Scope.PERSON, "", "", 10, cursorAtC)
            .files()
            .isEmpty());
    assertTrue(
        store
            .list(
                adaAccess,
                new KnowledgeTypes.ListFilter(
                    KnowledgePath.Scope.PERSON, "", "", "", "", false, 10, flatCursor))
            .files()
            .isEmpty());

    // MAJOR #1: Hard-deleted FDE still reports author_kind="person"; "helios" resolves to "Helios".
    var tempPerson = new FdeStore(db).add("temp", "Temp User", "temp@example.com", "member");
    var tempCreated =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "history/deleted-author.md",
                0,
                "by temp\n",
                null,
                null,
                "temp write",
                null,
                tempPerson.id(),
                false,
                false));
    store.write(
        new KnowledgeTypes.WriteRequest(
            KnowledgePath.Scope.COMPANY,
            "",
            "",
            "history/deleted-author.md",
            1,
            "by helios\n",
            null,
            null,
            "helios edit",
            null,
            "helios",
            false,
            false));
    db.execute("DELETE FROM fdes WHERE id = ?1", tempPerson.id());
    var afterFdeDeleteRevs = store.revisions(tempCreated.file().id());
    assertEquals("agent", afterFdeDeleteRevs.get(0).authorKind());
    assertEquals("Helios", afterFdeDeleteRevs.get(0).authorName());
    assertEquals("person", afterFdeDeleteRevs.get(1).authorKind());
    assertEquals(tempPerson.id(), afterFdeDeleteRevs.get(1).authorId());
  }

  @Test
  void inTransactionToctouEnforcementBlocksNonMembersArchivedChannelsAndDemotedAdmins() {
    var salesDoc =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.CHANNEL,
                salesChannel,
                "",
                "team/plan.md",
                0,
                "v1\n",
                null,
                null,
                "seed",
                null,
                adaId,
                true,
                false));
    var secretDoc =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.CHANNEL,
                secretChannel,
                "",
                "secret/plan.md",
                0,
                "top secret\n",
                null,
                null,
                "seed",
                null,
                adaId,
                true,
                false));
    var adaPrivate =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.PERSON,
                "",
                adaId,
                "private.md",
                0,
                "mine\n",
                null,
                null,
                "seed",
                null,
                adaId,
                true,
                false));
    var policyDoc =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "policies/security.md",
                0,
                "strict\n",
                null,
                null,
                "seed",
                null,
                adaId,
                true,
                false));

    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.CHANNEL,
                    secretChannel,
                    "",
                    "secret/new.md",
                    0,
                    "leak\n",
                    null,
                    null,
                    "",
                    null,
                    bobId,
                    false,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.append(
                new KnowledgeTypes.AppendRequest(
                    KnowledgePath.Scope.CHANNEL,
                    secretChannel,
                    "",
                    "secret/plan.md",
                    "sneak\n",
                    null,
                    null,
                    false,
                    "",
                    bobId,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.append(
                KnowledgeTypes.AppendRequest.byId(
                    secretDoc.file().id(), "sneak\n", null, null, "", bobId, false)));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.updateMeta(secretDoc.file().id(), "secret/renamed.md", null, 1, bobId, false));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.softDelete(secretDoc.file().id(), null, bobId, false));

    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.PERSON,
                    "",
                    adaId,
                    "private.md",
                    1,
                    "hijack\n",
                    null,
                    null,
                    "",
                    null,
                    bobId,
                    false,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.append(
                new KnowledgeTypes.AppendRequest(
                    KnowledgePath.Scope.PERSON,
                    "",
                    adaId,
                    "private.md",
                    "hijack\n",
                    null,
                    null,
                    false,
                    "",
                    bobId,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.updateMeta(adaPrivate.file().id(), "stolen.md", null, 1, bobId, false));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.softDelete(adaPrivate.file().id(), null, bobId, false));

    db.execute(
        "UPDATE channel_members SET left_at = ?1 WHERE channel_id = ?2 AND member_id = ?3",
        clock.get().toEpochMilli(),
        salesChannel,
        bobId);
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.CHANNEL,
                    salesChannel,
                    "",
                    "team/plan.md",
                    1,
                    "after-leave\n",
                    null,
                    null,
                    "",
                    null,
                    bobId,
                    false,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.append(
                new KnowledgeTypes.AppendRequest(
                    KnowledgePath.Scope.CHANNEL,
                    salesChannel,
                    "",
                    "team/plan.md",
                    "after-leave\n",
                    null,
                    null,
                    false,
                    "",
                    bobId,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.updateMeta(salesDoc.file().id(), "team/plan2.md", null, 1, bobId, false));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.softDelete(salesDoc.file().id(), null, bobId, false));

    db.execute(
        "UPDATE channels SET archived_at = ?1 WHERE id = ?2",
        clock.get().toEpochMilli(),
        salesChannel);
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.CHANNEL,
                    salesChannel,
                    "",
                    "team/plan.md",
                    1,
                    "archived\n",
                    null,
                    null,
                    "",
                    null,
                    adaId,
                    true,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.CHANNEL,
                    salesChannel,
                    "",
                    "team/plan.md",
                    1,
                    "archived-agent\n",
                    null,
                    null,
                    "",
                    null,
                    "claude-code",
                    false,
                    false)));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            store.append(
                new KnowledgeTypes.AppendRequest(
                    KnowledgePath.Scope.CHANNEL,
                    salesChannel,
                    "",
                    "team/plan.md",
                    "archived\n",
                    null,
                    null,
                    false,
                    "",
                    adaId,
                    true)));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.updateMeta(salesDoc.file().id(), "team/plan3.md", null, 1, adaId, true));
    assertThrows(
        MessagingNotFoundException.class,
        () -> store.softDelete(salesDoc.file().id(), null, adaId, true));

    db.execute("UPDATE fdes SET role = 'member' WHERE id = ?1", adaId);
    assertThrows(
        MessagingRefusedException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "policies/security.md",
                    1,
                    "demoted\n",
                    null,
                    null,
                    "",
                    null,
                    adaId,
                    true,
                    false)));
    assertThrows(
        MessagingRefusedException.class,
        () ->
            store.append(
                new KnowledgeTypes.AppendRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "policies/security.md",
                    "demoted\n",
                    null,
                    null,
                    false,
                    "",
                    adaId,
                    true)));
    assertThrows(
        MessagingRefusedException.class,
        () ->
            store.append(
                KnowledgeTypes.AppendRequest.byId(
                    policyDoc.file().id(), "demoted\n", null, null, "", adaId, true)));
    assertThrows(
        MessagingRefusedException.class,
        () -> store.updateMeta(policyDoc.file().id(), null, false, 1, adaId, true));
    assertThrows(
        MessagingRefusedException.class,
        () -> store.softDelete(policyDoc.file().id(), null, adaId, true));
    assertThrows(
        MessagingRefusedException.class,
        () -> store.restore(policyDoc.file().id(), 1, 1, adaId, true));
  }

  @Test
  void softDeleteExpectedRevisionCasAndOptInThreeWayMergeWorkSafely() {
    var adaAccess = KnowledgeTypes.AccessContext.forPerson(adaId);
    var base = "sec1\nkeep-a\nsec2\nkeep-b\nsec3\n";
    var created =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "collab/notes.md",
                0,
                base,
                null,
                null,
                "init",
                null,
                adaId,
                true,
                false));
    var fileId = created.file().id();
    assertFalse(created.merged());

    var tipEdit =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "collab/notes.md",
                1,
                "sec1-ada\nkeep-a\nsec2\nkeep-b\nsec3\n",
                null,
                null,
                "ada edits sec1",
                null,
                adaId,
                true,
                true));
    assertFalse(tipEdit.merged());
    assertEquals(2, tipEdit.file().revision());

    var bobIncoming = "sec1\nkeep-a\nsec2\nkeep-b\nsec3-bob\n";
    var defaultConflict =
        assertThrows(
            KnowledgeTypes.RevisionConflictException.class,
            () ->
                store.write(
                    new KnowledgeTypes.WriteRequest(
                        KnowledgePath.Scope.COMPANY,
                        "",
                        "",
                        "collab/notes.md",
                        1,
                        bobIncoming,
                        null,
                        null,
                        "no merge",
                        null,
                        bobId,
                        false,
                        false)));
    assertEquals(2, defaultConflict.currentRevision());

    assertThrows(
        KnowledgeTypes.RevisionConflictException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "collab/notes.md",
                    1,
                    null,
                    "sec3",
                    "sec3-surgical",
                    "surgical stale",
                    null,
                    bobId,
                    false,
                    true)));

    assertThrows(
        KnowledgeTypes.RevisionConflictException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "collab/notes.md",
                    99,
                    bobIncoming,
                    null,
                    null,
                    "future rev",
                    null,
                    bobId,
                    false,
                    true)));

    assertThrows(
        IllegalArgumentException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "collab/notes.md",
                    1,
                    "bad\0byte\n",
                    null,
                    null,
                    "nul",
                    null,
                    bobId,
                    false,
                    true)));

    var merged =
        store.write(
            new KnowledgeTypes.WriteRequest(
                KnowledgePath.Scope.COMPANY,
                "",
                "",
                "collab/notes.md",
                1,
                bobIncoming,
                null,
                null,
                "bob merges sec3",
                null,
                bobId,
                false,
                true));
    assertTrue(merged.merged());
    assertFalse(merged.created());
    assertEquals(3, merged.file().revision());
    assertEquals(
        "sec1-ada\nkeep-a\nsec2\nkeep-b\nsec3-bob\n",
        store.readByIdRaw(adaAccess, fileId, false).orElseThrow().content());

    var overlap =
        assertThrows(
            KnowledgeTypes.RevisionConflictException.class,
            () ->
                store.write(
                    new KnowledgeTypes.WriteRequest(
                        KnowledgePath.Scope.COMPANY,
                        "",
                        "",
                        "collab/notes.md",
                        1,
                        "sec1-bob-clash\nkeep-a\nsec2\nkeep-b\nsec3\n",
                        null,
                        null,
                        "overlap",
                        null,
                        bobId,
                        false,
                        true)));
    assertEquals(3, overlap.currentRevision());

    db.execute("DELETE FROM knowledge_revisions WHERE file_id = ?1 AND revision = 1", fileId);
    assertThrows(
        KnowledgeTypes.RevisionConflictException.class,
        () ->
            store.write(
                new KnowledgeTypes.WriteRequest(
                    KnowledgePath.Scope.COMPANY,
                    "",
                    "",
                    "collab/notes.md",
                    1,
                    "sec1\nkeep-a\nsec2-pruned\nkeep-b\nsec3\n",
                    null,
                    null,
                    "pruned base",
                    null,
                    bobId,
                    false,
                    true)));

    var deleteConflict =
        assertThrows(
            KnowledgeTypes.RevisionConflictException.class,
            () -> store.softDelete(fileId, 2, adaId, true));
    assertEquals(3, deleteConflict.currentRevision());
    assertEquals(bobId, deleteConflict.updatedBy());
    assertTrue(store.findById(adaAccess, fileId, false).isPresent());

    var deleted = store.softDelete(fileId, 3, adaId, true);
    assertNotNull(deleted.file().deletedAt());
    assertFalse(deleted.merged());
  }
}
