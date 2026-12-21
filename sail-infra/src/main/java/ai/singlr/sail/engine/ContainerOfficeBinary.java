/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeoutException;

/**
 * Self-healing sync of the static Linux ELF {@code sail-office} binary from the Sail host into
 * Incus containers ({@value #CONTAINER_BINARY_PATH}), verified idempotently via SHA-256 stamp at
 * {@value #STAMP_PATH}. When no Linux ELF {@code sail-office} binary is installed on the host, sync
 * is a zero-cost no-op.
 */
public final class ContainerOfficeBinary {

  /** Container path where {@code sail-office} is installed. */
  public static final String CONTAINER_BINARY_PATH = SailPaths.INSTALLED_OFFICE_BINARY.toString();

  /** Container stamp recording the SHA-256 of the synced {@code sail-office} binary. */
  public static final String STAMP_PATH = ContainerExec.DEV_HOME + "/.sail/.office-binary";

  private static final int HASH_BUFFER_BYTES = 64 * 1024;
  private static final Map<Path, CachedHash> HASH_CACHE = new ConcurrentHashMap<>();

  private static final String VERIFY_SCRIPT =
      """
      set -eu
      [ "$(cat -- "$1" 2>/dev/null)" = "$2" ] && [ -x "$3" ]
      """;

  private record CachedHash(long size, long modifiedMillis, String sha256) {}

  /** Outcome of checking/syncing {@code sail-office} into a container. */
  public enum Result {
    NOT_INSTALLED_ON_HOST,
    ALREADY_PRESENT,
    UPDATED
  }

  private ContainerOfficeBinary() {}

  /**
   * Syncs the host's installed {@code sail-office} binary ({@link
   * SailPaths#INSTALLED_OFFICE_BINARY}) into {@code container} when present on the host.
   */
  public static Result syncIfPresent(ShellExec probe, ShellExec mutator, String container)
      throws IOException, InterruptedException, TimeoutException {
    var installed = SailPaths.findInstalledOfficeBinary();
    if (installed.isEmpty()) {
      return Result.NOT_INSTALLED_ON_HOST;
    }
    return syncIfPresent(probe, mutator, container, installed.get());
  }

  /**
   * Syncs {@code hostBinary} into {@code container} when {@code hostBinary} is an executable Linux
   * ELF regular file on the host. Probes on {@code probe} and pushes/stamps on {@code mutator}.
   */
  public static Result syncIfPresent(
      ShellExec probe, ShellExec mutator, String container, Path hostBinary)
      throws IOException, InterruptedException, TimeoutException {
    NameValidator.requireValidProjectName(container);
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
                    STAMP_PATH,
                    sha256,
                    CONTAINER_BINARY_PATH)));
    if (check.ok()) {
      return Result.ALREADY_PRESENT;
    }
    ContainerFilePush.push(
        mutator,
        container,
        CONTAINER_BINARY_PATH,
        resolved,
        List.of("--uid", "0", "--gid", "0", "--mode", "0755"));
    ContainerSailSetup.writeStamp(mutator, container, STAMP_PATH, sha256);
    return Result.UPDATED;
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
