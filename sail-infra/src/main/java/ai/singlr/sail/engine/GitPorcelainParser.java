/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;

/** Pure parser for NUL-delimited {@code git status --porcelain=v1 --untracked-files=all -z}. */
public final class GitPorcelainParser {

  /**
   * Parsed changed worktree paths, total porcelain status entries, and per-path status ({@code
   * added}, {@code modified}, or {@code deleted}, including worktree-deleted files).
   */
  public record Status(
      Set<String> changedPaths, int totalEntries, Map<String, String> pathStatuses) {

    public Status(Set<String> changedPaths, int totalEntries) {
      this(changedPaths, totalEntries, Map.of());
    }
  }

  private GitPorcelainParser() {}

  /**
   * Parses NUL-delimited {@code git status --porcelain=v1 --untracked-files=all -z} output into a
   * set of changed or untracked relative workspace paths (skipping worktree-deleted entries).
   */
  public static Set<String> parseChangedPaths(byte[] raw) {
    return parseStatus(raw).changedPaths();
  }

  /**
   * Parses NUL-delimited {@code git status --porcelain=v1 --untracked-files=all -z} output into
   * present changed paths, total status entry count, and per-path statuses.
   */
  public static Status parseStatus(byte[] raw) {
    if (raw == null || raw.length == 0) {
      return new Status(Set.of(), 0, Map.of());
    }
    var changed = new LinkedHashSet<String>();
    var statuses = new LinkedHashMap<String, String>();
    var totalEntries = 0;
    var i = 0;
    while (i < raw.length) {
      var end = i;
      while (end < raw.length && raw[end] != 0) {
        end++;
      }
      var entry = new String(raw, i, end - i, StandardCharsets.UTF_8);
      i = end + 1;
      if (entry.length() < 4 || entry.charAt(2) != ' ') {
        continue;
      }
      var x = entry.charAt(0);
      var y = entry.charAt(1);
      var path = entry.substring(3);
      if (x == 'R' || x == 'C' || y == 'R' || y == 'C') {
        while (i < raw.length && raw[i] != 0) {
          i++;
        }
        i++;
      }
      totalEntries++;
      if (path.isEmpty()) {
        continue;
      }
      if (isWorktreeDeleted(x, y)) {
        statuses.put(path, SnapshotDiff.STATUS_DELETED);
        continue;
      }
      changed.add(path);
      statuses.put(path, classifyStatus(x, y));
    }
    return new Status(Set.copyOf(changed), totalEntries, Map.copyOf(statuses));
  }

  private static String classifyStatus(char x, char y) {
    return (x == '?' || x == 'A' || y == 'A')
        ? SnapshotDiff.STATUS_ADDED
        : SnapshotDiff.STATUS_MODIFIED;
  }

  private static boolean isWorktreeDeleted(char x, char y) {
    return y == 'D' || (x == 'D' && y == ' ');
  }
}
