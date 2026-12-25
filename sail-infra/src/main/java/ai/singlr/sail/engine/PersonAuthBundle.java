/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.PrivateDirectory;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Bounded, allowlisted JSON-serializable pack/unpack helper for syncing per-person subscription
 * auth ({@link PersonAuthStore}) ephemerally to and from remote {@code cloud_incus} runners
 * (AUTH-2). Enforces the exact same size, file-count, symlink-refusal, prefix-allowlist, and {@code
 * mtime} freshness invariants as {@link PersonAuthSync}.
 */
public final class PersonAuthBundle {

  public static final int MAX_FILE_BYTES = PersonAuthSync.MAX_FILE_BYTES;
  public static final int MAX_TOTAL_BYTES = PersonAuthSync.MAX_TOTAL_BYTES;
  public static final int MAX_FILES = PersonAuthSync.MAX_FILES;

  private PersonAuthBundle() {}

  /**
   * Packs every allowlisted regular file inside {@code root} (e.g. {@link
   * PersonAuthStore#personDir}) into {@code relPath -> {"b64": ..., "mtime": epochSeconds}}.
   */
  public static Map<String, Map<String, Object>> pack(Path root) throws IOException {
    var out = new LinkedHashMap<String, Map<String, Object>>();
    if (root == null
        || Files.isSymbolicLink(root)
        || !Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS)) {
      return out;
    }
    var realRoot = root.toRealPath();
    var totalBytes = new int[] {0};
    for (var prefix : PersonAuthStore.persistedPaths()) {
      var target = realRoot.resolve(prefix).normalize();
      if (!target.startsWith(realRoot)
          || Files.isSymbolicLink(target)
          || !Files.exists(target, LinkOption.NOFOLLOW_LINKS)) {
        continue;
      }
      if (Files.isRegularFile(target, LinkOption.NOFOLLOW_LINKS)) {
        addFile(realRoot, target, out, totalBytes);
      } else if (Files.isDirectory(target, LinkOption.NOFOLLOW_LINKS)) {
        try (var stream = Files.walk(target, 6)) {
          var files = stream.sorted().toList();
          for (var candidate : files) {
            if (Files.isSymbolicLink(candidate)
                || !Files.isRegularFile(candidate, LinkOption.NOFOLLOW_LINKS)) {
              continue;
            }
            addFile(realRoot, candidate, out, totalBytes);
          }
        }
      }
    }
    return out;
  }

  /**
   * Unpacks a validated bundle into {@code root}, writing each file atomically ({@code 0600}) only
   * when its {@code mtime} is strictly newer than any existing file on disk. Returns the number of
   * files updated.
   */
  public static int unpack(Path root, Map<?, ?> bundle) throws IOException {
    if (root == null || bundle == null || bundle.isEmpty()) {
      return 0;
    }
    PrivateDirectory.ensure(root);
    var realRoot = root.toRealPath();
    var allowedPrefixes = PersonAuthStore.persistedPaths();
    var maxEncodedLength = ((long) MAX_FILE_BYTES + 2) / 3 * 4 + 4;
    var totalBytes = 0;
    var count = 0;
    var updated = 0;
    for (var entry : bundle.entrySet()) {
      if (count >= MAX_FILES) {
        break;
      }
      if (!(entry.getKey() instanceof String rel)
          || !(entry.getValue() instanceof Map<?, ?> meta)) {
        continue;
      }
      if (!isAllowedRelativePath(rel, allowedPrefixes)) {
        continue;
      }
      if (!(meta.get("b64") instanceof String b64) || b64.length() > maxEncodedLength) {
        continue;
      }
      var mtime = PersonAuthBundleWriter.parseBundleMtime(meta);
      if (mtime == null) {
        continue;
      }
      byte[] bytes;
      try {
        bytes = Base64.getDecoder().decode(b64);
      } catch (IllegalArgumentException badBase64) {
        continue;
      }
      if (bytes.length > MAX_FILE_BYTES || totalBytes + bytes.length > MAX_TOTAL_BYTES) {
        continue;
      }
      count++;
      totalBytes += bytes.length;
      if (PersonAuthBundleWriter.writeIfNewer(realRoot, rel, bytes, mtime)) {
        updated++;
      }
    }
    return updated;
  }

  public static boolean isAllowedRelativePath(String rel, List<String> prefixes) {
    return PersonAuthBundleWriter.isAllowedRelativePath(rel, prefixes);
  }

  /**
   * Parses GNU {@code stat -c '%.3Y'} or {@code '%Y'} epoch timestamp output into epoch
   * milliseconds (0 on invalid input).
   */
  public static long parseMtimeMillis(String raw) {
    return PersonAuthBundleWriter.parseMtimeMillis(raw);
  }

  private static void addFile(
      Path realRoot, Path file, Map<String, Map<String, Object>> out, int[] totalBytes)
      throws IOException {
    if (out.size() >= MAX_FILES) {
      return;
    }
    var realFile = file.toRealPath();
    if (!realFile.startsWith(realRoot)) {
      return;
    }
    var size = Files.size(realFile);
    if (size <= 0 || size > MAX_FILE_BYTES || totalBytes[0] + size > MAX_TOTAL_BYTES) {
      return;
    }
    var rel = realRoot.relativize(realFile).toString().replace('\\', '/');
    if (!isAllowedRelativePath(rel, PersonAuthStore.persistedPaths())) {
      return;
    }
    var bytes = Files.readAllBytes(realFile);
    if (bytes.length > MAX_FILE_BYTES || totalBytes[0] + bytes.length > MAX_TOTAL_BYTES) {
      return;
    }
    totalBytes[0] += bytes.length;
    var mtime = Files.getLastModifiedTime(realFile).toInstant();
    out.put(
        rel,
        Map.of(
            "b64",
            Base64.getEncoder().encodeToString(bytes),
            "mtime",
            mtime.getEpochSecond(),
            "mtime_ms",
            mtime.toEpochMilli()));
  }
}
