/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.file.Path;
import java.util.concurrent.TimeoutException;

/**
 * Self-healing sync of the host's Linux ELF {@code sail} CLI binary into Incus containers ({@value
 * #CONTAINER_BINARY_PATH}), verified idempotently via SHA-256 stamp at {@value #STAMP_PATH}, so
 * agents running inside thread containers can invoke {@code sail company ...} over {@code
 * SAIL_COMPANY_SOCKET}.
 */
public final class ContainerSailBinary {

  /** Container path where {@code sail} is installed. */
  public static final String CONTAINER_BINARY_PATH = SailPaths.INSTALLED_BINARY.toString();

  /** Container stamp recording the SHA-256 of the synced {@code sail} binary. */
  public static final String STAMP_PATH = ContainerExec.DEV_HOME + "/.sail/.sail-binary";

  private static final ContainerBinarySync.Spec SPEC =
      new ContainerBinarySync.Spec(CONTAINER_BINARY_PATH, STAMP_PATH);

  private ContainerSailBinary() {}

  /** Syncs the host's installed {@code sail} binary into {@code container} when present. */
  public static ContainerBinarySync.Result syncIfPresent(
      ShellExec probe, ShellExec mutator, String container)
      throws IOException, InterruptedException, TimeoutException {
    var installed = SailPaths.findInstalledBinary();
    if (installed.isEmpty()) {
      return ContainerBinarySync.Result.NOT_INSTALLED_ON_HOST;
    }
    return syncIfPresent(probe, mutator, container, installed.get());
  }

  /** Syncs {@code hostBinary} into {@code container} when it is an executable Linux ELF file. */
  public static ContainerBinarySync.Result syncIfPresent(
      ShellExec probe, ShellExec mutator, String container, Path hostBinary)
      throws IOException, InterruptedException, TimeoutException {
    return ContainerBinarySync.syncIfPresent(probe, mutator, container, hostBinary, SPEC);
  }

  /**
   * Best-effort sync of host-installed {@code sail} and {@code sail-office} binaries into {@code
   * container}, logging a warning on failure rather than failing container bring-up or socket open.
   * Each binary is synced independently so a failure on one does not skip the other.
   */
  public static void syncAllQuietly(ShellExec shell, String container) {
    try {
      syncIfPresent(shell, shell, container);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return;
    } catch (Exception failed) {
      System.err.println(
          "  [runner] Warning: could not sync sail binary into "
              + container
              + ": "
              + failed.getMessage());
    }
    try {
      ContainerOfficeBinary.syncIfPresent(shell, shell, container);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      System.err.println(
          "  [runner] Warning: could not sync sail-office binary into "
              + container
              + ": "
              + failed.getMessage());
    }
  }

  /** Returns whether {@value #CONTAINER_BINARY_PATH} is executable inside {@code container}. */
  public static boolean isAvailable(ShellExec probe, String container)
      throws IOException, InterruptedException, TimeoutException {
    return ContainerBinarySync.isExecutable(probe, container, CONTAINER_BINARY_PATH);
  }

  /**
   * Ensures {@value #CONTAINER_BINARY_PATH} is synced (when present on the host) and executable in
   * {@code container}, returning whether the container can run {@code sail company ...} commands.
   */
  public static boolean ensureAvailableForCompanySkill(ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    return ensureAvailableForCompanySkill(
        shell, container, SailPaths.findInstalledBinary().orElse(null));
  }

  static boolean ensureAvailableForCompanySkill(ShellExec shell, String container, Path hostBinary)
      throws IOException, InterruptedException, TimeoutException {
    var synced = syncIfPresent(shell, shell, container, hostBinary);
    if (synced != ContainerBinarySync.Result.NOT_INSTALLED_ON_HOST) {
      return true;
    }
    return isAvailable(shell, container);
  }
}
