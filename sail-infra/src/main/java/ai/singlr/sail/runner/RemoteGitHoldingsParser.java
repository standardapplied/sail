/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Parses git probe output and constructs digested repository maps for {@link RemoteGitHoldings}.
 */
final class RemoteGitHoldingsParser {

  private static final int MAX_SHOWN = 20;

  private RemoteGitHoldingsParser() {}

  static List<Map<String, Object>> parseProbeOutput(String stdout) {
    var repos = new ArrayList<Map<String, Object>>();
    if (Strings.isBlank(stdout)) {
      return repos;
    }
    String currentPath = null;
    var uncommitted = new ArrayList<String>();
    var untracked = new ArrayList<String>();
    var stashes = new ArrayList<String>();
    var unpushed = new ArrayList<String>();
    for (var line : stdout.split("\\R")) {
      if (line.startsWith("REPO\t")) {
        currentPath = line.substring(5).strip();
        uncommitted.clear();
        untracked.clear();
        stashes.clear();
        unpushed.clear();
      } else if ("ENDREPO".equals(line)) {
        if (Strings.isNotBlank(currentPath)) {
          repos.add(buildRepoMap(currentPath, uncommitted, untracked, stashes, unpushed));
        }
        currentPath = null;
      } else if (currentPath != null) {
        if (line.startsWith("UNCOMMITTED\t")) {
          uncommitted.add(line.substring(12));
        } else if (line.startsWith("UNTRACKED\t")) {
          untracked.add(line.substring(10));
        } else if (line.startsWith("STASH\t")) {
          stashes.add(line.substring(6));
        } else if (line.startsWith("UNPUSHED\t")) {
          unpushed.add(line.substring(9));
        }
      }
    }
    return repos;
  }

  /**
   * Parses NUL-delimited {@code git status --porcelain=v1 -uall -z} output so filenames containing
   * newlines or special characters cannot spoof status boundaries.
   */
  static void parsePorcelainZ(byte[] raw, List<String> uncommitted, List<String> untracked) {
    if (raw == null || raw.length == 0) {
      return;
    }
    var i = 0;
    while (i < raw.length) {
      var end = i;
      while (end < raw.length && raw[end] != 0) {
        end++;
      }
      var entry = new String(raw, i, end - i, StandardCharsets.UTF_8);
      i = end + 1;
      if (entry.length() < 4) {
        continue;
      }
      if (entry.startsWith("?? ")) {
        untracked.add(entry.substring(3));
      } else {
        uncommitted.add(entry);
        var x = entry.charAt(0);
        var y = entry.charAt(1);
        if (x == 'R' || x == 'C' || y == 'R' || y == 'C') {
          while (i < raw.length && raw[i] != 0) {
            i++;
          }
          i++;
        }
      }
    }
  }

  static Map<String, Object> buildRepoMap(
      String path,
      List<String> uncommitted,
      List<String> untracked,
      List<String> stashes,
      List<String> unpushed) {
    var map = new LinkedHashMap<String, Object>();
    map.put("path", path);
    map.put("missing", false);
    map.put("uncommitted", listedMap(uncommitted));
    map.put("untracked", listedMap(untracked));
    map.put("stashes", listedMap(stashes));
    map.put("unpushed", listedMap(unpushed));
    map.put("digest", digest(path, uncommitted, untracked, stashes, unpushed));
    return map;
  }

  private static Map<String, Object> listedMap(List<String> items) {
    var shown =
        items.size() <= MAX_SHOWN ? List.copyOf(items) : List.copyOf(items.subList(0, MAX_SHOWN));
    return Map.of("shown", shown, "count", (long) items.size());
  }

  private static String digest(
      String path,
      List<String> uncommitted,
      List<String> untracked,
      List<String> stashes,
      List<String> unpushed) {
    try {
      var md = MessageDigest.getInstance("SHA-256");
      md.update(path.getBytes(StandardCharsets.UTF_8));
      md.update((byte) 0);
      for (var list : List.of(uncommitted, untracked, stashes, unpushed)) {
        for (var item : list) {
          md.update(item.getBytes(StandardCharsets.UTF_8));
          md.update((byte) '\n');
        }
        md.update((byte) 0);
      }
      return HexFormat.of().formatHex(md.digest());
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }
}
