/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.io.IOException;
import java.nio.channels.FileChannel;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.PosixFileAttributeView;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.List;
import java.util.Optional;

/**
 * Copies the retired V8 tables and legacy workspace chats out of a database file into {@code
 * archive-<YYYYMMDD>.db} (or {@code archive-<YYYYMMDD>-2.db}, {@code -3.db}, ... if an archive from
 * the same day already exists) beside it before migration {@code 1023} drops them (V8, rules 1 and
 * 2). Only a database that actually holds rows in at least one archived table produces an archive;
 * a fresh or empty database leaves no file behind. The archive is written inside an owner-only
 * {@code .partial} folder, synced to disk, and atomically moved into place so no partial archive
 * ever carries the final name and no existing archive is ever overwritten.
 */
final class LegacyArchive {

  static final List<String> FULL_TABLES =
      List.of(
          "specs",
          "spec_dependencies",
          "spec_repos",
          "spec_content",
          "slack_threads",
          "rooms",
          "room_messages",
          "room_guard",
          "run_delivered_messages",
          "reviews",
          "review_stages",
          "review_findings",
          "runs",
          "run_principals",
          "run_credentials",
          "container_leases",
          "session_usage",
          "uncounted_runs",
          "attention",
          "events");

  private static final DateTimeFormatter DAY =
      DateTimeFormatter.ofPattern("yyyyMMdd").withZone(ZoneOffset.UTC);

  private LegacyArchive() {}

  /**
   * Archives every retired table and legacy workspace chat ({@code thread_id IS NULL}) of {@code
   * db} into the first unused {@code archive-<YYYYMMDD>.db} (or {@code archive-<YYYYMMDD>-N.db})
   * beside {@code db.path()}, answering that file when written, and empty when {@code db} holds no
   * rows to archive.
   */
  static Optional<Path> archive(Sqlite db) {
    var file = db.path();
    if (file == null || !hasLegacyRows(db)) {
      return Optional.empty();
    }
    var dir = file.getParent();
    var day = DAY.format(DateTimeUtils.now());
    var target = nextTarget(dir, day);
    var stem = target.getFileName().toString();
    var partial = dir.resolve(stem.substring(0, stem.length() - ".db".length()) + ".partial");
    try {
      clear(partial);
      ownerOnly(partial);
      var written = partial.resolve("archive.db");
      writeArchive(file, written);
      if (Files.getFileAttributeView(written, PosixFileAttributeView.class) != null) {
        Files.setPosixFilePermissions(written, PosixFilePermissions.fromString("rw-------"));
      }
      try (var channel = FileChannel.open(written, StandardOpenOption.WRITE)) {
        channel.force(true);
      }
      Files.move(written, target, StandardCopyOption.ATOMIC_MOVE);
      clear(partial);
      return Optional.of(target);
    } catch (IOException | RuntimeException failed) {
      try {
        clear(partial);
      } catch (IOException left) {
        failed.addSuppressed(left);
      }
      throw Remedied.state(
          "Database "
              + file
              + " is not migrated: archiving retired tables failed: "
              + failed.getMessage(),
          Remedy.of("Run '", Remedy.sail("migrate"), "' again once that is fixed."));
    }
  }

  private static boolean hasLegacyRows(Sqlite db) {
    for (var table : FULL_TABLES) {
      if (tableExists(db, table) && count(db, "SELECT EXISTS(SELECT 1 FROM " + table + ")")) {
        return true;
      }
    }
    return tableExists(db, "chat_sessions")
        && count(db, "SELECT EXISTS(SELECT 1 FROM chat_sessions WHERE thread_id IS NULL)");
  }

  private static boolean tableExists(Sqlite db, String table) {
    return db.queryOne(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
            row -> row.integer(0),
            table)
        .isPresent();
  }

  private static boolean count(Sqlite db, String sql) {
    return db.queryOne(sql, row -> row.integer(0)).orElse(0L) != 0L;
  }

  private static Path nextTarget(Path dir, String day) {
    var first = dir.resolve("archive-" + day + ".db");
    if (!Files.exists(first)) {
      return first;
    }
    for (var n = 2; ; n++) {
      var candidate = dir.resolve("archive-" + day + "-" + n + ".db");
      if (!Files.exists(candidate)) {
        return candidate;
      }
    }
  }

  private static void writeArchive(Path source, Path destination) {
    try (var archive = Sqlite.open(destination)) {
      archive.execute("PRAGMA foreign_keys = OFF");
      archive.execute("PRAGMA journal_mode = DELETE");
      archive.execute("ATTACH DATABASE ?1 AS src", source.toAbsolutePath().toString());
      copyFullTables(archive);
      copyLegacyChats(archive);
      archive.execute("DETACH DATABASE src");
    }
  }

  private static void copyFullTables(Sqlite archive) {
    for (var table : FULL_TABLES) {
      var ddl = sourceTableDdl(archive, table);
      if (ddl.isEmpty()) {
        continue;
      }
      archive.execute(ddl.get());
      archive.execute("INSERT INTO main." + table + " SELECT * FROM src." + table);
    }
  }

  private static void copyLegacyChats(Sqlite archive) {
    var sessionsDdl = sourceTableDdl(archive, "chat_sessions");
    if (sessionsDdl.isEmpty()) {
      return;
    }
    archive.execute(sessionsDdl.get());
    archive.execute(
        "INSERT INTO main.chat_sessions SELECT * FROM src.chat_sessions WHERE thread_id IS NULL");
    var itemsDdl = sourceTableDdl(archive, "chat_items");
    if (itemsDdl.isPresent()) {
      archive.execute(itemsDdl.get());
      archive.execute(
          "INSERT INTO main.chat_items SELECT * FROM src.chat_items"
              + " WHERE session IN (SELECT id FROM src.chat_sessions WHERE thread_id IS NULL)");
    }
  }

  private static Optional<String> sourceTableDdl(Sqlite archive, String table) {
    return archive.queryOne(
        "SELECT sql FROM src.sqlite_master WHERE type = 'table' AND name = ?",
        row -> row.text(0),
        table);
  }

  private static void ownerOnly(Path dir) throws IOException {
    if (Files.getFileAttributeView(dir.getParent(), PosixFileAttributeView.class) == null) {
      Files.createDirectory(dir);
      return;
    }
    Files.createDirectory(
        dir, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
  }

  private static void clear(Path partial) throws IOException {
    if (!Files.isDirectory(partial, LinkOption.NOFOLLOW_LINKS)) {
      Files.deleteIfExists(partial);
      return;
    }
    try (var left = Files.list(partial)) {
      for (var file : left.toList()) {
        Files.deleteIfExists(file);
      }
    }
    Files.deleteIfExists(partial);
  }
}
