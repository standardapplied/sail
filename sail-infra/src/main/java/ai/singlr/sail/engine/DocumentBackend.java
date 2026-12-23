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
import java.util.Optional;
import java.util.concurrent.TimeoutException;

/**
 * Container-side filesystem and port inspection seam shared by portals, checkpoints and documents.
 */
public interface DocumentBackend {

  record ListeningPort(int port, String process) {}

  record WorkspaceFile(String relativePath, long sizeBytes, Instant modifiedAt) {}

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
   * Counts modified, staged, or untracked files in {@code containerName}'s workspace (N5). Returns
   * empty when the workspace is not a git repo or cannot be inspected cheaply.
   */
  default Optional<Integer> changedFileCount(String containerName) {
    return Optional.empty();
  }
}
