/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.file.Path;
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

  private static final ContainerBinarySync.Spec SPEC =
      new ContainerBinarySync.Spec(CONTAINER_BINARY_PATH, STAMP_PATH);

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
    return switch (ContainerBinarySync.syncIfPresent(probe, mutator, container, hostBinary, SPEC)) {
      case NOT_INSTALLED_ON_HOST -> Result.NOT_INSTALLED_ON_HOST;
      case ALREADY_PRESENT -> Result.ALREADY_PRESENT;
      case UPDATED -> Result.UPDATED;
    };
  }

  static String sha256Cached(Path file) throws IOException {
    return ContainerBinarySync.sha256Cached(file);
  }
}
