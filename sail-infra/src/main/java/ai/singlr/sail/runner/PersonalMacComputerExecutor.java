/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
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

  private final Path configuredRoot;
  private final Set<String> active = ConcurrentHashMap.newKeySet();
  private final Map<String, String> mcpPaths = new ConcurrentHashMap<>();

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
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    if (shared && !Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      throw new IllegalStateException("Workspace " + workspace + " of " + project + " is gone.");
    }
    var projectDir = wsDir.getParent();
    PersonalMacWorkspaceStore.ensurePrivateDirectory(projectDir, root);
    PersonalMacWorkspaceStore.ensurePrivateDirectory(wsDir, root);
    var realWs = PersonalMacWorkspaceStore.verifyContained(wsDir, root);
    PersonalMacWorkspaceStore.enforceOrWriteThreadMarker(realWs, threadId, shared);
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
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    if (Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      PersonalMacWorkspaceStore.verifyThreadMarker(
          PersonalMacWorkspaceStore.verifyContained(wsDir, root), threadId);
    }
    active.remove(key(project, workspace));
    return Map.of("stopped", true, "state", "stopped", "running", false);
  }

  @Override
  public Map<String, Object> delete(String project, String workspace, String threadId)
      throws Exception {
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    if (Files.exists(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      PersonalMacWorkspaceStore.verifyContained(wsDir.getParent(), root);
      var realWs = PersonalMacWorkspaceStore.verifyContained(wsDir, root);
      PersonalMacWorkspaceStore.verifyThreadMarker(realWs, threadId);
      if (realWs.equals(root)) {
        throw new SecurityException("Refusing to delete workspace root.");
      }
      PersonalMacWorkspaceStore.deleteTreeWithoutFollowingSymlinks(realWs);
    }
    active.remove(key(project, workspace));
    return Map.of("deleted", true);
  }

  @Override
  public Map<String, Object> inspect(String project, String workspace) throws Exception {
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    var exists = Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS);
    String markerThread = null;
    if (exists) {
      var real = PersonalMacWorkspaceStore.verifyContained(wsDir, root);
      markerThread = PersonalMacWorkspaceStore.readThreadMarker(real);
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
    if (Strings.isNotBlank(markerThread)) {
      out.put("thread_id", markerThread);
    }
    return out;
  }

  @Override
  public Map<String, Object> list() throws Exception {
    var computers = new ArrayList<Map<String, Object>>();
    if (!Files.isDirectory(configuredRoot, LinkOption.NOFOLLOW_LINKS)) {
      return Map.of("computers", computers);
    }
    var root = configuredRoot.toRealPath();
    try (var projects = Files.list(root)) {
      for (var projectDir : projects.sorted().toList()) {
        if (Files.isSymbolicLink(projectDir)
            || !Files.isDirectory(projectDir, LinkOption.NOFOLLOW_LINKS)) {
          continue;
        }
        var project = projectDir.getFileName().toString();
        try (var workspaces = Files.list(projectDir)) {
          for (var wsDir : workspaces.sorted().toList()) {
            if (Files.isSymbolicLink(wsDir)
                || !Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
              continue;
            }
            var workspace = wsDir.getFileName().toString();
            var entry = new LinkedHashMap<String, Object>();
            entry.put("project", project);
            entry.put("workspace", workspace);
            entry.put("running", active.contains(key(project, workspace)));
            var tid = PersonalMacWorkspaceStore.readThreadMarker(wsDir);
            if (Strings.isNotBlank(tid)) {
              entry.put("thread_id", tid);
            }
            computers.add(entry);
          }
        }
      }
    }
    return Map.of("computers", computers);
  }

  @Override
  public Map<String, Object> holdings(String project, String workspace, String threadId)
      throws Exception {
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    if (!Files.exists(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      return Map.of("repositories", List.of());
    }
    var real = PersonalMacWorkspaceStore.verifyContained(wsDir, root);
    PersonalMacWorkspaceStore.verifyThreadMarker(real, threadId);
    return RemoteGitHoldings.inspectDirectory(real);
  }

  @Override
  public Map<String, Object> rest(String project, String workspace, String threadId)
      throws Exception {
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    if (Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
      PersonalMacWorkspaceStore.verifyThreadMarker(
          PersonalMacWorkspaceStore.verifyContained(wsDir, root), threadId);
    }
    active.remove(key(project, workspace));
    return Map.of("stopped", true);
  }

  @Override
  public Map<String, Object> retire(String project, String workspace, String threadId)
      throws Exception {
    var held = holdings(project, workspace, threadId);
    if (held.get("unreadable") instanceof String reason) {
      active.remove(key(project, workspace));
      return Map.of("kept_why", "UNREAD", "kept_detail", reason);
    }
    if (RemoteGitHoldings.hasUnsavedWork(held)) {
      active.remove(key(project, workspace));
      return Map.of("kept_why", "UNSAVED", "kept_detail", "Workspace has unsaved repositories.");
    }
    delete(project, workspace, threadId);
    return Map.of();
  }

  @Override
  public Map<String, Object> prepareTurn(
      String project,
      String workspace,
      String threadId,
      String harness,
      Map<String, String> skills,
      String mcpJson)
      throws Exception {
    var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
    var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
    var realWs = PersonalMacWorkspaceStore.verifyContained(wsDir, root);
    PersonalMacWorkspaceStore.verifyThreadMarker(realWs, threadId);
    var sailDir = realWs.resolve(".sail");
    PersonalMacWorkspaceStore.ensurePrivateDirectory(sailDir, root);
    var skillsDir = sailDir.resolve("skills");
    PersonalMacWorkspaceStore.ensurePrivateDirectory(skillsDir, root);
    for (var entry : skills.entrySet()) {
      var slug = entry.getKey();
      if (slug == null
          || slug.isBlank()
          || ".".equals(slug)
          || "..".equals(slug)
          || !slug.matches("[A-Za-z0-9._-]+")) {
        continue;
      }
      var dir = skillsDir.resolve(slug);
      PersonalMacWorkspaceStore.ensurePrivateDirectory(dir, root);
      writePrivateAtomic(dir.resolve("SKILL.md"), entry.getValue());
    }
    var mcpFile = sailDir.resolve("mcp.json");
    if (Strings.isBlank(mcpJson)) {
      if (!Files.isSymbolicLink(mcpFile)) {
        Files.deleteIfExists(mcpFile);
      }
      mcpPaths.remove(key(project, workspace));
    } else {
      writePrivateAtomic(mcpFile, mcpJson);
      mcpPaths.put(key(project, workspace), mcpFile.toString());
    }
    return Map.of("ok", true);
  }

  private static void writePrivateAtomic(Path target, String content) throws IOException {
    if (Files.isSymbolicLink(target)) {
      throw new SecurityException("Refusing to write through symlink: " + target);
    }
    var tmp = Files.createTempFile(target.getParent(), ".sail-tmp-", ".tmp");
    try {
      try {
        Files.setPosixFilePermissions(
            tmp, java.nio.file.attribute.PosixFilePermissions.fromString("rw-------"));
      } catch (UnsupportedOperationException ignored) {
        var unused = ignored;
      }
      Files.writeString(tmp, content, StandardCharsets.UTF_8);
      Files.move(
          tmp,
          target,
          java.nio.file.StandardCopyOption.REPLACE_EXISTING,
          java.nio.file.StandardCopyOption.ATOMIC_MOVE);
    } finally {
      Files.deleteIfExists(tmp);
    }
  }

  @Override
  public String mcpConfigPath(String project, String workspace) {
    return mcpPaths.get(key(project, workspace));
  }

  @Override
  public int activeComputers() {
    return active.size();
  }

  @Override
  public Optional<Path> workspaceDirectory(String project, String workspace) {
    try {
      var root = PersonalMacWorkspaceStore.ensureRoot(configuredRoot);
      var wsDir = PersonalMacWorkspaceStore.validatedPath(root, project, workspace);
      if (Files.isDirectory(wsDir, LinkOption.NOFOLLOW_LINKS)) {
        return Optional.of(PersonalMacWorkspaceStore.verifyContained(wsDir, root));
      }
      return Optional.of(wsDir);
    } catch (IOException e) {
      throw new IllegalStateException(
          "Failed to resolve workspace directory: " + e.getMessage(), e);
    }
  }

  private static String key(String project, String workspace) {
    return project + "/" + workspace;
  }
}
