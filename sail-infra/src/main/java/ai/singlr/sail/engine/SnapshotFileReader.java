/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.NoSuchFileException;
import java.nio.file.NotDirectoryException;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.regex.Pattern;

/**
 * Symlink-safe host-side reader for files inside Incus read-only container snapshots across both
 * ZFS ({@code .zfs/snapshot/snapshot-<name>}) and dir/btrfs ({@code
 * containers-snapshots/<container>/<name>}) storage pools.
 */
final class SnapshotFileReader {

  static final Path INCUS_STORAGE_POOLS = Path.of("/var/lib/incus/storage-pools");

  private static final Pattern SAFE_NAME = Pattern.compile("[A-Za-z0-9._-]{1,128}");

  @FunctionalInterface
  interface SnapshotRootResolver {
    Optional<Path> resolveWorkspaceRoot(String containerName, String snapshotName)
        throws IOException, InterruptedException, TimeoutException;
  }

  private final SnapshotRootResolver resolver;

  SnapshotFileReader(ShellExec shell, Path storagePoolsRoot) {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(storagePoolsRoot, "storagePoolsRoot");
    this.resolver =
        (containerName, snapshotName) ->
            resolveOnHost(shell, storagePoolsRoot, containerName, snapshotName);
  }

  SnapshotFileReader(SnapshotRootResolver resolver) {
    this.resolver = Objects.requireNonNull(resolver, "resolver");
  }

  DocumentBackend.FileRead read(
      String containerName, String snapshotName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    NameValidator.requireValidProjectName(containerName);
    requireSafeName(snapshotName, "Invalid checkpoint snapshot name.");
    var root = resolver.resolveWorkspaceRoot(containerName, snapshotName);
    if (root.isEmpty()) {
      return new DocumentBackend.FileRead.Missing();
    }
    return readConfinedFile(root.get(), relativePath, maxBytes);
  }

  Optional<WorkspaceTreeWalker.WalkResult> listFiles(
      String containerName, String snapshotName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException {
    NameValidator.requireValidProjectName(containerName);
    requireSafeName(snapshotName, "Invalid checkpoint snapshot name.");
    var root = resolver.resolveWorkspaceRoot(containerName, snapshotName);
    if (root.isEmpty()) {
      return Optional.empty();
    }
    return Optional.of(
        WorkspaceTreeWalker.walk(
            root.get(), maxDepth, maxFiles, WorkspaceTreeWalker.DEFAULT_MAX_LISTING_BYTES));
  }

  private static Optional<Path> resolveOnHost(
      ShellExec shell, Path storagePoolsRoot, String containerName, String snapshotName)
      throws IOException, InterruptedException, TimeoutException {
    var result =
        shell.exec(List.of("incus", "config", "device", "get", containerName, "root", "pool"));
    if (!result.ok()) {
      throw new IOException("Failed to resolve container storage pool: " + result.stderr().strip());
    }
    var pool = result.stdout().strip();
    if (pool.isEmpty()) {
      pool = "default";
    }
    if (!isSafeName(pool)) {
      throw new IOException("Invalid storage pool name: " + pool);
    }
    var poolDir = storagePoolsRoot.resolve(pool);
    var zfsRootfs =
        poolDir
            .resolve("containers")
            .resolve(containerName)
            .resolve(".zfs")
            .resolve("snapshot")
            .resolve("snapshot-" + snapshotName)
            .resolve("rootfs");
    var zfsWorkspace = resolveConfinedWorkspace(zfsRootfs);
    if (zfsWorkspace.isPresent()) {
      return zfsWorkspace;
    }
    var dirRootfs =
        poolDir
            .resolve("containers-snapshots")
            .resolve(containerName)
            .resolve(snapshotName)
            .resolve("rootfs");
    return resolveConfinedWorkspace(dirRootfs);
  }

  /**
   * Resolves {@code rootfs/home/dev/workspace} rejecting symlinks at any segment inside the
   * container rootfs so a malicious container cannot redirect host-side reads onto the host FS.
   */
  private static Optional<Path> resolveConfinedWorkspace(Path rootfs) throws IOException {
    if (!Files.isDirectory(rootfs, LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    var canonicalRootfs = rootfs.toRealPath();
    var current = canonicalRootfs;
    for (var seg : List.of("home", "dev", "workspace")) {
      current = current.resolve(seg);
      if (Files.isSymbolicLink(current) || !Files.isDirectory(current, LinkOption.NOFOLLOW_LINKS)) {
        return Optional.empty();
      }
    }
    var canonicalWorkspace = current.toRealPath();
    if (!canonicalWorkspace.startsWith(canonicalRootfs)) {
      return Optional.empty();
    }
    return Optional.of(canonicalWorkspace);
  }

  private static DocumentBackend.FileRead readConfinedFile(
      Path workspaceRoot, String relativePath, int maxBytes) throws IOException {
    var canonicalRoot = workspaceRoot.toRealPath();
    var segments = relativePath.split("/", -1);
    var current = canonicalRoot;
    for (var i = 0; i < segments.length; i++) {
      current = current.resolve(segments[i]);
      BasicFileAttributes attrs;
      try {
        attrs = Files.readAttributes(current, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
      } catch (NoSuchFileException | NotDirectoryException missing) {
        return new DocumentBackend.FileRead.Missing();
      }
      if (i < segments.length - 1) {
        if (attrs.isSymbolicLink()) {
          throw new IllegalArgumentException(
              "Document path must not traverse symlinks inside snapshot.");
        }
        if (!attrs.isDirectory()) {
          return new DocumentBackend.FileRead.Missing();
        }
      } else {
        if (attrs.isSymbolicLink() || !attrs.isRegularFile()) {
          throw new IllegalArgumentException(
              "Document path must refer to a regular file inside the workspace.");
        }
        if (attrs.size() > maxBytes) {
          return new DocumentBackend.FileRead.TooLarge(attrs.size());
        }
      }
    }
    var canonicalLeaf = current.toRealPath(LinkOption.NOFOLLOW_LINKS);
    if (!canonicalLeaf.startsWith(canonicalRoot)) {
      throw new IllegalArgumentException("Document path escapes snapshot workspace root.");
    }
    try (var stream = Files.newInputStream(current, LinkOption.NOFOLLOW_LINKS)) {
      var bytes = stream.readNBytes(maxBytes + 1);
      if (bytes.length > maxBytes) {
        return new DocumentBackend.FileRead.TooLarge(bytes.length);
      }
      return new DocumentBackend.FileRead.Present(bytes);
    }
  }

  private static void requireSafeName(String value, String message) {
    if (!isSafeName(value)) {
      throw new IllegalArgumentException(message);
    }
  }

  private static boolean isSafeName(String value) {
    return value != null
        && SAFE_NAME.matcher(value).matches()
        && !value.equals(".")
        && !value.equals("..");
  }
}
