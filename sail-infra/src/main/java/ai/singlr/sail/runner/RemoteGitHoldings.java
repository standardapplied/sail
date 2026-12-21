/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Inspects unsaved git work (uncommitted changes, untracked files, stashes, and unpushed commits)
 * for remote {@code cloud_incus} containers and {@code personal_mac} workspace directories,
 * producing the exact JSON payload parsed by {@link RunnerRpc#parseHoldings}.
 */
final class RemoteGitHoldings {

  private static final Duration GIT_TIMEOUT = Duration.ofSeconds(15);
  private static final int MAX_GIT_OUTPUT_BYTES = 2 * 1024 * 1024;

  /**
   * Bounded POSIX shell script executed as {@code dev} inside a container to inspect every git
   * repository directly under {@code /home/dev/workspace} (or {@code /home/dev/workspace} itself).
   */
  private static final String CONTAINER_PROBE_SCRIPT =
      """
      set -eu
      ROOT=/home/dev/workspace
      [ -d "$ROOT" ] || exit 0
      probe() {
        rel="$1"
        dir="$2"
        printf 'REPO\\t%s\\n' "$rel"
        git -c core.fsmonitor=false -c core.pager=cat -C "$dir" --no-optional-locks status --porcelain=v1 -uall 2>/dev/null | while IFS= read -r line; do
          case "$line" in
            '?? '*) printf 'UNTRACKED\\t%s\\n' "${line#???}" ;;
            *) printf 'UNCOMMITTED\\t%s\\n' "$line" ;;
          esac
        done
        git -c core.fsmonitor=false -c core.pager=cat -C "$dir" stash list --format='%gd %s' 2>/dev/null | while IFS= read -r line; do
          [ -n "$line" ] && printf 'STASH\\t%s\\n' "$line"
        done
        git -c core.fsmonitor=false -c core.pager=cat -C "$dir" log --branches --not --remotes --oneline 2>/dev/null | while IFS= read -r line; do
          [ -n "$line" ] && printf 'UNPUSHED\\t%s\\n' "$line"
        done
        printf 'ENDREPO\\n'
      }
      if [ -d "$ROOT/.git" ] || [ -f "$ROOT/.git" ]; then
        probe "." "$ROOT"
      fi
      for sub in "$ROOT"/*; do
        [ -d "$sub" ] || continue
        if [ -d "$sub/.git" ] || [ -f "$sub/.git" ]; then
          probe "$(basename "$sub")" "$sub"
        fi
      done
      """;

  private RemoteGitHoldings() {}

  /**
   * Inspects git holdings inside an Incus container (starts briefly if stopped? Caller decides).
   */
  static Map<String, Object> inspectContainer(ShellExec shell, String instance) {
    try {
      var res =
          shell.exec(
              List.of(
                  "incus",
                  "exec",
                  instance,
                  "--user",
                  "1000",
                  "--group",
                  "1000",
                  "--env",
                  "HOME=/home/dev",
                  "--",
                  "sh",
                  "-c",
                  CONTAINER_PROBE_SCRIPT),
              null,
              GIT_TIMEOUT);
      if (!res.ok()) {
        return Map.of("unreadable", "Could not inspect git repositories: " + res.reason());
      }
      return Map.of("repositories", RemoteGitHoldingsParser.parseProbeOutput(res.stdout()));
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return Map.of("unreadable", "Interrupted while inspecting workspace holdings.");
    } catch (Exception e) {
      return Map.of(
          "unreadable",
          e.getMessage() == null ? "Failed to inspect workspace holdings." : e.getMessage());
    }
  }

  /** Inspects git holdings inside a local host directory ({@code personal_mac}). */
  static Map<String, Object> inspectDirectory(Path workspaceDir) {
    if (!Files.isDirectory(workspaceDir, LinkOption.NOFOLLOW_LINKS)) {
      return Map.of("repositories", List.of());
    }
    try {
      var repos = new ArrayList<Map<String, Object>>();
      if (isGitRepo(workspaceDir)) {
        repos.add(inspectLocalRepo(".", workspaceDir));
      }
      try (var entries = Files.list(workspaceDir)) {
        var children = entries.sorted().toList();
        for (var child : children) {
          if (!Files.isSymbolicLink(child)
              && Files.isDirectory(child, LinkOption.NOFOLLOW_LINKS)
              && isGitRepo(child)) {
            repos.add(inspectLocalRepo(child.getFileName().toString(), child));
          }
        }
      }
      return Map.of("repositories", repos);
    } catch (Exception e) {
      return Map.of(
          "unreadable",
          e.getMessage() == null ? "Failed to inspect workspace holdings." : e.getMessage());
    }
  }

  /** Returns whether any parsed repository entry holds unsaved work. */
  @SuppressWarnings("unchecked")
  static boolean hasUnsavedWork(Map<String, Object> holdingsPayload) {
    if (!(holdingsPayload.get("repositories") instanceof List<?> repos)) {
      return false;
    }
    for (var entry : repos) {
      if (!(entry instanceof Map<?, ?> map)) {
        continue;
      }
      if (Boolean.TRUE.equals(map.get("missing"))) {
        continue;
      }
      if (countOf(map.get("uncommitted")) > 0
          || countOf(map.get("untracked")) > 0
          || countOf(map.get("stashes")) > 0
          || countOf(map.get("unpushed")) > 0) {
        return true;
      }
    }
    return false;
  }

  private static long countOf(Object raw) {
    if (raw instanceof Map<?, ?> map && map.get("count") instanceof Number number) {
      return number.longValue();
    }
    return 0L;
  }

  private static boolean isGitRepo(Path dir) {
    var dotGit = dir.resolve(".git");
    return Files.exists(dotGit, LinkOption.NOFOLLOW_LINKS);
  }

  private static Map<String, Object> inspectLocalRepo(String relPath, Path repoDir)
      throws IOException, InterruptedException {
    var uncommitted = new ArrayList<String>();
    var untracked = new ArrayList<String>();
    var stashes = new ArrayList<String>();
    var unpushed = new ArrayList<String>();
    var statusRes =
        BoundedGit.run(
            repoDir,
            List.of("--no-optional-locks", "status", "--porcelain=v1", "-uall", "-z"),
            GIT_TIMEOUT,
            MAX_GIT_OUTPUT_BYTES);
    if (statusRes.timedOut()) {
      throw new IOException("git timed out inspecting " + repoDir);
    }
    if (statusRes.exitCode() == 0) {
      RemoteGitHoldingsParser.parsePorcelainZ(statusRes.bytes(), uncommitted, untracked);
    }
    for (var line : runGitLines(repoDir, List.of("stash", "list", "--format=%gd %s"))) {
      if (!line.isBlank()) {
        stashes.add(line);
      }
    }
    for (var line :
        runGitLines(repoDir, List.of("log", "--branches", "--not", "--remotes", "--oneline"))) {
      if (!line.isBlank()) {
        unpushed.add(line);
      }
    }
    return RemoteGitHoldingsParser.buildRepoMap(relPath, uncommitted, untracked, stashes, unpushed);
  }

  private static List<String> runGitLines(Path repoDir, List<String> args)
      throws IOException, InterruptedException {
    var res = BoundedGit.run(repoDir, args, GIT_TIMEOUT, MAX_GIT_OUTPUT_BYTES);
    if (res.timedOut()) {
      throw new IOException("git timed out inspecting " + repoDir);
    }
    if (res.exitCode() != 0 || res.bytes().length == 0) {
      return List.of();
    }
    var out = new String(res.bytes(), StandardCharsets.UTF_8);
    return out.isEmpty() ? List.of() : List.of(out.split("\\R"));
  }

  static List<Map<String, Object>> parseProbeOutput(String stdout) {
    return RemoteGitHoldingsParser.parseProbeOutput(stdout);
  }
}
