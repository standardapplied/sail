/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Manages the per-person host-backed Incus disk device ({@value #DEVICE_NAME}) mounted at
 * root-owned {@value #CONTAINER_PATH} and serializes attach, detach, strip, seed, and capture
 * operations via a per-container {@link FileMutex} lock.
 *
 * <p>Never mounts or syncs into template containers (T1). Detaching removes only the Incus device
 * and never deletes host files, while serializing against async captures (T2, T3).
 */
public final class PersonAuthMount {

  /** Incus disk device name for the per-person persisted subscription auth mount. */
  public static final String DEVICE_NAME = "sail-person-auth";

  /** Root-owned container-side mount point for the per-person host auth directory. */
  public static final String CONTAINER_PATH =
      SailPaths.systemDataDir().resolve("person-auth").toString();

  static final String SEED_TAG = PersonAuthSync.SEED_TAG;
  static final String CAPTURE_TAG = PersonAuthSync.CAPTURE_TAG;
  static final int MAX_FILE_BYTES = PersonAuthSync.MAX_FILE_BYTES;
  static final String SEED_SCRIPT = PersonAuthSync.SEED_SCRIPT;
  static final String CAPTURE_SCRIPT = PersonAuthSync.CAPTURE_SCRIPT;

  private static final PersonAuthCapturer CAPTURER = new PersonAuthCapturer();

  private PersonAuthMount() {}

  /** Returns whether {@code container} names a template instance or template placeholder. */
  public static boolean isTemplate(String container) {
    return container != null
        && (container.endsWith(BoxInstances.TEMPLATE_SUFFIX)
            || PtyMessage.TEMPLATE_PLACE.equals(container));
  }

  /**
   * Acquires the per-container person-auth lock that serializes {@link WorkspaceCredentials#strip},
   * {@link #give}, and {@link #captureFromContainer} across threads and host processes. Lock order
   * is strictly {@code workspace.lock -> person-auth.lock -> machinery.lock}. Returns {@code null}
   * during dry runs.
   */
  static FileMutex hold(ShellExec shell, Path locks, String container) throws IOException {
    NameValidator.requireValidProjectName(container);
    return shell.isDryRun()
        ? null
        : FileMutex.acquire(locks.resolve(container + ".person-auth.lock"));
  }

  /**
   * Attaches and seeds {@code ownerId}'s per-person subscription auth into {@code container} under
   * the container's person-auth lock when not a dry run, not a template, and {@code ownerId} is
   * present.
   */
  public static void give(ShellExec shell, String container, String ownerId)
      throws IOException, InterruptedException, TimeoutException {
    give(shell, container, ownerId, PersonAuthStore.onThisBox());
  }

  /**
   * Same as {@link #give(ShellExec, String, String)}, resolving {@code ownerId}'s directory from
   * {@code authStore}.
   */
  public static void give(
      ShellExec shell, String container, String ownerId, PersonAuthStore authStore)
      throws IOException, InterruptedException, TimeoutException {
    if (shell.isDryRun() || isTemplate(container) || Strings.isBlank(ownerId)) {
      return;
    }
    var store = authStore != null ? authStore : PersonAuthStore.onThisBox();
    if (store.root() == null) {
      return;
    }
    var locks = SailPaths.locksDir();
    try (var held = hold(shell, locks, container)) {
      var personDir = store.personDir(ownerId);
      attach(shell, locks, container, personDir);
      seedIntoContainer(shell, container);
    }
  }

  /**
   * Idempotently attaches {@value #DEVICE_NAME} on {@code container} pointing at {@code
   * hostPersonDir} mounted at {@value #CONTAINER_PATH} with {@code shift=true}. Inspects the
   * configured device's {@code type}, {@code source}, {@code path}, and {@code shift} properties
   * and replaces the device if any differs. Fails loudly if {@code shift=true} is unsupported.
   */
  public static void attach(ShellExec shell, String container, Path hostPersonDir)
      throws IOException, InterruptedException, TimeoutException {
    attach(shell, SailPaths.locksDir(), container, hostPersonDir);
  }

  static void attach(ShellExec shell, Path locks, String container, Path hostPersonDir)
      throws IOException, InterruptedException, TimeoutException {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(locks, "locks");
    Objects.requireNonNull(hostPersonDir, "hostPersonDir");
    requireNotTemplate(container);
    requireSafeHostDir(hostPersonDir);
    var target = hostPersonDir.toString();
    var config = new ContainerConfig(shell, locks);
    config.atomically(
        container,
        () -> {
          var existing = currentDevice(shell, container);
          if (matchesExpected(existing, target)) {
            return null;
          }
          if (existing != null) {
            removeDevice(config, container);
          }
          addDevice(config, container, target);
          return null;
        });
  }

  /**
   * Idempotently removes {@value #DEVICE_NAME} from {@code container}, ignoring a missing device.
   * Allowed on template containers so template builds and strips can always guarantee T1. Never
   * deletes files inside the host person directory.
   */
  public static void detach(ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    detach(shell, SailPaths.locksDir(), container);
  }

  static void detach(ShellExec shell, Path locks, String container)
      throws IOException, InterruptedException, TimeoutException {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(locks, "locks");
    NameValidator.requireValidProjectName(container);
    var config = new ContainerConfig(shell, locks);
    config.atomically(
        container,
        () -> {
          removeDevice(config, container);
          return null;
        });
  }

  /**
   * Copies persisted harness logins from {@value #CONTAINER_PATH} into {@code /home/dev} inside
   * {@code container}, streaming bounded bytes to {@code runuser -u dev} for atomic {@code 0600} /
   * {@code 0700} writes without clobbering fresher in-container tokens.
   */
  public static void seedIntoContainer(ShellExec shell, String container)
      throws IOException, InterruptedException, TimeoutException {
    Objects.requireNonNull(shell, "shell");
    requireNotTemplate(container);
    PersonAuthSync.seed(shell, container);
  }

  /**
   * Captures updated harness logins from {@code /home/dev} back into {@value #CONTAINER_PATH}
   * inside {@code container} under the container's person-auth lock so it never races with {@link
   * WorkspaceCredentials#strip}. Idempotent and non-fatal when {@code container} is stopped or
   * unreachable.
   *
   * @return {@code true} when the sync command exited 0, {@code false} when skipped or unavailable
   */
  public static boolean captureFromContainer(ShellExec shell, String container) {
    return captureFromContainer(shell, SailPaths.locksDir(), container);
  }

  static boolean captureFromContainer(ShellExec shell, Path locks, String container) {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(locks, "locks");
    requireNotTemplate(container);
    try (var held = hold(shell, locks, container)) {
      return PersonAuthSync.capture(shell, container);
    } catch (IOException unavailable) {
      return false;
    }
  }

  /**
   * Schedules a coalesced, non-blocking capture for {@code container} (at most one in-flight and
   * one pending re-run per container). No-op for templates.
   */
  public static void captureAsync(ShellExec shell, String container) {
    Objects.requireNonNull(shell, "shell");
    if (isTemplate(container)) {
      return;
    }
    CAPTURER.submit(container, () -> captureFromContainer(shell, container));
  }

  /** Waits briefly for any in-flight asynchronous captures scheduled via {@link #captureAsync}. */
  public static void drainCaptures() {
    CAPTURER.drain();
  }

  static void requireNotTemplate(String container) {
    if (isTemplate(container)) {
      throw new IllegalArgumentException(
          "Refusing to attach or sync person auth on template container '" + container + "'.");
    }
    NameValidator.requireValidProjectName(container);
  }

  private static void requireSafeHostDir(Path hostPersonDir) throws IOException {
    if (!hostPersonDir.isAbsolute()) {
      throw new IllegalArgumentException(
          "Person auth host path must be absolute: " + hostPersonDir);
    }
    if (Files.isSymbolicLink(hostPersonDir)) {
      throw new IOException("Refusing symlink as person auth host directory: " + hostPersonDir);
    }
    if (Files.exists(hostPersonDir, LinkOption.NOFOLLOW_LINKS)
        && !Files.isDirectory(hostPersonDir, LinkOption.NOFOLLOW_LINKS)) {
      throw new IOException("Person auth host path is not a directory: " + hostPersonDir);
    }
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
        && CONTAINER_PATH.equals(existing.get("path"))
        && "true".equals(String.valueOf(existing.get("shift")));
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
            List.of(
                DEVICE_NAME, "disk", "source=" + source, "path=" + CONTAINER_PATH, "shift=true"));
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
}
