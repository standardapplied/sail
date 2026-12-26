/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.BoundedFileStream;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Runner-aware {@link DocumentBackend} routing port listing, workspace file listing, document/git
 * reads, and snapshot reads to the assigned remote runner over {@link RunnerRegistry} when {@code
 * containerName} belongs to a remote computer, falling back to the local box {@link
 * DocumentBackend} otherwise.
 */
public final class CompositeDocumentBackend implements DocumentBackend {

  private static final Duration RPC_TIMEOUT = Duration.ofSeconds(20);

  private final DocumentBackend local;
  private final RunnerStore runners;
  private final RunnerRegistry registry;

  public CompositeDocumentBackend(
      DocumentBackend local, RunnerStore runners, RunnerRegistry registry) {
    this.local = Objects.requireNonNull(local, "local");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.registry = Objects.requireNonNull(registry, "registry");
  }

  @Override
  public List<ListeningPort> listListeningPorts(String containerName)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.listListeningPorts(containerName);
    }
    var target = assigned.get();
    var res =
        call(
            target,
            "docs.ports",
            Map.of("project", target.project(), "workspace", target.workspace()));
    var out = new ArrayList<ListeningPort>();
    if (res.get("ports") instanceof List<?> list) {
      for (var entry : list) {
        if (entry instanceof Map<?, ?> map && map.get("port") instanceof Number port) {
          var proc = map.get("process") instanceof String p ? p : "";
          out.add(new ListeningPort(port.intValue(), proc));
        }
      }
    }
    return out;
  }

  @Override
  public List<WorkspaceFile> listWorkspaceFiles(String containerName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException {
    return listWorkspaceWithChanges(containerName, maxDepth, maxFiles).files();
  }

  @Override
  public WorkspaceListing listWorkspaceWithChanges(String containerName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.listWorkspaceWithChanges(containerName, maxDepth, maxFiles);
    }
    var target = assigned.get();
    var res =
        call(
            target,
            "docs.list",
            Map.of(
                "project",
                target.project(),
                "workspace",
                target.workspace(),
                "max_depth",
                maxDepth,
                "max_files",
                maxFiles));
    var out = new ArrayList<WorkspaceFile>();
    if (res.get("files") instanceof List<?> list) {
      for (var entry : list) {
        if (entry instanceof Map<?, ?> map && map.get("path") instanceof String path) {
          var size = map.get("size_bytes") instanceof Number n ? n.longValue() : 0L;
          var mtime =
              map.get("modified_ms") instanceof Number n
                  ? Instant.ofEpochMilli(n.longValue())
                  : Instant.EPOCH;
          out.add(new WorkspaceFile(path, size, mtime));
        }
      }
    }
    var changed = new LinkedHashSet<String>();
    if (res.get("changed_files") instanceof List<?> changedList) {
      for (var item : changedList) {
        if (item instanceof String path && !path.isEmpty()) {
          changed.add(path);
        }
      }
    }
    var changedStatuses = new java.util.LinkedHashMap<String, String>();
    if (res.get("changed_statuses") instanceof Map<?, ?> statusMap) {
      statusMap.forEach(
          (k, v) -> {
            if (k instanceof String path
                && !path.isEmpty()
                && v instanceof String st
                && !st.isEmpty()) {
              changedStatuses.put(path, st);
            }
          });
    }
    var changedCount =
        res.get("changed_count") instanceof Number n
            ? Optional.of(Math.max(0, n.intValue()))
            : Optional.<Integer>empty();
    return new WorkspaceListing(
        out, Set.copyOf(changed), changedCount, Map.copyOf(changedStatuses));
  }

  @Override
  public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.readCurrentFile(containerName, relativePath, maxBytes);
    }
    return readRemote(assigned.get(), "docs.read_current", null, relativePath, maxBytes);
  }

  @Override
  public FileStream openCurrentFile(String containerName, String relativePath, long maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.openCurrentFile(containerName, relativePath, maxBytes);
    }
    var target = assigned.get();
    if (target.revoked()) {
      throw new IOException("Assigned runner has been revoked.");
    }
    var stream =
        registry.openStream(
            target.runner().id(),
            Map.of(
                "kind",
                "file",
                "project",
                target.project(),
                "workspace",
                target.workspace(),
                "path",
                relativePath,
                "max_bytes",
                maxBytes),
            RPC_TIMEOUT);
    return BoundedFileStream.parseHeader(stream.inputStream(), maxBytes, stream);
  }

  @Override
  public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.readGitHeadFile(containerName, relativePath, maxBytes);
    }
    return readRemote(assigned.get(), "docs.read_git_head", null, relativePath, maxBytes);
  }

  @Override
  public FileRead readSnapshotFile(
      String containerName, String snapshotName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.readSnapshotFile(containerName, snapshotName, relativePath, maxBytes);
    }
    return readRemote(assigned.get(), "docs.read_snapshot", snapshotName, relativePath, maxBytes);
  }

  @Override
  public Optional<SnapshotChanges> listChangesSinceSnapshot(
      String containerName, String snapshotName, int maxDepth, int maxFiles)
      throws IOException, InterruptedException, TimeoutException {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.listChangesSinceSnapshot(containerName, snapshotName, maxDepth, maxFiles);
    }
    var target = assigned.get();
    var res =
        call(
            target,
            "docs.snapshot_changes",
            Map.of(
                "project",
                target.project(),
                "workspace",
                target.workspace(),
                "snapshot",
                snapshotName,
                "max_depth",
                maxDepth,
                "max_files",
                maxFiles));
    if (!"ok".equals(res.get("status"))) {
      return Optional.empty();
    }
    var changes = new ArrayList<SnapshotChange>();
    if (res.get("changes") instanceof List<?> list) {
      for (var entry : list) {
        if (entry instanceof Map<?, ?> map
            && map.get("path") instanceof String path
            && map.get("status") instanceof String status) {
          var size = map.get("size_bytes") instanceof Number n ? n.longValue() : 0L;
          var mtime =
              map.get("modified_ms") instanceof Number n
                  ? Instant.ofEpochMilli(n.longValue())
                  : Instant.EPOCH;
          changes.add(new SnapshotChange(path, status, size, mtime));
        }
      }
    }
    var truncated = Boolean.TRUE.equals(res.get("truncated"));
    return Optional.of(new SnapshotChanges(List.copyOf(changes), truncated));
  }

  @Override
  public Optional<String> gitHead(String containerName) {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.gitHead(containerName);
    }
    var target = assigned.get();
    try {
      var res =
          call(
              target,
              "docs.git_head",
              Map.of("project", target.project(), "workspace", target.workspace()));
      return res.get("head") instanceof String head && !head.isBlank()
          ? Optional.of(head)
          : Optional.empty();
    } catch (Exception ignored) {
      return Optional.empty();
    }
  }

  private FileRead readRemote(
      RunnerStore.AssignedContainer target,
      String method,
      String snapshot,
      String relativePath,
      int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    var params = new LinkedHashMap<String, Object>();
    params.put("project", target.project());
    params.put("workspace", target.workspace());
    params.put("path", relativePath);
    params.put("max_bytes", maxBytes);
    if (snapshot != null) {
      params.put("snapshot", snapshot);
    }
    var res = call(target, method, params);
    var status = res.get("status") instanceof String s ? s : "missing";
    return switch (status) {
      case "present" -> {
        var b64 = res.get("b64") instanceof String s ? s : "";
        var maxEncoded = ((long) maxBytes + 2) / 3 * 4 + 4;
        if (b64.length() > maxEncoded) {
          yield new FileRead.TooLarge((long) maxBytes + 1L);
        }
        var decoded = Base64.getDecoder().decode(b64);
        if (decoded.length > maxBytes) {
          yield new FileRead.TooLarge(decoded.length);
        }
        yield new FileRead.Present(decoded);
      }
      case "too_large" -> {
        var size = res.get("size_bytes") instanceof Number n ? n.longValue() : 0L;
        yield new FileRead.TooLarge(size);
      }
      default -> new FileRead.Missing();
    };
  }

  @Override
  public Set<String> changedFiles(String containerName) {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.changedFiles(containerName);
    }
    return Set.of();
  }

  @Override
  public Optional<Integer> changedFileCount(String containerName) {
    var assigned = runners.findAssignedByContainer(containerName);
    if (assigned.isEmpty()) {
      return local.changedFileCount(containerName);
    }
    return Optional.empty();
  }

  private Map<String, Object> call(
      RunnerStore.AssignedContainer target, String method, Map<String, Object> params)
      throws IOException, InterruptedException, TimeoutException {
    if (target.revoked()) {
      throw new IOException("Assigned runner has been revoked.");
    }
    try {
      return RunnerRpc.invoke(registry, target.runner().id(), method, params, RPC_TIMEOUT);
    } catch (IOException | InterruptedException | TimeoutException e) {
      throw e;
    } catch (Exception e) {
      throw new IOException("Remote runner " + method + " failed: " + e.getMessage(), e);
    }
  }
}
