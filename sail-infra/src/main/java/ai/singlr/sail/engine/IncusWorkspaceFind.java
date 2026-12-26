/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.List;

/** Bounded container-side {@code find} runner for workspace file inventory listings. */
final class IncusWorkspaceFind {

  /** Collected {@code find} output paired with whether reading stopped at a count or byte cap. */
  record FindOutput(String stdout, boolean truncated) {}

  private IncusWorkspaceFind() {}

  static FindOutput readOutput(
      ShellExec shell, String containerName, int maxDepth, int maxFiles, int maxBytes)
      throws IOException {
    var cmd =
        ContainerExec.asDevUser(
            containerName,
            List.of(
                "find",
                ContainerExec.DEV_WORKSPACE,
                "-maxdepth",
                Integer.toString(maxDepth),
                "(",
                "-name",
                ".git",
                "-o",
                "-name",
                ".sail",
                "-o",
                "-name",
                ".sail-thread",
                "-o",
                "-name",
                "node_modules",
                "-o",
                "-name",
                ".venv",
                "-o",
                "-name",
                "target",
                "-o",
                "-name",
                "build",
                "-o",
                "-name",
                "dist",
                ")",
                "-prune",
                "-o",
                "-type",
                "f",
                "-printf",
                "%P\\t%s\\t%T@\\n"));
    var collected = new StringBuilder();
    var lineCount = 0;
    var utf8Bytes = 0;
    var truncated = false;
    try (var reader =
        new BufferedReader(new InputStreamReader(shell.stream(cmd), StandardCharsets.UTF_8))) {
      String line;
      while ((line = reader.readLine()) != null) {
        var lineBytes = line.getBytes(StandardCharsets.UTF_8).length + 1;
        if (lineCount >= maxFiles || utf8Bytes + lineBytes > maxBytes) {
          truncated = true;
          break;
        }
        collected.append(line).append('\n');
        utf8Bytes += lineBytes;
        lineCount++;
      }
    }
    return new FindOutput(collected.toString(), truncated);
  }
}
