/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;

/**
 * Pure comparison of a checkpoint snapshot's workspace file inventory against the current workspace
 * inventory, producing sorted {@code added}, {@code modified}, and {@code deleted} entries (Y1).
 */
public final class SnapshotDiff {

  public static final String STATUS_ADDED = "added";
  public static final String STATUS_MODIFIED = "modified";
  public static final String STATUS_DELETED = "deleted";

  private SnapshotDiff() {}

  /**
   * Compares {@code snapshotFiles} against {@code currentFiles} capped to {@code maxScanFiles} per
   * side. Both sides ignore internal {@code .git}/{@code .sail}/{@code .sail-thread} paths so
   * internal metadata never appears as a diff entry.
   */
  public static DocumentBackend.SnapshotChanges compare(
      List<DocumentBackend.WorkspaceFile> snapshotFiles,
      List<DocumentBackend.WorkspaceFile> currentFiles,
      int maxScanFiles) {
    var safeSnap = snapshotFiles == null ? List.<DocumentBackend.WorkspaceFile>of() : snapshotFiles;
    var safeCurr = currentFiles == null ? List.<DocumentBackend.WorkspaceFile>of() : currentFiles;
    var truncated = safeSnap.size() > maxScanFiles || safeCurr.size() > maxScanFiles;
    var cappedSnap = safeSnap.size() > maxScanFiles ? safeSnap.subList(0, maxScanFiles) : safeSnap;
    var cappedCurr = safeCurr.size() > maxScanFiles ? safeCurr.subList(0, maxScanFiles) : safeCurr;

    var snapByPath = new LinkedHashMap<String, DocumentBackend.WorkspaceFile>(cappedSnap.size());
    for (var file : cappedSnap) {
      if (!isInternal(file.relativePath())) {
        snapByPath.put(file.relativePath(), file);
      }
    }

    var changes = new ArrayList<DocumentBackend.SnapshotChange>();
    for (var file : cappedCurr) {
      var path = file.relativePath();
      if (isInternal(path)) {
        continue;
      }
      var before = snapByPath.remove(path);
      if (before == null) {
        changes.add(
            new DocumentBackend.SnapshotChange(
                path, STATUS_ADDED, file.sizeBytes(), file.modifiedAt()));
      } else if (before.sizeBytes() != file.sizeBytes()
          || before.modifiedAt().toEpochMilli() != file.modifiedAt().toEpochMilli()) {
        changes.add(
            new DocumentBackend.SnapshotChange(
                path, STATUS_MODIFIED, file.sizeBytes(), file.modifiedAt()));
      }
    }
    for (var removed : snapByPath.values()) {
      changes.add(
          new DocumentBackend.SnapshotChange(
              removed.relativePath(), STATUS_DELETED, removed.sizeBytes(), removed.modifiedAt()));
    }
    changes.sort(Comparator.comparing(DocumentBackend.SnapshotChange::relativePath));
    return new DocumentBackend.SnapshotChanges(List.copyOf(changes), truncated);
  }

  /**
   * Parses tab-delimited {@code find -printf '%P\t%s\t%T@\n'} output preserving millisecond
   * precision on modification times for snapshot-vs-current diffing (Y1).
   */
  public static List<DocumentBackend.WorkspaceFile> parseFindOutputMillis(
      String stdout, int maxFiles) {
    if (stdout == null || stdout.isEmpty()) {
      return List.of();
    }
    var files = new ArrayList<DocumentBackend.WorkspaceFile>();
    for (var rawLine : stdout.split("\n")) {
      var end = rawLine.length();
      while (end > 0 && (rawLine.charAt(end - 1) == '\r' || rawLine.charAt(end - 1) == '\n')) {
        end--;
      }
      if (end == 0) {
        continue;
      }
      var parts = rawLine.substring(0, end).split("\t", -1);
      if (parts.length < 3 || parts[0].isEmpty()) {
        continue;
      }
      var size = WorkspaceParsers.parseLongOrDefault(parts[1].strip(), -1L);
      if (size < 0) {
        continue;
      }
      files.add(
          new DocumentBackend.WorkspaceFile(parts[0], size, parseEpochMillis(parts[2].strip())));
    }
    files.sort(Comparator.comparing(DocumentBackend.WorkspaceFile::relativePath));
    return files.size() > maxFiles ? List.copyOf(files.subList(0, maxFiles)) : List.copyOf(files);
  }

  private static Instant parseEpochMillis(String raw) {
    try {
      var dot = raw.indexOf('.');
      if (dot < 0) {
        return Instant.ofEpochSecond(Long.parseLong(raw));
      }
      var seconds = Long.parseLong(raw.substring(0, dot));
      var frac = raw.substring(dot + 1);
      var millis = 0L;
      for (var i = 0; i < 3; i++) {
        millis *= 10L;
        if (i < frac.length()) {
          var ch = frac.charAt(i);
          if (ch < '0' || ch > '9') {
            return Instant.EPOCH;
          }
          millis += ch - '0';
        }
      }
      return Instant.ofEpochSecond(seconds, millis * 1_000_000L);
    } catch (NumberFormatException e) {
      return Instant.EPOCH;
    }
  }

  private static boolean isInternal(String relativePath) {
    if (relativePath == null || relativePath.isEmpty()) {
      return true;
    }
    for (var seg : relativePath.split("/", -1)) {
      var lower = seg.toLowerCase(Locale.ROOT);
      if (".git".equals(lower) || ".sail".equals(lower) || ".sail-thread".equals(lower)) {
        return true;
      }
    }
    return false;
  }
}
