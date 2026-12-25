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
import java.util.Map;
import java.util.regex.Pattern;

/** Atomic {@code 0600}, symlink-refusing, mtime-guarded writer for {@link PersonAuthBundle}. */
final class PersonAuthBundleWriter {

  private static final Pattern SAFE_REL = Pattern.compile("[A-Za-z0-9._][A-Za-z0-9._/-]*");
  private static final Pattern EPOCH_TIME = Pattern.compile("[0-9]+(?:\\.[0-9]+)?");

  private PersonAuthBundleWriter() {}

  static long parseMtimeMillis(String raw) {
    if (raw == null || !EPOCH_TIME.matcher(raw).matches()) {
      return 0L;
    }
    try {
      var dot = raw.indexOf('.');
      if (dot < 0) {
        return Math.multiplyExact(Long.parseLong(raw), 1_000L);
      }
      var sec = Long.parseLong(raw.substring(0, dot));
      var frac = raw.substring(dot + 1);
      var padded = (frac + "000").substring(0, 3);
      return Math.addExact(Math.multiplyExact(sec, 1_000L), Long.parseLong(padded));
    } catch (NumberFormatException | ArithmeticException bad) {
      return 0L;
    }
  }

  static Instant parseBundleMtime(Map<?, ?> meta) {
    if (meta.containsKey("mtime_ms")) {
      var ms = exactIntegral(meta.get("mtime_ms"));
      return ms > 0 ? Instant.ofEpochMilli(ms) : null;
    }
    var sec = exactIntegral(meta.get("mtime"));
    if (sec <= 0) {
      return null;
    }
    try {
      return Instant.ofEpochMilli(Math.multiplyExact(sec, 1_000L));
    } catch (ArithmeticException overflow) {
      return null;
    }
  }

  private static long exactIntegral(Object raw) {
    if (raw instanceof Byte
        || raw instanceof Short
        || raw instanceof Integer
        || raw instanceof Long) {
      return ((Number) raw).longValue();
    }
    return 0L;
  }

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

  static boolean writeIfNewer(Path realRoot, String rel, byte[] bytes, Instant mtime)
      throws IOException {
    if (mtime == null || !mtime.isAfter(Instant.EPOCH)) {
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
      var existingMtime = Files.getLastModifiedTime(target).toInstant();
      if (!existingMtime.isBefore(mtime)) {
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
      Files.setLastModifiedTime(tmp, FileTime.from(mtime));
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
