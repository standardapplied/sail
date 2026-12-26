/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.SnapshotDiff;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Encodes {@link DocumentBackend} results into bounded runner RPC response payloads. */
final class RemoteDocsPayloads {

  private static final int MAX_CHANGED_PATHS_BYTES = 256 * 1024;
  private static final int MAX_SNAPSHOT_CHANGES_BYTES = 2 * 1024 * 1024;

  private RemoteDocsPayloads() {}

  static Map<String, Object> encodePorts(List<DocumentBackend.ListeningPort> discovered) {
    var ports =
        discovered.stream()
            .map(
                p -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("port", p.port());
                  m.put("process", p.process());
                  return (Map<String, Object>) m;
                })
            .toList();
    return Map.of("ports", ports);
  }

  static Map<String, Object> encodeListing(DocumentBackend.WorkspaceListing listing) {
    var presentPaths = HashSet.<String>newHashSet(listing.files().size());
    var out =
        listing.files().stream()
            .map(
                f -> {
                  presentPaths.add(f.relativePath());
                  var m = new LinkedHashMap<String, Object>();
                  m.put("path", f.relativePath());
                  m.put("size_bytes", f.sizeBytes());
                  m.put("modified_ms", f.modifiedAt().toEpochMilli());
                  return (Map<String, Object>) m;
                })
            .toList();
    var boundedChanged = new ArrayList<String>();
    var changedBytes = 0;
    for (var path : listing.changedPaths()) {
      if (!presentPaths.contains(path)) {
        continue;
      }
      var pathBytes = path.getBytes(StandardCharsets.UTF_8).length + 4;
      if (changedBytes + pathBytes > MAX_CHANGED_PATHS_BYTES) {
        break;
      }
      changedBytes += pathBytes;
      boundedChanged.add(path);
    }
    var boundedStatuses = new LinkedHashMap<String, String>();
    var statusBytes = 0;
    for (var entry : listing.changedStatuses().entrySet()) {
      var path = entry.getKey();
      var st = entry.getValue();
      if (!presentPaths.contains(path) && !SnapshotDiff.STATUS_DELETED.equals(st)) {
        continue;
      }
      var entryBytes = path.getBytes(StandardCharsets.UTF_8).length * 2 + 24;
      if (statusBytes + entryBytes > MAX_CHANGED_PATHS_BYTES) {
        break;
      }
      statusBytes += entryBytes;
      boundedStatuses.put(path, st);
    }
    var body = new LinkedHashMap<String, Object>();
    body.put("files", out);
    body.put("changed_files", boundedChanged);
    if (!boundedStatuses.isEmpty()) {
      body.put("changed_statuses", boundedStatuses);
    }
    listing.changedCount().ifPresent(count -> body.put("changed_count", count));
    return body;
  }

  static Map<String, Object> encodeSnapshotChanges(DocumentBackend.SnapshotChanges snapshot) {
    var changes = new ArrayList<Map<String, Object>>();
    var truncated = snapshot.truncated();
    var encodedBytes = 0;
    for (var c : snapshot.changes()) {
      // Worst-case JSON escape expansion for path plus fixed field overhead.
      var entryBytes = c.relativePath().getBytes(StandardCharsets.UTF_8).length * 2 + 96;
      if (encodedBytes + entryBytes > MAX_SNAPSHOT_CHANGES_BYTES) {
        truncated = true;
        break;
      }
      encodedBytes += entryBytes;
      var m = new LinkedHashMap<String, Object>();
      m.put("path", c.relativePath());
      m.put("status", c.status());
      m.put("size_bytes", c.sizeBytes());
      m.put("modified_ms", c.modifiedAt().toEpochMilli());
      changes.add(m);
    }
    var body = new LinkedHashMap<String, Object>();
    body.put("status", "ok");
    body.put("changes", List.copyOf(changes));
    body.put("truncated", truncated);
    return body;
  }

  static Map<String, Object> encodeRead(DocumentBackend.FileRead read) {
    return switch (read) {
      case DocumentBackend.FileRead.Present(var bytes) ->
          Map.of("status", "present", "b64", Base64.getEncoder().encodeToString(bytes));
      case DocumentBackend.FileRead.TooLarge(var size) ->
          Map.of("status", "too_large", "size_bytes", size);
      case DocumentBackend.FileRead.Missing ignored -> Map.of("status", "missing");
    };
  }
}
