/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.NameValidator;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;

/**
 * Containment-checked directory operations and {@code .sail-thread} ownership markers for {@link
 * PersonalMacComputerExecutor}.
 */
final class PersonalMacWorkspaceStore {

  static final String THREAD_MARKER = ".sail-thread";

  private PersonalMacWorkspaceStore() {}

  static Path ensureRoot(Path configuredRoot) throws IOException {
    rejectNonDirectoryOrSymlink(configuredRoot, "Workspace root");
    var parent = configuredRoot.getParent();
    if (parent != null && !Files.exists(parent, LinkOption.NOFOLLOW_LINKS)) {
      Files.createDirectories(parent);
    }
    PrivateDirectory.ensure(configuredRoot);
    return configuredRoot.toRealPath();
  }

  static Path validatedPath(Path root, String project, String workspace) throws IOException {
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);
    var projectDir = root.resolve(project).normalize();
    if (!projectDir.startsWith(root) || projectDir.equals(root)) {
      throw new SecurityException("Project path escapes work root.");
    }
    rejectNonDirectoryOrSymlink(projectDir, "Project directory");
    if (Files.exists(projectDir, LinkOption.NOFOLLOW_LINKS)) {
      verifyContained(projectDir, root);
    }
    var wsDir = projectDir.resolve(workspace).normalize();
    if (!wsDir.startsWith(projectDir) || wsDir.equals(projectDir)) {
      throw new SecurityException("Workspace path escapes project directory.");
    }
    rejectNonDirectoryOrSymlink(wsDir, "Workspace directory");
    return wsDir;
  }

  static void rejectNonDirectoryOrSymlink(Path path, String label) {
    if (Files.isSymbolicLink(path)) {
      throw new SecurityException("Refusing symlink " + label + ": " + path);
    }
    if (Files.exists(path, LinkOption.NOFOLLOW_LINKS)
        && !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
      throw new SecurityException(label + " must be a directory, not a file: " + path);
    }
  }

  static void ensurePrivateDirectory(Path dir, Path root) throws IOException {
    rejectNonDirectoryOrSymlink(dir, "Workspace directory");
    PrivateDirectory.ensure(dir);
    verifyContained(dir, root);
  }

  static Path verifyContained(Path path, Path root) throws IOException {
    rejectNonDirectoryOrSymlink(path, "Workspace directory");
    var real = path.toRealPath();
    if (!real.startsWith(root)) {
      throw new SecurityException("Resolved path escapes workspace root: " + path);
    }
    return real;
  }

  static void deleteTreeWithoutFollowingSymlinks(Path target) throws IOException {
    Files.walkFileTree(
        target,
        new SimpleFileVisitor<>() {
          @Override
          public FileVisitResult visitFile(Path file, BasicFileAttributes attrs)
              throws IOException {
            Files.deleteIfExists(file);
            return FileVisitResult.CONTINUE;
          }

          @Override
          public FileVisitResult postVisitDirectory(Path dir, IOException exc) throws IOException {
            if (exc != null) {
              throw exc;
            }
            Files.deleteIfExists(dir);
            return FileVisitResult.CONTINUE;
          }
        });
  }

  static void enforceOrWriteThreadMarker(Path wsDir, String threadId, boolean shared)
      throws IOException {
    if (shared || Strings.isBlank(threadId)) {
      return;
    }
    var marker = wsDir.resolve(THREAD_MARKER);
    if (Files.isSymbolicLink(marker)) {
      throw new SecurityException("Refusing symlink thread marker: " + marker);
    }
    if (Files.exists(marker, LinkOption.NOFOLLOW_LINKS)) {
      var recorded = Files.readString(marker, StandardCharsets.UTF_8).strip();
      if (!recorded.equals(threadId.strip())) {
        throw new IllegalStateException(
            "Workspace " + wsDir.getFileName() + " belongs to a different thread.");
      }
      return;
    }
    Files.writeString(marker, threadId.strip(), StandardCharsets.UTF_8);
  }

  static void verifyThreadMarker(Path wsDir, String threadId) throws IOException {
    var recorded = readThreadMarker(wsDir);
    if (Strings.isBlank(recorded)) {
      return;
    }
    if (Strings.isBlank(threadId) || !recorded.equals(threadId.strip())) {
      throw new IllegalStateException(
          "Workspace " + wsDir.getFileName() + " belongs to a different thread.");
    }
  }

  static String readThreadMarker(Path wsDir) {
    var marker = wsDir.resolve(THREAD_MARKER);
    if (Files.isSymbolicLink(marker) || !Files.isRegularFile(marker, LinkOption.NOFOLLOW_LINKS)) {
      return null;
    }
    try {
      return Files.readString(marker, StandardCharsets.UTF_8).strip();
    } catch (IOException ignored) {
      return null;
    }
  }
}
