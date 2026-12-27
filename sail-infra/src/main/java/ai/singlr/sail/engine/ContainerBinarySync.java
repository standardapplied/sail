/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Ids;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeoutException;

/**
 * Shared self-healing sync of host-installed Linux ELF CLI binaries ({@code sail}, {@code
 * sail-office}) into Incus containers, verified idempotently via a container-side SHA-256 stamp.
 * When no executable Linux ELF binary is present on the host, sync is a zero-cost no-op.
 */
public final class ContainerBinarySync {

  /** Target binary and stamp locations inside an Incus container. */
  public record Spec(String containerPath, String stampPath) {
    public Spec {
      Objects.requireNonNull(containerPath, "containerPath");
      Objects.requireNonNull(stampPath, "stampPath");
    }
  }

  /** Outcome of checking/syncing a host CLI binary into a container. */
  public enum Result {
    NOT_INSTALLED_ON_HOST,
    ALREADY_PRESENT,
    UPDATED
  }

  private static final int HASH_BUFFER_BYTES = 64 * 1024;
  private static final Map<Path, CachedHash> HASH_CACHE = new ConcurrentHashMap<>();

  private static final String VERIFY_SCRIPT =
      """
      set -eu
      [ "$(cat -- "$1" 2>/dev/null)" = "$2" ] && [ -x "$3" ]
      """;

  private record CachedHash(long size, long modifiedMillis, String sha256) {}

  private ContainerBinarySync() {}

  /**
   * Syncs {@code hostBinary} into {@code container} at {@code spec.containerPath()} when {@code
   * hostBinary} is an executable Linux ELF regular file on the host.
   */
  public static Result syncIfPresent(
      ShellExec probe, ShellExec mutator, String container, Path hostBinary, Spec spec)
      throws IOException, InterruptedException, TimeoutException {
    NameValidator.requireValidProjectName(container);
    Objects.requireNonNull(spec, "spec");
    if (hostBinary == null) {
      return Result.NOT_INSTALLED_ON_HOST;
    }
    Path resolved;
    try {
      resolved = hostBinary.toRealPath();
    } catch (IOException missing) {
      return Result.NOT_INSTALLED_ON_HOST;
    }
    if (!Files.isRegularFile(resolved) || !Files.isExecutable(resolved) || !isElfBinary(resolved)) {
      return Result.NOT_INSTALLED_ON_HOST;
    }
    var sha256 = sha256Cached(resolved);
    var check =
        probe.exec(
            ContainerExec.asDevUser(
                container,
                List.of(
                    "bash",
                    "-c",
                    VERIFY_SCRIPT,
                    "bash",
                    spec.stampPath(),
                    sha256,
                    spec.containerPath())));
    if (check.ok()) {
      return Result.ALREADY_PRESENT;
    }
    var stagedPath = spec.containerPath() + ".sail-new." + Ids.newId();
    try {
      ContainerFilePush.push(
          mutator,
          container,
          stagedPath,
          resolved,
          List.of("--uid", "0", "--gid", "0", "--mode", "0755"));
      var moved =
          mutator.exec(
              List.of(
                  "incus",
                  "exec",
                  container,
                  "--",
                  "mv",
                  "-f",
                  "--",
                  stagedPath,
                  spec.containerPath()));
      if (!moved.ok()) {
        throw new IOException(
            "Failed to install "
                + spec.containerPath()
                + " in "
                + container
                + ": "
                + moved.stderr());
      }
    } catch (IOException | TimeoutException | RuntimeException failed) {
      try {
        mutator.exec(List.of("incus", "exec", container, "--", "rm", "-f", "--", stagedPath));
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
      } catch (Exception ignored) {
        // best-effort cleanup of temp file
      }
      throw failed;
    }
    ContainerSailSetup.writeStamp(mutator, container, spec.stampPath(), sha256);
    return Result.UPDATED;
  }

  /** Returns whether {@code containerPath} exists and is executable inside {@code container}. */
  public static boolean isExecutable(ShellExec probe, String container, String containerPath)
      throws IOException, InterruptedException, TimeoutException {
    NameValidator.requireValidProjectName(container);
    Objects.requireNonNull(containerPath, "containerPath");
    return probe
        .exec(ContainerExec.asDevUser(container, List.of("test", "-x", containerPath)))
        .ok();
  }

  static String sha256Cached(Path file) throws IOException {
    var resolved = file.toRealPath();
    var size = Files.size(resolved);
    var mtime = Files.getLastModifiedTime(resolved).toMillis();
    var cached = HASH_CACHE.get(resolved);
    if (cached != null && cached.size() == size && cached.modifiedMillis() == mtime) {
      return cached.sha256();
    }
    var hash = computeSha256(resolved);
    if (HASH_CACHE.size() > 64) {
      HASH_CACHE.clear();
    }
    HASH_CACHE.put(resolved, new CachedHash(size, mtime, hash));
    return hash;
  }

  private static boolean isElfBinary(Path file) {
    var magic = new byte[4];
    try (InputStream in = Files.newInputStream(file)) {
      return in.readNBytes(magic, 0, 4) == 4
          && magic[0] == 0x7F
          && magic[1] == 'E'
          && magic[2] == 'L'
          && magic[3] == 'F';
    } catch (IOException unreadable) {
      return false;
    }
  }

  private static String computeSha256(Path file) throws IOException {
    MessageDigest digest;
    try {
      digest = MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("SHA-256 unavailable", e);
    }
    var buf = new byte[HASH_BUFFER_BYTES];
    try (InputStream in = Files.newInputStream(file)) {
      int read;
      while ((read = in.read(buf)) >= 0) {
        if (read > 0) {
          digest.update(buf, 0, read);
        }
      }
    }
    return HexFormat.of().formatHex(digest.digest());
  }
}
