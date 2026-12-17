/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.traces;

import ai.singlr.sail.common.PrivateDirectory;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.regex.Pattern;

/**
 * Filesystem containment, {@code 0700} ownership, and symlink guards for {@link ColdTraceStore}.
 */
final class TracePaths {

  private static final Pattern SAFE_TRACE_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9._-]{0,127}");
  private static final Pattern SAFE_FILE_PATH =
      Pattern.compile("^\\d{4}-\\d{2}/run_[A-Za-z0-9][A-Za-z0-9._-]{0,127}\\.jsonl\\.gz$");

  private TracePaths() {}

  static String requireSafeTraceId(String traceId) {
    if (traceId == null || !SAFE_TRACE_ID.matcher(traceId).matches() || traceId.contains("..")) {
      throw new IllegalArgumentException(
          "Unsafe traceId '" + traceId + "': must match [A-Za-z0-9][A-Za-z0-9._-]{0,127}");
    }
    return traceId;
  }

  static Path ensureRoot(Path requested) {
    try {
      var parent = requested.getParent();
      if (parent != null) {
        Files.createDirectories(parent);
      }
      PrivateDirectory.ensure(requested);
      return requested.toRealPath();
    } catch (IOException e) {
      throw new UncheckedIOException("Failed to prepare traces directory " + requested, e);
    }
  }

  static Path resolveFile(Path tracesRoot, String relativePath) {
    if (relativePath == null
        || relativePath.contains("..")
        || !SAFE_FILE_PATH.matcher(relativePath).matches()) {
      throw new IllegalArgumentException("Unsafe trace file_path: " + relativePath);
    }
    var resolved = tracesRoot.resolve(relativePath).normalize();
    var monthDir = resolved.getParent();
    if (!resolved.startsWith(tracesRoot)
        || monthDir == null
        || !monthDir.getParent().equals(tracesRoot)) {
      throw new IllegalArgumentException("Trace file escapes tracesDir: " + relativePath);
    }
    requireContained(tracesRoot, monthDir);
    requireContained(tracesRoot, resolved);
    return resolved;
  }

  private static void requireContained(Path tracesRoot, Path path) {
    if (Files.isSymbolicLink(path)) {
      throw new IllegalArgumentException("Refusing symbolic link in tracesDir: " + path);
    }
    if (Files.exists(path)) {
      try {
        if (!path.toRealPath().startsWith(tracesRoot)) {
          throw new IllegalArgumentException("Resolved path escapes tracesDir: " + path);
        }
      } catch (IOException e) {
        throw new UncheckedIOException("Failed to resolve trace path " + path, e);
      }
    }
  }
}
