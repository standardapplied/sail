/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Production {@link DocumentBackend} backed by {@link ShellExec}, {@link ContainerExec} and {@link
 * SnapshotFileReader}. Untrusted relative paths are passed strictly as argv arguments, symlinks and
 * non-regular files are refused, and every file or listing read is bounded while streaming.
 */
public final class IncusDocumentBackend implements DocumentBackend {

  private static final int MAX_LISTING_BYTES = 1024 * 1024;

  static final String READ_CURRENT_SCRIPT =
      """
      import os, stat, sys
      root = os.path.realpath(sys.argv[1])
      rel = sys.argv[2]
      limit = int(sys.argv[3])
      cur = root
      for part in rel.split("/"):
          if not part or part in (".", ".."):
              sys.stdout.buffer.write(b"R")
              sys.exit(0)
          nxt = os.path.join(cur, part)
          try:
              st = os.lstat(nxt)
          except (FileNotFoundError, NotADirectoryError):
              sys.stdout.buffer.write(b"M")
              sys.exit(0)
          if stat.S_ISLNK(st.st_mode):
              sys.stdout.buffer.write(b"R")
              sys.exit(0)
          cur = nxt
      if os.path.realpath(cur) != cur or not cur.startswith(root + os.sep):
          sys.stdout.buffer.write(b"R")
          sys.exit(0)
      try:
          fd = os.open(cur, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
      except FileNotFoundError:
          sys.stdout.buffer.write(b"M")
          sys.exit(0)
      except OSError:
          sys.stdout.buffer.write(b"R")
          sys.exit(0)
      try:
          st = os.fstat(fd)
          if not stat.S_ISREG(st.st_mode):
              sys.stdout.buffer.write(b"R")
              sys.exit(0)
          if st.st_size > limit:
              sys.stdout.buffer.write(b"L" + str(st.st_size).encode())
              sys.exit(0)
          chunks = []
          total = 0
          while total <= limit:
              chunk = os.read(fd, limit + 1 - total)
              if not chunk:
                  break
              chunks.append(chunk)
              total += len(chunk)
          if total > limit:
              sys.stdout.buffer.write(b"L" + str(total).encode())
              sys.exit(0)
          sys.stdout.buffer.write(b"P" + b"".join(chunks))
      finally:
          os.close(fd)
      """;

  static final String STREAM_CURRENT_SCRIPT =
      """
      import json, os, stat, sys
      root = os.path.realpath(sys.argv[1])
      rel = sys.argv[2]
      limit = int(sys.argv[3])
      out = sys.stdout.buffer
      def emit(obj):
          out.write((json.dumps(obj) + "\\n").encode("utf-8"))
          out.flush()
      cur = root
      for part in rel.split("/"):
          if not part or part in (".", "..") or part.lower() in (".git", ".sail", ".sail-thread"):
              emit({"status": "refused"})
              sys.exit(0)
          nxt = os.path.join(cur, part)
          try:
              st = os.lstat(nxt)
          except (FileNotFoundError, NotADirectoryError):
              emit({"status": "missing"})
              sys.exit(0)
          if stat.S_ISLNK(st.st_mode):
              emit({"status": "refused"})
              sys.exit(0)
          cur = nxt
      if os.path.realpath(cur) != cur or not cur.startswith(root + os.sep):
          emit({"status": "refused"})
          sys.exit(0)
      try:
          fd = os.open(cur, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
      except FileNotFoundError:
          emit({"status": "missing"})
          sys.exit(0)
      except OSError:
          emit({"status": "refused"})
          sys.exit(0)
      try:
          st = os.fstat(fd)
          if not stat.S_ISREG(st.st_mode):
              emit({"status": "refused"})
              sys.exit(0)
          if st.st_size > limit:
              emit({"status": "too_large", "size": st.st_size})
              sys.exit(0)
          emit({"status": "present", "size": st.st_size})
          remaining = st.st_size
          while remaining > 0:
              chunk = os.read(fd, min(65536, remaining))
              if not chunk:
                  break
              out.write(chunk)
              remaining -= len(chunk)
          out.flush()
      finally:
          os.close(fd)
      """;

  private final ShellExec shell;
  private final SnapshotFileReader snapshotReader;

  public IncusDocumentBackend(ShellExec shell) {
    this(shell, SnapshotFileReader.INCUS_STORAGE_POOLS);
  }

  IncusDocumentBackend(ShellExec shell, Path storagePoolsRoot) {
    this.shell = Objects.requireNonNull(shell, "shell");
    this.snapshotReader = new SnapshotFileReader(shell, storagePoolsRoot);
  }

  IncusDocumentBackend(ShellExec shell, SnapshotFileReader.SnapshotRootResolver snapshotRoots) {
    this.shell = Objects.requireNonNull(shell, "shell");
    this.snapshotReader = new SnapshotFileReader(snapshotRoots);
  }

  @Override
  public List<ListeningPort> listListeningPorts(String containerName)
      throws IOException, InterruptedException, TimeoutException {
    var result = shell.exec(ContainerExec.asDevUser(containerName, List.of("ss", "-ltnpH")));
    if (!result.ok()) {
      throw new IOException("Failed to list listening ports: " + result.stderr().strip());
    }
    return WorkspaceParsers.parseListeningPorts(result.stdout());
  }

  @Override
  public List<WorkspaceFile> listWorkspaceFiles(String containerName, int maxDepth, int maxFiles)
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
    try (var reader =
        new BufferedReader(new InputStreamReader(shell.stream(cmd), StandardCharsets.UTF_8))) {
      String line;
      while (lineCount < maxFiles
          && collected.length() < MAX_LISTING_BYTES
          && (line = reader.readLine()) != null) {
        collected.append(line).append('\n');
        lineCount++;
      }
    }
    return WorkspaceParsers.parseWorkspaceFiles(collected.toString(), maxFiles);
  }

  @Override
  public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes)
      throws IOException {
    requireSafeRelativePath(relativePath);
    var cmd =
        ContainerExec.asDevUser(
            containerName,
            List.of(
                "python3",
                "-I",
                "-c",
                READ_CURRENT_SCRIPT,
                ContainerExec.DEV_WORKSPACE,
                relativePath,
                Integer.toString(maxBytes)));
    byte[] raw;
    try (var stream = shell.stream(cmd)) {
      raw = stream.readNBytes(maxBytes + 2);
    }
    if (raw.length == 0) {
      return new FileRead.Missing();
    }
    var tag = raw[0];
    if (tag == 'M') {
      return new FileRead.Missing();
    }
    if (tag == 'R') {
      throw new IllegalArgumentException(
          "Document path must refer to a regular file inside the workspace.");
    }
    if (tag == 'L') {
      var reported =
          WorkspaceParsers.parseLongOrDefault(
              new String(raw, 1, raw.length - 1, StandardCharsets.UTF_8).strip(), maxBytes + 1L);
      return new FileRead.TooLarge(Math.max(reported, maxBytes + 1L));
    }
    if (tag != 'P') {
      throw new IOException("Unexpected response reading workspace document.");
    }
    var payloadLen = raw.length - 1;
    if (payloadLen > maxBytes) {
      return new FileRead.TooLarge(payloadLen);
    }
    return new FileRead.Present(Arrays.copyOfRange(raw, 1, raw.length));
  }

  @Override
  public FileStream openCurrentFile(String containerName, String relativePath, long maxBytes)
      throws IOException {
    BoundedFileStream.requireSafeWorkspacePath(relativePath);
    if (maxBytes <= 0L) {
      throw new IllegalArgumentException("maxBytes must be positive.");
    }
    var cmd =
        ContainerExec.asDevUser(
            containerName,
            List.of(
                "python3",
                "-I",
                "-c",
                STREAM_CURRENT_SCRIPT,
                ContainerExec.DEV_WORKSPACE,
                relativePath,
                Long.toString(maxBytes)));
    var raw = shell.stream(cmd);
    return BoundedFileStream.parseHeader(raw, maxBytes, null);
  }

  @Override
  public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    requireSafeRelativePath(relativePath);
    var listed =
        shell.exec(
            ContainerExec.asDevUser(
                containerName,
                List.of(
                    "git",
                    "-C",
                    ContainerExec.DEV_WORKSPACE,
                    "ls-tree",
                    "HEAD",
                    "--",
                    relativePath)));
    if (!listed.ok()) {
      return new FileRead.Missing();
    }
    var entry = WorkspaceParsers.parseGitLsTree(listed.stdout(), relativePath).orElse(null);
    if (entry == null) {
      return new FileRead.Missing();
    }
    if ("120000".equals(entry.mode())) {
      throw new IllegalArgumentException(
          "Document path must refer to a regular file, not a symlink.");
    }
    if (!"blob".equals(entry.type())
        || (!"100644".equals(entry.mode()) && !"100755".equals(entry.mode()))) {
      return new FileRead.Missing();
    }
    var stat =
        shell.exec(
            ContainerExec.asDevUser(
                containerName,
                List.of("git", "-C", ContainerExec.DEV_WORKSPACE, "cat-file", "-s", entry.oid())));
    if (!stat.ok()) {
      return new FileRead.Missing();
    }
    var size = WorkspaceParsers.parseLongOrDefault(stat.stdout().strip(), -1L);
    if (size < 0) {
      return new FileRead.Missing();
    }
    if (size > maxBytes) {
      return new FileRead.TooLarge(size);
    }
    var blobCmd =
        ContainerExec.asDevUser(
            containerName,
            List.of("git", "-C", ContainerExec.DEV_WORKSPACE, "cat-file", "blob", entry.oid()));
    try (var stream = shell.stream(blobCmd)) {
      var bytes = stream.readNBytes(maxBytes + 1);
      if (bytes.length > maxBytes) {
        return new FileRead.TooLarge(bytes.length);
      }
      return new FileRead.Present(bytes);
    }
  }

  @Override
  public FileRead readSnapshotFile(
      String containerName, String snapshotName, String relativePath, int maxBytes)
      throws IOException, InterruptedException, TimeoutException {
    requireSafeRelativePath(relativePath);
    return snapshotReader.read(containerName, snapshotName, relativePath, maxBytes);
  }

  @Override
  public Optional<String> gitHead(String containerName) {
    try {
      var result =
          shell.exec(
              ContainerExec.asDevUser(
                  containerName,
                  List.of("git", "-C", ContainerExec.DEV_WORKSPACE, "rev-parse", "HEAD")));
      if (!result.ok()) {
        return Optional.empty();
      }
      var sha = result.stdout().strip();
      return sha.isEmpty() ? Optional.empty() : Optional.of(sha);
    } catch (IOException | TimeoutException ignored) {
      return Optional.empty();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return Optional.empty();
    }
  }

  @Override
  public Set<String> changedFiles(String containerName) {
    return readGitStatus(containerName)
        .map(GitPorcelainParser.Status::changedPaths)
        .orElse(Set.of());
  }

  @Override
  public WorkspaceListing listWorkspaceWithChanges(String containerName, int maxDepth, int maxFiles)
      throws IOException {
    var files = listWorkspaceFiles(containerName, maxDepth, maxFiles);
    var status = readGitStatus(containerName);
    return new WorkspaceListing(
        files,
        status.map(GitPorcelainParser.Status::changedPaths).orElse(Set.of()),
        status.map(GitPorcelainParser.Status::totalEntries));
  }

  private Optional<GitPorcelainParser.Status> readGitStatus(String containerName) {
    var cmd =
        ContainerExec.asDevUser(
            containerName,
            List.of(
                "git",
                "-c",
                "core.fsmonitor=false",
                "-c",
                "core.pager=cat",
                "-C",
                ContainerExec.DEV_WORKSPACE,
                "status",
                "--porcelain=v1",
                "--untracked-files=all",
                "-z"));
    try (var stream = shell.stream(cmd)) {
      var raw = stream.readNBytes(MAX_LISTING_BYTES + 1);
      if (raw.length > MAX_LISTING_BYTES) {
        return Optional.empty();
      }
      return Optional.of(GitPorcelainParser.parseStatus(raw));
    } catch (IOException ignored) {
      return Optional.empty();
    }
  }

  @Override
  public Optional<Integer> changedFileCount(String containerName) {
    try {
      var result =
          shell.exec(
              ContainerExec.asDevUser(
                  containerName,
                  List.of(
                      "git",
                      "-C",
                      ContainerExec.DEV_WORKSPACE,
                      "status",
                      "--porcelain=v1",
                      "--untracked-files=all")));
      if (!result.ok()) {
        return Optional.empty();
      }
      var stdout = result.stdout();
      if (stdout == null || stdout.isBlank()) {
        return Optional.of(0);
      }
      var count = 0;
      for (var line : stdout.split("\\R")) {
        if (!line.isBlank()) {
          count++;
        }
      }
      return Optional.of(count);
    } catch (IOException | TimeoutException ignored) {
      return Optional.empty();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return Optional.empty();
    }
  }

  private static void requireSafeRelativePath(String relativePath) {
    if (relativePath == null
        || relativePath.isEmpty()
        || relativePath.startsWith("/")
        || relativePath.indexOf('\\') >= 0) {
      throw new IllegalArgumentException("Invalid relative document path.");
    }
    for (var segment : relativePath.split("/", -1)) {
      if (segment.isEmpty() || segment.equals(".") || segment.equals("..")) {
        throw new IllegalArgumentException("Invalid relative document path.");
      }
    }
  }
}
