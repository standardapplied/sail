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

/**
 * The copy of a box's database taken before its schema moves (V8, rule 3), beside the database,
 * named for the schema it holds and when it was taken: {@code
 * sail-schema-1020-20261214T101500123Z.db} beside {@code sail.db}. Restoring it, with the release
 * that made that schema, is the way back. SQLite's own consistent copy ({@code VACUUM INTO}) reads
 * the database as one snapshot, WAL included, while others may still write it. The copy is written
 * in a folder of its own, its owner's alone ({@code sail-schema-1020.partial}), and moved to its
 * final name only once it is whole and on disk, so no half copy ever carries a copy's name, none is
 * readable by others for a moment, and a copy cut short is cleared and taken again from the start.
 */
final class DatabaseCopy {

  /** Room the disk keeps beyond the copy, for the migration that follows to grow into. */
  static final long HEADROOM = 64L * 1024 * 1024;

  private static final long MEGABYTE = 1024L * 1024;

  private static final DateTimeFormatter STAMP =
      DateTimeFormatter.ofPattern("yyyyMMdd'T'HHmmssSSS'Z'").withZone(ZoneOffset.UTC);

  private DatabaseCopy() {}

  /**
   * Copies {@code db}, a database file at schema {@code from}, beside itself, answering where.
   *
   * @throws IllegalStateException naming why and what to do, when the disk holding it has no room
   *     for the copy or the copy could not be taken: its schema is then not moved
   */
  static Path take(Sqlite db, int from) {
    var dir = db.path().getParent();
    long usable;
    try {
      usable = Files.getFileStore(dir).getUsableSpace();
    } catch (IOException unread) {
      throw notTaken(db.path(), "the room on its disk could not be read: " + unread.getMessage());
    }
    return take(db, from, usable);
  }

  /** As {@link #take(Sqlite, int)}, with {@code usable} bytes free on the disk holding it. */
  static Path take(Sqlite db, int from, long usable) {
    var file = db.path();
    var dir = file.getParent();
    var stem = file.getFileName().toString().replaceFirst("\\.db$", "");
    var needed = size(file) + size(dir.resolve(file.getFileName() + "-wal")) + HEADROOM;
    if (usable < needed) {
      throw Remedied.state(
          "Database "
              + file
              + " is not migrated: a copy of it is taken first, which needs "
              + megabytes(needed)
              + " MB free beside it, and the disk holds "
              + megabytes(usable)
              + " MB.",
          Remedy.of("Free space in " + dir + ", then run '", Remedy.sail("migrate"), "'."));
    }
    var partial = dir.resolve(stem + "-schema-" + from + ".partial");
    var copy =
        dir.resolve(stem + "-schema-" + from + "-" + STAMP.format(DateTimeUtils.now()) + ".db");
    try {
      clear(partial);
      ownerOnly(partial);
      var written = partial.resolve("copy.db");
      db.execute("VACUUM INTO ?1", written.toString());
      if (Files.getFileAttributeView(written, PosixFileAttributeView.class) != null) {
        Files.setPosixFilePermissions(written, PosixFilePermissions.fromString("rw-------"));
      }
      try (var channel = FileChannel.open(written, StandardOpenOption.WRITE)) {
        channel.force(true);
      }
      Files.move(written, copy, StandardCopyOption.ATOMIC_MOVE);
      clear(partial);
      return copy;
    } catch (IOException | RuntimeException failed) {
      try {
        clear(partial);
      } catch (IOException left) {
        failed.addSuppressed(left);
      }
      throw notTaken(file, failed.getMessage());
    }
  }

  private static IllegalStateException notTaken(Path file, String why) {
    return Remedied.state(
        "Database " + file + " is not migrated: a copy of it is taken first, and it failed: " + why,
        Remedy.of("Run '", Remedy.sail("migrate"), "' again once that is fixed."));
  }

  /**
   * Makes {@code dir}, the folder a copy is written in before it is whole, its owner's alone, so
   * the copy is never readable by others, not for a moment ({@code VACUUM INTO} writes its file as
   * the process's umask says).
   */
  private static void ownerOnly(Path dir) throws IOException {
    if (Files.getFileAttributeView(dir.getParent(), PosixFileAttributeView.class) == null) {
      Files.createDirectory(dir);
      return;
    }
    Files.createDirectory(
        dir, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")));
  }

  /** Removes {@code partial} and what a copy cut short left in it, when it is there. */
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

  private static long size(Path file) {
    try {
      return Files.size(file);
    } catch (IOException absent) {
      return 0L;
    }
  }

  private static long megabytes(long bytes) {
    return (bytes + MEGABYTE - 1) / MEGABYTE;
  }
}
