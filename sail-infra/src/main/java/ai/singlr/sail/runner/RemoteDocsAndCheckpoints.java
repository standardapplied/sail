/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.GitPorcelainParser;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.store.RunnerStore;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * Worker-side handler for {@code docs.*} and {@code checkpoint.*} runner RPCs. Reuses {@link
 * IncusDocumentBackend} and {@link SnapshotManager} directly on {@code cloud_incus} nodes, and safe
 * local workspace filesystem + {@code git -C} reads on {@code personal_mac} nodes.
 */
public final class RemoteDocsAndCheckpoints {

  private static final int MAX_READ_CAP = 10 * 1024 * 1024;
  private static final int MAX_CHANGED_PATHS_BYTES = 256 * 1024;

  private final RunnerStore.Kind kind;
  private final RunnerComputerExecutor computers;
  private final ShellExec shell;
  private final DocumentBackend incusDocs;
  private final SnapshotManager snapshots;

  public RemoteDocsAndCheckpoints(
      RunnerStore.Kind kind, RunnerComputerExecutor computers, ShellExec shell, Path locksDir) {
    this.kind = Objects.requireNonNull(kind, "kind");
    this.computers = Objects.requireNonNull(computers, "computers");
    this.shell = shell;
    this.incusDocs =
        kind == RunnerStore.Kind.CLOUD_INCUS && shell != null
            ? new IncusDocumentBackend(shell)
            : null;
    this.snapshots =
        kind == RunnerStore.Kind.CLOUD_INCUS && shell != null
            ? new SnapshotManager(shell, locksDir)
            : null;
  }

  public Map<String, Object> handle(String method, Map<String, Object> params) throws Exception {
    var project = requireString(params, "project");
    var workspace = requireString(params, "workspace");
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);
    var container =
        "main".equals(workspace) ? project : IncusRunnerCli.instanceName(project, workspace);
    return switch (method) {
      case "docs.ports" -> handlePorts(container);
      case "docs.list" -> handleList(project, workspace, container, params);
      case "docs.read_current" -> handleReadCurrent(project, workspace, container, params);
      case "docs.read_git_head" -> handleReadGitHead(project, workspace, container, params);
      case "docs.read_snapshot" -> handleReadSnapshot(container, params);
      case "docs.git_head" -> handleGitHead(project, workspace, container);
      case "checkpoint.create" -> handleCheckpointCreate(container, params);
      case "checkpoint.restore" -> handleCheckpointRestore(container, params);
      case "checkpoint.delete" -> handleCheckpointDelete(container, params);
      default -> throw new IllegalArgumentException("Unknown docs/checkpoint RPC: " + method);
    };
  }

  private Map<String, Object> handlePorts(String container) throws Exception {
    var discovered =
        incusDocs != null
            ? incusDocs.listListeningPorts(container)
            : LocalListeningPorts.list(shell);
    var ports =
        discovered.stream()
            .map(
                p -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("port", p.port());
                  m.put("process", p.process());
                  return (Map<String, Object>) m;
                })
            .toList();
    return Map.of("ports", ports);
  }

  private Map<String, Object> handleList(
      String project, String workspace, String container, Map<String, Object> params)
      throws Exception {
    var maxDepth = Math.clamp(intParam(params, "max_depth", 8), 1, 16);
    var maxFiles = Math.clamp(intParam(params, "max_files", 500), 1, 5000);
    DocumentBackend.WorkspaceListing listing;
    if (incusDocs != null) {
      listing = incusDocs.listWorkspaceWithChanges(container, maxDepth, maxFiles);
    } else {
      var files = LocalWorkspaceFiles.list(computers, project, workspace, maxDepth, maxFiles);
      var status = LocalWorkspaceFiles.gitStatus(computers, project, workspace);
      listing =
          new DocumentBackend.WorkspaceListing(
              files,
              status.map(GitPorcelainParser.Status::changedPaths).orElse(Set.of()),
              status.map(GitPorcelainParser.Status::totalEntries));
    }
    var presentPaths = HashSet.<String>newHashSet(listing.files().size());
    var out =
        listing.files().stream()
            .map(
                f -> {
                  presentPaths.add(f.relativePath());
                  var m = new LinkedHashMap<String, Object>();
                  m.put("path", f.relativePath());
                  m.put("size_bytes", f.sizeBytes());
                  m.put("modified_ms", f.modifiedAt().toEpochMilli());
                  return (Map<String, Object>) m;
                })
            .toList();
    var boundedChanged = new ArrayList<String>();
    var changedBytes = 0;
    for (var path : listing.changedPaths()) {
      if (!presentPaths.contains(path)) {
        continue;
      }
      var pathBytes = path.getBytes(StandardCharsets.UTF_8).length + 4;
      if (changedBytes + pathBytes > MAX_CHANGED_PATHS_BYTES) {
        break;
      }
      changedBytes += pathBytes;
      boundedChanged.add(path);
    }
    var body = new LinkedHashMap<String, Object>();
    body.put("files", out);
    body.put("changed_files", boundedChanged);
    listing.changedCount().ifPresent(count -> body.put("changed_count", count));
    return body;
  }

  private Map<String, Object> handleReadCurrent(
      String project, String workspace, String container, Map<String, Object> params)
      throws Exception {
    var path = requireSafeRelativePath(requireString(params, "path"));
    var maxBytes = Math.clamp(intParam(params, "max_bytes", 1024 * 1024), 1, MAX_READ_CAP);
    var read =
        incusDocs != null
            ? incusDocs.readCurrentFile(container, path, maxBytes)
            : LocalWorkspaceFiles.readCurrent(computers, project, workspace, path, maxBytes);
    return encodeRead(read);
  }

  private Map<String, Object> handleReadGitHead(
      String project, String workspace, String container, Map<String, Object> params)
      throws Exception {
    var path = requireSafeRelativePath(requireString(params, "path"));
    var maxBytes = Math.clamp(intParam(params, "max_bytes", 1024 * 1024), 1, MAX_READ_CAP);
    var read =
        incusDocs != null
            ? incusDocs.readGitHeadFile(container, path, maxBytes)
            : LocalWorkspaceFiles.readGitHead(computers, project, workspace, path, maxBytes);
    return encodeRead(read);
  }

  private Map<String, Object> handleReadSnapshot(String container, Map<String, Object> params)
      throws Exception {
    if (incusDocs == null) {
      return Map.of("status", "missing");
    }
    var snapshot = requireString(params, "snapshot");
    var path = requireSafeRelativePath(requireString(params, "path"));
    var maxBytes = Math.clamp(intParam(params, "max_bytes", 1024 * 1024), 1, MAX_READ_CAP);
    return encodeRead(incusDocs.readSnapshotFile(container, snapshot, path, maxBytes));
  }

  private Map<String, Object> handleGitHead(String project, String workspace, String container) {
    Optional<String> head =
        incusDocs != null
            ? incusDocs.gitHead(container)
            : LocalWorkspaceFiles.gitHead(computers, project, workspace);
    return head.map(h -> Map.<String, Object>of("head", h)).orElse(Map.of());
  }

  private Map<String, Object> handleCheckpointCreate(String container, Map<String, Object> params)
      throws Exception {
    requireCloudIncusSnapshots();
    var label = requireSafeLabel(requireString(params, "label"));
    snapshots.create(container, label);
    return Map.of("ok", true);
  }

  private Map<String, Object> handleCheckpointRestore(String container, Map<String, Object> params)
      throws Exception {
    requireCloudIncusSnapshots();
    var label = requireSafeLabel(requireString(params, "label"));
    snapshots.restore(container, label);
    return Map.of("ok", true);
  }

  private Map<String, Object> handleCheckpointDelete(String container, Map<String, Object> params)
      throws Exception {
    requireCloudIncusSnapshots();
    var label = requireSafeLabel(requireString(params, "label"));
    snapshots.delete(container, label);
    return Map.of("ok", true);
  }

  private void requireCloudIncusSnapshots() {
    if (kind != RunnerStore.Kind.CLOUD_INCUS || snapshots == null) {
      throw new IllegalStateException("ZFS checkpoints require a Cloud Incus runner.");
    }
  }

  private static Map<String, Object> encodeRead(DocumentBackend.FileRead read) {
    return switch (read) {
      case DocumentBackend.FileRead.Present(var bytes) ->
          Map.of("status", "present", "b64", Base64.getEncoder().encodeToString(bytes));
      case DocumentBackend.FileRead.TooLarge(var size) ->
          Map.of("status", "too_large", "size_bytes", size);
      case DocumentBackend.FileRead.Missing ignored -> Map.of("status", "missing");
    };
  }

  private static String requireString(Map<String, Object> params, String key) {
    if (!(params.get(key) instanceof String val) || val.isBlank()) {
      throw new IllegalArgumentException("Field '" + key + "' is required.");
    }
    return val;
  }

  private static int intParam(Map<String, Object> params, String key, int fallback) {
    return params.get(key) instanceof Number n ? n.intValue() : fallback;
  }

  private static String requireSafeRelativePath(String path) {
    if (path.isEmpty()
        || path.startsWith("/")
        || path.indexOf('\\') >= 0
        || path.indexOf('\0') >= 0) {
      throw new IllegalArgumentException("Invalid relative workspace path: " + path);
    }
    for (var seg : path.split("/", -1)) {
      if (seg.isEmpty() || ".".equals(seg) || "..".equals(seg)) {
        throw new IllegalArgumentException("Invalid relative workspace path: " + path);
      }
    }
    return path;
  }

  private static String requireSafeLabel(String label) {
    if (Strings.isBlank(label) || !label.matches("[A-Za-z0-9._-]{1,128}")) {
      throw new IllegalArgumentException("Invalid checkpoint label: " + label);
    }
    return label;
  }
}
