/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Archiving of retired V8 tables and legacy workspace chats before migration {@code 1023} drops
 * them (V8, rules 1 and 2): atomic file creation beside the database, exact filtering of {@code
 * chat_sessions} ({@code thread_id IS NULL}) while keeping thread-backed chats in the live
 * database, idempotency, and skipping on fresh or empty databases.
 */
class LegacyArchiveTest {

  private static final Instant AT = Instant.parse("2026-12-14T10:15:00Z");

  @TempDir Path dir;
  private Clock saved;

  @BeforeEach
  void setUp() {
    saved = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = saved;
  }

  @Test
  void migration1023ArchivesLegacyRowsAtomicallyAndPreservesThreadChatsAndKeptTables()
      throws Exception {
    var dbPath = dir.resolve("sail.db");
    Files.createDirectory(dir.resolve("archive-20261214.partial"));
    Files.writeString(dir.resolve("archive-20261214.partial/archive.db"), "stale partial");

    try (var db = Sqlite.open(dbPath)) {
      seedSchemaAt(db, 1022);
      seedLegacyAndKeptData(db);

      new SchemaManager(db).migrate();

      var archivePath = dir.resolve("archive-20261214.db");
      assertTrue(Files.isRegularFile(archivePath), "archive file created beside sail.db");
      assertFalse(Files.exists(dir.resolve("archive-20261214.partial")), "partial folder cleared");
      assertEquals(
          PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(archivePath));

      try (var archive = Sqlite.open(archivePath)) {
        assertEquals(List.of("spec-1"), archive.query("SELECT id FROM specs", row -> row.text(0)));
        assertEquals(List.of("room-1"), archive.query("SELECT id FROM rooms", row -> row.text(0)));
        assertEquals(
            List.of("msg-1"), archive.query("SELECT id FROM room_messages", row -> row.text(0)));
        assertEquals(List.of("rev-1"), archive.query("SELECT id FROM reviews", row -> row.text(0)));
        assertEquals(List.of("run-1"), archive.query("SELECT id FROM runs", row -> row.text(0)));
        assertEquals(List.of("ev-1"), archive.query("SELECT type FROM events", row -> row.text(0)));
        assertEquals(
            List.of("conv-1"),
            archive.query("SELECT conversation FROM attention", row -> row.text(0)));
        assertEquals(
            List.of("legacy-chat"),
            archive.query("SELECT id FROM chat_sessions", row -> row.text(0)),
            "only legacy workspace chats with thread_id IS NULL are archived");
        assertEquals(
            List.of("legacy-chat:1"),
            archive.query("SELECT session || ':' || seq FROM chat_items", row -> row.text(0)),
            "only chat_items belonging to legacy workspace chats are archived");
      }

      assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
      assertEquals(
          List.of("thread-chat"),
          db.query("SELECT id FROM chat_sessions", row -> row.text(0)),
          "thread-backed chat_sessions survive migration 1023");
      assertEquals(
          List.of("thread-chat:1"),
          db.query("SELECT session || ':' || seq FROM chat_items", row -> row.text(0)),
          "thread-backed chat_items survive and legacy items cascade-delete");
      assertEquals(
          List.of("acme"),
          db.query("SELECT name FROM projects", row -> row.text(0)),
          "kept tables retain their rows");
      assertEquals(
          List.of("chan-1"),
          db.query("SELECT id FROM channels", row -> row.text(0)),
          "channels survive migration 1023");

      var liveTables =
          db.query(
              "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
              row -> row.text(0));
      for (var dropped : LegacyArchive.FULL_TABLES) {
        assertFalse(liveTables.contains(dropped), dropped + " must be dropped");
      }
      for (var syncTable :
          List.of(
              "change_log",
              "change_heads",
              "sync_conflicts",
              "sync_health",
              "sync_state",
              "sync_offers",
              "sync_scope",
              "compacted_entries",
              "erase_requests",
              "fde_boxes",
              "main_limits",
              "fde_pairings",
              "box_credential")) {
        assertFalse(liveTables.contains(syncTable), syncTable + " must be dropped");
      }
      for (var kept :
          List.of(
              "projects",
              "project_files",
              "blobs",
              "chunks",
              "materialized_files",
              "catalog",
              "project_grants",
              "chat_sessions",
              "chat_items",
              "commit_emails",
              "preferences",
              "fdes",
              "channels",
              "threads",
              "messages")) {
        assertTrue(liveTables.contains(kept), kept + " must be kept");
      }
    }
  }

  @Test
  void freshDatabaseCreatesNoArchive() {
    var dbPath = dir.resolve("fresh.db");
    try (var db = Sqlite.open(dbPath)) {
      new SchemaManager(db).migrate();
    }
    assertFalse(Files.exists(dir.resolve("archive-20261214.db")));
  }

  @Test
  void emptyLegacyTablesCreateNoArchiveEvenWhenThreadChatsExist() {
    var dbPath = dir.resolve("empty-legacy.db");
    try (var db = Sqlite.open(dbPath)) {
      seedSchemaAt(db, 1022);
      db.execute("INSERT INTO fdes (id, handle, created_at) VALUES ('fde-1', 'ada', 1000)");
      db.execute(
          "INSERT INTO chat_sessions (id, opener, project, workspace, harness, mode, inside,"
              + " created_at, thread_id) VALUES ('thread-chat', 'fde-1', 'acme', 'w1', 'claude-code',"
              + " 'plan', 0, 1000, 'thread-1')");

      new SchemaManager(db).migrate();

      assertFalse(Files.exists(dir.resolve("archive-20261214.db")));
      assertEquals(
          List.of("thread-chat"), db.query("SELECT id FROM chat_sessions", row -> row.text(0)));
    }
  }

  @Test
  void sameDayReArchiveUsesNextNumericSuffixAndMigratingAt1023WritesNothing() throws Exception {
    var dbPath = dir.resolve("same-day.db");
    try (var db = Sqlite.open(dbPath)) {
      seedSchemaAt(db, 1022);
      db.execute("INSERT INTO events (timestamp, type, host) VALUES (1000, 'ev-1', 'box')");

      var first = LegacyArchive.archive(db);
      assertEquals(dir.resolve("archive-20261214.db"), first.orElseThrow());
      var firstMtime = Files.getLastModifiedTime(first.get());

      db.execute("INSERT INTO events (timestamp, type, host) VALUES (2000, 'ev-2', 'box')");
      var second = LegacyArchive.archive(db);
      assertEquals(dir.resolve("archive-20261214-2.db"), second.orElseThrow());
      assertEquals(firstMtime, Files.getLastModifiedTime(first.get()), "first archive untouched");
      try (var archive1 = Sqlite.open(first.get());
          var archive2 = Sqlite.open(second.get())) {
        assertEquals(
            List.of("ev-1"), archive1.query("SELECT type FROM events", row -> row.text(0)));
        assertEquals(
            List.of("ev-1", "ev-2"), archive2.query("SELECT type FROM events", row -> row.text(0)));
      }

      new SchemaManager(db).migrate();
      assertEquals(SchemaManager.CURRENT_VERSION, new SchemaManager(db).currentVersion());
      assertTrue(Files.isRegularFile(dir.resolve("archive-20261214-3.db")));

      new SchemaManager(db).migrate();
      assertFalse(
          Files.exists(dir.resolve("archive-20261214-4.db")),
          "re-running migrate once at 1023 writes no further archive");
    }
  }

  @Test
  void archiveIoFailureStopsMigrationAndLeavesLiveDatabaseIntactAt1022() throws Exception {
    var dbPath = dir.resolve("blocked.db");
    var nested = Files.createDirectories(dir.resolve("archive-20261214.partial/nested"));
    Files.writeString(nested.resolve("blocker"), "cannot delete non-empty subdir");

    try (var db = Sqlite.open(dbPath)) {
      seedSchemaAt(db, 1022);
      seedLegacyAndKeptData(db);

      var failed = assertThrows(IllegalStateException.class, () -> new SchemaManager(db).migrate());
      assertTrue(
          failed.getMessage().contains("archiving retired tables failed"), failed.getMessage());

      assertEquals(1022, new SchemaManager(db).currentVersion());
      assertFalse(Files.exists(dir.resolve("archive-20261214.db")));
      assertEquals(List.of("spec-1"), db.query("SELECT id FROM specs", row -> row.text(0)));
      assertEquals(List.of("room-1"), db.query("SELECT id FROM rooms", row -> row.text(0)));
      assertEquals(
          List.of("legacy-chat", "thread-chat"),
          db.query("SELECT id FROM chat_sessions ORDER BY id", row -> row.text(0)));
    }
  }

  private static void seedSchemaAt(Sqlite db, int targetVersion) {
    db.execute(SchemaManager.SCHEMA_VERSION_TABLE);
    SchemaManager.BASELINE.forEach(db::execute);
    for (var migration : SchemaManager.MIGRATIONS) {
      if (migration.version() <= targetVersion) {
        migration.statements().forEach(db::execute);
      }
    }
    db.execute(
        "INSERT INTO schema_version (version, applied_at) VALUES (?, ?)", targetVersion, 1000L);
  }

  private static void seedLegacyAndKeptData(Sqlite db) {
    db.execute("INSERT INTO fdes (id, handle, created_at) VALUES ('fde-1', 'ada', 1000)");
    db.execute(
        "INSERT INTO projects (name, definition, created_at, updated_at)"
            + " VALUES ('acme', '{\"name\":\"acme\"}', 1000, 1000)");
    db.execute(
        "INSERT INTO channels (id, name, created_by, client_id, created_at)"
            + " VALUES ('chan-1', 'acme', 'fde-1', 'c1', 1000)");
    db.execute(
        "INSERT INTO specs (id, title, status, created_at, updated_at, project)"
            + " VALUES ('spec-1', 'Old spec', 'done', 1000, 1000, 'acme')");
    db.execute(
        "INSERT INTO rooms (id, project, title, created_at, updated_at)"
            + " VALUES ('room-1', 'acme', 'Old room', 1000, 1000)");
    db.execute(
        "INSERT INTO room_messages (id, room_id, author, body, created_at, rev)"
            + " VALUES ('msg-1', 'room-1', 'ada', 'hello', 1000, '1-a')");
    db.execute(
        "INSERT INTO reviews (id, spec_id, iteration, status, created_at)"
            + " VALUES ('rev-1', 'spec-1', 1, 'passed', 1000)");
    db.execute(
        "INSERT INTO runs (id, project, spec_id, agent, status, started_at, role)"
            + " VALUES ('run-1', 'acme', 'spec-1', 'claude-code', 'completed', 1000, 'build')");
    db.execute("INSERT INTO events (timestamp, type, host) VALUES (1000, 'ev-1', 'box')");
    db.execute(
        "INSERT INTO attention (person, conversation, minute, channel)"
            + " VALUES ('ada', 'conv-1', 100, 'post')");
    db.execute(
        "INSERT INTO chat_sessions (id, opener, project, workspace, harness, mode, inside,"
            + " created_at, thread_id) VALUES ('legacy-chat', 'fde-1', 'acme', 'w1', 'claude-code',"
            + " 'plan', 0, 1000, NULL)");
    db.execute(
        "INSERT INTO chat_items (session, seq, kind, payload, at)"
            + " VALUES ('legacy-chat', 1, 'text', '{}', 1000)");
    db.execute(
        "INSERT INTO chat_sessions (id, opener, project, workspace, harness, mode, inside,"
            + " created_at, thread_id) VALUES ('thread-chat', 'fde-1', 'acme', 'w2', 'claude-code',"
            + " 'plan', 0, 1000, 'thread-1')");
    db.execute(
        "INSERT INTO chat_items (session, seq, kind, payload, at)"
            + " VALUES ('thread-chat', 1, 'text', '{}', 1000)");
  }
}
