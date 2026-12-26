/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.GitPorcelainParser;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.Set;

/** Local host filesystem and {@code git -C} document reads for {@code personal_mac} runners. */
final class LocalWorkspaceFiles {

  private static final Duration GIT_TIMEOUT = Duration.ofSeconds(15);
  private static final int MAX_HEAD_BYTES = 1024;
  private static final int MAX_LISTING_BYTES = 1024 * 1024;
  private static final Set<String> EXCLUDED_DIRS =
      Set.of(".git", ".sail", "node_modules", ".venv", "target", "build", "dist");

  private LocalWorkspaceFiles() {}

  static List<DocumentBackend.WorkspaceFile> list(
      RunnerComputerExecutor computers,
      String project,
      String workspace,
      int maxDepth,
      int maxFiles)
      throws IOException {
    var rootOpt = computers.workspaceDirectory(project, workspace);
    if (rootOpt.isEmpty() || !Files.isDirectory(rootOpt.get(), LinkOption.NOFOLLOW_LINKS)) {
      return List.of();
    }
    var root = rootOpt.get().toRealPath();
    var out = new ArrayList<DocumentBackend.WorkspaceFile>();
    var totalPathBytes = new int[] {0};
    Files.walkFileTree(
        root,
        Set.of(),
        maxDepth,
        new SimpleFileVisitor<>() {
          @Override
          public FileVisitResult preVisitDirectory(Path dir, BasicFileAttributes attrs) {
            if (!dir.equals(root)) {
              var name = dir.getFileName().toString();
              if (EXCLUDED_DIRS.contains(name) || Files.isSymbolicLink(dir)) {
                return FileVisitResult.SKIP_SUBTREE;
              }
            }
            return FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) {
            if (out.size() >= maxFiles || totalPathBytes[0] >= MAX_LISTING_BYTES) {
              return FileVisitResult.TERMINATE;
            }
            if (!Files.isSymbolicLink(file) && attrs.isRegularFile()) {
              var rel = root.relativize(file).toString().replace('\\', '/');
              if (!".sail-thread".equals(rel)) {
                totalPathBytes[0] += rel.length() + 32;
                out.add(
                    new DocumentBackend.WorkspaceFile(
                        rel, attrs.size(), attrs.lastModifiedTime().toInstant()));
              }
            }
            return FileVisitResult.CONTINUE;
          }
        });
    return out;
  }

  static DocumentBackend.FileRead readCurrent(
      RunnerComputerExecutor computers,
      String project,
      String workspace,
      String relativePath,
      int maxBytes)
      throws IOException {
    if (isHiddenInternalPath(relativePath)) {
      return new DocumentBackend.FileRead.Missing();
    }
    var rootOpt = computers.workspaceDirectory(project, workspace);
    if (rootOpt.isEmpty() || !Files.isDirectory(rootOpt.get(), LinkOption.NOFOLLOW_LINKS)) {
      return new DocumentBackend.FileRead.Missing();
    }
    var root = rootOpt.get().toRealPath();
    var target = root.resolve(relativePath).normalize();
    if (!target.startsWith(root)
        || Files.isSymbolicLink(target)
        || !Files.isRegularFile(target, LinkOption.NOFOLLOW_LINKS)) {
      return new DocumentBackend.FileRead.Missing();
    }
    var real = target.toRealPath();
    if (!real.startsWith(root)) {
      return new DocumentBackend.FileRead.Missing();
    }
    var size = Files.size(real);
    if (size > maxBytes) {
      return new DocumentBackend.FileRead.TooLarge(size);
    }
    return new DocumentBackend.FileRead.Present(Files.readAllBytes(real));
  }

  static DocumentBackend.FileRead readGitHead(
      RunnerComputerExecutor computers,
      String project,
      String workspace,
      String relativePath,
      int maxBytes)
      throws IOException, InterruptedException {
    if (isHiddenInternalPath(relativePath)) {
      return new DocumentBackend.FileRead.Missing();
    }
    var rootOpt = computers.workspaceDirectory(project, workspace);
    if (rootOpt.isEmpty() || !Files.isDirectory(rootOpt.get(), LinkOption.NOFOLLOW_LINKS)) {
      return new DocumentBackend.FileRead.Missing();
    }
    var res =
        BoundedGit.run(
            rootOpt.get(), List.of("show", "HEAD:" + relativePath), GIT_TIMEOUT, maxBytes);
    if (res.truncated()) {
      return new DocumentBackend.FileRead.TooLarge((long) maxBytes + 1L);
    }
    if (!res.ok()) {
      return new DocumentBackend.FileRead.Missing();
    }
    return new DocumentBackend.FileRead.Present(res.bytes());
  }

  static Set<String> changedFiles(
      RunnerComputerExecutor computers, String project, String workspace) {
    return gitStatus(computers, project, workspace)
        .map(GitPorcelainParser.Status::changedPaths)
        .orElse(Set.of());
  }

  static Optional<GitPorcelainParser.Status> gitStatus(
      RunnerComputerExecutor computers, String project, String workspace) {
    var rootOpt = computers.workspaceDirectory(project, workspace);
    if (rootOpt.isEmpty() || !Files.isDirectory(rootOpt.get(), LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    try {
      var res =
          BoundedGit.run(
              rootOpt.get(),
              List.of("status", "--porcelain=v1", "--untracked-files=all", "-z"),
              GIT_TIMEOUT,
              MAX_LISTING_BYTES);
      if (res.ok() && !res.truncated()) {
        return Optional.of(GitPorcelainParser.parseStatus(res.bytes()));
      }
    } catch (Exception ignored) {
      if (ignored instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
    }
    return Optional.empty();
  }

  static Optional<String> gitHead(
      RunnerComputerExecutor computers, String project, String workspace) {
    var rootOpt = computers.workspaceDirectory(project, workspace);
    if (rootOpt.isEmpty() || !Files.isDirectory(rootOpt.get(), LinkOption.NOFOLLOW_LINKS)) {
      return Optional.empty();
    }
    try {
      var res =
          BoundedGit.run(rootOpt.get(), List.of("rev-parse", "HEAD"), GIT_TIMEOUT, MAX_HEAD_BYTES);
      if (res.ok()) {
        var out = new String(res.bytes(), StandardCharsets.UTF_8).strip();
        if (!out.isBlank()) {
          return Optional.of(out);
        }
      }
    } catch (Exception ignored) {
      if (ignored instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
    }
    return Optional.empty();
  }

  private static boolean isHiddenInternalPath(String relativePath) {
    if (relativePath == null || relativePath.isBlank()) {
      return true;
    }
    for (var segment : relativePath.split("/")) {
      if (".git".equals(segment) || ".sail".equals(segment) || ".sail-thread".equals(segment)) {
        return true;
      }
    }
    return false;
  }
}
