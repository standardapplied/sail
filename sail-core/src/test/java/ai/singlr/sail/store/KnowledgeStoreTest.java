/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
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
                true));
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
                        true)));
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
                    false)));
    assertThrows(
        MessagingRefusedException.class, () -> store.softDelete(created.file().id(), bobId, false));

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
    var deleted = store.softDelete(created.file().id(), adaId, true);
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
                true));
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
            true));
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
            true));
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
            true));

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
    store.softDelete(f1.file().id(), adaId, true);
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
}
