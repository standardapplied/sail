/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.SnapshotDiff;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.function.Function;

/** Query parsing and changed-files-first ranking for {@code GET /v1/threads/{t}/documents} (W5). */
final class DocumentSearch {

  static final int DEFAULT_LIMIT = 500;
  static final int MAX_QUERY_CHARS = 200;

  record Entry(DocumentBackend.WorkspaceFile file, boolean changed, String status) {
    Entry(DocumentBackend.WorkspaceFile file, boolean changed) {
      this(file, changed, null);
    }
  }

  record Result(List<Entry> entries, boolean truncated) {}

  private DocumentSearch() {}

  static List<String> parseQuery(String raw) {
    if (Strings.isBlank(raw)) {
      return List.of();
    }
    var trimmed = raw.strip();
    if (trimmed.length() > MAX_QUERY_CHARS) {
      throw new IllegalArgumentException("q must be at most " + MAX_QUERY_CHARS + " characters.");
    }
    for (var i = 0; i < trimmed.length(); i++) {
      if (Character.isISOControl(trimmed.charAt(i))) {
        throw new IllegalArgumentException("q must not contain control characters.");
      }
    }
    return List.of(trimmed.toLowerCase(Locale.ROOT).split("\\s+"));
  }

  static int parseLimit(String raw) {
    if (Strings.isBlank(raw)) {
      return DEFAULT_LIMIT;
    }
    var trimmed = raw.strip();
    if (trimmed.length() > 4 || !trimmed.matches("[0-9]+")) {
      throw new IllegalArgumentException(
          "limit must be an integer between 1 and " + DEFAULT_LIMIT + ".");
    }
    var parsed = Integer.parseInt(trimmed);
    if (parsed < 1 || parsed > DEFAULT_LIMIT) {
      throw new IllegalArgumentException("limit must be between 1 and " + DEFAULT_LIMIT + ".");
    }
    return parsed;
  }

  static Result filterAndRank(
      DocumentBackend.WorkspaceListing listing, List<String> tokens, int limit, int maxScanFiles) {
    var allFiles = listing.files();
    var scanTruncated = allFiles.size() > maxScanFiles;
    var scanFiles = scanTruncated ? allFiles.subList(0, maxScanFiles) : allFiles;
    var safeChanged = listing.changedPaths() == null ? Set.<String>of() : listing.changedPaths();
    var entries = new ArrayList<Entry>(scanFiles.size());
    for (var file : scanFiles) {
      entries.add(new Entry(file, safeChanged.contains(file.relativePath())));
    }
    return rankAndCap(entries, tokens, limit, scanTruncated);
  }

  /**
   * Builds the {@code GET /v1/threads/{t}/documents?base=...} response body for files changed since
   * a checkpoint snapshot (Y1), reporting total {@code changed_count} before {@code q}/{@code
   * limit} filtering.
   */
  static Map<String, Object> baseListBody(
      String base,
      DocumentBackend.SnapshotChanges snapshotChanges,
      List<String> tokens,
      int limit,
      Function<String, String> kindOf) {
    var entries =
        snapshotChanges.changes().stream()
            .map(
                c ->
                    new Entry(
                        new DocumentBackend.WorkspaceFile(
                            c.relativePath(), c.sizeBytes(), c.modifiedAt()),
                        true,
                        c.status()))
            .toList();
    var result = rankAndCap(entries, tokens, limit, snapshotChanges.truncated());
    return baseBody(base, snapshotChanges.changes().size(), result, kindOf);
  }

  /**
   * Builds the {@code GET /v1/threads/{t}/documents?base=HEAD} response body containing all files
   * changed relative to git {@code HEAD} (including worktree-deleted files when reported in {@code
   * changedStatuses}), with total {@code changed_count} matching {@code computer.changed_files}.
   */
  static Map<String, Object> changedHeadBody(
      DocumentBackend.WorkspaceListing listing,
      List<String> tokens,
      int limit,
      int maxScanFiles,
      Function<String, String> kindOf) {
    var allFiles = listing.files();
    var scanTruncated = allFiles.size() > maxScanFiles;
    var scanFiles = scanTruncated ? allFiles.subList(0, maxScanFiles) : allFiles;
    var safeChanged = listing.changedPaths() == null ? Set.<String>of() : listing.changedPaths();
    var statuses =
        listing.changedStatuses() == null ? Map.<String, String>of() : listing.changedStatuses();
    var byPath = new LinkedHashMap<String, Entry>();
    for (var file : scanFiles) {
      var path = file.relativePath();
      if (safeChanged.contains(path)) {
        var status = statuses.getOrDefault(path, SnapshotDiff.STATUS_MODIFIED);
        byPath.put(path, new Entry(file, true, status));
      }
    }
    for (var entry : statuses.entrySet()) {
      var path = entry.getKey();
      if (SnapshotDiff.STATUS_DELETED.equals(entry.getValue()) && !byPath.containsKey(path)) {
        byPath.put(
            path,
            new Entry(
                new DocumentBackend.WorkspaceFile(path, 0L, Instant.EPOCH),
                true,
                SnapshotDiff.STATUS_DELETED));
      }
    }
    var changedOnly = new ArrayList<>(byPath.values());
    changedOnly.sort(Comparator.comparing(e -> e.file().relativePath()));
    var totalChanged = listing.changedCount().orElse(changedOnly.size());
    var countTruncated = totalChanged > changedOnly.size();
    var result = rankAndCap(changedOnly, tokens, limit, scanTruncated || countTruncated);
    return baseBody("HEAD", totalChanged, result, kindOf);
  }

  private static Map<String, Object> baseBody(
      String base, int changedCount, Result result, Function<String, String> kindOf) {
    var body = new LinkedHashMap<String, Object>();
    body.put("base", base);
    body.put("changed_count", changedCount);
    body.put("documents", toMaps(result.entries(), kindOf));
    if (result.truncated()) {
      body.put("truncated", true);
    }
    return body;
  }

  private static Result rankAndCap(
      List<Entry> entries, List<String> tokens, int limit, boolean scanTruncated) {
    var matches = new ArrayList<Entry>(entries.size());
    for (var entry : entries) {
      if (tokens.isEmpty() || matchesAll(entry.file().relativePath(), tokens)) {
        matches.add(entry);
      }
    }
    if (tokens.isEmpty()) {
      matches.sort(Comparator.comparing(Entry::changed).reversed());
    } else {
      var firstToken = tokens.getFirst();
      matches.sort(
          Comparator.comparing(Entry::changed)
              .reversed()
              .thenComparing(
                  (Entry e) -> basenameStartsWith(e.file().relativePath(), firstToken),
                  Comparator.reverseOrder())
              .thenComparing(
                  (Entry e) -> basenameMatchesAll(e.file().relativePath(), tokens),
                  Comparator.reverseOrder())
              .thenComparingInt(e -> e.file().relativePath().length())
              .thenComparing(e -> e.file().relativePath()));
    }
    var overLimit = matches.size() > limit;
    var capped = overLimit ? List.copyOf(matches.subList(0, limit)) : List.copyOf(matches);
    return new Result(capped, scanTruncated || overLimit);
  }

  private static boolean matchesAll(String path, List<String> tokens) {
    var lower = path.toLowerCase(Locale.ROOT);
    for (var token : tokens) {
      if (!lower.contains(token)) {
        return false;
      }
    }
    return true;
  }

  private static boolean basenameStartsWith(String path, String firstToken) {
    return basenameLower(path).startsWith(firstToken);
  }

  private static boolean basenameMatchesAll(String path, List<String> tokens) {
    var name = basenameLower(path);
    for (var token : tokens) {
      if (!name.contains(token)) {
        return false;
      }
    }
    return true;
  }

  static Map<String, Object> listBody(
      DocumentBackend.WorkspaceListing listing,
      List<String> tokens,
      int limit,
      int maxScanFiles,
      Function<String, String> kindOf) {
    var result = filterAndRank(listing, tokens, limit, maxScanFiles);
    var body = new LinkedHashMap<String, Object>();
    body.put("documents", toMaps(result.entries(), kindOf));
    if (result.truncated()) {
      body.put("truncated", true);
    }
    return body;
  }

  static List<Map<String, Object>> toMaps(List<Entry> entries, Function<String, String> kindOf) {
    return entries.stream()
        .map(
            entry -> {
              var file = entry.file();
              var path = file.relativePath();
              var map = new LinkedHashMap<String, Object>();
              map.put("path", path);
              map.put("name", fileName(path));
              map.put("kind", kindOf.apply(path));
              map.put("size_bytes", file.sizeBytes());
              map.put("modified_at", DateTimeUtils.format(file.modifiedAt()));
              map.put("changed", entry.changed());
              if (entry.status() != null) {
                map.put("status", entry.status());
              }
              return (Map<String, Object>) map;
            })
        .toList();
  }

  static String fileName(String path) {
    var slash = path.lastIndexOf('/');
    return slash >= 0 ? path.substring(slash + 1) : path;
  }

  private static String basenameLower(String path) {
    return fileName(path).toLowerCase(Locale.ROOT);
  }
}
