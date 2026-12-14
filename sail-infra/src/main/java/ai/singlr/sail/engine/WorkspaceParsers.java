/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.PortalPorts;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.TreeMap;

/** Pure parsers for container-side {@code ss -ltnpH}, {@code find}, and {@code git ls-tree}. */
public final class WorkspaceParsers {

  record GitTreeEntry(String mode, String type, String oid, String path) {}

  private WorkspaceParsers() {}

  /** Parses {@code ss -ltnpH} output into sorted, deduplicated allowed portal ports. */
  public static List<DocumentBackend.ListeningPort> parseListeningPorts(String stdout) {
    if (Strings.isBlank(stdout)) {
      return List.of();
    }
    Map<Integer, String> found = new TreeMap<>();
    for (var rawLine : stdout.split("\n")) {
      var line = rawLine.strip();
      if (line.isEmpty()) {
        continue;
      }
      var tokens = line.split("\\s+");
      if (tokens.length < 4) {
        continue;
      }
      var port = parsePortFromAddress(tokens[3]);
      if (port < 0 || !PortalPorts.isAutoDetected(port)) {
        continue;
      }
      var process = parseProcessName(line);
      found.merge(port, process == null ? "" : process, (a, b) -> a.isEmpty() ? b : a);
    }
    return found.entrySet().stream()
        .map(
            entry ->
                new DocumentBackend.ListeningPort(
                    entry.getKey(), entry.getValue().isEmpty() ? null : entry.getValue()))
        .toList();
  }

  /**
   * Parses tab-delimited {@code find -printf '%P\t%s\t%T@\n'} output sorted by relative path,
   * preserving leading and trailing spaces in filenames by stripping only line-ending characters.
   */
  public static List<DocumentBackend.WorkspaceFile> parseWorkspaceFiles(
      String stdout, int maxFiles) {
    if (stdout == null || stdout.isEmpty()) {
      return List.of();
    }
    var files = new ArrayList<DocumentBackend.WorkspaceFile>();
    for (var rawLine : stdout.split("\n")) {
      var line = stripLineEnding(rawLine);
      if (line.isEmpty()) {
        continue;
      }
      var parts = line.split("\t", -1);
      if (parts.length < 3 || parts[0].isEmpty()) {
        continue;
      }
      var size = parseLongOrDefault(parts[1].strip(), -1L);
      if (size < 0) {
        continue;
      }
      files.add(
          new DocumentBackend.WorkspaceFile(parts[0], size, parseEpochSeconds(parts[2].strip())));
    }
    files.sort(Comparator.comparing(DocumentBackend.WorkspaceFile::relativePath));
    return files.size() > maxFiles ? List.copyOf(files.subList(0, maxFiles)) : List.copyOf(files);
  }

  /** Parses the first {@code git ls-tree} entry matching {@code expectedPath}. */
  static Optional<GitTreeEntry> parseGitLsTree(String stdout, String expectedPath) {
    if (Strings.isBlank(stdout)) {
      return Optional.empty();
    }
    var firstLine = stripLineEnding(stdout.split("\n", 2)[0]);
    var tab = firstLine.indexOf('\t');
    if (tab <= 0 || tab == firstLine.length() - 1) {
      return Optional.empty();
    }
    var path = firstLine.substring(tab + 1);
    if (!path.equals(expectedPath)) {
      return Optional.empty();
    }
    var meta = firstLine.substring(0, tab).split("\\s+");
    if (meta.length != 3 || !isHexOid(meta[2])) {
      return Optional.empty();
    }
    return Optional.of(new GitTreeEntry(meta[0], meta[1], meta[2], path));
  }

  static long parseLongOrDefault(String raw, long fallback) {
    try {
      return Long.parseLong(raw);
    } catch (NumberFormatException e) {
      return fallback;
    }
  }

  private static String stripLineEnding(String raw) {
    var end = raw.length();
    while (end > 0 && (raw.charAt(end - 1) == '\r' || raw.charAt(end - 1) == '\n')) {
      end--;
    }
    return raw.substring(0, end);
  }

  private static boolean isHexOid(String oid) {
    if (oid.length() < 40 || oid.length() > 64) {
      return false;
    }
    for (var i = 0; i < oid.length(); i++) {
      var ch = oid.charAt(i);
      var hex = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f');
      if (!hex) {
        return false;
      }
    }
    return true;
  }

  private static int parsePortFromAddress(String address) {
    var colon = address.lastIndexOf(':');
    if (colon < 0 || colon == address.length() - 1) {
      return -1;
    }
    try {
      return Integer.parseInt(address.substring(colon + 1));
    } catch (NumberFormatException e) {
      return -1;
    }
  }

  private static String parseProcessName(String line) {
    var marker = "users:((\"";
    var start = line.indexOf(marker);
    if (start < 0) {
      return null;
    }
    var nameStart = start + marker.length();
    var end = line.indexOf('"', nameStart);
    if (end <= nameStart) {
      return null;
    }
    return line.substring(nameStart, end);
  }

  private static Instant parseEpochSeconds(String raw) {
    try {
      var dot = raw.indexOf('.');
      var seconds = Long.parseLong(dot >= 0 ? raw.substring(0, dot) : raw);
      return Instant.ofEpochSecond(seconds);
    } catch (NumberFormatException e) {
      return Instant.EPOCH;
    }
  }
}
