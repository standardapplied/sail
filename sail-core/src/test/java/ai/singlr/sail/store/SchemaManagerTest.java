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

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.LoginKind;
import java.nio.charset.StandardCharsets;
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
        "Database schema v244 was made by an earlier Sail release; this release upgrades only"
            + " v1008 and later: the box is reinstalled.",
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
        "Database schema v1007 was made by an earlier Sail release; this release upgrades only"
            + " v1008 and later: the box is reinstalled.",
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
   * The database 0.82.3 made (v1008), a person and their preference in it: walked to this release
   * with every row kept, each step stamped, and left with exactly the schema a fresh one gets.
   */
  @Test
  void aDatabaseTheReleaseBeforeMadeIsWalkedToThisOneKeepingWhatItHolds() {
    stageRelease(SchemaManager.BASELINE_VERSION);
    db.execute(
        "INSERT INTO fdes (id, handle, email, created_at)"
            + " VALUES ('fde_maya', 'maya', 'maya@example.com', 1)");
    db.execute("INSERT INTO preferences (person, session_form) VALUES ('fde_maya', 'terminal')");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(
            1008L, 1009L, 1010L, 1011L, 1012L, 1013L, 1014L, 1015L, 1016L, 1017L, 1018L, 1019L,
            1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
    assertEquals(
        List.of("maya|maya@example.com|terminal"),
        db.query(
            "SELECT f.handle, f.email, p.session_form FROM fdes f"
                + " JOIN preferences p ON p.person = f.id",
            row -> row.text(0) + "|" + row.text(1) + "|" + row.text(2)));
    var preferences = new PreferenceStore(db);
    preferences.commitEmail("fde_maya", "acme", "maya@client.example");
    assertEquals(Map.of("acme", "maya@client.example"), preferences.commitEmails("fde_maya"));
    try (var fresh = Sqlite.open(tempDir.resolve("fresh.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  @Test
  void aV1009DatabaseIsWalkedToThisOneKeepingWhatItHolds() {
    stageReleaseThrough(1009);
    db.execute(
        "INSERT INTO fdes (id, handle, email, created_at)"
            + " VALUES ('fde_maya', 'maya', 'maya@example.com', 1)");
    db.execute(
        "INSERT INTO commit_emails (person, project, email)"
            + " VALUES ('fde_maya', 'acme', 'maya@client.example')");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(
            1009L, 1010L, 1011L, 1012L, 1013L, 1014L, 1015L, 1016L, 1017L, 1018L, 1019L, 1020L,
            1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
    assertEquals(
        List.of("maya|maya@example.com|acme|maya@client.example"),
        db.query(
            "SELECT f.handle, f.email, c.project, c.email FROM fdes f"
                + " JOIN commit_emails c ON c.person = f.id",
            row -> row.text(0) + "|" + row.text(1) + "|" + row.text(2) + "|" + row.text(3)));
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1009.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  @Test
  void aV1010DatabaseIsWalkedToThisOneKeepingWhatItHolds() {
    stageReleaseThrough(1010);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'app', 'fde_ada', 'c1', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'fde_ada', 'person', 'Ada',"
            + " 1, 1, 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000002',"
            + " '00000000-0000-7000-8000-000000000001', 'Hi', 'channel', 'fde_ada', 't1',"
            + " 1, 'fde_ada', 'hello', 10, 2, 10)");
    db.execute(
        "INSERT INTO thread_participants (thread_id, member_id, since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 1, 'fde_ada', 'text', 'hello',"
            + " 't1', NULL, 10, 2)");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1010L, 1011L, 1012L, 1013L, 1014L, 1015L, 1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
    var thread =
        db.queryOne(
                "SELECT agent, direct FROM threads WHERE id = ?",
                row -> Arrays.asList(row.text(0), row.text(1)),
                "00000000-0000-7000-8000-000000000002")
            .orElseThrow();
    assertEquals(Arrays.asList(null, "owner"), thread);
    var mentions =
        db.queryOne(
                "SELECT mentions FROM messages WHERE thread_id = ? AND seq = 1",
                row -> Optional.ofNullable(row.text(0)),
                "00000000-0000-7000-8000-000000000002")
            .orElseThrow();
    assertEquals(Optional.empty(), mentions);
    var threads = new ThreadStore(db, new StreamLog(db, StreamLog.Listener.NONE));
    var threadMessages = new ThreadMessages(db, new StreamLog(db, StreamLog.Listener.NONE));
    var readThread = threads.thread("fde_ada", "00000000-0000-7000-8000-000000000002").value();
    assertNull(readThread.agent());
    assertEquals(ThreadAgents.Direct.OWNER, readThread.direct());
    var readMessages =
        threadMessages
            .messages("fde_ada", "00000000-0000-7000-8000-000000000002", null, null)
            .value();
    assertEquals(List.of(), readMessages.messages().getFirst().mentions());
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1010.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  @Test
  void aV1011DatabaseIsWalkedToThisOneKeepingWhatItHolds() {
    stageReleaseThrough(1011);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 1)");
    db.execute(
        "INSERT INTO chat_sessions"
            + " (id, opener, project, workspace, harness, mode, inside, created_at)"
            + " VALUES ('chat-1', 'fde_ada', 'app', 'main', 'claude-code', 'default', 0, 5)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'app', 'fde_ada', 'c1', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'fde_ada', 'person', 'Ada',"
            + " 1, 1, 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent, direct)"
            + " VALUES ('00000000-0000-7000-8000-000000000002',"
            + " '00000000-0000-7000-8000-000000000001', 'Hi', 'channel', 'fde_ada', 't1',"
            + " 1, 'fde_ada', 'hello', 10, 2, 10, 'claude-code', 'owner')");
    db.execute(
        "INSERT INTO thread_participants (thread_id, member_id, since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event, mentions)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 1, 'fde_ada', 'text', 'hello',"
            + " 't1', NULL, 10, 2, 'claude-code')");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1011L, 1012L, 1013L, 1014L, 1015L, 1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
    var chat = new ChatStore(db).find("chat-1").orElseThrow();
    assertNull(chat.thread());
    assertEquals("app", chat.project());
    assertEquals(
        0L,
        db.queryOne(
                "SELECT agent_handed FROM threads WHERE id = ?",
                row -> row.integer(0),
                "00000000-0000-7000-8000-000000000002")
            .orElseThrow());
    var msgCols =
        db.queryOne(
                "SELECT turn, steps, seconds FROM messages WHERE thread_id = ? AND seq = 1",
                row ->
                    Arrays.asList(
                        row.isNull(0) ? null : row.integer(0),
                        row.isNull(1) ? null : row.integer(1),
                        row.isNull(2) ? null : row.integer(2)),
                "00000000-0000-7000-8000-000000000002")
            .orElseThrow();
    assertEquals(Arrays.asList(null, null, null), msgCols);
    var threads = new ThreadStore(db, new StreamLog(db, StreamLog.Listener.NONE));
    var threadMessages = new ThreadMessages(db, new StreamLog(db, StreamLog.Listener.NONE));
    var readThread = threads.thread("fde_ada", "00000000-0000-7000-8000-000000000002").value();
    assertEquals("claude-code", readThread.agent());
    assertEquals(ThreadAgents.Direct.OWNER, readThread.direct());
    assertFalse(readThread.turnOpen());
    var readMessage =
        threadMessages
            .messages("fde_ada", "00000000-0000-7000-8000-000000000002", null, null)
            .value()
            .messages()
            .getFirst();
    assertEquals(List.of("claude-code"), readMessage.mentions());
    assertNull(readMessage.turn());
    assertNull(readMessage.steps());
    assertNull(readMessage.seconds());
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1011.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  @Test
  void aV1012DatabaseIsWalkedToThisOneKeepingWhatItHolds() {
    stageReleaseThrough(1012);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'app', 'fde_ada', 'c1', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'fde_ada', 'person', 'Ada',"
            + " 1, 1, 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent,"
            + " direct, agent_handed)"
            + " VALUES ('00000000-0000-7000-8000-000000000002',"
            + " '00000000-0000-7000-8000-000000000001', 'Hi', 'channel', 'fde_ada', 't1',"
            + " 2, 'claude-code', 'reply', 20, 3, 10, 'claude-code', 'participants', 1)");
    db.execute(
        "INSERT INTO thread_participants (thread_id, member_id, since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event,"
            + " mentions, turn, steps, seconds)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 1, 'fde_ada', 'text', 'hello',"
            + " 't1', NULL, 10, 2, 'claude-code', NULL, NULL, NULL)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event,"
            + " mentions, turn, steps, seconds)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 2, 'claude-code', 'text', 'reply',"
            + " 'm2', NULL, 20, 3, NULL, 1, NULL, NULL)");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1012L, 1013L, 1014L, 1015L, 1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
    var threadMessages = new ThreadMessages(db, new StreamLog(db, StreamLog.Listener.NONE));
    var msgs =
        threadMessages
            .messages("fde_ada", "00000000-0000-7000-8000-000000000002", null, null)
            .value()
            .messages();
    assertEquals(2, msgs.size());
    assertNull(msgs.get(0).detail());
    assertEquals("reply", msgs.get(0).text());
    assertNull(msgs.get(1).detail());
    assertEquals("hello", msgs.get(1).text());
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1012.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1013 made, a thread an agent took part in: walked to this release, keeping the
   * thread, which has no computer until its agent's next turn gives it one.
   */
  @Test
  void aV1013DatabaseIsWalkedToThisOneItsThreadsWithNoComputer() {
    stageReleaseThrough(1013);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'app', 'fde_ada', 'c1', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'fde_ada', 'person', 'Ada',"
            + " 1, 1, 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent,"
            + " direct, agent_handed)"
            + " VALUES ('00000000-0000-7000-8000-000000000002',"
            + " '00000000-0000-7000-8000-000000000001', 'Hi', 'channel', 'fde_ada', 't1',"
            + " 1, 'fde_ada', 'hello', 10, 2, 10, 'claude-code', 'participants', 1)");
    db.execute(
        "INSERT INTO thread_participants (thread_id, member_id, since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event,"
            + " mentions, turn, steps, seconds, detail)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 1, 'fde_ada', 'text', 'hello',"
            + " 't1', NULL, 10, 2, 'claude-code', NULL, NULL, NULL, NULL)");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1013L, 1014L, 1015L, 1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    var thread =
        new ThreadStore(db, new StreamLog(db, StreamLog.Listener.NONE))
            .thread("fde_ada", "00000000-0000-7000-8000-000000000002")
            .value();
    assertEquals("Hi", thread.title());
    assertEquals("claude-code", thread.agent());
    assertNull(thread.computer());
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1013.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1014 made, where every thread let all who post in it direct its agent, by a
   * default no one chose: walked to this release, each thread's agent, and the one a thread with
   * none may yet be given, takes direction from its owner alone, as a new thread's does, and the
   * thread keeps everything else. A turn open across the upgrade stays open and runs to its end:
   * its owner stops it, and no one else any longer.
   */
  @Test
  void aV1014DatabaseIsWalkedToThisOneItsThreadsDirectedByTheirOwnersAlone() {
    stageReleaseThrough(1014);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 1),"
            + " ('fde_bob', 'bob', 'Bob', 'bob@example.com', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'app', 'fde_ada', 'c1', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'fde_ada', 'person', 'Ada',"
            + " 1, 1, 10),"
            + " ('00000000-0000-7000-8000-000000000001', 'fde_bob', 'person', 'Bob', 1, 1, 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent,"
            + " direct, agent_handed, computer_project, computer_workspace)"
            + " VALUES ('00000000-0000-7000-8000-000000000002',"
            + " '00000000-0000-7000-8000-000000000001', 'Hi', 'channel', 'fde_ada', 't1',"
            + " 1, 'fde_ada', 'hello', 10, 2, 10, 'claude-code', 'participants', 1, 'app', 'ada'),"
            + " ('00000000-0000-7000-8000-000000000003',"
            + " '00000000-0000-7000-8000-000000000001', 'Quiet', 'channel', 'fde_bob', 't2',"
            + " 1, 'fde_bob', 'hello', 10, 3, 10, NULL, 'participants', 0, NULL, NULL)");
    db.execute(
        "INSERT INTO thread_turns"
            + " (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 1, 'claude-code', 's1', 0, 1, 10)");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1014L, 1015L, 1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of("Hi|fde_ada|claude-code|owner|1|app|ada", "Quiet|fde_bob|null|owner|0|null|null"),
        db.query(
            "SELECT title, owner_id, agent, direct, agent_handed, computer_project,"
                + " computer_workspace FROM threads ORDER BY title",
            row ->
                String.join(
                    "|",
                    row.text(0),
                    row.text(1),
                    String.valueOf(row.text(2)),
                    row.text(3),
                    String.valueOf(row.integer(4)),
                    String.valueOf(row.text(5)),
                    String.valueOf(row.text(6)))));
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var agents = new ThreadAgents(db, log);
    assertTrue(agents.mayDirect("fde_ada", "00000000-0000-7000-8000-000000000002"));
    assertFalse(agents.mayDirect("fde_bob", "00000000-0000-7000-8000-000000000002"));
    assertTrue(
        new ThreadStore(db, log)
            .thread("fde_bob", "00000000-0000-7000-8000-000000000002")
            .value()
            .turnOpen(),
        "the turn open across the upgrade is still open");
    assertEquals(
        List.of(0L, 0L),
        db.query("SELECT direct_since FROM threads ORDER BY title", row -> row.integer(0)));
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1014.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1015 made, a thread its owner alone directs and whose agent took a turn in a
   * workspace: walked to this release, keeping the thread, which is on no board until someone puts
   * it there.
   */
  @Test
  void aV1015DatabaseIsWalkedToThisOneItsThreadsOnNoBoard() {
    stageReleaseThrough(1015);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'app', 'fde_ada', 'c1', 10)");
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000001', 'fde_ada', 'person', 'Ada',"
            + " 1, 1, 10)");
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent,"
            + " direct, agent_handed, computer_project, computer_workspace, direct_since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002',"
            + " '00000000-0000-7000-8000-000000000001', 'Hi', 'channel', 'fde_ada', 't1',"
            + " 1, 'fde_ada', 'hello', 10, 2, 10, 'claude-code', 'owner', 1, 'app', 'ada', 0)");
    db.execute(
        "INSERT INTO thread_participants (thread_id, member_id, since)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 'fde_ada', 1)");
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event,"
            + " mentions, turn, steps, seconds, detail)"
            + " VALUES ('00000000-0000-7000-8000-000000000002', 1, 'fde_ada', 'text', 'hello',"
            + " 't1', NULL, 10, 2, NULL, NULL, NULL, NULL, NULL)");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1015L, 1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(SchemaManager.CURRENT_VERSION, schema.currentVersion());
    var thread =
        new ThreadStore(db, new StreamLog(db, StreamLog.Listener.NONE))
            .thread("fde_ada", "00000000-0000-7000-8000-000000000002")
            .value();
    assertEquals("Hi", thread.title());
    assertEquals("claude-code", thread.agent());
    assertNull(thread.task(), "a thread written before migration 1016 is on no board");
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1015.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1016 made, an agent's turn open in a thread with an ask of its owner open, one
   * answered and a question, and tasks in review and waiting on people: walked to this release with
   * the inbox it would hold now, told to no one, and nothing for a person who no longer sees the
   * thread.
   */
  @Test
  void aV1016DatabaseIsWalkedToThisOneWithTheInboxItsThreadsAskFor() {
    stageV1016Threads();
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1016L, 1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of(
            "fde_ada|" + THREAD + "|ask|2|approval|2|Run echo hi?|allow,allow_always,deny|20|1",
            "fde_ada|" + THREAD + "|ask|4|ask|4|Which branch?||40|1",
            "fde_ada|" + THREAD + "|review|0|review||Ready for your review: Ship||50|1",
            "fde_ada|" + UNTITLED + "|needs|0|waits||A task waits on you.||60|1"),
        db.query(
            "SELECT person_id || '|' || thread_id || '|' || cause || '|' || ask_seq || '|' || kind"
                + " || '|' || COALESCE(message_seq, '') || '|' || text || '|'"
                + " || COALESCE(options, '') || '|' || at || '|' || open"
                + " FROM inbox_items ORDER BY thread_id, cause, ask_seq",
            row -> row.text(0)),
        "nothing for Bob, who left the channel, nor for an answered ask");
    for (var id : db.query("SELECT id FROM inbox_items", row -> row.text(0))) {
      assertEquals(id, Ids.requireUuid(id));
    }
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0)).orElseThrow(),
        "an item made at the upgrade is told to no one");
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    assertEquals(4L, new ChannelStore(db, log).me("fde_ada").value().inboxOpen());
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1016.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1017 made, two threads of Ada bound to her workspace {@code ada} of {@code app}
   * and one of Bob's bound to nothing: walked to this release, the bound threads keep sharing her
   * workspace (rule 9), each a shared computer, said running as before and told to no one; nothing
   * is made or deleted, and the thread with none has none.
   */
  @Test
  void aV1017DatabaseIsWalkedToThisOneItsBoundThreadsSharingTheirOwnersWorkspace() {
    stageV1016Threads();
    db.execute("DELETE FROM schema_version");
    for (var migration : SchemaManager.MIGRATIONS) {
      if (migration.version() == 1017) {
        migration.statements().forEach(db::execute);
      }
    }
    db.execute("INSERT INTO schema_version (version, applied_at) VALUES (1017, 1)");
    db.execute(
        "UPDATE threads SET computer_project = NULL, computer_workspace = NULL WHERE id = ?1",
        UNTITLED);
    db.execute(
        "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
            + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent,"
            + " direct, agent_handed, computer_project, computer_workspace, direct_since)"
            + " VALUES (?1, ?2, 'Also', 'channel', 'fde_ada', 't3', 1, 'fde_ada', 'hi', 10, 9, 10,"
            + " 'claude-code', 'owner', 1, 'app', 'ada', 0)",
        ALSO,
        CHANNEL);
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1017L, 1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of(THREAD + "|app|ada|running|1|0|null|null", ALSO + "|app|ada|running|1|0|null|null"),
        db.query(
            "SELECT thread_id || '|' || project || '|' || workspace || '|' || state || '|'"
                + " || shared || '|' || attempt || '|' || COALESCE(template_version, 'null')"
                + " || '|' || COALESCE(reason, 'null')"
                + " FROM thread_computers ORDER BY thread_id",
            row -> row.text(0)),
        "each bound thread shares Ada's workspace, and the unbound one has no computer");
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    var threads = new ThreadStore(db, log);
    var bound = threads.thread("fde_ada", THREAD).value().computer();
    assertEquals("ada", bound.workspace());
    assertTrue(bound.shared());
    assertEquals(
        Map.of(
            "kind", "workspace", "state", "running", "since", DateTimeUtils.format(bound.since())),
        MessagingObjects.computerObject(bound));
    assertNull(threads.thread("fde_ada", UNTITLED).value().computer());
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0)).orElseThrow(),
        "the upgrade tells no one");
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1017.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1018 made, channel {@code app} beside the catalogued project {@code app}, channel
   * {@code ops} with no project of its name and project {@code lonely} with no channel: walked to
   * this release, {@code app}'s Environment is the project of its name (rule 4), stored and told to
   * no one, {@code ops} has none, and nothing else is linked.
   */
  @Test
  void aV1018DatabaseIsWalkedToThisOneEachChannelLinkedToTheProjectOfItsName() {
    stageV1016Threads();
    db.execute("DELETE FROM schema_version");
    for (var migration : SchemaManager.MIGRATIONS) {
      if (migration.version() == 1017 || migration.version() == 1018) {
        migration.statements().forEach(db::execute);
      }
    }
    db.execute("INSERT INTO schema_version (version, applied_at) VALUES (1018, 1)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('00000000-0000-7000-8000-000000000009', 'ops', 'fde_ada', 'c2', 11)");
    for (var person :
        List.of(
            List.of("mallory", "member", "granted", "active"),
            List.of("grace", "member", "granted", "active"),
            List.of("vic", "viewer", "all", "active"),
            List.of("gone", "member", "all", "disabled"),
            List.of("root", "admin", "all", "active"))) {
      db.execute(
          "INSERT INTO fdes (id, handle, display_name, email, role, scope, status, created_at)"
              + " VALUES ('fde_' || ?1, ?1, ?1, ?1 || '@example.com', ?2, ?3, ?4, 1)",
          person.get(0),
          person.get(1),
          person.get(2),
          person.get(3));
    }
    db.execute(
        "INSERT INTO project_grants (fde_id, project, granted_at) VALUES ('fde_grace', 'granted', 1)");
    for (var channel :
        List.of(
            List.of("10", "payroll", "mallory"),
            List.of("11", "granted", "grace"),
            List.of("12", "viewed", "vic"),
            List.of("13", "old", "gone"),
            List.of("14", "ruled", "root"))) {
      db.execute(
          "INSERT INTO channels (id, name, created_by, client_id, created_at)"
              + " VALUES ('00000000-0000-7000-8000-0000000000' || ?1, ?2, 'fde_' || ?3, ?2, 12)",
          channel.get(0),
          channel.get(1),
          channel.get(2));
    }
    for (var project : List.of("app", "lonely", "payroll", "granted", "viewed", "old", "ruled")) {
      db.execute(
          "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
              + " VALUES (?1, '{\"name\":\"' || ?1 || '\"}', 'ada', 1, 'ada', 1)",
          project);
    }
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1018L, 1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of(
            CHANNEL + "|app|null|0",
            "00000000-0000-7000-8000-000000000011|granted|null|0",
            "00000000-0000-7000-8000-000000000014|ruled|null|0"),
        db.query(
            "SELECT channel_id || '|' || project || '|' || COALESCE(shown, 'null') || '|'"
                + " || shown_seq FROM channel_environments ORDER BY channel_id",
            row -> row.text(0)),
        "a channel named like a project is linked to it only where its creator, active, could"
            + " configure it: a member who sees every project or was granted it, or an admin; not"
            + " one scoped without the grant, a viewer, or one disabled");
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0)).orElseThrow(),
        "the upgrade tells no one");
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1018.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
    }
  }

  /**
   * The database 1019 made, channel {@code app} linked to the project of its name: walked to this
   * release, it gains the edit sessions of channels' templates ({@code template_edits}), none open,
   * and where its template's current version is stored, none yet; its link kept as it was and told
   * to no one.
   */
  @Test
  void aV1019DatabaseIsWalkedToThisOneWithNoTemplateEditOpen() {
    stageV1016Threads();
    db.execute("DELETE FROM schema_version");
    db.execute(
        "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
            + " VALUES ('app', '{\"name\":\"app\"}', 'ada', 1, 'ada', 1)");
    for (var migration : SchemaManager.MIGRATIONS) {
      if (migration.version() >= 1017 && migration.version() <= 1019) {
        migration.statements().forEach(db::execute);
      }
    }
    db.execute("INSERT INTO schema_version (version, applied_at) VALUES (1019, 1)");
    var schema = new SchemaManager(db);

    schema.migrate();
    schema.migrate();

    assertEquals(
        List.of(1019L, 1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
    assertEquals(
        List.of(
            "channel_id",
            "editor",
            "since",
            "phase",
            "note",
            "from_editor",
            "from_since",
            "rested_at",
            "mark_by",
            "mark_since"),
        db.query("SELECT name FROM pragma_table_info('template_edits')", row -> row.text(0)));
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM template_edits", row -> row.integer(0)).orElseThrow(),
        "no edit is open after the upgrade");
    assertEquals(
        List.of(CHANNEL + "|app"),
        db.query(
            "SELECT channel_id || '|' || project FROM channel_environments", row -> row.text(0)),
        "the channel's Environment is the project it was");
    var environment = List.of("channel_id", "project", "shown", "shown_seq", "template_current");
    assertEquals(environment, columns(db, "channel_environments"));
    assertEquals(
        List.of(true),
        db.query(
            "SELECT template_current IS NULL FROM channel_environments",
            row -> row.integer(0) != 0),
        "its template's current version is stored once the box's read of it is told");
    assertEquals(
        0L,
        db.queryOne("SELECT COUNT(*) FROM stream_events", row -> row.integer(0)).orElseThrow(),
        "the upgrade tells no one");
    try (var fresh = Sqlite.open(tempDir.resolve("fresh-1019.db"))) {
      new SchemaManager(fresh).migrate();
      assertEquals(objects(fresh), objects(db), "a walked database is a fresh one's schema");
      assertEquals(environment, columns(fresh, "channel_environments"));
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
        List.of(1020L, 1021L),
        db.query("SELECT version FROM schema_version ORDER BY version", row -> row.integer(0)));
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

  private static final String ALSO = "00000000-0000-7000-8000-000000000004";

  private static final String CHANNEL = "00000000-0000-7000-8000-000000000001";
  private static final String THREAD = "00000000-0000-7000-8000-000000000002";
  private static final String UNTITLED = "00000000-0000-7000-8000-000000000003";

  /** What 1016 held of two threads, their tasks and the open turn of the first. */
  private void stageV1016Threads() {
    stageReleaseThrough(1016);
    for (var person : List.of("ada", "bob")) {
      db.execute(
          "INSERT INTO fdes (id, handle, display_name, email, created_at)"
              + " VALUES ('fde_' || ?1, ?1, ?1, ?1 || '@example.com', 1)",
          person);
    }
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES (?1, 'app', 'fde_ada', 'c1', 10)",
        CHANNEL);
    db.execute(
        "INSERT INTO channel_members"
            + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at, left_at)"
            + " VALUES (?1, 'fde_ada', 'person', 'Ada', 1, 1, 10, NULL),"
            + " (?1, 'fde_bob', 'person', 'Bob', 1, 1, 10, 70)",
        CHANNEL);
    for (var thread :
        List.of(List.of(THREAD, "Ship", "t1", "2"), List.of(UNTITLED, " ", "t2", "3"))) {
      db.execute(
          "INSERT INTO threads (id, channel_id, title, visibility, owner_id, client_id,"
              + " last_seq, last_author_id, last_text, last_at, activity, created_at, agent,"
              + " direct, agent_handed, computer_project, computer_workspace, direct_since)"
              + " VALUES (?1, ?2, ?3, 'channel', 'fde_ada', ?4, 4, 'fde_ada', 'hello', 10, ?5, 10,"
              + " 'claude-code', 'owner', 1, 'app', 'ada', 0)",
          thread.get(0),
          CHANNEL,
          thread.get(1),
          thread.get(2),
          Long.parseLong(thread.get(3)));
      db.execute(
          "INSERT INTO thread_participants (thread_id, member_id, since) VALUES (?1, 'fde_ada', 1)",
          thread.get(0));
    }
    db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to, since)"
            + " VALUES (?1, 1, 'claude-code', 's1', 0, 1, 15)",
        THREAD);
    stageMessage(THREAD, 1, "fde_ada", "text", null, null);
    stageMessage(
        THREAD,
        2,
        "claude-code",
        "ask",
        1L,
        "{\"ask\":{\"to\":\"fde_ada\",\"request_id\":\"r1\",\"question\":\"Run echo hi?\","
            + "\"options\":[\"allow\",\"allow_always\",\"deny\"],"
            + "\"request\":{\"type\":\"permission\"}}}");
    stageMessage(
        THREAD,
        3,
        "claude-code",
        "ask",
        1L,
        "{\"ask\":{\"to\":\"fde_ada\",\"request_id\":\"r2\",\"question\":\"Done?\","
            + "\"options\":[\"allow\",\"deny\"],\"request\":{\"type\":\"plan\"},"
            + "\"answered\":{\"by\":\"fde_ada\",\"decision\":\"allow\"}}}");
    stageMessage(
        THREAD,
        4,
        "claude-code",
        "ask",
        1L,
        "{\"ask\":{\"to\":\"fde_ada\",\"request_id\":\"r3\",\"question\":\"Which branch?\","
            + "\"options\":[\"answer\"],\"request\":{}}}");
    db.execute(
        "INSERT INTO thread_tasks (thread_id, channel_id, stage, stage_at, accountable, needs)"
            + " VALUES (?1, ?3, 'in_review', 50, 'fde_ada', 'fde_bob'),"
            + " (?2, ?3, 'ready', 60, 'fde_bob', 'fde_ada')",
        THREAD,
        UNTITLED,
        CHANNEL);
  }

  private void stageMessage(
      String thread, long seq, String author, String kind, Long turn, String detail) {
    db.execute(
        "INSERT INTO messages"
            + " (thread_id, seq, author_id, kind, text, client_id, reply_when, at, event,"
            + " mentions, turn, steps, seconds, detail)"
            + " VALUES (?1, ?2, ?3, ?4, NULL, NULL, NULL, ?2 * 10, ?2, NULL, ?5, NULL, NULL, ?6)",
        thread,
        seq,
        author,
        kind,
        turn,
        detail);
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
    stageRelease(SchemaManager.BASELINE_VERSION);
    db.execute("CREATE TABLE commit_emails (made_by_hand TEXT)");
    var schema = new SchemaManager(db);

    assertThrows(SqliteException.class, schema::migrate);

    assertEquals(SchemaManager.BASELINE_VERSION, schema.currentVersion());
    assertEquals(
        List.of("made_by_hand"),
        db.query("SELECT name FROM pragma_table_info('commit_emails')", row -> row.text(0)));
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
            Map.entry(1021, "28336cb6a7a11a8e0acf2c0a12f61335451e183ada5ad0ce1d9111dd8849617c")),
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

  private Instant since(String column) {
    return db.queryOne(
            "SELECT " + column + " FROM specs WHERE id = 's'",
            row -> Optional.ofNullable(row.instant(0)))
        .orElseThrow()
        .orElse(null);
  }

  /** The database a release made: the baseline, stamped {@code version}, as its binary left it. */
  private void stageRelease(int version) {
    db.execute(SchemaManager.SCHEMA_VERSION_TABLE);
    SchemaManager.BASELINE.forEach(db::execute);
    SchemaManager.FEED_INDEXES.forEach(db::execute);
    db.execute("INSERT INTO schema_version (version, applied_at) VALUES (?, 1)", version);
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
