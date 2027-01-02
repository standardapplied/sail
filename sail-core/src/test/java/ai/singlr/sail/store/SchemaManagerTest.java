/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Optional;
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
            "agent_wakes",
            "api_tokens",
            "artifacts",
            "artifacts_fts",
            "artifacts_fts_config",
            "artifacts_fts_data",
            "artifacts_fts_docsize",
            "artifacts_fts_idx",
            "artifacts_fts_map",
            "blobs",
            "catalog",
            "channel_environments",
            "channel_members",
            "channel_skills",
            "channels",
            "chat_items",
            "chat_sessions",
            "chunks",
            "commit_emails",
            "company_seeds",
            "connector_oauth_apps",
            "connectors",
            "default_template",
            "enrollment_tickets",
            "fde_ssh_keys",
            "fdes",
            "inbox_items",
            "knowledge_files",
            "knowledge_fts",
            "knowledge_fts_config",
            "knowledge_fts_content",
            "knowledge_fts_data",
            "knowledge_fts_docsize",
            "knowledge_fts_idx",
            "knowledge_fts_map",
            "knowledge_revisions",
            "materialized_files",
            "messages",
            "messages_fts",
            "messages_fts_config",
            "messages_fts_data",
            "messages_fts_docsize",
            "messages_fts_idx",
            "messages_fts_map",
            "person_agent_auth",
            "person_devices",
            "preferences",
            "project_files",
            "project_grants",
            "projects",
            "routine_channel_grants",
            "routine_runs",
            "routine_triggers",
            "routines",
            "runners",
            "schema_version",
            "sessions",
            "skill_versions",
            "skills",
            "sqlite_sequence",
            "stream_events",
            "task_waits",
            "template_edits",
            "templates",
            "terminal_session_titles",
            "thread_agents",
            "thread_checkpoints",
            "thread_computers",
            "thread_participants",
            "thread_queue_actions",
            "thread_reads",
            "thread_tasks",
            "thread_turns",
            "threads",
            "threads_fts",
            "threads_fts_config",
            "threads_fts_data",
            "threads_fts_docsize",
            "threads_fts_idx",
            "threads_fts_map",
            "webauthn_challenges",
            "webauthn_credentials",
            "widget_states"),
        tables);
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
        List.of(
            1020L, 1021L, 1022L, 1023L, 1024L, 1025L, 1026L, 1027L, 1028L, 1029L, 1030L, 1031L,
            1032L, 1033L, 1034L, 1035L, 1036L, 1037L, 1038L, 1039L, 1040L, 1041L, 1042L, 1043L,
            1044L, 1045L, 1046L, 1047L, 1048L, 1049L, 1050L, 1051L, 1052L, 1053L, 1054L, 1055L,
            1056L, 1057L, 1058L, 1059L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of("app"),
        db.query("SELECT slug FROM templates", row -> row.text(0)),
        "existing projects are backfilled into templates");
    assertTrue(
        db.query(
                "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'switch%'",
                row -> row.text(0))
            .isEmpty(),
        "obsolete switch_* tables are dropped in v1056");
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
            Map.entry(1022, "ddeef3db37d26790d63f36f938be69bf7771ee8dc6c68de27bfaeefbfe482be2"),
            Map.entry(1023, "f04e1a81efa09ba82a768584accd88a6d52c4addb2999812f584ca179b80b194"),
            Map.entry(1024, "c653b4a672b15f75f86b24e388da7ffeeb715819aed8c078d3325813ceb611f9"),
            Map.entry(1025, "978866f8d1735c78160751c850ac6ab721844906972fedaef5824ce09abcbd4f"),
            Map.entry(1026, "d67f8304dea057c611d5733a2c4858496d6e9c4b282a9f476fb9bc95889b8e13"),
            Map.entry(1027, "b433d154bbe92484ee929a6a6270a8be78c3560b056e594727095c6fe814007e"),
            Map.entry(1028, "795defeddeb5f543fc10d2b216ac27eadca2903b7ce722fa128e604b26a752c9"),
            Map.entry(1029, "a4b59ce4f0157bb50d6f2adeba291922712328026383cc34b74cfe540bb43a0d"),
            Map.entry(1030, "7dc2a6405454b2c65380e8c2d66cefe6cdc50ef3f16a6b866d7bf4f804ffcc8f"),
            Map.entry(1031, "0a9ade51d44733bbbf597376b9a184b9be35496f1648a937841a5a7935a9849d"),
            Map.entry(1032, "03df5df9e81e39592eb9d9263c64aa18c057e1b5c08091d7e8815766d181f0a3"),
            Map.entry(1033, "5ad10cbc5ead25973e30b8dc4e26e872286bec001afbd64ce906a38c01ba25e4"),
            Map.entry(1034, "7a7c9f1d23d002b650594fd3cfefdb48e04e4d8404974e1f476d26edc43c6874"),
            Map.entry(1035, "41ebeedade2a27583f3e206ccac49f4f86d78910fd8c5c023c858520a4068bfb"),
            Map.entry(1036, "582a8c7149d10ee38ca74be87fa78b30bfe9690b699ad7bdeea9d0a4c865e579"),
            Map.entry(1037, "529bbe2816c14cc725c50b8d7746197b44d53473acda3d00198f4ff11e49a90e"),
            Map.entry(1038, "104a7ff68a459b50c4af16a5baee78c695d2ee977e5a7448a66c898fa56a1e72"),
            Map.entry(1039, "e6110e44410fad7b98d7224563a58c4894af8989b0305cda3633accfdd58e478"),
            Map.entry(1040, "91172b3744ec55a3c201a9580b82910926c3a24d314fb29755b9a082bbc247b6"),
            Map.entry(1041, "0f281c185267c8574b1bbdfc5ad169c0cd4759771c13340a0ced2a6229e8d9c9"),
            Map.entry(1042, "2767208ed82272b7b70effe0615c8cfeabcb80004915c40c1c47bd333004e634"),
            Map.entry(1043, "fd016209f50cdf9cf7d9282f8b939af36ef0d8c2c9cbd7155a2a2e690f7471bf"),
            Map.entry(1044, "0c89f4fff7130334c5f9401fe3c9f1065c1a49ace4afa2207dcbf495d49c1f51"),
            Map.entry(1045, "8032012f1c42ac471ea84eee4f3dcef5489b380038d9f63df07cd41ad83b188b"),
            Map.entry(1046, "a6c6956b2862b6cbce2efdce22cfaeda6b1c410f38dbeb32109d0f0ed921d394"),
            Map.entry(1047, "451c7a652ffd8c39aa4a0ff8a8cfa3c3201c649c1c998d1692ec971ba99cc7d2"),
            Map.entry(1048, "257249cc460927031fe3d1141aa1daa85bece0e11b2c68469ac84f46fe161151"),
            Map.entry(1049, "5015ab0ae8d22f4b89b0c7b0dcfbccec0acb84cca4cf97208a6d8262db0c0ebc"),
            Map.entry(1050, "5cc120dba1673d689354d47521aae88e84cd76ad90d3efae4dd149784aefc9ef"),
            Map.entry(1051, "40e4dcb27aa2eb5227f4f2e9c7948e736968f60d42b5ecaadd6df8d022af9e0a"),
            Map.entry(1052, "3468683ac37976598cff397223259d4aef549f5b643567046e2be796b1e7b4aa"),
            Map.entry(1053, "56156e9a7d00c59be4146c1bb7abafc52f262e5da981b9d527b28ce2fd191396"),
            Map.entry(1054, "a9ee538fe7235b33d426fbdea33dabcf702b930021daf37ddd7edc25a8400885"),
            Map.entry(1055, "fdde9b6c286627c27a3ad06e9cf2a7a11b0926243ef014b7bf702ea8a24b2fb4"),
            Map.entry(1056, "e0eb407246a0f6b733ca62f8b9dc6d973527824caf7b88c2e6d34914f5f71340"),
            Map.entry(1057, "8ba0c9a268b6627de1b05f56e2fab17bb6bc82f0a4682fe1f8dc9defe9588e6a"),
            Map.entry(1058, "3f64f5af89bda91c15e2063400a06c074b01c198e81e4562380c22fac25a648e"),
            Map.entry(1059, "0aaffbc5d56ef5f048c24501fee83c2b2f41c8cb334fa909d0a3234b0d1027d6")),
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

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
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
    assertFalse(indexes.contains("idx_chat_sessions_thread_harness"));
    assertTrue(indexes.contains("idx_chat_sessions_thread_agent"));
    assertTrue(indexes.contains("idx_thread_turns_open"));
  }

  @Test
  void aV1023DatabaseAddsCatalogNameAndShellIndexes() {
    stageReleaseThrough(1023);
    var idBefore = new DatabaseCatalog(db).id();

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(idBefore, new DatabaseCatalog(db).id());
    assertEquals(Optional.empty(), new DatabaseCatalog(db).name());
    assertTrue(columns(db, "catalog").contains("name"));
    assertTrue(columns(db, "thread_computers").contains("ended_verb"));
    assertTrue(columns(db, "thread_computers").contains("ended_reason"));
    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name",
            row -> row.text(0));
    assertTrue(indexes.contains("idx_thread_tasks_global_board"));
    assertTrue(indexes.contains("idx_thread_tasks_open_accountable"));
    assertTrue(indexes.contains("idx_thread_tasks_open_claimant"));
    assertTrue(indexes.contains("idx_thread_computers_up"));
  }

  @Test
  void aV1024DatabaseAddsRunnersTablePartialIndexesAndRunnerIdColumn() {
    stageReleaseThrough(1024);

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(
            "id",
            "name",
            "kind",
            "owner_id",
            "token_hash",
            "os",
            "arch",
            "capabilities_json",
            "status",
            "last_seen",
            "active_computers",
            "max_computers",
            "created_by",
            "created_at",
            "revoked_at"),
        columns(db, "runners"));
    assertTrue(columns(db, "thread_computers").contains("runner_id"));
    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name",
            row -> row.text(0));
    assertTrue(indexes.contains("idx_runners_kind_status"));
    assertTrue(indexes.contains("idx_runners_owner"));

    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_mac', 'mac', 'Mac', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c_mac', 'mac', 'fde_mac', 'cl_mac', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t_mac', 'c_mac', 'Mac', 'channel', 'fde_mac', 'tc_mac', 1, 'fde_mac',"
            + " 'hi', 10, 1, 10)");
    db.execute(
        "INSERT INTO runners (id, name, kind, owner_id, token_hash, created_by, created_at)"
            + " VALUES ('run_mac', 'Mac', 'personal_mac', 'fde_mac', 'hash_mac', 'fde_mac', 10)");
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since,"
            + " runner_id) VALUES ('t_mac', 'app', 'ws1', 'running', 0, 10, 'run_mac')");

    db.execute("DELETE FROM fdes WHERE id = 'fde_mac'");

    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM runners WHERE id = 'run_mac'", row -> row.integer(0))
            .orElseThrow());
    assertTrue(
        db.queryOne(
                "SELECT runner_id FROM thread_computers WHERE thread_id = 't_mac'",
                row -> row.isNull(0))
            .orElseThrow(),
        "deleting an FDE cascades personal_mac runner deletion and sets runner_id NULL");
  }

  @Test
  void aV1025DatabaseWalksTo1026WithRoutinesSkillsAndIntegrations() {
    stageReleaseThrough(1025);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertTrue(columns(db, "channels").contains("agents_paused"));
    assertEquals(
        0L,
        db.queryOne("SELECT agents_paused FROM channels WHERE id = 'c1'", row -> row.integer(0))
            .orElseThrow());
    assertTrue(columns(db, "routines").contains("approval_policy"));
    assertTrue(columns(db, "routine_runs").contains("cost_cents"));
    assertTrue(columns(db, "company_seeds").contains("seed_key"));
    assertTrue(columns(db, "skills").contains("content_sha256"));
    assertTrue(columns(db, "channel_skills").contains("skill_id"));
    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name",
            row -> row.text(0));
    assertTrue(indexes.contains("idx_routines_due"));
    assertTrue(indexes.contains("idx_routines_channel"));
    assertTrue(indexes.contains("idx_routine_runs_routine"));
    assertTrue(indexes.contains("idx_routine_runs_active"));
    assertTrue(indexes.contains("idx_routine_runs_thread"));
    assertTrue(indexes.contains("idx_skills_auto_attach"));
    assertFalse(indexes.contains("idx_integrations_auto_attach"));
  }

  @Test
  void aV1026DatabaseAddsThreadCheckpointsTableAndIndexes() {
    stageReleaseThrough(1026);

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(
            "id",
            "thread_id",
            "snapshot_name",
            "kind",
            "label",
            "git_head",
            "turn_id",
            "created_by",
            "created_at",
            "agent"),
        columns(db, "thread_checkpoints"));
    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name",
            row -> row.text(0));
    assertTrue(indexes.contains("idx_thread_checkpoints_thread"));
    assertTrue(indexes.contains("idx_thread_checkpoints_thread_kind"));

    var listPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT id, thread_id, snapshot_name, kind, label, git_head,"
                + " turn_id, created_by, created_at FROM thread_checkpoints"
                + " WHERE thread_id = ?1 ORDER BY created_at DESC, id DESC",
            row -> row.text(3),
            "t1");
    assertTrue(
        listPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "list query uses idx_thread_checkpoints_thread without temp sort: " + listPlan);

    var countPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT COUNT(*) FROM thread_checkpoints"
                + " WHERE thread_id = ?1 AND kind = ?2",
            row -> row.text(3),
            "t1",
            "manual");
    assertTrue(
        countPlan.stream().anyMatch(p -> p.contains("COVERING INDEX")),
        "countByKind uses covering index: " + countPlan);

    var excessPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT id, thread_id, snapshot_name, kind, label, git_head,"
                + " turn_id, created_by, created_at FROM thread_checkpoints"
                + " WHERE thread_id = ?1 AND kind = ?2"
                + " ORDER BY created_at DESC, id DESC LIMIT -1 OFFSET ?3",
            row -> row.text(3),
            "t1",
            "auto_pre_turn",
            20);
    assertTrue(
        excessPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "oldestExcess uses idx_thread_checkpoints_thread_kind without temp sort: " + excessPlan);
  }

  @Test
  void aV1027DatabaseAddsCatalogLogoColumnsAndTerminalSessionTitlesTable() {
    stageReleaseThrough(1027);
    var idBefore = new DatabaseCatalog(db).id();
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t1', 'c1', 'T', 'channel', 'fde_ada', 'tc1', 1, 'fde_ada', 'hi', 10, 1,"
            + " 10)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(idBefore, new DatabaseCatalog(db).id());
    assertTrue(columns(db, "catalog").contains("logo"));
    assertTrue(columns(db, "catalog").contains("logo_etag"));
    assertEquals(
        List.of("thread_id", "session_name", "title", "updated_at"),
        columns(db, "terminal_session_titles"));

    db.execute(
        "INSERT INTO terminal_session_titles (thread_id, session_name, title, updated_at)"
            + " VALUES ('t1', 'app-shell', 'API server', 20)");
    var singlePlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT session_name, title FROM terminal_session_titles"
                + " WHERE thread_id = ?1",
            row -> row.text(3),
            "t1");
    assertTrue(
        singlePlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "single-thread title lookup uses PK prefix without scan: " + singlePlan);

    var batchPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT thread_id, session_name, title FROM terminal_session_titles"
                + " WHERE thread_id IN (?1, ?2)",
            row -> row.text(3),
            "t1",
            "t2");
    assertTrue(
        batchPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "batched title lookup uses PK prefix without scan: " + batchPlan);

    db.execute("DELETE FROM threads WHERE id = 't1'");
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM terminal_session_titles", row -> row.integer(0))
            .orElseThrow(),
        "deleting a thread cascades its terminal session titles");
  }

  @Test
  void aV1028DatabaseMigratesInboxItemsPreservingOpenAndSnoozedAndIndexingDoneQueries() {
    stageReleaseThrough(1028);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO channel_members (channel_id, member_id, kind, name, joined_at)"
            + " VALUES ('c1', 'fde_ada', 'person', 'Ada', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t1', 'c1', 'Launch', 'channel', 'fde_ada', 'tc1', 2, 'fde_ada', 'hi', 10,"
            + " 1, 10)");
    db.execute(
        "INSERT INTO inbox_items (id, person_id, thread_id, channel_id, cause, ask_seq, kind,"
            + " text, at) VALUES ('i-open', 'fde_ada', 't1', 'c1', 'mention', 0, 'mention', 'm', 10)");
    db.execute(
        "INSERT INTO inbox_items (id, person_id, thread_id, channel_id, cause, ask_seq, kind,"
            + " text, at, snoozed_to_reply)"
            + " VALUES ('i-snoozed', 'fde_ada', 't1', 'c1', 'review', 0, 'review', 'r', 11, 1)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of("i-open|open|1|", "i-snoozed|snoozed|0|"),
        db.query(
            "SELECT id || '|' || state || '|' || open || '|' || COALESCE(done_at, '')"
                + " FROM inbox_items ORDER BY id",
            row -> row.text(0)));

    var plans =
        Map.of(
            "active-first",
            db.query(
                "EXPLAIN QUERY PLAN " + InboxStore.FIRST_PAGE_SQL,
                row -> row.text(3),
                "fde_ada",
                50),
            "active-before",
            db.query(
                "EXPLAIN QUERY PLAN " + InboxStore.BEFORE_PAGE_SQL,
                row -> row.text(3),
                "fde_ada",
                1L,
                10L,
                "i-open",
                50),
            "done-first",
            db.query(
                "EXPLAIN QUERY PLAN " + InboxStore.DONE_FIRST_PAGE_SQL,
                row -> row.text(3),
                "fde_ada",
                1L,
                50),
            "done-before",
            db.query(
                "EXPLAIN QUERY PLAN " + InboxStore.DONE_BEFORE_PAGE_SQL,
                row -> row.text(3),
                "fde_ada",
                1L,
                10L,
                "i-open",
                50),
            "single-item",
            db.query(
                "EXPLAIN QUERY PLAN " + InboxStore.ITEM_SQL,
                row -> row.text(3),
                "fde_ada",
                "i-open"),
            "open-count",
            db.query(
                "EXPLAIN QUERY PLAN " + InboxItems.OPEN_COUNT_SQL, row -> row.text(3), "fde_ada"),
            "stream-page",
            db.query(
                "EXPLAIN QUERY PLAN " + StreamLog.PAGE_SQL,
                row -> row.text(3),
                0L,
                500L,
                "fde_ada"));
    plans.forEach(
        (name, plan) ->
            assertTrue(
                plan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
                name + " must not scan or sort: " + plan));
  }

  @Test
  void aV1030DatabaseMigratesToV1031PreservingThreadsTurnsAndForeignKeys() {
    stageReleaseThrough(1030);
    var idBefore = new DatabaseCatalog(db).id();
    db.execute("UPDATE catalog SET name = 'Stead'");
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t1', 'c1', 'Root', 'channel', 'fde_ada', 'tc1', 1, 'fde_ada', 'hi', 10,"
            + " 1, 10)");
    db.execute(
        "INSERT INTO chat_sessions (id, opener, project, workspace, harness, mode, inside,"
            + " created_at, thread_id)"
            + " VALUES ('s1', 'fde_ada', 'app', 'main', 'claude-code', 'default', 0, 10, 't1')");
    db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES ('t1', 1, 'claude-code', 's1', 0, 1, 10)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    var catalog = new DatabaseCatalog(db);
    assertEquals(idBefore, catalog.id());
    assertEquals(Optional.of("Stead"), catalog.name());
    assertFalse(catalog.cloakDefault());
    assertFalse(catalog.rlOptIn());

    assertTrue(columns(db, "threads").contains("parent_thread_id"));
    assertTrue(columns(db, "threads").contains("spawn_depth"));
    assertTrue(columns(db, "threads").contains("cloak_override"));
    assertTrue(columns(db, "thread_turns").contains("wake_id"));
    assertTrue(columns(db, "catalog").contains("cloak_default"));
    assertTrue(columns(db, "catalog").contains("rl_opt_in"));

    assertEquals(
        List.of("t1|null|0|null"),
        db.query(
            "SELECT id, parent_thread_id, spawn_depth, cloak_override FROM threads",
            row ->
                row.text(0)
                    + "|"
                    + row.text(1)
                    + "|"
                    + row.integer(2)
                    + "|"
                    + (row.isNull(3) ? "null" : row.integer(3))));
    assertEquals(
        List.of("t1|1|null"),
        db.query(
            "SELECT thread_id, turn, wake_id FROM thread_turns",
            row -> row.text(0) + "|" + row.integer(1) + "|" + row.text(2)));

    // CHECK constraints enforce spawn_depth in [0, 2] and boolean columns in {0, 1}
    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
                    + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
                    + " spawn_depth) VALUES ('t-deep', 'c1', 'Deep', 'channel', 'fde_ada', NULL,"
                    + " 0, 'fde_ada', '', 11, 2, 11, 3)"));
    assertThrows(
        SqliteException.class,
        () -> db.execute("UPDATE threads SET cloak_override = 2 WHERE id = 't1'"));
    assertThrows(SqliteException.class, () -> db.execute("UPDATE catalog SET cloak_default = 2"));
    assertThrows(SqliteException.class, () -> db.execute("UPDATE catalog SET rl_opt_in = 2"));

    // ON DELETE SET NULL preserves child threads when parent is deleted
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at,"
            + " parent_thread_id, spawn_depth)"
            + " VALUES ('t-child', 'c1', 'Child', 'channel', 'fde_ada', NULL, 0, 'fde_ada', '',"
            + " 12, 3, 12, 't1', 1)");
    db.execute("DELETE FROM threads WHERE id = 't1'");
    assertEquals(
        List.of("t-child|null|1"),
        db.query(
            "SELECT id, parent_thread_id, spawn_depth FROM threads WHERE id = 't-child'",
            row -> row.text(0) + "|" + row.text(1) + "|" + row.integer(2)));
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after migration and parent delete");

    var childrenPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + MessagingAccess.THREAD_CHILDREN_SQL,
            row -> row.text(3),
            "t-child",
            "fde_ada");
    assertTrue(
        childrenPlan.stream().anyMatch(p -> p.contains("idx_threads_parent")),
        "listChildren uses partial idx_threads_parent: " + childrenPlan);
    assertTrue(
        childrenPlan.stream()
            .filter(p -> !p.equals("SCAN s"))
            .noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "listChildren must not scan or sort: " + childrenPlan);
    var countPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ThreadHierarchy.childCountsSql(2),
            row -> row.text(3),
            "fde_ada",
            "t1",
            "t-child");
    assertTrue(
        countPlan.stream().anyMatch(p -> p.contains("idx_threads_parent")),
        "childCounts uses partial idx_threads_parent: " + countPlan);
    assertTrue(
        countPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "childCounts must not scan or sort: " + countPlan);
  }

  @Test
  void aV1031DatabaseMigratesToV1032PreservingRoutinesThreadsAndForeignKeys() {
    stageReleaseThrough(1031);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'app', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t1', 'c1', 'Root', 'channel', 'fde_ada', 'tc1', 1, 'fde_ada', 'hi', 10,"
            + " 1, 10)");
    db.execute(
        "INSERT INTO routines (id, slug, name, description, enabled, trigger_kind, schedule_cron,"
            + " timezone, channel_id, owner_id, agent, prompt, thread_mode, budget_cents,"
            + " approval_policy, created_by, created_at, updated_at)"
            + " VALUES ('r1', 'heartbeat', 'Heartbeat', 'Check status', 1, 'schedule',"
            + " '*/15 * * * *', 'UTC', 'c1', 'fde_ada', 'claude-code', 'Check queue',"
            + " 'reuse_thread', 500, 'ask_outbound', 'fde_ada', 10, 10)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(
            "id",
            "agent_id",
            "thread_id",
            "trigger_kind",
            "coalesce_key",
            "payload_json",
            "status",
            "attempt",
            "max_attempts",
            "available_at",
            "lease_until",
            "lease_owner",
            "last_error",
            "created_at",
            "updated_at"),
        columns(db, "agent_wakes"));
    assertTrue(columns(db, "routines").contains("precheck_command"));
    assertTrue(columns(db, "routines").contains("silent_on_noop"));
    assertTrue(columns(db, "routines").contains("consecutive_failures"));
    assertTrue(columns(db, "routines").contains("paused_reason"));

    assertEquals(
        List.of("r1|null|1|0|null"),
        db.query(
            "SELECT id, precheck_command, silent_on_noop, consecutive_failures, paused_reason"
                + " FROM routines",
            row ->
                row.text(0)
                    + "|"
                    + row.text(1)
                    + "|"
                    + row.integer(2)
                    + "|"
                    + row.integer(3)
                    + "|"
                    + row.text(4)));

    // CHECK constraints and partial unique indexes on agent_wakes + routines
    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO agent_wakes (id, agent_id, thread_id, trigger_kind, available_at,"
                    + " created_at, updated_at)"
                    + " VALUES ('w-bad', 'claude-code', 't1', 'invalid', 1000, 1000, 1000)"));
    assertThrows(
        SqliteException.class,
        () -> db.execute("UPDATE routines SET silent_on_noop = 2 WHERE id = 'r1'"));
    assertThrows(
        SqliteException.class,
        () -> db.execute("UPDATE routines SET consecutive_failures = -1 WHERE id = 'r1'"));

    db.execute(
        "INSERT INTO agent_wakes (id, agent_id, thread_id, trigger_kind, coalesce_key,"
            + " available_at, created_at, updated_at)"
            + " VALUES ('w1', 'claude-code', 't1', 'schedule', 'burst-1', 1000, 1000, 1000)");
    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                "INSERT INTO agent_wakes (id, agent_id, thread_id, trigger_kind, coalesce_key,"
                    + " available_at, created_at, updated_at)"
                    + " VALUES ('w2', 'claude-code', 't1', 'schedule', 'burst-1', 1000, 1000,"
                    + " 1000)"),
        "idx_agent_wakes_coalesce forbids duplicate pending wakes for same (agent_id, coalesce_key)");

    var duePlan =
        db.query("EXPLAIN QUERY PLAN " + WakeStore.CLAIM_DUE_SQL, row -> row.text(3), 2000L);
    assertTrue(
        duePlan.stream().anyMatch(p -> p.contains("idx_agent_wakes_due")),
        "claimNext due query must use idx_agent_wakes_due: " + duePlan);
    assertTrue(
        duePlan.stream().anyMatch(p -> p.contains("idx_agent_wakes_running")),
        "claimNext active check must use idx_agent_wakes_running: " + duePlan);
    assertTrue(
        duePlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "claimNext due query must not scan or sort: " + duePlan);

    var leasePlan =
        db.query("EXPLAIN QUERY PLAN " + WakeStore.EXPIRED_LEASES_SQL, row -> row.text(3), 2000L);
    assertTrue(
        leasePlan.stream().anyMatch(p -> p.contains("idx_agent_wakes_lease")),
        "expired lease recovery must use idx_agent_wakes_lease: " + leasePlan);
    assertTrue(
        leasePlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "expired lease recovery must not scan or sort: " + leasePlan);

    var threadPlan =
        db.query("EXPLAIN QUERY PLAN " + WakeStore.LIST_BY_THREAD_SQL, row -> row.text(3), "t1");
    assertTrue(
        threadPlan.stream().anyMatch(p -> p.contains("idx_agent_wakes_thread")),
        "listByThread must use idx_agent_wakes_thread: " + threadPlan);
    assertTrue(
        threadPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "listByThread must not scan or sort: " + threadPlan);

    // ON DELETE CASCADE cleans up wakes when their thread is deleted
    db.execute("DELETE FROM threads WHERE id = 't1'");
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM agent_wakes", row -> row.integer(0)).orElseThrow(),
        "deleting a thread cascades its agent_wakes");
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1031 -> 1032 migration");
  }

  @Test
  void aV1032DatabaseMigratesToV1033PreservingRoutinesCatalogAndTriggerForeignKeys() {
    stageReleaseThrough(1032);
    db.execute("INSERT INTO catalog (id) VALUES ('org-1032')");
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('ch1', 'ops', 'ada', 'cl-ops', 1)");
    db.execute(
        """
        INSERT INTO routines (
            id, slug, name, description, enabled, trigger_kind, schedule_cron, timezone,
            channel_id, owner_id, agent, prompt, thread_mode, budget_cents, approval_policy,
            created_by, created_at, updated_at)
        VALUES ('r1', 'cos', 'Chief of Staff', '', 1, 'manual', NULL, 'UTC',
                'ch1', 'ada', 'claude-code', 'Brief', 'reuse_thread', 500, 'ask_outbound',
                'ada', 1, 1)""");

    var copy = new SchemaManager(db).migrate();
    assertTrue(copy.isPresent(), "v1032 database gets a pre-migration backup");
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        "harness|inherit|0",
        db.queryOne(
                "SELECT runtime_kind || '|' || cloak_mode || '|' || daily_budget_cents"
                    + " FROM routines WHERE id = 'r1'",
                row -> row.text(0))
            .orElseThrow());
    assertEquals(
        0L,
        db.queryOne("SELECT daily_budget_cents FROM catalog", row -> row.integer(0)).orElseThrow());
    db.execute(
        """
        INSERT INTO routine_triggers (
            id, routine_id, kind, enabled, event_type, event_channel_id, created_at, updated_at)
        VALUES ('tr1', 'r1', 'event', 1, 'thread.added', 'ch1', 1, 1)""");
    db.execute("DELETE FROM routines WHERE id = 'r1'");
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM routine_triggers", row -> row.integer(0)).orElseThrow(),
        "deleting a routine cascades its routine_triggers");
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1032 -> 1033 migration");
  }

  @Test
  void aV1033DatabaseMigratesToV1034AndK1QueriesUseIndexesWithoutScans() {
    stageReleaseThrough(1033);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch1', 'ops', 'c-ops', 'fde_ada', 1)");
    db.execute(
        """
        INSERT INTO threads (
            id, channel_id, title, visibility, owner_id, last_seq, last_author_id,
            last_text, last_at, activity, created_at, agent, direct, agent_handed)
        VALUES ('t1', 'ch1', 'Root', 'channel', 'fde_ada', 1, 'fde_ada', 'hi', 1, 1, 1,
                'claude-code', 'owner', 0)""");
    db.execute(
        "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
            + " VALUES ('t1', 'claude-code', 0, 1)");
    db.execute(
        """
        INSERT INTO messages (thread_id, seq, author_id, kind, text, at, event)
        VALUES ('t1', 1, 'fde_ada', 'text', 'hi', 1, 1)""");

    var copy = new SchemaManager(db).migrate();
    assertTrue(copy.isPresent(), "v1033 database gets a pre-migration backup");
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertTrue(
        db.queryOne(
                "SELECT directed FROM messages WHERE thread_id = 't1' AND seq = 1",
                row -> row.isNull(0))
            .orElseThrow(),
        "legacy message rows stay NULL for directed");
    assertTrue(
        db.queryOne(
                "SELECT priority_at FROM thread_agents WHERE thread_id = 't1' AND agent = 'claude-code'",
                row -> row.isNull(0))
            .orElseThrow());

    db.execute(
        "INSERT INTO thread_queue_actions (thread_id, person_id, client_id, action, agent, at)"
            + " VALUES ('t1', 'fde_ada', 'cid-1', 'run_now', 'claude-code', 2)");
    assertEquals(
        1L,
        db.queryOne("SELECT COUNT(*) FROM thread_queue_actions", row -> row.integer(0))
            .orElseThrow());

    var childrenFirstPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + MessagingAccess.THREAD_CHILDREN_FIRST_PAGE_SQL,
            row -> row.text(3),
            "t1",
            "fde_ada",
            10);
    assertTrue(
        childrenFirstPlan.stream().anyMatch(p -> p.contains("idx_threads_parent")),
        "children first page uses idx_threads_parent: " + childrenFirstPlan);
    assertTrue(
        childrenFirstPlan.stream()
            .filter(p -> !p.equals("SCAN s"))
            .noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "children first page must not scan or sort: " + childrenFirstPlan);

    var childrenBeforePlan =
        db.query(
            "EXPLAIN QUERY PLAN " + MessagingAccess.THREAD_CHILDREN_BEFORE_PAGE_SQL,
            row -> row.text(3),
            "t1",
            "fde_ada",
            100L,
            "t1",
            10);
    assertTrue(
        childrenBeforePlan.stream().anyMatch(p -> p.contains("idx_threads_parent")),
        "children before page uses idx_threads_parent: " + childrenBeforePlan);
    assertTrue(
        childrenBeforePlan.stream()
            .filter(p -> !p.equals("SCAN s"))
            .noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "children before page must not scan or sort: " + childrenBeforePlan);

    var queuePlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ThreadQueue.laggingAgentsSql(2),
            row -> row.text(3),
            "t1",
            "t2");
    assertTrue(
        queuePlan.stream().noneMatch(p -> p.contains("SCAN")),
        "laggingAgentsSql must not full-scan: " + queuePlan);

    var afterPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ThreadMessages.MESSAGES_AFTER_PAGE_SQL,
            row -> row.text(3),
            "t1",
            1L,
            10);
    assertTrue(
        afterPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "after_seq uses PK seek without scan or sort: " + afterPlan);

    var atOrBeforePlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ThreadMessages.MESSAGES_AT_OR_BEFORE_PAGE_SQL,
            row -> row.text(3),
            "t1",
            5L,
            10);
    assertTrue(
        atOrBeforePlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "around_seq before half uses PK seek without scan or sort: " + atOrBeforePlan);

    var childCountsPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ThreadHierarchy.childCountsSql(2),
            row -> row.text(3),
            "fde_ada",
            "t1",
            "t2");
    assertTrue(
        childCountsPlan.stream().anyMatch(p -> p.contains("idx_threads_parent")),
        "childCountsSql uses idx_threads_parent: " + childCountsPlan);
    assertTrue(
        childCountsPlan.stream().noneMatch(p -> p.contains("SCAN")),
        "childCountsSql must not full-scan: " + childCountsPlan);

    var sharedSummaryPlan =
        db.query(
            "EXPLAIN QUERY PLAN "
                + ThreadHierarchy.sharedChildSummarySql(ThreadStore.Visibility.RESTRICTED, 1),
            row -> row.text(3),
            "t1",
            "c1",
            "fde_ada");
    assertTrue(
        sharedSummaryPlan.stream().anyMatch(p -> p.contains("idx_threads_parent")),
        "sharedChildSummarySql uses idx_threads_parent: " + sharedSummaryPlan);
    assertTrue(
        sharedSummaryPlan.stream().noneMatch(p -> p.contains("SCAN")),
        "sharedChildSummarySql must not full-scan: " + sharedSummaryPlan);

    var openTurnQueuesPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ChannelMembership.OPEN_TURN_QUEUES_IN_CHANNEL_SQL,
            row -> row.text(3),
            "c1");
    assertTrue(
        openTurnQueuesPlan.stream().anyMatch(p -> p.contains("idx_thread_turns_open")),
        "open-turn channel queue query uses idx_thread_turns_open: " + openTurnQueuesPlan);
    assertTrue(
        openTurnQueuesPlan.stream().noneMatch(p -> p.contains("SCAN")),
        "open-turn channel queue query must not full-scan: " + openTurnQueuesPlan);

    db.execute("DELETE FROM threads WHERE id = 't1'");
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM thread_queue_actions", row -> row.integer(0))
            .orElseThrow(),
        "deleting thread cascades thread_queue_actions");
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1033 -> 1034 migration");
  }

  @Test
  void aV1036DatabaseMigratesToV1037AndK4QueriesUseIndexesWithoutScans() {
    stageReleaseThrough(1036);
    new SchemaManager(db).migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertTrue(columns(db, "catalog").contains("agents_paused"));
    assertTrue(columns(db, "chat_sessions").contains("owner_agent"));
    assertEquals(
        0L, db.queryOne("SELECT agents_paused FROM catalog", row -> row.integer(0)).orElseThrow());

    var visiblePlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ThreadVisibility.visibleThreadsSql(3),
            row -> row.text(3),
            "fde_ada",
            "t1",
            "t2",
            "t3");
    assertTrue(
        visiblePlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "visibleThreadsSql must not full-scan or temp-sort: " + visiblePlan);

    var spendPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT routine_id, cost_cents FROM routine_runs"
                + " WHERE started_at >= ?1 AND cost_cents > 0"
                + "   AND (billing_source IS NULL OR billing_source != 'subscription')",
            row -> row.text(3),
            0L);
    assertTrue(
        spendPlan.stream().anyMatch(p -> p.contains("idx_routine_runs_started")),
        "daily routine spend query uses idx_routine_runs_started: " + spendPlan);
    assertTrue(
        spendPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "daily routine spend query must not full-scan or temp-sort: " + spendPlan);

    var triggersPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT id, routine_id FROM routine_triggers"
                + " WHERE routine_id IN (?1, ?2)"
                + " ORDER BY routine_id ASC, created_at ASC, id ASC",
            row -> row.text(3),
            "r1",
            "r2");
    assertTrue(
        triggersPlan.stream().anyMatch(p -> p.contains("idx_routine_triggers_routine")),
        "batched routine_triggers query uses idx_routine_triggers_routine: " + triggersPlan);
    assertTrue(
        triggersPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "batched routine_triggers query must not full-scan or temp-sort: " + triggersPlan);

    var openChatPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ChatStore.OPEN_FOR_THREAD_HARNESS_SQL,
            row -> row.text(3),
            "t1",
            "r1");
    assertTrue(
        openChatPlan.stream().anyMatch(p -> p.contains("idx_chat_sessions_thread_agent")),
        "openFor thread/agent lookup uses idx_chat_sessions_thread_agent: " + openChatPlan);
    assertTrue(
        openChatPlan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
        "openFor thread/agent lookup must not full-scan or temp-sort: " + openChatPlan);
  }

  @Test
  void aV1037DatabaseMigratesToV1038BackfillingFtsAndK5QueriesUseIndexesWithoutScans() {
    stageReleaseThrough(1037);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch1', 'ops', 'c-ops', 'fde_ada', 1)");
    db.execute(
        """
        INSERT INTO threads (
            id, channel_id, title, visibility, owner_id, last_seq, last_author_id,
            last_text, last_at, activity, created_at)
        VALUES ('t1', 'ch1', 'Northwind renewal plan', 'channel', 'fde_ada', 1, 'fde_ada',
                'Check contract clause', 1, 1, 1)""");
    db.execute(
        """
        INSERT INTO messages (thread_id, seq, author_id, kind, text, at, event)
        VALUES ('t1', 1, 'fde_ada', 'text', 'Check Northwind contract clause', 1, 1)""");

    new SchemaManager(db).migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of("t1"),
        db.query(
            "SELECT f.thread_id FROM threads_fts"
                + " JOIN threads_fts_map f ON f.fts_rowid = threads_fts.rowid"
                + " WHERE threads_fts MATCH '\"northwind\"*'",
            row -> row.text(0)),
        "v1038 migration backfills existing thread titles into threads_fts");
    assertEquals(
        List.of("t1:1"),
        db.query(
            "SELECT f.thread_id || ':' || f.seq FROM messages_fts"
                + " JOIN messages_fts_map f ON f.fts_rowid = messages_fts.rowid"
                + " WHERE messages_fts MATCH '\"contract\"*'",
            row -> row.text(0)),
        "v1038 migration backfills existing text messages into messages_fts");
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1037 -> 1038 migration");

    for (var check :
        List.of(
            db.query(
                "EXPLAIN QUERY PLAN " + ActiveChannelThreads.UNREAD_FIRST_SQL,
                row -> row.text(3),
                "ch1",
                "fde_ada",
                51),
            db.query(
                "EXPLAIN QUERY PLAN " + ActiveChannelThreads.UNREAD_BEFORE_SQL,
                row -> row.text(3),
                "ch1",
                "fde_ada",
                100L,
                51),
            db.query(
                "EXPLAIN QUERY PLAN " + ActiveChannelThreads.OPEN_ASK_SQL,
                row -> row.text(3),
                "ch1",
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN " + ActiveChannelThreads.TASK_NEEDS_SQL,
                row -> row.text(3),
                "ch1",
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN " + ActiveChannelThreads.OPEN_TURN_SQL,
                row -> row.text(3),
                "ch1",
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN " + ActiveChannelThreads.hydrateSql(2),
                row -> row.text(3),
                null,
                "fde_ada",
                "t1",
                "t2"))) {
      assertTrue(
          check.stream()
              .filter(p -> !p.equals("SCAN s"))
              .noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
          "ActiveChannelThreads query must not full-scan or temp-sort: " + check);
    }

    for (var check :
        List.of(
            db.query(
                "EXPLAIN QUERY PLAN " + CountsChanged.COUNTS_FOR_PERSON_SQL,
                row -> row.text(3),
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN " + CountsChanged.TURN_CHANGE_VIEWERS_SQL,
                row -> row.text(3),
                "t1"),
            db.query(
                "EXPLAIN QUERY PLAN " + CountsChanged.COMPUTER_OWNER_SQL, row -> row.text(3), "t1"),
            db.query(
                "EXPLAIN QUERY PLAN " + CountsChanged.COUNTS_IF_VISIBLE_SQL,
                row -> row.text(3),
                "t1",
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN " + CountsChanged.READ_VIEWERS_OF_ROOT_THREAD_SQL,
                row -> row.text(3),
                "t1",
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN " + CountsChanged.NEW_CHANNEL_THREAD_VIEWERS_SQL,
                row -> row.text(3),
                "c1",
                "fde_ada"))) {
      assertTrue(
          check.stream()
              .filter(
                  p ->
                      !p.equals("SCAN active")
                          && !p.equals("SCAN open_tasks")
                          && !p.equals("SCAN unread_threads"))
              .noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE")),
          "CountsChanged query must not full-scan or temp-sort: " + check);
    }
  }

  @Test
  void aV1038DatabaseMigratesToV1039AndConnectorQueriesUseIndexesWithoutScans() {
    stageReleaseThrough(1038);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch1', 'ops', 'c-ops', 'fde_ada', 1)");

    new SchemaManager(db).migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1038 -> 1039 migration");

    for (var plan :
        List.of(
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM connectors"
                    + " WHERE scope = 'company' AND slug = ?1",
                row -> row.text(3),
                "stripe"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM connectors"
                    + " WHERE scope = 'channel' AND channel_id = ?1 AND slug = ?2",
                row -> row.text(3),
                "ch1",
                "stripe"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM connectors"
                    + " WHERE scope = 'person' AND person_id = ?1 AND slug = ?2",
                row -> row.text(3),
                "fde_ada",
                "gmail"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM connectors"
                    + " WHERE scope = 'channel' AND channel_id = ?1",
                row -> row.text(3),
                "ch1"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM connectors"
                    + " WHERE scope = 'person' AND person_id = ?1",
                row -> row.text(3),
                "fde_ada"),
            db.query(
                """
                EXPLAIN QUERY PLAN
                SELECT c.id FROM connectors c WHERE c.scope = 'company'
                UNION ALL
                SELECT c.id FROM channel_members cm
                JOIN channels ch ON ch.id = cm.channel_id
                JOIN connectors c ON c.channel_id = cm.channel_id AND c.scope = 'channel'
                WHERE cm.member_id = ?1 AND cm.left_at IS NULL AND ch.archived_at IS NULL""",
                row -> row.text(3),
                "fde_ada"))) {
      assertTrue(
          plan.stream()
              .noneMatch(
                  p ->
                      (p.contains("SCAN")
                              && !p.contains("USING INDEX")
                              && !p.contains("USING COVERING INDEX"))
                          || p.contains("TEMP B-TREE")),
          "Connector query must use index without full table scan: " + plan);
      assertTrue(
          plan.stream()
              .anyMatch(p -> p.contains("USING INDEX") || p.contains("USING COVERING INDEX")),
          "Connector query must hit an index: " + plan);
    }
  }

  @Test
  void aV1039DatabaseMigratesToV1040AndBackfillsSkillVersionsAndUsesIndexes() {
    stageReleaseThrough(1039);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'ops', 'c-ops', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO skills (id, slug, name, description, version, content_md, content_sha256,"
            + " auto_attach, created_by, updated_by, created_at, updated_at)"
            + " VALUES ('sk_1', 'deploy', 'Deploy', 'Ship it', 2, '# Deploy', 'sha256-test', 1,"
            + " 'fde_ada', 'fde_ada', 100, 200)");
    db.execute(
        "INSERT INTO channel_skills (channel_id, skill_id, attached_by, attached_at)"
            + " VALUES ('ch_1', 'sk_1', 'fde_ada', 150)");
    db.execute(
        "INSERT INTO connectors (id, slug, name, scope, provider, status, config_json,"
            + " created_by, updated_by, created_at, updated_at)"
            + " VALUES ('cn_1', 'stripe', 'Stripe', 'company', 'http_api', 'connected', '{}',"
            + " 'fde_ada', 'fde_ada', 100, 200)");

    new SchemaManager(db).migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1039 -> 1040 migration");

    assertEquals(
        List.of("company"),
        db.query("SELECT scope FROM skills WHERE id = 'sk_1'", row -> row.text(0)));
    assertEquals(
        List.of("2:Deploy:# Deploy"),
        db.query(
            "SELECT version || ':' || name || ':' || content_md FROM skill_versions"
                + " WHERE skill_id = 'sk_1'",
            row -> row.text(0)));
    assertEquals(
        List.of(1L),
        db.query(
            "SELECT COUNT(*) FROM channel_skills WHERE channel_id = 'ch_1' AND skill_id = 'sk_1'",
            row -> row.integer(0)));
    assertEquals(
        List.of(1L),
        db.query(
            "SELECT COUNT(*) FROM connectors WHERE id = 'cn_1'"
                + " AND last_used_at IS NULL AND last_checked_at IS NULL AND last_error IS NULL",
            row -> row.integer(0)));

    for (var plan :
        List.of(
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM skills WHERE scope = 'company' AND slug = ?1",
                row -> row.text(3),
                "deploy"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM skills"
                    + " WHERE scope = 'person' AND person_id = ?1 AND slug = ?2",
                row -> row.text(3),
                "fde_ada",
                "deploy"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT id FROM skills WHERE scope = 'person' AND person_id = ?1",
                row -> row.text(3),
                "fde_ada"),
            db.query(
                "EXPLAIN QUERY PLAN SELECT version FROM skill_versions WHERE skill_id = ?1",
                row -> row.text(3),
                "sk_1"))) {
      assertTrue(
          plan.stream()
              .noneMatch(
                  p ->
                      (p.contains("SCAN")
                              && !p.contains("USING INDEX")
                              && !p.contains("USING COVERING INDEX"))
                          || p.contains("TEMP B-TREE")),
          "v1040 skill query must use index without full table scan: " + plan);
    }

    db.execute("DELETE FROM skills WHERE id = 'sk_1'");
    assertEquals(
        List.of(0L),
        db.query(
            "SELECT COUNT(*) FROM channel_skills WHERE skill_id = 'sk_1'", row -> row.integer(0)));
    assertEquals(
        List.of(0L),
        db.query(
            "SELECT COUNT(*) FROM skill_versions WHERE skill_id = 'sk_1'", row -> row.integer(0)));
  }

  @Test
  void aV1042DatabaseMigratesToV1043PreservingLegacyDevicesAndUsingCredentialIndex() {
    stageReleaseThrough(1042);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO person_devices"
            + " (person_id, device_id, platform, token, environment, app, created_at, updated_at)"
            + " VALUES ('fde_ada', 'legacy-iphone', 'ios',"
            + " '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',"
            + " 'production', 'sh.standardapplied.sail', 100, 100)");

    new SchemaManager(db).migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(),
        db.query("PRAGMA foreign_key_check", row -> row.text(0)),
        "no foreign key violations after 1042 -> 1043 migration");
    assertEquals(
        List.of("legacy-iphone:null"),
        db.query(
            "SELECT device_id || ':' || COALESCE(credential_hash, 'null') FROM person_devices",
            row -> row.text(0)));

    var deletePlan =
        db.query(
            "EXPLAIN QUERY PLAN DELETE FROM person_devices WHERE credential_hash = ?1",
            row -> row.text(3),
            "hash-1");
    assertTrue(
        deletePlan.stream().anyMatch(p -> p.contains("idx_person_devices_credential")),
        "DELETE by credential_hash must use idx_person_devices_credential: " + deletePlan);
  }

  @Test
  void aV1043DatabaseMigratesToV1044BackfillingAgentKindAndDefaultingCrossChannelScope() {
    stageReleaseThrough(1043);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('c1', 'eng', 'fde_ada', 'cl1', 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('t1', 'c1', 'Thread', 'channel', 'fde_ada', 'clt1', 1, 'fde_ada',"
            + " 'hi', 10, 10, 10)");
    db.execute(
        "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
            + " VALUES ('t1', 'claude-code', 0, 1), ('t1', 'rt_finance', 0, 2)");

    new SchemaManager(db).migrate();
    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(0L),
        db.query("SELECT cross_channel_scope FROM threads WHERE id = 't1'", row -> row.integer(0)));
    assertEquals(
        List.of("claude-code:harness", "rt_finance:company_agent"),
        db.query(
            "SELECT agent || ':' || agent_kind FROM thread_agents WHERE thread_id = 't1'"
                + " ORDER BY joined_at ASC",
            row -> row.text(0)));
    assertThrows(
        RuntimeException.class,
        () -> db.execute("UPDATE threads SET cross_channel_scope = 2 WHERE id = 't1'"));
    assertThrows(
        RuntimeException.class,
        () ->
            db.execute(
                "INSERT INTO thread_agents (thread_id, agent, handed, joined_at, agent_kind)"
                    + " VALUES ('t1', 'codex', 0, 3, 'invalid')"));
  }

  @Test
  void migration1047AddsPersonLastActiveAtAndRoutineRunWokeAt() {
    stageReleaseThrough(1046);
    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    var fdeCols = db.query("PRAGMA table_info(fdes)", row -> row.text(1));
    assertTrue(fdeCols.contains("last_active_at"), "fdes.last_active_at present: " + fdeCols);
    var runCols = db.query("PRAGMA table_info(routine_runs)", row -> row.text(1));
    assertTrue(runCols.contains("woke_at"), "routine_runs.woke_at present: " + runCols);
  }

  @Test
  void migration1048AddsActiveInboxThreadIndex() {
    stageReleaseThrough(1047);
    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    var indexes =
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'inbox_items'",
            row -> row.text(0));
    assertTrue(
        indexes.contains("idx_inbox_items_thread"), "idx_inbox_items_thread present: " + indexes);
  }

  @Test
  void migration1049AddsRoutinePauseAttribution() {
    stageReleaseThrough(1048);
    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    var cols = columns(db, "routines");
    assertTrue(cols.contains("paused_at"), "routines.paused_at present: " + cols);
    assertTrue(cols.contains("paused_by"), "routines.paused_by present: " + cols);
  }

  @Test
  void migration1050AddsWidgetKindWidgetStatesCascadeAndUsesPrimaryKeyLookup() {
    stageReleaseThrough(1049);
    db.execute(
        """
        INSERT INTO artifacts (
            id, title, kind, mime_type, filename, content_hash, size_bytes,
            scope, channel_id, thread_id, owner_id, created_by, created_at, updated_at)
        VALUES (
            'art-pre-1050', 'Pre Report', 'doc', 'text/plain', 'pre.txt', 'hash0', 10,
            'company', NULL, NULL, 'p1', 'p1', 1, 1)
        """);
    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of("artifact_id", "version", "state_json", "updated_by", "updated_at"),
        columns(db, "widget_states"));
    // Existing artifact preserved and FTS index stays intact.
    assertEquals(
        1L,
        db.queryOne(
                "SELECT COUNT(*) FROM artifacts_fts WHERE artifacts_fts MATCH 'Report'",
                r -> r.integer(0))
            .orElseThrow());
    db.execute("INSERT INTO artifacts_fts(artifacts_fts) VALUES('integrity-check')");

    // New 'widget' kind accepted and widget_states cascades on delete.
    db.execute(
        """
        INSERT INTO artifacts (
            id, title, kind, mime_type, filename, content_hash, size_bytes,
            scope, channel_id, thread_id, owner_id, created_by, created_at, updated_at)
        VALUES (
            'art-widget-1', 'Calc', 'widget', 'text/html; charset=utf-8', 'calc.html', 'hash1', 42,
            'company', NULL, NULL, 'p1', 'p1', 2, 2)
        """);
    db.execute(
        "INSERT INTO widget_states (artifact_id, version, state_json, updated_by, updated_at)"
            + " VALUES ('art-widget-1', 1, '{\"a\":1}', 'p1', 2)");
    var plan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT version, state_json FROM widget_states"
                + " WHERE artifact_id = 'art-widget-1'",
            r -> r.text(3));
    assertTrue(
        plan.stream().anyMatch(p -> p.contains("SEARCH widget_states USING PRIMARY KEY")),
        "Expected PK lookup on widget_states, got: " + plan);
    assertTrue(
        plan.stream().noneMatch(p -> p.contains("SCAN") || p.contains("AUTOMATIC")),
        "Unexpected SCAN/AUTOMATIC plan: " + plan);

    db.execute("DELETE FROM artifacts WHERE id = 'art-widget-1'");
    assertEquals(
        0L,
        db.queryOne(
                "SELECT COUNT(*) FROM widget_states WHERE artifact_id = 'art-widget-1'",
                r -> r.integer(0))
            .orElseThrow());
  }

  @Test
  void migration1051AddsCheckpointAgentBackfillsAutoPreTurnAndUsesIndexes() {
    stageReleaseThrough(1050);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'eng', 'c-eng', 'fde_ada', 1)");
    db.execute(
        """
        INSERT INTO threads (id, channel_id, title, visibility, owner_id, last_seq,
                             last_author_id, last_text, last_at, activity, created_at)
        VALUES ('t_1', 'ch_1', 'Work', 'channel', 'fde_ada', 1, 'fde_ada', 'Hi', 1, 1, 1)""");
    db.execute(
        """
        INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)
        VALUES ('t_1', 1, 'claude-code', 'sess-1', 0, 1, 1)""");
    db.execute(
        """
        INSERT INTO thread_checkpoints
            (id, thread_id, snapshot_name, kind, label, git_head, turn_id, created_by, created_at)
        VALUES ('cp_auto', 't_1', 'cp-20261226000001-aaaa', 'auto_pre_turn', '', 'sha1',
                't_1.1', 'fde_ada', 10),
               ('cp_manual', 't_1', 'cp-20261226000002-bbbb', 'manual', 'Saved', 'sha1',
                NULL, 'fde_ada', 20)""");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertTrue(columns(db, "thread_checkpoints").contains("agent"));
    assertEquals(
        "claude-code",
        db.queryOne("SELECT agent FROM thread_checkpoints WHERE id = 'cp_auto'", row -> row.text(0))
            .orElseThrow());
    assertTrue(
        db.queryOne(
                "SELECT agent FROM thread_checkpoints WHERE id = 'cp_manual'", row -> row.isNull(0))
            .orElseThrow());

    var listPlan =
        db.query(
            """
            EXPLAIN QUERY PLAN
            SELECT tc.id, tc.agent, r.name
            FROM thread_checkpoints tc
            LEFT JOIN routines r ON r.id = tc.agent
            WHERE tc.thread_id = 't_1'
            ORDER BY tc.created_at DESC, tc.id DESC""",
            row -> row.text(3));
    assertTrue(
        listPlan.stream().anyMatch(p -> p.contains("idx_thread_checkpoints_thread")),
        "Expected idx_thread_checkpoints_thread, got: " + listPlan);
    assertTrue(
        listPlan.stream()
            .noneMatch(p -> p.contains("SCAN") || p.contains("TEMP B-TREE") || p.contains("AUTO")),
        "Unexpected scan/temp/automatic plan: " + listPlan);
  }

  @Test
  void migration1053PreservesPostMessageGrantsAndAllowsKnowledgeRead() {
    stageReleaseThrough(1052);
    db.execute(
        """
        INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)
        VALUES ('fde_ada', 'ada', 'Ada', 'ada@test', 'admin', 'active', 1)""");
    db.execute(
        """
        INSERT INTO channels (id, name, client_id, created_by, created_at)
        VALUES ('ch_1', 'ops', 'c-1', 'fde_ada', 1), ('ch_2', 'sales', 'c-2', 'fde_ada', 1)""");
    db.execute(
        """
        INSERT INTO routines
            (id, slug, name, description, enabled, trigger_kind, timezone, channel_id, owner_id,
             agent, prompt, thread_mode, budget_cents, approval_policy, created_by, created_at,
             updated_at)
        VALUES ('rtn_1', 'daily', 'Daily', '', 1, 'manual', 'UTC', 'ch_1', 'fde_ada',
                'claude-code', 'Check.', 'new_thread', 200, 'auto', 'fde_ada', 1, 1)""");
    db.execute(
        """
        INSERT INTO routine_channel_grants
            (id, routine_id, channel_id, action, granted_by, created_at)
        VALUES ('gr_1', 'rtn_1', 'ch_2', 'post_message', 'fde_ada', 10)""");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        "post_message",
        db.queryOne(
                "SELECT action FROM routine_channel_grants WHERE id = 'gr_1'", row -> row.text(0))
            .orElseThrow());
    db.execute(
        """
        INSERT INTO routine_channel_grants
            (id, routine_id, channel_id, action, granted_by, created_at)
        VALUES ('gr_2', 'rtn_1', 'ch_2', 'knowledge_read', 'fde_ada', 20)""");
    assertEquals(
        2L,
        db.queryOne("SELECT COUNT(*) FROM routine_channel_grants", row -> row.integer(0))
            .orElseThrow());
    assertTrue(
        db.queryOne(
                "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name ="
                    + " 'idx_routine_channel_grants_routine'",
                row -> row.integer(0))
            .isPresent(),
        "idx_routine_channel_grants_routine must be recreated after migration 1053");
  }

  @Test
  void migration1054AddsAutoTitleColumnDefaultingToZeroForExistingThreads() {
    stageReleaseThrough(1053);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'stead', 'c-1', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, last_seq,"
            + " last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('th_old', 'ch_1', '', 'channel', 'fde_ada', 0, 'fde_ada', '', 1, 1, 1)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        0L,
        db.queryOne("SELECT auto_title FROM threads WHERE id = 'th_old'", row -> row.integer(0))
            .orElseThrow());
  }

  @Test
  void migration1055AddsKeepAliveAndPresentIndexForTerminalsAndLocalCount() {
    stageReleaseThrough(1054);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'stead', 'c-1', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, last_seq,"
            + " last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('th_1', 'ch_1', 'dev', 'channel', 'fde_ada', 0, 'fde_ada', '', 1, 1, 1)");
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, since)"
            + " VALUES ('th_1', 'acme', 't-1', 'stopped', 1)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        0L,
        db.queryOne(
                "SELECT keep_alive FROM thread_computers WHERE thread_id = 'th_1'",
                row -> row.integer(0))
            .orElseThrow());
    var terminalsPlan =
        db.query(
            "EXPLAIN QUERY PLAN " + ActiveChannelThreads.TERMINAL_THREADS_SQL,
            row -> row.text(3),
            null,
            "fde_ada");
    assertTrue(
        terminalsPlan.stream().anyMatch(step -> step.contains("idx_thread_computers_present")),
        "GET /v1/terminals must drive from idx_thread_computers_present: " + terminalsPlan);
    var localCountPlan =
        db.query(
            "EXPLAIN QUERY PLAN SELECT COUNT(*) FROM thread_computers"
                + " WHERE state IN ('starting', 'running') AND runner_id IS NULL",
            row -> row.text(3));
    assertTrue(
        localCountPlan.stream().anyMatch(step -> step.contains("idx_thread_computers_up")),
        "countActiveLocalComputers must drive from idx_thread_computers_up: " + localCountPlan);
  }

  @Test
  void aV1055DatabaseWalksTo1056WithNamedTemplatesAndSharedChannels() {
    stageReleaseThrough(1055);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'eng', 'c-1', 'fde_ada', 1), ('ch_2', 'ops', 'c-2', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
            + " VALUES ('app', '{\"name\":\"app\"}', 'ada', 10, 'ada', 20)");
    db.execute(
        "INSERT INTO channel_environments (channel_id, project, template_current)"
            + " VALUES ('ch_1', 'app', 'v3')");
    db.execute(
        "INSERT INTO template_edits (channel_id, editor, since, phase)"
            + " VALUES ('ch_1', 'fde_ada', 30, 'open')");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(),
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'switch%'",
            row -> row.text(0)));
    assertEquals(
        List.of("app|app|0|v3"),
        db.query(
            "SELECT slug, name, is_default, template_current FROM templates",
            row -> row.text(0) + "|" + row.text(1) + "|" + row.integer(2) + "|" + row.text(3)));
    assertEquals(
        List.of("app|ch_1|fde_ada|open"),
        db.query(
            "SELECT project, channel_id, editor, phase FROM template_edits",
            row -> row.text(0) + "|" + row.text(1) + "|" + row.text(2) + "|" + row.text(3)));
    // N:1 sharing: a second channel can now bind to the same template slug.
    db.execute("INSERT INTO channel_environments (channel_id, project) VALUES ('ch_2', 'app')");
    assertEquals(
        2L,
        db.queryOne(
                "SELECT COUNT(*) FROM channel_environments WHERE project = 'app'",
                row -> row.integer(0))
            .orElseThrow());
    assertTrue(columns(db, "threads").contains("template"));
    assertEquals(List.of(), db.query("PRAGMA foreign_key_check", row -> row.text(0)));
  }

  @Test
  void aV1056DatabaseDropsLegacyIntegrationsTables() {
    stageReleaseThrough(1056);
    db.execute(
        "INSERT INTO integrations (id, slug, name, kind, transport_json, created_by,"
            + " updated_by, created_at, updated_at)"
            + " VALUES ('ig1', 'gh', 'GitHub', 'mcp_http', '{}', 'ada', 'ada', 1, 1)");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        List.of(),
        db.query(
            "SELECT name FROM sqlite_master WHERE type = 'table'"
                + " AND name IN ('integrations', 'channel_integrations')",
            row -> row.text(0)));
    assertEquals(List.of(), db.query("PRAGMA foreign_key_check", row -> row.text(0)));
  }

  @Test
  void aV1057DatabaseMigratesToV1058BackfillingReauthSinceAndUpdatedBy() {
    stageReleaseThrough(1057);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'ops', 'c-1', 'fde_ada', 1)");
    db.execute(
        """
        INSERT INTO connectors
            (id, slug, name, scope, provider, status, created_by, updated_by, created_at,
             updated_at)
        VALUES
            ('cn_reauth', 'gws-reauth', 'GWS', 'company', 'google_workspace', 'needs_reauth',
             'ada', 'ada', 100, 500),
            ('cn_ok', 'gws-ok', 'GWS OK', 'company', 'google_workspace', 'connected',
             'ada', 'ada', 100, 600)""");
    db.execute(
        """
        INSERT INTO routines
            (id, slug, name, description, enabled, trigger_kind, timezone, channel_id, owner_id,
             agent, prompt, thread_mode, budget_cents, approval_policy, created_by, created_at,
             updated_at)
        VALUES
            ('rtn_1', 'daily', 'Daily', '', 1, 'manual', 'UTC', 'ch_1', 'fde_ada',
             'claude-code', 'Check.', 'new_thread', 200, 'auto', 'fde_ada', 100, 100),
            ('rtn_2', 'weekly', 'Weekly', '', 1, 'manual', 'UTC', 'ch_1', 'fde_ada',
             'claude-code', 'Check.', 'new_thread', 200, 'auto', 'fde_ada', 100, 100)""");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        500L,
        db.queryOne(
                "SELECT reauth_since FROM connectors WHERE id = 'cn_reauth'", row -> row.integer(0))
            .orElseThrow(),
        "needs_reauth connector backfills reauth_since from updated_at");
    assertTrue(
        db.queryOne(
                "SELECT reauth_since FROM connectors WHERE id = 'cn_ok'",
                row -> row.isNull(0) ? "NULL" : String.valueOf(row.integer(0)))
            .orElseThrow()
            .equals("NULL"),
        "connected connector keeps NULL reauth_since");
    assertEquals(
        "fde_ada",
        db.queryOne("SELECT updated_by FROM routines WHERE id = 'rtn_1'", row -> row.text(0))
            .orElseThrow(),
        "existing routines backfill updated_by from created_by");
    db.execute("UPDATE routines SET client_id = 'cid-1' WHERE id = 'rtn_1'");
    assertThrows(
        SqliteException.class,
        () -> db.execute("UPDATE routines SET client_id = 'cid-1' WHERE id = 'rtn_2'"),
        "idx_routines_creator_client enforces uniqueness per creator");
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_bob', 'bob', 'Bob', 'bob@example.com', 'member', 'active', 1)");
    db.execute(
        """
        INSERT INTO routines
            (id, slug, name, description, enabled, trigger_kind, timezone, channel_id, owner_id,
             agent, prompt, thread_mode, budget_cents, approval_policy, created_by, updated_by,
             client_id, created_at, updated_at)
        VALUES
            ('rtn_3', 'bob-daily', 'Bob Daily', '', 1, 'manual', 'UTC', 'ch_1', 'fde_bob',
             'claude-code', 'Check.', 'new_thread', 200, 'auto', 'fde_bob', 'fde_bob',
             'cid-1', 100, 100),
            ('rtn_4', 'null-a', 'Null A', '', 1, 'manual', 'UTC', 'ch_1', 'fde_ada',
             'claude-code', 'Check.', 'new_thread', 200, 'auto', 'fde_ada', 'fde_ada',
             NULL, 100, 100),
            ('rtn_5', 'null-b', 'Null B', '', 1, 'manual', 'UTC', 'ch_1', 'fde_ada',
             'claude-code', 'Check.', 'new_thread', 200, 'auto', 'fde_ada', 'fde_ada',
             NULL, 100, 100)""");
    db.execute(
        """
        INSERT INTO routine_triggers
            (id, routine_id, kind, enabled, event_type, event_channel_id, client_id, created_at,
             updated_at)
        VALUES
            ('tr_1', 'rtn_1', 'event', 1, 'thread.added', 'ch_1', 'tcid-1', 10, 10),
            ('tr_other', 'rtn_2', 'event', 1, 'thread.added', 'ch_1', 'tcid-1', 10, 10),
            ('tr_null_1', 'rtn_1', 'event', 1, 'thread.added', 'ch_1', NULL, 10, 10),
            ('tr_null_2', 'rtn_1', 'event', 1, 'thread.added', 'ch_1', NULL, 10, 10)""");
    assertThrows(
        SqliteException.class,
        () ->
            db.execute(
                """
                INSERT INTO routine_triggers
                    (id, routine_id, kind, enabled, event_type, event_channel_id, client_id,
                     created_at, updated_at)
                VALUES ('tr_2', 'rtn_1', 'event', 1, 'thread.added', 'ch_1', 'tcid-1', 11, 11)"""),
        "idx_routine_triggers_client enforces uniqueness per routine");
    assertTrue(
        db.queryOne(
                "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name ="
                    + " 'idx_channel_skills_skill'",
                row -> row.integer(0))
            .isPresent());
    assertEquals(List.of(), db.query("PRAGMA foreign_key_check", row -> row.text(0)));
  }

  @Test
  void aV1058DatabaseMigratesToV1059BackfillingPersonIdsAndPresentIndex() {
    stageReleaseThrough(1058);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1),"
            + " ('fde_delia', 'fdelia', 'Fdelia', 'fdelia@example.com', 'admin', 'active', 1)");
    db.execute(
        "INSERT INTO channels (id, name, client_id, created_by, created_at)"
            + " VALUES ('ch_1', 'ops', 'c-1', 'fde_ada', 1)");
    db.execute(
        """
        INSERT INTO connectors
            (id, slug, name, scope, provider, status, created_by, updated_by, created_at,
             updated_at)
        VALUES
            ('cn_1', 'gws', 'GWS', 'company', 'google_workspace', 'connected',
             'ada', 'fdelia', 100, 200),
            ('cn_2', 'custom-mcp', 'Custom MCP', 'company', 'custom_mcp', 'connected',
             'fde_ada', 'unknown_handle', 100, 200)""");
    db.execute(
        """
        INSERT INTO connector_oauth_apps
            (provider, client_id, client_secret_enc, updated_by, updated_at)
        VALUES ('google_workspace', 'cid', X'01', 'fdelia', 100)""");
    db.execute(
        """
        INSERT INTO skills
            (id, slug, name, description, content_md, content_sha256, auto_attach, created_by,
             updated_by, created_at, updated_at)
        VALUES ('sk_1', 'deploy', 'Deploy', '', 'body', 'sha1', 0, 'fdelia', 'ada', 100, 200)""");
    db.execute(
        """
        INSERT INTO skill_versions
            (skill_id, version, name, description, content_md, content_sha256, created_by,
             created_at)
        VALUES ('sk_1', 1, 'Deploy', '', 'body', 'sha1', 'fdelia', 100)""");
    db.execute(
        """
        INSERT INTO channel_skills (channel_id, skill_id, attached_by, attached_at)
        VALUES ('ch_1', 'sk_1', 'fdelia', 100)""");

    new SchemaManager(db).migrate();

    assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
    assertEquals(
        "fde_ada:fde_delia",
        db.queryOne(
                "SELECT created_by || ':' || updated_by FROM connectors WHERE id = 'cn_1'",
                row -> row.text(0))
            .orElseThrow());
    assertEquals(
        "fde_ada:unknown_handle",
        db.queryOne(
                "SELECT created_by || ':' || updated_by FROM connectors WHERE id = 'cn_2'",
                row -> row.text(0))
            .orElseThrow());
    assertEquals(
        "fde_delia",
        db.queryOne(
                "SELECT updated_by FROM connector_oauth_apps WHERE provider = 'google_workspace'",
                row -> row.text(0))
            .orElseThrow());
    assertEquals(
        "fde_delia:fde_ada",
        db.queryOne(
                "SELECT created_by || ':' || updated_by FROM skills WHERE id = 'sk_1'",
                row -> row.text(0))
            .orElseThrow());
    assertEquals(
        "fde_delia",
        db.queryOne(
                "SELECT created_by FROM skill_versions WHERE skill_id = 'sk_1' AND version = 1",
                row -> row.text(0))
            .orElseThrow());
    assertEquals(
        "fde_delia",
        db.queryOne(
                "SELECT attached_by FROM channel_skills WHERE channel_id = 'ch_1'"
                    + " AND skill_id = 'sk_1'",
                row -> row.text(0))
            .orElseThrow());
    var idxSql =
        db.queryOne(
                "SELECT sql FROM sqlite_master WHERE type = 'index'"
                    + " AND name = 'idx_thread_computers_present'",
                row -> row.text(0))
            .orElseThrow();
    assertTrue(idxSql.contains("'failed'"), idxSql);
    assertTrue(columns(db, "threads").contains("initial_agent"));
    assertEquals(List.of(), db.query("PRAGMA foreign_key_check", row -> row.text(0)));
  }

  /** The database a release made: the baseline plus migrations through {@code version}, stamped. */
  private void stageReleaseThrough(int version) {
    db.execute(SchemaManager.SCHEMA_VERSION_TABLE);
    SchemaManager.BASELINE.forEach(db::execute);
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
