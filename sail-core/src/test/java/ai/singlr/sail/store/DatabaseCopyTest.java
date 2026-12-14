/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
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
 * The copy of a database taken before its schema moves (V8, rule 3): whole and under its final name
 * only once taken, readable by its owner alone, and refused, with nothing moved, when the disk has
 * no room for it or it cannot be taken.
 */
class DatabaseCopyTest {

  private static final Instant AT = Instant.parse("2026-12-14T10:15:00.123Z");

  @TempDir Path dir;
  private Sqlite db;
  private Clock saved;

  @BeforeEach
  void setUp() {
    saved = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.open(dir.resolve("sail.db"));
    db.execute("CREATE TABLE kept (word TEXT)");
    db.execute("INSERT INTO kept (word) VALUES ('before')");
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = saved;
    db.close();
  }

  /** The copy is beside the database, named for its schema and when, its owner's alone. */
  @Test
  void theCopyIsBesideTheDatabaseNamedForItsSchemaAndWhen() throws Exception {
    Files.createDirectory(dir.resolve("sail-schema-1020.partial"));
    Files.writeString(dir.resolve("sail-schema-1020.partial/copy.db"), "half of an earlier copy");

    var copy = DatabaseCopy.take(db, 1020);

    assertEquals(dir.resolve("sail-schema-1020-20261214T101500123Z.db"), copy);
    assertFalse(Files.exists(dir.resolve("sail-schema-1020.partial")), "no half copy is left");
    assertEquals(PosixFilePermissions.fromString("rw-------"), Files.getPosixFilePermissions(copy));
    try (var copied = Sqlite.open(copy)) {
      assertEquals(List.of("before"), copied.query("SELECT word FROM kept", row -> row.text(0)));
    }
  }

  /** A disk without room for the copy and some to spare refuses the migration, naming both. */
  @Test
  void aDiskWithoutRoomRefusesTheMigration() {
    var refused =
        assertThrows(Remedied.State.class, () -> DatabaseCopy.take(db, 1020, 1024L * 1024));

    assertEquals(
        "Database "
            + db.path()
            + " is not migrated: a copy of it is taken first, which needs 65 MB free beside it,"
            + " and the disk holds 1 MB.",
        refused.reason());
    assertEquals("Free space in " + dir + ", then run 'sail migrate'.", refused.remedy().plain());
    assertEquals(List.of("sail.db", "sail.db-shm", "sail.db-wal"), files());
  }

  /** A copy that fails leaves no part of itself, and says why. */
  @Test
  void aCopyThatFailsLeavesNothing() {
    var closed = Sqlite.open(dir.resolve("other.db"));
    closed.close();

    var refused = assertThrows(Remedied.State.class, () -> DatabaseCopy.take(closed, 1020));

    assertEquals(
        "Database "
            + closed.path()
            + " is not migrated: a copy of it is taken first, and it failed: Database is closed",
        refused.reason());
    assertEquals("Run 'sail migrate' again once that is fixed.", refused.remedy().plain());
    assertFalse(Files.exists(dir.resolve("other-schema-1020.partial")), "no half copy is left");
    assertFalse(files().stream().anyMatch(name -> name.startsWith("other-schema-1020-")));
  }

  private List<String> files() {
    try (var listed = Files.list(dir)) {
      return listed.map(file -> file.getFileName().toString()).sorted().toList();
    } catch (Exception e) {
      throw new IllegalStateException(e);
    }
  }
}
