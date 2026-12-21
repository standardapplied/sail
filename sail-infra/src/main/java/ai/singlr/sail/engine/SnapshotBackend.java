/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.time.Duration;
import java.util.concurrent.TimeoutException;

/**
 * Container snapshot lifecycle seam implemented locally by {@link SnapshotManager} and across
 * remote {@code cloud_incus} runners by {@code CompositeSnapshotBackend}.
 */
public interface SnapshotBackend {

  void create(String containerName, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException;

  default void create(String containerName, String label)
      throws IOException, InterruptedException, TimeoutException {
    create(containerName, label, SnapshotManager.DEFAULT_TIMEOUT);
  }

  void restore(String containerName, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException;

  default void restore(String containerName, String label)
      throws IOException, InterruptedException, TimeoutException {
    restore(containerName, label, SnapshotManager.DEFAULT_TIMEOUT);
  }

  void delete(String containerName, String label, Duration timeout)
      throws IOException, InterruptedException, TimeoutException;

  default void delete(String containerName, String label)
      throws IOException, InterruptedException, TimeoutException {
    delete(containerName, label, SnapshotManager.DEFAULT_TIMEOUT);
  }
}
