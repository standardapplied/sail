/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.SequencedMap;
import java.util.concurrent.TimeoutException;

/**
 * Self-healing entry point for sail's in-container machinery (sshd keepalive drop-in and machinery
 * stamp).
 */
public final class ContainerSailSetup {

  /** Container-side path of the machinery fingerprint stamp. */
  public static final String STAMP_PATH = "/home/dev/.sail/.machinery";

  private ContainerSailSetup() {}

  public enum Result {
    ALREADY_PRESENT,
    UPDATED
  }

  public static Result ensureInstalled(ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    return ensureInstalled(shell, shell, container);
  }

  public static Result ensureInstalled(ShellExec probe, ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    return ensureInstalled(probe, shell, container, SailPaths.locksDir());
  }

  public static Result ensureInstalled(
      ShellExec probe, ShellExec shell, String container, Path locks)
      throws IOException, InterruptedException, TimeoutException {
    return ensureInstalled(
        probe,
        shell,
        container,
        locks,
        SailPaths.findInstalledOfficeBinary().orElse(null),
        SailPaths.findInstalledBinary().orElse(null));
  }

  static Result ensureInstalled(
      ShellExec probe, ShellExec shell, String container, Path locks, Path officeBinary)
      throws IOException, InterruptedException, TimeoutException {
    return ensureInstalled(probe, shell, container, locks, officeBinary, null);
  }

  static Result ensureInstalled(
      ShellExec probe,
      ShellExec shell,
      String container,
      Path locks,
      Path officeBinary,
      Path sailBinary)
      throws IOException, InterruptedException, TimeoutException {
    NameValidator.requireValidProjectName(container);
    if (shell.isDryRun()) {
      return reconcile(probe, shell, container, officeBinary, sailBinary);
    }
    try (var held = ContainerConfig.hold(locks, container)) {
      return reconcile(probe, shell, container, officeBinary, sailBinary);
    }
  }

  private static Result reconcile(
      ShellExec probe, ShellExec shell, String container, Path officeBinary, Path sailBinary)
      throws IOException, InterruptedException, TimeoutException {
    var expected = fingerprint();
    var machineryCurrent = stampMatches(probe, container, expected);
    if (!machineryCurrent) {
      new SshdKeepalive(shell).install(container);
      writeStamp(shell, container, STAMP_PATH, expected);
    }
    var office = ContainerOfficeBinary.syncIfPresent(probe, shell, container, officeBinary);
    var sail = ContainerSailBinary.syncIfPresent(probe, shell, container, sailBinary);
    return machineryCurrent
            && office != ContainerOfficeBinary.Result.UPDATED
            && sail != ContainerBinarySync.Result.UPDATED
        ? Result.ALREADY_PRESENT
        : Result.UPDATED;
  }

  public static String fingerprint() {
    return fingerprintOf(installedFiles());
  }

  static String fingerprintOf(SequencedMap<String, String> files) {
    MessageDigest digest;
    try {
      digest = MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("SHA-256 unavailable", e);
    }
    files.forEach(
        (path, content) -> {
          digest.update(path.getBytes(StandardCharsets.UTF_8));
          digest.update((byte) 0);
          digest.update(content.getBytes(StandardCharsets.UTF_8));
          digest.update((byte) 0);
        });
    return HexFormat.of().formatHex(digest.digest());
  }

  static SequencedMap<String, String> installedFiles() {
    var files = new LinkedHashMap<String, String>();
    files.put(SshdKeepalive.DROP_IN.path(), SshdKeepalive.DROP_IN.content());
    return files;
  }

  private static final String VERIFY_SCRIPT =
      """
      set -eu
      stamp=$1
      expected=$2
      shift 2
      [ "$(cat -- "$stamp" 2>/dev/null)" = "$expected" ]
      while [ "$#" -gt 0 ]; do
        path=$1
        content=$2
        shift 2
        printf '%s' "$content" | cmp -s -- "$path" -
      done
      """;

  private static boolean stampMatches(ShellExec shell, String container, String expected)
      throws IOException, InterruptedException, TimeoutException {
    var command =
        new ArrayList<>(List.of("bash", "-c", VERIFY_SCRIPT, "bash", STAMP_PATH, expected));
    installedFiles()
        .forEach(
            (path, content) -> {
              command.add(path);
              command.add(content);
            });
    return shell.exec(ContainerExec.asDevUser(container, command)).ok();
  }

  static void writeStamp(ShellExec shell, String container, String path, String fingerprint)
      throws IOException, InterruptedException, TimeoutException {
    var write =
        shell.exec(
            ContainerExec.asDevUser(
                container,
                List.of(
                    "bash",
                    "-c",
                    "mkdir -p \"$(dirname \"$2\")\" && printf '%s' \"$1\" > \"$2\"",
                    "bash",
                    fingerprint,
                    path)));
    if (!write.ok()) {
      throw new IOException("Failed to stamp " + path + " in " + container + ": " + write.reason());
    }
  }
}
