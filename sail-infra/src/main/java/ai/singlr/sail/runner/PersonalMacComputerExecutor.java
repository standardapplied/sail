/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.engine.NameValidator;
import java.io.IOException;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Worker-side {@link RunnerComputerExecutor} for {@code personal_mac} runners. Maps each {@code
 * <project>/<workspace>} strictly inside a validated {@code --work-root} directory with {@code
 * 0700} permissions via {@link PrivateDirectory}, {@link Path#toRealPath} containment checks,
 * regular-file rejection, and symlink-escape refusal.
 */
public final class PersonalMacComputerExecutor implements RunnerComputerExecutor {

  static final String UNSUPPORTED_HOLDINGS =
      "Remote git holdings inspection is not yet supported on this runner";

  private final Path configuredRoot;
  private final Set<String> active = ConcurrentHashMap.newKeySet();

  public PersonalMacComputerExecutor(Path workRoot) {
    this.configuredRoot = Objects.requireNonNull(workRoot, "workRoot").toAbsolutePath().normalize();
  }

  public static Path defaultWorkRoot() {
    return Path.of(System.getProperty("user.home", "."), "sail-workspaces");
  }

  @Override
  public Map<String, Object> bringUp(
      String project,
      String workspace,
      String threadId,
      String title,
      boolean shared,
      Map<String, Object> options)
      throws Exception {
    var root = ensureRoot();
    var wsDir = validatedPath(root, project, workspace);
    if (shared && !Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      throw new IllegalStateException("Workspace " + workspace + " of " + project + " is gone.");
    }
    var projectDir = wsDir.getParent();
    ensurePrivateDirectory(projectDir, root);
    ensurePrivateDirectory(wsDir, root);
    var realWs = verifyContained(wsDir, root);
    active.add(key(project, workspace));
    return Map.of(
        "state",
        "running",
        "running",
        true,
        "path",
        realWs.toString(),
        "template_version",
        "local");
  }

  @Override
  public Map<String, Object> start(String project, String workspace, String threadId)
      throws Exception {
    return bringUp(project, workspace, threadId, "", false, Map.of());
  }

  @Override
  public Map<String, Object> stop(String project, String workspace, String threadId)
      throws Exception {
    var root = ensureRoot();
    validatedPath(root, project, workspace);
    active.remove(key(project, workspace));
    return Map.of("stopped", true, "state", "stopped", "running", false);
  }

  @Override
  public Map<String, Object> delete(String project, String workspace, String threadId)
      throws Exception {
    var root = ensureRoot();
    var wsDir = validatedPath(root, project, workspace);
    active.remove(key(project, workspace));
    if (Files.exists(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      verifyContained(wsDir.getParent(), root);
      var realWs = verifyContained(wsDir, root);
      if (realWs.equals(root)) {
        throw new SecurityException("Refusing to delete workspace root.");
      }
      deleteTreeWithoutFollowingSymlinks(realWs);
    }
    return Map.of("deleted", true);
  }

  @Override
  public Map<String, Object> inspect(String project, String workspace) throws Exception {
    var root = ensureRoot();
    var wsDir = validatedPath(root, project, workspace);
    var exists = Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS);
    if (exists) {
      verifyContained(wsDir, root);
    }
    var running = exists && active.contains(key(project, workspace));
    if (!exists) {
      active.remove(key(project, workspace));
    }
    var out = new LinkedHashMap<String, Object>();
    out.put("exists", exists);
    out.put("running", running);
    out.put("state", running ? "running" : (exists ? "stopped" : "absent"));
    out.put("path", wsDir.toString());
    return out;
  }

  @Override
  public Map<String, Object> holdings(String project, String workspace, String threadId)
      throws Exception {
    var root = ensureRoot();
    var wsDir = validatedPath(root, project, workspace);
    if (Files.exists(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      verifyContained(wsDir, root);
    }
    return Map.of("unreadable", UNSUPPORTED_HOLDINGS);
  }

  @Override
  public Map<String, Object> rest(String project, String workspace, String threadId)
      throws Exception {
    var root = ensureRoot();
    validatedPath(root, project, workspace);
    active.remove(key(project, workspace));
    return Map.of("stopped", true);
  }

  @Override
  public Map<String, Object> retire(String project, String workspace, String threadId)
      throws Exception {
    var held = holdings(project, workspace, threadId);
    active.remove(key(project, workspace));
    if (held.get("unreadable") instanceof String reason) {
      return Map.of("kept_why", "UNREAD", "kept_detail", reason);
    }
    delete(project, workspace, threadId);
    return Map.of();
  }

  @Override
  public int activeComputers() {
    return active.size();
  }

  @Override
  public Optional<Path> workspaceDirectory(String project, String workspace) {
    try {
      var root = ensureRoot();
      var wsDir = validatedPath(root, project, workspace);
      if (Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
        return Optional.of(verifyContained(wsDir, root));
      }
      return Optional.of(wsDir);
    } catch (IOException e) {
      throw new IllegalStateException(
          "Failed to resolve workspace directory: " + e.getMessage(), e);
    }
  }

  private Path ensureRoot() throws IOException {
    rejectNonDirectoryOrSymlink(configuredRoot, "Workspace root");
    var parent = configuredRoot.getParent();
    if (parent != null && !Files.exists(parent, LinkOption.NOFOLLOW_LINKS)) {
      Files.createDirectories(parent);
    }
    PrivateDirectory.ensure(configuredRoot);
    return configuredRoot.toRealPath();
  }

  private Path validatedPath(Path root, String project, String workspace) throws IOException {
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

  private static void rejectNonDirectoryOrSymlink(Path path, String label) {
    if (Files.isSymbolicLink(path)) {
      throw new SecurityException("Refusing symlink " + label + ": " + path);
    }
    if (Files.exists(path, LinkOption.NOFOLLOW_LINKS)
        && !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
      throw new SecurityException(label + " must be a directory, not a file: " + path);
    }
  }

  private static void ensurePrivateDirectory(Path dir, Path root) throws IOException {
    rejectNonDirectoryOrSymlink(dir, "Workspace directory");
    PrivateDirectory.ensure(dir);
    verifyContained(dir, root);
  }

  private static Path verifyContained(Path path, Path root) throws IOException {
    rejectNonDirectoryOrSymlink(path, "Workspace directory");
    var real = path.toRealPath();
    if (!real.startsWith(root)) {
      throw new SecurityException("Resolved path escapes workspace root: " + path);
    }
    return real;
  }

  private static void deleteTreeWithoutFollowingSymlinks(Path target) throws IOException {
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

  private static String key(String project, String workspace) {
    return project + "/" + workspace;
  }
}
