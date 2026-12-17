/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;
import java.nio.file.attribute.PosixFilePermission;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Objects;
import java.util.Set;

/**
 * Hardened host directory preparation ({@code 0700} root, {@code 0711} container leaf) and stale
 * socket sweeping backing {@link CompanySocketMount}.
 */
final class CompanySocketDirs {

  private static final Set<PosixFilePermission> HOST_ROOT_MODE =
      Set.of(
          PosixFilePermission.OWNER_READ,
          PosixFilePermission.OWNER_WRITE,
          PosixFilePermission.OWNER_EXECUTE);

  private static final Set<PosixFilePermission> CONTAINER_LEAF_MODE =
      Set.of(
          PosixFilePermission.OWNER_READ,
          PosixFilePermission.OWNER_WRITE,
          PosixFilePermission.OWNER_EXECUTE,
          PosixFilePermission.GROUP_EXECUTE,
          PosixFilePermission.OTHERS_EXECUTE);

  private CompanySocketDirs() {}

  static void prepare(Path hostRoot, Path containerLeaf) throws IOException {
    Objects.requireNonNull(containerLeaf, "containerLeaf");
    if (hostRoot != null) {
      ensureDirectoryAtomic(hostRoot, HOST_ROOT_MODE);
    }
    ensureDirectoryAtomic(containerLeaf, CONTAINER_LEAF_MODE);
  }

  static int sweepStaleSockets(Path hostRoot) throws IOException {
    Objects.requireNonNull(hostRoot, "hostRoot");
    if (!Files.exists(hostRoot, LinkOption.NOFOLLOW_LINKS)
        || Files.isSymbolicLink(hostRoot)
        || !Files.isDirectory(hostRoot, LinkOption.NOFOLLOW_LINKS)) {
      return 0;
    }
    var removed = 0;
    try (var dirs = Files.list(hostRoot)) {
      for (var dir : dirs.toList()) {
        if (Files.isSymbolicLink(dir) || !Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS)) {
          continue;
        }
        try (var entries = Files.list(dir)) {
          for (var entry : entries.toList()) {
            if (entry.getFileName().toString().endsWith(".sock") && deleteIfStaleSocket(entry)) {
              removed++;
            }
          }
        } catch (NoSuchFileException vanished) {
          var unused = vanished;
        }
      }
    }
    return removed;
  }

  private static boolean deleteIfStaleSocket(Path entry) throws IOException {
    try {
      var attrs = Files.readAttributes(entry, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
      return !attrs.isSymbolicLink() && attrs.isOther() && Files.deleteIfExists(entry);
    } catch (NoSuchFileException vanished) {
      return false;
    }
  }

  private static void ensureDirectoryAtomic(Path dir, Set<PosixFilePermission> mode)
      throws IOException {
    if (Files.isSymbolicLink(dir)) {
      throw new IOException("Refusing symlink as company socket directory: " + dir);
    }
    if (!Files.exists(dir, LinkOption.NOFOLLOW_LINKS)) {
      var parent = dir.getParent();
      if (parent != null && !Files.exists(parent, LinkOption.NOFOLLOW_LINKS)) {
        Files.createDirectories(parent);
      }
      try {
        Files.createDirectory(dir, PosixFilePermissions.asFileAttribute(mode));
      } catch (FileAlreadyExistsException raced) {
        if (Files.isSymbolicLink(dir) || !Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS)) {
          throw new IOException("Company socket path is not a directory: " + dir, raced);
        }
      }
    } else if (!Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS)) {
      throw new IOException("Company socket path is not a directory: " + dir);
    }
    Files.setPosixFilePermissions(dir, mode);
  }
}
