/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Set;

/**
 * Symlink-safe, bounded workspace directory walker shared by host-side snapshot inspection ({@link
 * SnapshotFileReader}) and local runner workspace listing.
 */
public final class WorkspaceTreeWalker {

  public static final int DEFAULT_MAX_LISTING_BYTES = 1024 * 1024;
  static final Set<String> EXCLUDED_DIRS =
      Set.of(".git", ".sail", "node_modules", ".venv", "target", "build", "dist");

  /** Sorted workspace file inventory plus whether traversal hit a file-count or byte cap. */
  public record WalkResult(List<DocumentBackend.WorkspaceFile> files, boolean truncated) {}

  private WorkspaceTreeWalker() {}

  /** Convenience wrapper returning only the sorted file list from {@link #walk}. */
  public static List<DocumentBackend.WorkspaceFile> listFiles(
      Path root, int maxDepth, int maxFiles, int maxBytes) throws IOException {
    return walk(root, maxDepth, maxFiles, maxBytes).files();
  }

  /**
   * Walks regular files under {@code root} up to {@code maxDepth}, {@code maxFiles}, and {@code
   * maxBytes} (UTF-8 bytes) without following symlinks, pruning standard VCS/build/internal
   * directories, skipping unreadable or vanished entries, and returning entries sorted by relative
   * POSIX path with millisecond-precision mtimes.
   */
  public static WalkResult walk(Path root, int maxDepth, int maxFiles, int maxBytes)
      throws IOException {
    if (root == null || !Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS)) {
      return new WalkResult(List.of(), false);
    }
    var canonicalRoot = root.toRealPath();
    var out = new ArrayList<DocumentBackend.WorkspaceFile>();
    var totalPathBytes = new int[] {0};
    var truncated = new boolean[] {false};
    Files.walkFileTree(
        canonicalRoot,
        Set.of(),
        maxDepth,
        new SimpleFileVisitor<>() {
          @Override
          public FileVisitResult preVisitDirectory(Path dir, BasicFileAttributes attrs) {
            if (!dir.equals(canonicalRoot)) {
              var name = dir.getFileName().toString();
              if (EXCLUDED_DIRS.contains(name) || Files.isSymbolicLink(dir)) {
                return FileVisitResult.SKIP_SUBTREE;
              }
            }
            return FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) {
            if (attrs.isDirectory() && !Files.isSymbolicLink(file)) {
              var name = file.getFileName().toString();
              if (!EXCLUDED_DIRS.contains(name) && hasAnyEntry(file)) {
                truncated[0] = true;
              }
              return FileVisitResult.CONTINUE;
            }
            if (!Files.isSymbolicLink(file) && attrs.isRegularFile()) {
              var rel = canonicalRoot.relativize(file).toString().replace('\\', '/');
              if (!".sail-thread".equals(rel)) {
                var entryBytes = rel.getBytes(StandardCharsets.UTF_8).length + 32;
                if (out.size() >= maxFiles || totalPathBytes[0] + entryBytes > maxBytes) {
                  truncated[0] = true;
                  return FileVisitResult.TERMINATE;
                }
                totalPathBytes[0] += entryBytes;
                out.add(
                    new DocumentBackend.WorkspaceFile(
                        rel,
                        attrs.size(),
                        attrs.lastModifiedTime().toInstant().truncatedTo(ChronoUnit.MILLIS)));
              }
            }
            return FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult visitFileFailed(Path file, IOException exc) {
            return FileVisitResult.CONTINUE;
          }
        });
    out.sort(Comparator.comparing(DocumentBackend.WorkspaceFile::relativePath));
    return new WalkResult(List.copyOf(out), truncated[0]);
  }

  private static boolean hasAnyEntry(Path dir) {
    try (var entries = Files.list(dir)) {
      return entries.findFirst().isPresent();
    } catch (IOException ignored) {
      return true;
    }
  }
}
