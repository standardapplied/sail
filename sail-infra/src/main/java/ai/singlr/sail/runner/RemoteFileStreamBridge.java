/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.Objects;

/**
 * Worker-side handler for multiplexed {@code kind="file"} binary streams opened by the control
 * plane to stream workspace files up to 50 MiB without base64 JSON bloat.
 */
public final class RemoteFileStreamBridge {

  private static final int CHUNK_BYTES = 64 * 1024;

  private final RunnerStore.Kind kind;
  private final RunnerComputerExecutor computers;
  private final DocumentBackend incusDocs;

  public RemoteFileStreamBridge(
      RunnerStore.Kind kind, RunnerComputerExecutor computers, ShellExec shell) {
    this.kind = Objects.requireNonNull(kind, "kind");
    this.computers = Objects.requireNonNull(computers, "computers");
    this.incusDocs =
        kind == RunnerStore.Kind.CLOUD_INCUS && shell != null
            ? new IncusDocumentBackend(shell)
            : null;
  }

  public void openFile(Map<String, Object> header, RunnerStreamMux.MultiplexedStream stream) {
    var project = header.get("project") instanceof String s ? s : null;
    var workspace = header.get("workspace") instanceof String s ? s : null;
    var path = header.get("path") instanceof String s ? s : null;
    var requestedMax =
        header.get("max_bytes") instanceof Number n
            ? n.longValue()
            : ArtifactStore.MAX_ARTIFACT_BYTES;
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);
    ai.singlr.sail.engine.BoundedFileStream.requireSafeWorkspacePath(path);
    if (requestedMax <= 0L) {
      throw new IllegalArgumentException("max_bytes must be positive.");
    }
    var maxBytes = Math.min(requestedMax, ArtifactStore.MAX_ARTIFACT_BYTES);

    Thread.ofVirtual()
        .name("sail-runner-file-stream")
        .start(() -> streamFile(project, workspace, path, maxBytes, stream));
  }

  private void streamFile(
      String project,
      String workspace,
      String path,
      long maxBytes,
      RunnerStreamMux.MultiplexedStream stream) {
    var sentEof = false;
    try {
      var opened = openBackendStream(project, workspace, path, maxBytes);
      var out = stream.outputStream();
      switch (opened) {
        case DocumentBackend.FileStream.Missing ignored ->
            writeHeader(out, Map.of("status", "missing"));
        case DocumentBackend.FileStream.TooLarge(var size) ->
            writeHeader(out, Map.of("status", "too_large", "size", size));
        case DocumentBackend.FileStream.Present present -> {
          try (present) {
            writeHeader(out, Map.of("status", "present", "size", present.sizeBytes()));
            var buf = new byte[CHUNK_BYTES];
            var remaining = present.sizeBytes();
            while (remaining > 0L) {
              var n = present.stream().read(buf, 0, (int) Math.min(buf.length, remaining));
              if (n < 0) {
                break;
              }
              out.write(buf, 0, n);
              remaining -= n;
            }
            out.flush();
          }
        }
      }
      out.close();
      sentEof = true;
    } catch (IllegalArgumentException refused) {
      writeHeaderQuietly(stream, Map.of("status", "refused"));
      closeOutputQuietly(stream);
      sentEof = true;
    } catch (Exception failed) {
      if (failed instanceof InterruptedException) {
        Thread.currentThread().interrupt();
      }
    } finally {
      if (!sentEof) {
        stream.closeQuietly();
      }
    }
  }

  private DocumentBackend.FileStream openBackendStream(
      String project, String workspace, String path, long maxBytes) throws Exception {
    if (kind == RunnerStore.Kind.CLOUD_INCUS && incusDocs != null) {
      var container =
          "main".equals(workspace) ? project : IncusRunnerCli.instanceName(project, workspace);
      return incusDocs.openCurrentFile(container, path, maxBytes);
    }
    return openLocalFile(project, workspace, path, maxBytes);
  }

  private DocumentBackend.FileStream openLocalFile(
      String project, String workspace, String relativePath, long maxBytes) throws IOException {
    ai.singlr.sail.engine.BoundedFileStream.requireSafeWorkspacePath(relativePath);
    var rootOpt = computers.workspaceDirectory(project, workspace);
    if (rootOpt.isEmpty()
        || !java.nio.file.Files.isDirectory(
            rootOpt.get(), java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
      return new DocumentBackend.FileStream.Missing();
    }
    var root = rootOpt.get().toRealPath();
    var cur = root;
    for (var seg : relativePath.split("/", -1)) {
      cur = cur.resolve(seg);
      if (java.nio.file.Files.isSymbolicLink(cur)) {
        throw new IllegalArgumentException(
            "Document path must refer to a regular file inside the workspace.");
      }
      if (!java.nio.file.Files.exists(cur, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
        return new DocumentBackend.FileStream.Missing();
      }
    }
    if (!java.nio.file.Files.isRegularFile(cur, java.nio.file.LinkOption.NOFOLLOW_LINKS)) {
      throw new IllegalArgumentException(
          "Document path must refer to a regular file inside the workspace.");
    }
    var real = cur.toRealPath();
    if (!real.startsWith(root)) {
      throw new IllegalArgumentException(
          "Document path must refer to a regular file inside the workspace.");
    }
    ai.singlr.sail.engine.BoundedFileStream.requireSafeWorkspacePath(
        root.relativize(real).toString().replace('\\', '/'));
    var channel = java.nio.channels.FileChannel.open(real, java.nio.file.StandardOpenOption.READ);
    try {
      var size = channel.size();
      if (size > maxBytes) {
        channel.close();
        return new DocumentBackend.FileStream.TooLarge(size);
      }
      var bounded =
          ai.singlr.sail.engine.BoundedFileStream.bounded(
              java.nio.channels.Channels.newInputStream(channel), size, channel);
      return new DocumentBackend.FileStream.Present(bounded, size);
    } catch (IOException | RuntimeException failed) {
      channel.close();
      throw failed;
    }
  }

  private static void writeHeader(java.io.OutputStream out, Map<String, Object> header)
      throws IOException {
    var line = (YamlUtil.dumpJson(header) + "\n").getBytes(StandardCharsets.UTF_8);
    out.write(line);
    out.flush();
  }

  private static void writeHeaderQuietly(
      RunnerStreamMux.MultiplexedStream stream, Map<String, Object> header) {
    try {
      writeHeader(stream.outputStream(), header);
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }

  private static void closeOutputQuietly(RunnerStreamMux.MultiplexedStream stream) {
    try {
      stream.outputStream().close();
    } catch (IOException ignored) {
      var unused = ignored;
    }
  }
}
