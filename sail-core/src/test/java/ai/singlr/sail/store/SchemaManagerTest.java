/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.LoginKind;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class SchemaManagerTest {

  @TempDir Path tempDir;
  private Sqlite db;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("test.db"));
  }

  @AfterEach
  void tearDown() {
    if (db != null) db.close();
  }

  @Test
  void aFreshDatabaseGetsEveryTableAndNoMigrationBookkeeping() {
    new SchemaManager(db).migrate();

    var tables =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
            row -> row.text(0));
    assertEquals(
        List.of(
            "api_tokens",
            "attention",
            "blobs",
            "box_credential",
            "catalog",
            "change_heads",
            "change_log",
            "channel_environments",
            "channel_members",
            "channels",
            "chat_items",
            "chat_sessions",
            "chunks",
            "commit_emails",
            "compacted_entries",
            "container_leases",
            "default_template",
            "enrollment_tickets",
            "erase_requests",
            "events",
            "fde_boxes",
            "fde_pairings",
            "fde_ssh_keys",
            "fdes",
            "inbox_items",
            "main_limits",
            "materialized_files",
            "messages",
            "preferences",
            "project_files",
            "project_grants",
            "projects",
            "review_findings",
            "review_stages",
            "reviews",
            "room_guard",
            "room_messages",
            "rooms",
            "run_credentials",
            "run_delivered_messages",
            "run_principals",
            "runs",
            "schema_version",
            "session_usage",
            "sessions",
            "slack_threads",
            "spec_content",
            "spec_dependencies",
            "spec_repos",
            "specs",
            "sqlite_sequence",
            "stream_events",
            "switch_crossing",
            "switch_projects",
            "switch_settled",
            "switched_projects",
            "switched_workspaces",
            "sync_conflicts",
            "sync_health",
            "sync_offers",
            "sync_scope",
            "sync_state",
            "task_waits",
            "template_edits",
            "thread_agents",
            "thread_computers",
            "thread_participants",
            "thread_reads",
            "thread_tasks",
            "thread_turns",
            "threads",
            "uncounted_runs",
            "webauthn_challenges",
            "webauthn_credentials"),
        tables);
    assertEquals(
        List.of(),
        db.query(
            "SELECT name FROM pragma_table_info('review_stages') WHERE name = 'finding_counts'",
            row -> row.text(0)));
  }

  @Test
  void aFreshDatabaseIsMintedACatalogOfItsOwnAndNamesNoMain() {
    new SchemaManager(db).migrate();

    var catalog = db.query("SELECT id, main FROM catalog", row -> row.text(0) + "|" + row.text(1));

    assertEquals(1, catalog.size());
    assertTrue(catalog.getFirst().matches("[0-9a-f]{32}\\|null"), catalog.getFirst());
  }

  @Test
  void aDatabaseOfAReleaseBeforeV1IsRefusedNamingAFreshOne() {
    stageAtVersion(244);
    var schema = new SchemaManager(db);

    var refusal = assertThrows(Remedied.State.class, schema::migrate);

    assertEquals(
        "Database schema v244 was made by a Sail release before 0.79.0, which no later release"
            + " upgrades: the box is reinstalled.",
        refusal.reason());
    assertEquals(List.of(Remedy.sail("init")), refusal.remedy().commands());
    assertEquals(
        "Move " + tempDir.resolve("test.db") + " aside and run 'sail init' to make a fresh one.",
        refusal.remedy().plain());
    assertEquals(244, schema.currentVersion());
    assertEquals(
        List.of("schema_version"),
        db.query("SELECT name FROM sqlite_master WHERE type = 'table'", row -> row.text(0)),
        "nothing is created beside a refused database");
  }

  /**
   * A database older than the baseline, which holds no preferences: refused whole, the reinstall
   * named, nothing created or changed beside it.
   */
  @Test
  void aDatabaseOlderThanTheBaselineIsRefusedNamingAReinstallAndLeftAsItWas() {
    stageAtVersion(1007);
    db.execute("CREATE TABLE runs (id TEXT PRIMARY KEY)");
    var schema = new SchemaManager(db);

    var refusal = assertThrows(Remedied.State.class, schema::migrate);

    assertEquals(
        "Database schema v1007 was made by a Sail release before 0.79.0, which no later release"
            + " upgrades: the box is reinstalled.",
        refusal.reason());
    assertEquals(
        "Move " + tempDir.resolve("test.db") + " aside and run 'sail init' to make a fresh one.",
        refusal.remedy().plain());
    assertEquals(1007, schema.currentVersion());
    assertEquals(
        List.of("id"),
        db.query("SELECT name FROM pragma_table_info('runs')", row -> row.text(0)),
        "no column is added to a refused database");
    assertEquals(
        List.of("runs", "schema_version"),
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
            row -> row.text(0)));
  }

  /**
   * A database a release before 0.82.8 made (schema 1008 to 1019) is refused before anything is
   * copied or changed (V8, rule 29), naming the release that made it when one shipped that schema,
   * and how to step through 0.82.8.
   */
  @Test
  void aDatabaseBelowTheFloorIsRefusedBeforeAnythingIsCopiedOrChanged() throws Exception {
    var made =
        Map.of(
            1008, "Sail 0.79.0 to 0.82.3",
            1010, "Sail 0.82.4",
            1015, "Sail 0.82.5",
            1016, "Sail 0.82.6 or 0.82.7",
            1019, "a Sail build before 0.82.8");
    for (var version : List.of(1008, 1010, 1015, 1016, 1019)) {
      var path = tempDir.resolve("v" + version).resolve("sail.db");
      Files.createDirectories(path.getParent());
      try (var old = Sqlite.open(path)) {
        old.execute(SchemaManager.SCHEMA_VERSION_TABLE);
        SchemaManager.BASELINE.forEach(old::execute);
        old.execute("INSERT INTO schema_version (version, applied_at) VALUES (?, 1)", version);
        var tables = objects(old);
        var schema = new SchemaManager(old);

        var refusal = assertThrows(Remedied.State.class, schema::migrate);

        assertEquals(
            "Database "
                + path.toAbsolutePath().normalize()
                + " is at schema v"
                + version
                + ", made by "
                + made.get(version)
                + ": this release upgrades only a database Sail 0.82.8 or later made, so upgrade"
                + " to Sail 0.82.8 first, then to this release.",
            refusal.reason());
        assertEquals(
            "Put Sail 0.82.8 back with 'curl -fsSL"
                + " https://raw.githubusercontent.com/standardapplied/sail/main/install.sh | bash"
                + " -s 0.82.8', run 'sail migrate' with it, then 'sail upgrade' again.",
            refusal.remedy().plain());
        assertEquals(
            List.of(Remedy.sail("migrate"), Remedy.sail("upgrade")), refusal.remedy().commands());
        assertEquals(version, schema.currentVersion());
        assertEquals(tables, objects(old), "nothing is changed");
      }
      try (var listed = Files.list(path.getParent())) {
        assertEquals(
            List.of(),
            listed
                .map(file -> file.getFileName().toString())
                .filter(name -> name.contains("schema-"))
                .toList(),
            "nothing is copied");
      }
    }
  }

  /**
   * A database 0.82.8 made (v1020) is copied beside itself, then walked: it gains where the switch
   * to channels records what it did, nothing of it recorded yet, and nothing else of it moves; the
   * copy is the database as that release left it.
   */
  @Test
  void aV1020DatabaseIsCopiedThenWalkedToThisOneWithNothingSwitchedYet() throws Exception {
    stageReleaseThrough(1020);
    db.execute(
        "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
            + " VALUES ('app', '{\"name\":\"app\"}', 'ada', 1, 'ada', 1)");
    var schema = new SchemaManager(db);

    var copy = schema.migrate();
    assertEquals(Optional.empty(), schema.migrate(), "a database at this release is not copied");

    assertEquals(
        List.of(1020L, 1021L, 1022L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of("app"),
        db.query("SELECT project FROM switch_projects", row -> row.text(0)),
        "the switch converts what the database held as it crossed");
    assertEquals(
        1L,
        db.queryOne("SELECT COUNT(*) FROM switch_crossing", row -> row.integer(0)).orElseThrow());
    for (var table : List.of("switched_projects", "switched_workspaces", "switch_settled")) {
      assertEquals(
          0L,
          db.queryOne("SELECT COUNT(*) FROM " + table, row -> row.integer(0)).orElseThrow(),
          table);
    }
    assertEquals(
        List.of("project", "workspace", "owner_id", "thread_id", "at"),
        columns(db, "switched_workspaces"));
    assertTrue(copy.isPresent());
    assertEquals(tempDir, copy.get().getParent());
    assertTrue(
        copy.get().getFileName().toString().matches("test-schema-1020-\\d{8}T\\d{9}Z\\.db"),
        copy.get().toString());
    try (var copied = Sqlite.open(copy.get())) {
      assertEquals(1020, new SchemaManager(copied).currentVersion());
      assertEquals(List.of("app"), copied.query("SELECT name FROM projects", row -> row.text(0)));
    }
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1020.db"))) {
      assertEquals(Optional.empty(), new SchemaManager(fresh).migrate(), "a fresh one is not");
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  @Test
  void deletingAnFdeMarksActiveChannelMembershipsLeftAndKeepsAuthoredThreadsAndMessages() {
    new SchemaManager(db).migrate();
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c2', 'ops', 'fde_ada', 'cl2', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, joined_at, left_at)"
            + " VALUES ('c1', 'fde_ada', 'person', 'Ada', 0, 10, NULL)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, joined_at, left_at)"
            + " VALUES ('c2', 'fde_ada', 'person', 'Ada', 0, 10, 55)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t1', 'c1', 'T', 'channel', 'fde_ada', 'tc1', 1, 'fde_ada', 'hi', 10, 1, 10)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event)"
            + " VALUES ('t1', 1, 'fde_ada', 'text', 'hi', NULL, NULL, 10, 1)");

    db.execute("DELETE FROM fdes WHERE id = 'fde_ada'");

    var c1LeftAt =
        db.queryOne(
                "SELECT left_at FROM channel_members WHERE channel_id = 'c1' AND member_id = 'fde_ada'",
                row -> row.isNull(0) ? null : row.integer(0))
            .orElseThrow();
    assertTrue(c1LeftAt != null && c1LeftAt > 0, "active membership is marked left with now ms");
    assertEquals(
        55L,
        db.queryOne(
                "SELECT left_at FROM channel_members WHERE channel_id = 'c2' AND member_id = 'fde_ada'",
                row -> row.integer(0))
            .orElseThrow(),
        "already-left membership keeps its original left_at");
    assertEquals(
        List.of("fde_ada|hi"),
        db.query(
            "SELECT author_id, text FROM messages WHERE thread_id = 't1'",
            row -> row.text(0) + "|" + row.text(1)));
    assertEquals(
        List.of("fde_ada"),
        db.query("SELECT owner_id FROM threads WHERE id = 't1'", row -> row.text(0)));
  }

  /** A migration that fails leaves the database as the release before made it, stamp and all. */
  @Test
  void aWalkThatFailsLeavesTheDatabaseAsItWas() {
    stageReleaseThrough(SchemaManager.FLOOR_VERSION);
    db.execute("CREATE TABLE switch_settled (made_by_hand TEXT)");
    var schema = new SchemaManager(db);

    assertThrows(SqliteException.class, schema::migrate);

    assertEquals(SchemaManager.FLOOR_VERSION, schema.currentVersion());
    assertEquals(
        List.of("made_by_hand"),
        db.query("SELECT name FROM pragma_table_info('switch_settled')", row -> row.text(0)));
  }

  /**
   * The live database must survive every upgrade: the baseline and each migration a release shipped
   * are what live databases already ran, so none is ever edited, moved or removed, and a change to
   * the schema is one more entry, one version on, pinned here beside the others.
   */
  @Test
  void theBaselineAndEveryShippedMigrationAreFrozenAndTheNextIsAppended() {
    assertEquals(
        "51e27a8775437847480a5895666087b0f91d05141ba221793b5c031042a81e3d",
        digest(SchemaManager.BASELINE),
        "the baseline is frozen: append a migration");
    assertEquals(
        Map.ofEntries(
            Map.entry(1009, "a6e1fa38bcefd09563da49a9304be14512ed43c7e7605309bfbf93cfa14fe807"),
            Map.entry(1010, "b56efeeca1274d6198b839da2b7be363e4538f5ef00313e40ec5cdee23baa742"),
            Map.entry(1011, "37dc0429e2d7567da76fb9fd10222393cf7f25d9ff8ed77eae3104a12583648b"),
            Map.entry(1012, "71ba008274c3b4d920f3ff71435b08d5787c2fadda9a33de34c8a3432fa3be27"),
            Map.entry(1013, "444318d1931041f459555aa821e8d358aaed03a876462c0587199e31bbca7a1f"),
            Map.entry(1014, "89ab519060d6ea8bd0934aed8335d6c1639545d8ddb40977b2fe2012bb70543b"),
            Map.entry(1015, "913dac6a260c258f0af8f51e44d4394579f809e2992e4544ec83947b109e70bd"),
            Map.entry(1016, "a36ddac2886c6dd0a9e2453050b0d6371c0f01c9177152f3db2efc207516863e"),
            Map.entry(1017, "dd724e3fb83814ee5b540c846c660bd012568b99aaf09fdcc37873792b58fe8e"),
            Map.entry(1018, "519fe552431ab7c030e1533069544c4a9a3c79ceaf206c489cb4b36cfef37c93"),
            Map.entry(1019, "e42e4ff63fd6608920bfc3b5678de14e5acfbd449b0b673df63dae1f5de8d8dd"),
            Map.entry(1020, "f592b2717f4c1ee578b08cbc47e83cbce45d2fff2bc823904274285ecf29bcd7"),
            Map.entry(1021, "ca651340afffa651fae6cf46e6e6b065d1f37414fd4b271cb85c633860f51c4e"),
            Map.entry(1022, "ddeef3db37d26790d63f36f938be69bf7771ee8dc6c68de27bfaeefbfe482be2")),
        SchemaManager.MIGRATIONS.stream()
            .collect(
                Collectors.toMap(
                    SchemaManager.Migration::version, migration -> digest(migration.statements()))),
        "a shipped migration is frozen: append the next");
    assertEquals(
        IntStream.rangeClosed(SchemaManager.BASELINE_VERSION + 1, SchemaManager.CURRENT_VERSION)
            .boxed()
            .toList(),
        SchemaManager.MIGRATIONS.stream().map(SchemaManager.Migration::version).toList(),
        "one migration a version, in order, the last the current version");
  }

  private static List<String> columns(Sqlite database, String table) {
    return database.query(
        "SELECT name FROM pragma_table_info('" + table + "')", row -> row.text(0));
  }

  private static List<String> objects(Sqlite database) {
    return database.query(
        "SELECT type, name, sql FROM sqlite_master ORDER BY type, name",
        row -> row.text(0) + " " + row.text(1) + " " + row.text(2));
  }

  private static String digest(List<String> statements) {
    try {
      return HexFormat.of()
          .formatHex(
              MessageDigest.getInstance("SHA-256")
                  .digest(String.join("\n", statements).getBytes(StandardCharsets.UTF_8)));
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  @Test
  void migrateRefusesADatabaseNewerThanThisBinary() {
    var newer = SchemaManager.CURRENT_VERSION + 1;
    stageAtVersion(newer);
    var schema = new SchemaManager(db);

    var refusal = assertThrows(Remedied.State.class, schema::migrate);

    assertEquals(
        "Database schema v"
            + newer
            + " is newer than this Sail binary supports (v"
            + SchemaManager.CURRENT_VERSION
            + ").",
        refusal.reason());
    assertEquals("Run 'sail upgrade' before opening this database.", refusal.remedy().plain());
    assertEquals(newer, schema.currentVersion());
  }

  @Test
  void theLinksAPruneWalksAreIndexed() {
    new SchemaManager(db).migrate();

    for (var probe :
        List.of(
            "SELECT id FROM room_messages WHERE reply_to IN ('x')",
            "SELECT id FROM runs WHERE room_id IN ('x')",
            "SELECT id FROM rooms WHERE project IN ('x')",
            "SELECT id FROM specs WHERE room_id = 'x'",
            "SELECT run_id FROM run_delivered_messages WHERE message_id = 'x'",
            "SELECT entity_id FROM change_log WHERE entity_type = 'spec' AND kind = 'tombstone'")) {
      var plan =
          String.join(
              " ",
              db.query("EXPLAIN QUERY PLAN " + probe, row -> Objects.toString(row.text(3), "")));
      assertTrue(plan.contains("USING") && plan.contains("INDEX"), probe + " → " + plan);
    }
  }

  @Test
  void readingTheDeletionsOfATypeNeverScansTheHeads() {
    new SchemaManager(db).migrate();

    var plan =
        String.join(
            " ",
            db.query(
                "EXPLAIN QUERY PLAN " + ChangeLog.TOMBSTONED_BY,
                row -> Objects.toString(row.text(3), ""),
                "$.room_id",
                "spec"));

    assertFalse(plan.contains("SCAN"), plan);
  }

  @Test
  void theStatusTimesAreTheRevisionsThatMadeTheTransitionAndLeavingTheStatusClearsIt() {
    new SchemaManager(db).migrate();
    db.execute(
        "INSERT INTO specs (id, title, status, created_at, updated_at) VALUES ('s', 's',"
            + " 'archived', 1767225600000, 1767225600000)");
    assertEquals(Instant.parse("2026-01-01T00:00:00Z"), since("archived_at"));

    db.execute("UPDATE specs SET title = 'renamed', updated_at = 1767312000000 WHERE id = 's'");
    assertEquals(
        Instant.parse("2026-01-01T00:00:00Z"),
        since("archived_at"),
        "an edit that keeps the status keeps it");

    db.execute(
        "UPDATE specs SET status = 'cancelled', updated_at = 1767398400000" + " WHERE id = 's'");
    assertNull(since("archived_at"));
    assertEquals(Instant.parse("2026-01-03T00:00:00Z"), since("cancelled_at"));

    db.execute("UPDATE specs SET status = 'pending' WHERE id = 's'");
    assertNull(since("archived_at"));
    assertNull(since("cancelled_at"));
  }

  /**
   * M4 at its source: ready is the first move into pending, written once; awaiting merge and done
   * the latest moves into them, kept as the change moves on to done and archived and cleared on any
   * other move; each the moving revision's own {@code updated_at}.
   */
  @Test
  void aSpecsReadyAwaitingMergeAndDoneTimesAreItsMovesOwn() {
    new SchemaManager(db).migrate();
    db.execute(
        "INSERT INTO specs (id, title, status, created_at, updated_at) VALUES ('s', 's',"
            + " 'pending', 1000, 1000)");
    move("in_progress", 2000);
    move("pending", 3000);
    move("awaiting_merge", 4000);
    db.execute("UPDATE specs SET title = 'renamed', updated_at = 4500 WHERE id = 's'");
    move("done", 5000);
    assertEquals(List.of(1000L, 4000L, 5000L), times());
    move("archived", 6000);
    assertEquals(List.of(1000L, 4000L, 5000L), times(), "a shipped change archived keeps them");

    move("pending", 7000);
    assertEquals(Arrays.asList(1000L, null, null), times(), "reopened, it holds no done");
    move("done", 8000);
    assertEquals(Arrays.asList(1000L, null, 8000L), times(), "done again, not through merge");
    db.execute(
        "INSERT INTO specs (id, title, status, created_at, updated_at) VALUES ('d', 'd', 'draft',"
            + " 1, 1)");
    assertEquals(
        Arrays.asList(null, null, null),
        db.query(
                "SELECT ready_at, awaiting_merge_at, done_at FROM specs WHERE id = 'd'",
                row -> Arrays.asList(row.instant(0), row.instant(1), row.instant(2)))
            .getFirst());
  }

  private void move(String status, long at) {
    db.execute("UPDATE specs SET status = ?, updated_at = ? WHERE id = 's'", status, at);
  }

  private List<Long> times() {
    return db.query(
            "SELECT ready_at, awaiting_merge_at, done_at FROM specs WHERE id = 's'",
            row ->
                Arrays.asList(
                    row.isNull(0) ? null : row.integer(0),
                    row.isNull(1) ? null : row.integer(1),
                    row.isNull(2) ? null : row.integer(2)))
        .getFirst();
  }

  /**
   * M14 at its source: a run's row finishing here adds it to its spec's kept sums, one leaving a
   * finished status takes it back, and deleting a row, as retention does, takes nothing; a spec
   * that arrives after its runs starts from the finished ones held.
   */
  @Test
  void aSpecsKeptSumsAreItsFinishedRunsAndDeletingARowLowersNone() {
    new SchemaManager(db).migrate();
    db.execute("INSERT INTO specs (id, title, created_at, updated_at) VALUES ('s', 's', 1, 1)");
    run("b1", "s", null, "build", "completed", 10, 0.5, "result");
    run("x1", "s", null, "fix", "running", 20, 1.0, null);
    run("w1", null, "s", "room", "failed", null, null, "none");
    run("o1", "other", null, "build", "completed", 99, 9.0, "result");
    assertEquals(List.of(2L, 1L, 0L, 1L, 1L, 10L, 0.5), kept("s"));

    db.execute("UPDATE runs SET status = 'stopped' WHERE id = 'x1'");
    assertEquals(List.of(3L, 1L, 1L, 2L, 1L, 30L, 1.5), kept("s"));
    db.execute("UPDATE runs SET status = 'running' WHERE id = 'x1'");
    assertEquals(List.of(2L, 1L, 0L, 1L, 1L, 10L, 0.5), kept("s"), "taken back out");
    db.execute("UPDATE runs SET status = 'stopped' WHERE id = 'x1'");
    db.execute("UPDATE runs SET exit_code = 3 WHERE id = 'x1'");
    assertEquals(List.of(3L, 1L, 1L, 2L, 1L, 30L, 1.5), kept("s"), "a finished row's edit nets 0");

    db.execute("DELETE FROM runs WHERE spec_id = 's' OR room_id = 's'");
    assertEquals(List.of(3L, 1L, 1L, 2L, 1L, 30L, 1.5), kept("s"), "erasing a run lowers nothing");

    run("l1", "late", null, "build", "completed", 5, 0.25, "result");
    run("l2", "late", null, "fix", "running", 5, 0.25, "result");
    db.execute("INSERT INTO specs (id, title, created_at, updated_at) VALUES ('late', 'l', 1, 1)");
    assertEquals(List.of(1L, 1L, 0L, 0L, 0L, 5L, 0.25), kept("late"));
  }

  private void run(
      String id,
      String spec,
      String room,
      String role,
      String status,
      Integer tokens,
      Double usd,
      String source) {
    db.execute(
        "INSERT INTO runs (id, project, spec_id, room_id, agent, role, status, started_at,"
            + " tokens_in, tokens_out, tokens_cache_read, tokens_cache_write, cost_usd,"
            + " usage_source) VALUES (?, 'acme', ?, ?, 'claude-code', ?, ?, 1, ?, ?, ?, ?, ?, ?)",
        id,
        spec,
        room,
        role,
        status,
        tokens,
        tokens == null ? null : 0,
        tokens == null ? null : 0,
        tokens == null ? null : 0,
        usd,
        source);
  }

  private List<Object> kept(String spec) {
    return db.query(
            "SELECT runs_total, runs_build, runs_fix, runs_without_usage, runs_without_cost,"
                + " run_tokens_in, run_cost_usd FROM specs WHERE id = ?",
            row ->
                List.<Object>of(
                    row.integer(0),
                    row.integer(1),
                    row.integer(2),
                    row.integer(3),
                    row.integer(4),
                    row.integer(5),
                    row.real(6)),
            spec)
        .getFirst();
  }

  @Test
  void migrateIsIdempotent() {
    var schema = new SchemaManager(db);
    schema.migrate();
    var v1 = schema.currentVersion();

    schema.migrate();
    var v2 = schema.currentVersion();

    assertEquals(v1, v2);
  }

  @Test
  void currentVersionIsZeroBeforeMigration() {
    assertEquals(0, new SchemaManager(db).currentVersion());
  }

  @Test
  void freshInstallStampsTheCurrentVersion() {
    var schema = new SchemaManager(db);
    schema.migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
  }

  @Test
  void statusCheckAcceptsAwaitingMergeAfterMigration() {
    new SchemaManager(db).migrate();

    db.execute(
        "INSERT INTO specs (id, title, status, created_at, updated_at)"
            + " VALUES ('m', 'M', 'awaiting_merge', 't', 't')");

    assertEquals(
        "awaiting_merge",
        db.queryOne("SELECT status FROM specs WHERE id = 'm'", row -> row.text(0)).orElseThrow());
  }

  @Test
  void statusCheckStillRejectsGarbageAfterMigration() {
    new SchemaManager(db).migrate();

    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO specs (id, title, status, created_at, updated_at)"
                    + " VALUES ('m', 'M', 'bogus', 't', 't')"));
  }

  @Test
  void baselineWiresChildCascades() {
    new SchemaManager(db).migrate();
    db.execute(
        "INSERT INTO specs (id, title, status, created_at, updated_at)"
            + " VALUES ('auth', 'OAuth', 'pending', 0, 0)");
    db.execute("INSERT INTO spec_content (spec_id, body, plan) VALUES ('auth', 'b', 'p')");

    db.execute("DELETE FROM specs WHERE id = 'auth'");

    assertTrue(
        db.queryOne("SELECT body FROM spec_content WHERE spec_id = 'auth'", r -> r.text(0))
            .isEmpty());
  }

  @Test
  void migrateOnFreshDatabaseCreatesIndexes() {
    new SchemaManager(db).migrate();

    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'idx_%' ORDER BY name",
            row -> row.text(0));
    assertTrue(indexes.contains("idx_events_type"));
    assertTrue(indexes.contains("idx_events_project"));
    assertTrue(indexes.contains("idx_events_spec"));
    assertTrue(indexes.contains("idx_events_timestamp"));
    assertTrue(indexes.contains("idx_runs_project"));
    assertTrue(indexes.contains("idx_runs_spec"));
    assertTrue(indexes.contains("idx_room_messages_page"));
  }

  /**
   * The kinds {@code runs.login_kind} takes are a literal of this schema version, and they are the
   * kinds the harnesses declare: a kind added, renamed or removed fails here until the version is
   * bumped with the literal, so no box made by an earlier build of this version refuses the runs a
   * newer build records.
   */
  @Test
  void theRunsLoginKindsAreTheKindsTheHarnessesDeclareSoANewKindBumpsTheVersion() {
    new SchemaManager(db).migrate();
    var runs =
        db.queryOne(
                "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'runs'",
                row -> row.text(0))
            .orElseThrow();
    var check = Pattern.compile("login_kind TEXT CHECK \\(login_kind IN \\(([^)]*)\\)\\)");
    var found = check.matcher(runs);
    assertTrue(found.find(), runs);

    assertEquals(
        Harnesses.all().stream()
            .flatMap(harness -> harness.loginKinds().stream())
            .map(LoginKind::kind)
            .distinct()
            .sorted()
            .toList(),
        Arrays.stream(found.group(1).split(","))
            .map(kind -> kind.strip().replace("'", ""))
            .sorted()
            .toList(),
        "a kind added, renamed or removed changes runs.login_kind: append the"
            + " SchemaManager.MIGRATIONS entry that rebuilds it and say so in the change's entry");
  }

  @Test
  void theRunsRoleCheckAdmitsBothInviteLanesAndRefusesUnknownRoles() {
    new SchemaManager(db).migrate();

    db.execute(
        "INSERT INTO runs (id, project, agent, status, started_at, role)"
            + " VALUES ('i1', 'acme', 'claude-code', 'running', 't1', 'invite')");
    db.execute(
        "INSERT INTO runs (id, project, agent, status, started_at, role)"
            + " VALUES ('i2', 'acme', 'codex', 'running', 't1', 'invite-full')");

    assertEquals(
        "invite",
        db.queryOne("SELECT role FROM runs WHERE id = 'i1'", r -> r.text(0)).orElseThrow());
    assertEquals(
        "invite-full",
        db.queryOne("SELECT role FROM runs WHERE id = 'i2'", r -> r.text(0)).orElseThrow());
    assertThrows(
        RuntimeException.class,
        () ->
            db.execute(
                "INSERT INTO runs (id, project, agent, status, started_at, role)"
                    + " VALUES ('i3', 'acme', 'claude-code', 'running', 't1', 'bogus')"));
  }

  @Test
  void theRoomGuardTableExistsAndCascadesWithItsRun() {
    new SchemaManager(db).migrate();
    db.execute(
        "INSERT INTO runs (id, project, agent, status, started_at, role)"
            + " VALUES ('r9', 'acme', 'claude-code', 'running', 't1', 'room')");
    db.execute("INSERT INTO room_guard (run_id, baseline) VALUES ('r9', '{}')");

    db.execute("DELETE FROM runs WHERE id = 'r9'");

    assertTrue(
        db.queryOne("SELECT baseline FROM room_guard WHERE run_id = 'r9'", r -> r.text(0))
            .isEmpty(),
        "a deleted run takes its guard baseline with it");
  }

  @Test
  void aV1021DatabaseBackfillsThreadAgentsAndReplacesChatSessionIndex() {
    stageReleaseThrough(1021);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
            + " agent, direct, agent_handed)"
            + " VALUES ('t1', 'c1', 'With agent', 'channel', 'fde_ada', 'tc1', 3, 'fde_ada',"
            + " 'hi', 20, 2, 15, 'claude-code', 'owner', 2)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
            + " agent, direct, agent_handed)"
            + " VALUES ('t2', 'c1', 'Plain', 'channel', 'fde_ada', 'tc2', 1, 'fde_ada',"
            + " 'yo', 25, 3, 25, NULL, 'owner', 0)");

    new SchemaManager(db).migrate();

    assertEquals(1022, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of("t1|claude-code|2|15"),
        db.query(
            "SELECT thread_id, agent, handed, joined_at FROM thread_agents",
            row -> row.text(0) + "|" + row.text(1) + "|" + row.integer(2) + "|" + row.integer(3)));
    assertTrue(columns(db, "channels").contains("default_agent"));
    assertTrue(columns(db, "messages").contains("target_agents"));
    assertEquals(List.of("id", "project", "template_current"), columns(db, "default_template"));
    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name",
            row -> row.text(0));
    assertFalse(indexes.contains("idx_chat_sessions_thread"));
    assertTrue(indexes.contains("idx_chat_sessions_thread_harness"));
    assertTrue(indexes.contains("idx_thread_turns_open"));
  }

  private Instant since(String column) {
    return db.queryOne(
            "SELECT " + column + " FROM specs WHERE id = 's'",
            row -> Optional.ofNullable(row.instant(0)))
        .orElseThrow()
        .orElse(null);
  }

  /** The database a release made: the baseline plus migrations through {@code version}, stamped. */
  private void stageReleaseThrough(int version) {
    db.execute(SchemaManager.SCHEMA_VERSION_TABLE);
    SchemaManager.BASELINE.forEach(db::execute);
    SchemaManager.FEED_INDEXES.forEach(db::execute);
    for (var migration : SchemaManager.MIGRATIONS) {
      if (migration.version() <= version) {
        migration.statements().forEach(db::execute);
      }
    }
    db.execute("INSERT INTO schema_version (version, applied_at) VALUES (?, 1)", version);
  }

  private void stageAtVersion(int version) {
    db.execute(
        "CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)");
    db.execute("INSERT INTO schema_version (version, applied_at) VALUES (?, 'staged')", version);
  }
}
