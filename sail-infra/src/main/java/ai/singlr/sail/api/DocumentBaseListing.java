/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.SnapshotDiff;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Function;

/**
 * Response assembly for {@code GET /v1/threads/{t}/documents?base=<checkpoint_id|HEAD>} (Y1/Z1),
 * reporting {@code changed_count} and {@code changed_count_exact: false} whenever scan or RPC byte
 * caps turn {@code changed_count} into a lower bound.
 */
final class DocumentBaseListing {

  private DocumentBaseListing() {}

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
                    new DocumentSearch.Entry(
                        new DocumentBackend.WorkspaceFile(
                            c.relativePath(), c.sizeBytes(), c.modifiedAt()),
                        true,
                        c.status()))
            .toList();
    var scanTruncated = snapshotChanges.truncated();
    var result = DocumentSearch.rankAndCap(entries, tokens, limit, scanTruncated);
    return baseBody(base, snapshotChanges.changes().size(), !scanTruncated, result, kindOf);
  }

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
    var byPath = new LinkedHashMap<String, DocumentSearch.Entry>();
    for (var file : scanFiles) {
      var path = file.relativePath();
      if (safeChanged.contains(path)) {
        var status = statuses.getOrDefault(path, SnapshotDiff.STATUS_MODIFIED);
        byPath.put(path, new DocumentSearch.Entry(file, true, status));
      }
    }
    for (var entry : statuses.entrySet()) {
      var path = entry.getKey();
      if (SnapshotDiff.STATUS_DELETED.equals(entry.getValue()) && !byPath.containsKey(path)) {
        byPath.put(
            path,
            new DocumentSearch.Entry(
                new DocumentBackend.WorkspaceFile(path, 0L, Instant.EPOCH),
                true,
                SnapshotDiff.STATUS_DELETED));
      }
    }
    var changedOnly = new ArrayList<>(byPath.values());
    changedOnly.sort(Comparator.comparing(e -> e.file().relativePath()));
    var reportedCount = listing.changedCount();
    var totalChanged = reportedCount.orElse(changedOnly.size());
    var countTruncated = totalChanged > changedOnly.size();
    var countExact = reportedCount.isPresent();
    var result =
        DocumentSearch.rankAndCap(
            changedOnly, tokens, limit, scanTruncated || countTruncated || !countExact);
    return baseBody("HEAD", totalChanged, countExact, result, kindOf);
  }

  private static Map<String, Object> baseBody(
      String base,
      int changedCount,
      boolean changedCountExact,
      DocumentSearch.Result result,
      Function<String, String> kindOf) {
    var body = new LinkedHashMap<String, Object>();
    body.put("base", base);
    body.put("changed_count", changedCount);
    if (!changedCountExact) {
      body.put("changed_count_exact", false);
    }
    body.put("documents", DocumentSearch.toMaps(result.entries(), kindOf));
    if (result.truncated()) {
      body.put("truncated", true);
    }
    return body;
  }
}
