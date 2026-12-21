/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.nio.file.Path;
import java.util.List;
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

  /** Materializes channel skills and optional {@code mcp.json} for a remote turn. */
  default Map<String, Object> prepareTurn(
      String project,
      String workspace,
      String threadId,
      String harness,
      Map<String, String> skills,
      String mcpJson)
      throws Exception {
    return Map.of("ok", true);
  }

  /** Seeds bounded per-person subscription auth files into a remote container (AUTH-2). */
  default Map<String, Object> seedAuth(
      String project, String workspace, String threadId, Map<?, ?> files) throws Exception {
    return Map.of("seeded", 0);
  }

  /** Captures fresher per-person subscription auth files from a remote container (AUTH-2). */
  default Map<String, Object> captureAuth(String project, String workspace, String threadId)
      throws Exception {
    return Map.of("files", Map.of());
  }

  /** Returns the materialized MCP config path inside the workspace/container, if any. */
  default String mcpConfigPath(String project, String workspace) {
    return null;
  }

  /** Lists all managed computers currently present on this worker (for control-plane lifecycle). */
  default Map<String, Object> list() throws Exception {
    return Map.of("computers", List.of());
  }

  /** Live count of running computers tracked by this worker, reported on hello and heartbeats. */
  int activeComputers();

  /** Local host directory for {@code (project, workspace)}, when backed by host directories. */
  default Optional<Path> workspaceDirectory(String project, String workspace) {
    return Optional.empty();
  }

  @Override
  default void close() {}
}
