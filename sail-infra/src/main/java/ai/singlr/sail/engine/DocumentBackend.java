/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Container-side filesystem and port inspection seam shared by portals, checkpoints and documents.
 */
public interface DocumentBackend {

  record ListeningPort(int port, String process) {}

  record WorkspaceFile(String relativePath, long sizeBytes, Instant modifiedAt) {}

  /**
   * Workspace file listing paired with uncommitted/untracked paths, optional total entry count, and
   * optional per-path status ({@code added}, {@code modified}, {@code deleted}).
   */
  record WorkspaceListing(
      List<WorkspaceFile> files,
      Set<String> changedPaths,
      Optional<Integer> changedCount,
      Map<String, String> changedStatuses) {
    public WorkspaceListing(List<WorkspaceFile> files, Set<String> changedPaths) {
      this(files, changedPaths, Optional.empty(), Map.of());
    }

    public WorkspaceListing(
        List<WorkspaceFile> files, Set<String> changedPaths, Optional<Integer> changedCount) {
      this(files, changedPaths, changedCount, Map.of());
    }
  }

  /** One file added, modified, or deleted since a checkpoint snapshot (Y1). */
  record SnapshotChange(String relativePath, String status, long sizeBytes, Instant modifiedAt) {}

  /** Bounded set of files changed since a checkpoint snapshot (Y1). */
  record SnapshotChanges(List<SnapshotChange> changes, boolean truncated) {}

  sealed interface FileRead {

    record Present(byte[] bytes) implements FileRead {}

    record Missing() implements FileRead {}

    record TooLarge(long sizeBytes) implements FileRead {}
  }

  /** Streaming workspace file result up to 50 MiB without buffering the payload into memory. */
  sealed interface FileStream {

    record Present(InputStream stream, long sizeBytes) implements FileStream, AutoCloseable {
      @Override
      public void close() throws IOException {
        stream.close();
      }
    }

    record Missing() implements FileStream {}

    record TooLarge(long sizeBytes) implements FileStream {}
  }

  List<ListeningPort> listListeningPorts(String containerName)
      throws IOException, InterruptedException, TimeoutException;

  List<WorkspaceFile> listWorkspaceFiles(String containerName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException;

  FileRead readCurrentFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException;

  /**
   * Opens a bounded raw byte stream to a regular workspace file without buffering large payloads in
   * memory. Backends that do not override this fall back to {@link #readCurrentFile}.
   */
  default FileStream openCurrentFile(String containerName, String relativePath, long maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    var limit = (int) Math.min(maxBytes, Integer.MAX_VALUE);
    return switch (readCurrentFile(containerName, relativePath, limit)) {
      case FileRead.Present(var bytes) ->
          new FileStream.Present(new ByteArrayInputStream(bytes), bytes.length);
      case FileRead.Missing ignored -> new FileStream.Missing();
      case FileRead.TooLarge(var size) -> new FileStream.TooLarge(size);
    };
  }

  FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException;

  FileRead readSnapshotFile(
      String containerName, String snapshotName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException;

  Optional<String> gitHead(String containerName);

  /**
   * Lists relative workspace paths with uncommitted or untracked git changes. Returns an empty set
   * when the workspace is not a git repo or cannot be inspected cheaply.
   */
  default Set<String> changedFiles(String containerName) {
    return Set.of();
  }

  /**
   * Lists workspace files together with their changed-path set and count in a single backend
   * round-trip where supported.
   */
  default WorkspaceListing listWorkspaceWithChanges(
      String containerName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException {
    return new WorkspaceListing(
        listWorkspaceFiles(containerName, maxDepth, maxFiles),
        changedFiles(containerName),
        changedFileCount(containerName));
  }

  /**
   * Lists workspace files that were added, modified, or deleted since {@code snapshotName} (Y1).
   * Returns empty when the snapshot is unavailable (for example, on {@code personal_mac} runners or
   * if the snapshot was removed out of band).
   */
  default Optional<SnapshotChanges> listChangesSinceSnapshot(
      String containerName, String snapshotName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException {
    return Optional.empty();
  }

  /**
   * Counts modified, staged, or untracked files in {@code containerName}'s workspace (N5). Returns
   * empty when the workspace is not a git repo or cannot be inspected cheaply.
   */
  default Optional<Integer> changedFileCount(String containerName) {
    return Optional.empty();
  }
}
