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
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.FileTime;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Instant;
import java.util.List;
import java.util.regex.Pattern;

/** Atomic {@code 0600}, symlink-refusing, mtime-guarded writer for {@link PersonAuthBundle}. */
final class PersonAuthBundleWriter {

  private static final Pattern SAFE_REL = Pattern.compile("[A-Za-z0-9._][A-Za-z0-9._/-]*");

  private PersonAuthBundleWriter() {}

  static boolean isAllowedRelativePath(String rel, List<String> prefixes) {
    if (rel == null
        || rel.isBlank()
        || rel.startsWith("/")
        || rel.contains("..")
        || !SAFE_REL.matcher(rel).matches()) {
      return false;
    }
    for (var prefix : prefixes) {
      if (rel.equals(prefix)) {
        return true;
      }
      if (!prefix.endsWith(".json") && rel.startsWith(prefix + "/")) {
        return true;
      }
    }
    return false;
  }

  static boolean writeIfNewer(Path realRoot, String rel, byte[] bytes, long mtimeSec)
      throws IOException {
    if (mtimeSec <= 0) {
      return false;
    }
    var target = realRoot.resolve(rel).normalize();
    if (!target.startsWith(realRoot) || target.equals(realRoot)) {
      return false;
    }
    var parent = target.getParent();
    if (parent != null && !parent.equals(realRoot)) {
      ensurePrivateSubdirs(realRoot, parent);
    }
    if (Files.isSymbolicLink(target)) {
      return false;
    }
    if (Files.exists(target, LinkOption.NOFOLLOW_LINKS)) {
      if (!Files.isRegularFile(target, LinkOption.NOFOLLOW_LINKS)) {
        return false;
      }
      var existingMtime = Files.getLastModifiedTime(target).toInstant().getEpochSecond();
      if (existingMtime >= mtimeSec) {
        return false;
      }
    }
    var tmp = Files.createTempFile(parent != null ? parent : realRoot, ".auth-", ".tmp");
    try {
      Files.write(tmp, bytes);
      try {
        Files.setPosixFilePermissions(tmp, PosixFilePermissions.fromString("rw-------"));
      } catch (UnsupportedOperationException ignored) {
        var unused = ignored;
      }
      if (mtimeSec > 0) {
        Files.setLastModifiedTime(tmp, FileTime.from(Instant.ofEpochSecond(mtimeSec)));
      }
      Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
      return true;
    } finally {
      Files.deleteIfExists(tmp);
    }
  }

  private static void ensurePrivateSubdirs(Path realRoot, Path dir) throws IOException {
    var rel = realRoot.relativize(dir);
    var cur = realRoot;
    for (var part : rel) {
      cur = cur.resolve(part);
      if (Files.isSymbolicLink(cur)) {
        throw new SecurityException("Refusing symlink inside auth directory: " + cur);
      }
      PrivateDirectory.ensure(cur);
    }
  }
}
