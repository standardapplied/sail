/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.harness.Harness;
import java.io.IOException;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.time.Instant;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * Read-only host filesystem probe for persisted per-person subscription credentials under {@link
 * PersonAuthStore}. Never creates directories, rejects symlinks along every path segment, and
 * enforces {@link Path#toRealPath} containment inside the store root.
 */
final class PersonAuthProbe {

  /** Maximum directory depth scanned when inspecting a directory-valued harness login path. */
  private static final int CREDENTIAL_SCAN_DEPTH = 16;

  private PersonAuthProbe() {}

  /**
   * Returns the newest modification instant of non-empty regular credential file(s) under {@code
   * harness.primaryLoginPath()} for {@code personId}, or empty when absent/empty.
   */
  static Optional<Instant> modifiedAt(Path root, String personId, Harness harness)
      throws IOException {
    Objects.requireNonNull(harness, "harness");
    var safeId = PersonAuthStore.requireSafePersonId(personId);
    var primary = harness.primaryLoginPath();
    if (root == null || primary.isEmpty() || !Files.exists(root, LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    rejectSymlink(root);
    if (!Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS)) {
      throw new IOException("Person auth root is not a directory: " + root);
    }
    var rootReal = root.toRealPath();
    var personCandidate = rootReal.resolve(safeId);
    if (!Files.exists(personCandidate, LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    rejectSymlink(personCandidate);
    if (!Files.isDirectory(personCandidate, LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    var personReal = requireContained(rootReal, personCandidate);
    var target = resolveSafeRelative(personReal, primary.get());
    if (target == null || !Files.exists(target, LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    var attrs = Files.readAttributes(target, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
    if (attrs.isSymbolicLink()) {
      throw new IOException("Refusing symlink in person auth store: " + target);
    }
    if (attrs.isRegularFile()) {
      return attrs.size() > 0L
          ? Optional.of(attrs.lastModifiedTime().toInstant())
          : Optional.empty();
    }
    if (!attrs.isDirectory()) {
      return Optional.empty();
    }
    return newestRegularFileIn(target);
  }

  private static Path resolveSafeRelative(Path baseReal, String relativePath) throws IOException {
    var rel = Path.of(relativePath);
    if (rel.isAbsolute()) {
      throw new IOException("Login path must be relative: " + relativePath);
    }
    var current = baseReal;
    for (var part : rel) {
      var name = part.toString();
      if ("..".equals(name) || ".".equals(name) || name.isEmpty()) {
        throw new IOException("Invalid segment in login path: " + relativePath);
      }
      current = current.resolve(name);
      if (!Files.exists(current, LinkOption.NOFOLLOW_LINKS)) {
        return null;
      }
      rejectSymlink(current);
    }
    var resolved = current.toRealPath();
    if (!resolved.startsWith(baseReal) || resolved.equals(baseReal)) {
      throw new IOException("Login path escapes person auth directory: " + relativePath);
    }
    return resolved;
  }

  private static Optional<Instant> newestRegularFileIn(Path dir) throws IOException {
    var newest = new Instant[1];
    Files.walkFileTree(
        dir,
        Set.of(),
        CREDENTIAL_SCAN_DEPTH,
        new SimpleFileVisitor<>() {
          @Override
          public FileVisitResult preVisitDirectory(Path sub, BasicFileAttributes attrs) {
            return attrs.isSymbolicLink() ? FileVisitResult.SKIP_SUBTREE : FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) {
            if (!attrs.isSymbolicLink() && attrs.isRegularFile() && attrs.size() > 0L) {
              var mtime = attrs.lastModifiedTime().toInstant();
              if (newest[0] == null || mtime.isAfter(newest[0])) {
                newest[0] = mtime;
              }
            }
            return FileVisitResult.CONTINUE;
          }
        });
    return Optional.ofNullable(newest[0]);
  }

  private static void rejectSymlink(Path path) throws IOException {
    if (Files.isSymbolicLink(path)) {
      throw new IOException("Refusing symlink in person auth store: " + path);
    }
  }

  private static Path requireContained(Path rootReal, Path candidate) throws IOException {
    rejectSymlink(candidate);
    var real = candidate.toRealPath();
    if (!real.startsWith(rootReal) || real.equals(rootReal)) {
      throw new IOException("Person auth directory escapes store root: " + candidate);
    }
    return real;
  }
}
