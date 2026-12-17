/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.nio.file.Path;
import java.util.Map;
import java.util.Optional;

/**
 * Worker-side computer lifecycle executor behind {@link RunnerWorker}, implemented for multi-node
 * Hetzner ZFS Incus pools ({@link CloudIncusComputerExecutor}) and Mac-as-a-Runner local workspace
 * directories ({@link PersonalMacComputerExecutor}).
 */
public interface RunnerComputerExecutor extends AutoCloseable {

  Map<String, Object> bringUp(
      String project,
      String workspace,
      String threadId,
      String title,
      boolean shared,
      Map<String, Object> options)
      throws Exception;

  Map<String, Object> start(String project, String workspace, String threadId) throws Exception;

  Map<String, Object> stop(String project, String workspace, String threadId) throws Exception;

  Map<String, Object> delete(String project, String workspace, String threadId) throws Exception;

  Map<String, Object> inspect(String project, String workspace) throws Exception;

  Map<String, Object> holdings(String project, String workspace, String threadId) throws Exception;

  Map<String, Object> rest(String project, String workspace, String threadId) throws Exception;

  Map<String, Object> retire(String project, String workspace, String threadId) throws Exception;

  /** Live count of running computers tracked by this worker, reported on hello and heartbeats. */
  int activeComputers();

  /** Local host directory for {@code (project, workspace)}, when backed by host directories. */
  default Optional<Path> workspaceDirectory(String project, String workspace) {
    return Optional.empty();
  }

  @Override
  default void close() {}
}
