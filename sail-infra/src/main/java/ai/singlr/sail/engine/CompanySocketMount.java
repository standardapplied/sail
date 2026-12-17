/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.nio.file.Path;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Manages the per-container {@code sail-company-sock} Incus disk device that bind-mounts a
 * container's scoped company socket directory ({@code <dataDir>/co/<hash>}) at {@value
 * #CONTAINER_DIR}. Directory permission hardening and startup sweeping delegate to {@link
 * CompanySocketDirs}.
 */
public final class CompanySocketMount {

  /** Incus disk device name for the scoped company socket directory mount. */
  public static final String DEVICE_NAME = "sail-company-sock";

  /** Container-side directory where the container's company socket directory is mounted. */
  public static final String CONTAINER_DIR = SailPaths.companySocketContainerDir().toString();

  private static final int HASH_HEX_CHARS = 12;

  private CompanySocketMount() {}

  /** Deterministic short host subdirectory for {@code container} under {@code hostRoot}. */
  public static Path hostDirFor(Path hostRoot, String container) {
    Objects.requireNonNull(hostRoot, "hostRoot");
    NameValidator.requireValidProjectName(container);
    return hostRoot.resolve(shortHash(container));
  }

  /** Deterministic short socket filename for {@code sessionId}. */
  public static String socketFileName(String sessionId) {
    var clean = Strings.requireNonBlank(sessionId, "sessionId").trim();
    return "s-" + shortHash(clean) + ".sock";
  }

  /** Container-side path to the scoped company socket for {@code sessionId}. */
  public static String containerSocketPath(String sessionId) {
    return SailPaths.companySocketContainerDir().resolve(socketFileName(sessionId)).toString();
  }

  /**
   * Atomically prepares {@code hostRoot} ({@code 0700}) and {@code containerLeaf} ({@code 0711}).
   */
  public static void prepareContainerDirs(Path hostRoot, Path containerLeaf) throws IOException {
    CompanySocketDirs.prepare(hostRoot, containerLeaf);
  }

  /**
   * Idempotently prepares {@code hostRoot/<hash>} and attaches {@value #DEVICE_NAME} to {@code
   * container} under {@link ContainerConfig#atomically}. Refuses template containers and symlinks.
   */
  public static Path ensureAttached(ShellExec shell, Path locksDir, Path hostRoot, String container)
      throws IOException, InterruptedException, TimeoutException {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(locksDir, "locksDir");
    Objects.requireNonNull(hostRoot, "hostRoot");
    requireWorkspaceContainer(container);
    if (!hostRoot.isAbsolute()) {
      throw new IllegalArgumentException("Company socket host root must be absolute: " + hostRoot);
    }
    var hostDir = hostDirFor(hostRoot, container);
    CompanySocketDirs.prepare(hostRoot, hostDir);
    var config = new ContainerConfig(shell, locksDir);
    config.atomically(
        container,
        () -> {
          var existing = currentDevice(shell, container);
          if (matchesExpected(existing, hostDir.toString())) {
            return null;
          }
          if (existing != null) {
            removeDevice(config, container);
          }
          addDevice(config, container, hostDir.toString());
          return null;
        });
    return hostDir;
  }

  /** Idempotently removes {@value #DEVICE_NAME} from {@code container}; never deletes host data. */
  public static void detach(ShellExec shell, Path locksDir, String container)
      throws IOException, InterruptedException, TimeoutException {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(locksDir, "locksDir");
    NameValidator.requireValidProjectName(container);
    var config = new ContainerConfig(shell, locksDir);
    config.atomically(
        container,
        () -> {
          removeDevice(config, container);
          return null;
        });
  }

  /** Deletes leftover {@code *.sock} special files under {@code hostRoot/*} on server startup. */
  public static int sweepStaleSockets(Path hostRoot) throws IOException {
    return CompanySocketDirs.sweepStaleSockets(hostRoot);
  }

  private static void requireWorkspaceContainer(String container) {
    if (PersonAuthMount.isTemplate(container)) {
      throw new IllegalArgumentException(
          "Refusing to attach company socket on template container '" + container + "'.");
    }
    NameValidator.requireValidProjectName(container);
  }

  private static Map<?, ?> currentDevice(ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    var result = shell.exec(List.of("incus", "config", "device", "show", container));
    if (!result.ok()) {
      throw new IOException(
          "Failed to inspect devices on " + container + ": " + result.reason().strip());
    }
    if (result.stdout().isBlank()) {
      return null;
    }
    Map<String, Object> devices;
    try {
      devices = YamlUtil.parseMap(result.stdout());
    } catch (RuntimeException malformed) {
      throw new IOException("Could not parse device config for " + container, malformed);
    }
    var entry = devices.get(DEVICE_NAME);
    if (entry == null) {
      return null;
    }
    return entry instanceof Map<?, ?> map ? map : Map.of();
  }

  private static boolean matchesExpected(Map<?, ?> existing, String expectedSource) {
    return existing != null
        && "disk".equals(existing.get("type"))
        && expectedSource.equals(existing.get("source"))
        && CONTAINER_DIR.equals(existing.get("path"));
  }

  private static void removeDevice(ContainerConfig config, String container)
      throws IOException, InterruptedException, TimeoutException {
    var result = config.device(container, "remove", List.of(DEVICE_NAME));
    if (result.ok() || isMissingDevice(result)) {
      return;
    }
    throw new IOException(
        "Failed to detach " + DEVICE_NAME + " from " + container + ": " + result.reason().strip());
  }

  private static void addDevice(ContainerConfig config, String container, String source)
      throws IOException, InterruptedException, TimeoutException {
    var result =
        config.device(
            container,
            "add",
            List.of(DEVICE_NAME, "disk", "source=" + source, "path=" + CONTAINER_DIR));
    if (!result.ok()) {
      throw new IOException(
          "Failed to attach " + DEVICE_NAME + " to " + container + ": " + result.reason().strip());
    }
  }

  private static boolean isMissingDevice(ShellExec.Result result) {
    var text = result.reason().toLowerCase(Locale.ROOT);
    return text.contains("doesn't exist")
        || text.contains("does not exist")
        || text.contains("not found")
        || text.contains("no such device");
  }

  private static String shortHash(String value) {
    return Secrets.hash(value).substring(0, HASH_HEX_CHARS);
  }
}
