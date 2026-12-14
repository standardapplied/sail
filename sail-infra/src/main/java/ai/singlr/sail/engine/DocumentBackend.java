/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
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

  List<ListeningPort> listListeningPorts(String containerName)
      throws IOException, InterruptedException, TimeoutException;

  List<WorkspaceFile> listWorkspaceFiles(String containerName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException;

  FileRead readCurrentFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException;

  FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException;

  FileRead readSnapshotFile(
      String containerName, String snapshotName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException;

  Optional<String> gitHead(String containerName);
}
