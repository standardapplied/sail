/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ContainerConfig;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ShellExec;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Low-level bounded Incus CLI adapter shared by {@link CloudIncusComputerExecutor} and {@link
 * RunnerCapabilities}.
 */
final class IncusRunnerCli {

  static final int MAX_INSTANCE_NAME = 63;
  static final String TEMPLATE_CURRENT_KEY = "user.sail.template.current";
  static final String TEMPLATE_VERSION_KEY = "user.sail.template";

  private static final Duration PROBE_TIMEOUT = Duration.ofSeconds(3);
  private static final Duration QUERY_TIMEOUT = Duration.ofSeconds(15);
  private static final Duration LIFECYCLE_TIMEOUT = Duration.ofSeconds(90);

  record StorageProbe(boolean available, String zfsPool) {}

  record InstanceSummary(String name, String state, String pool, Map<String, String> config) {

    boolean running() {
      return "running".equals(state);
    }

    String templateVersion() {
      var version = config.get(TEMPLATE_VERSION_KEY);
      return Strings.isNotBlank(version) ? version : config.get(TEMPLATE_CURRENT_KEY);
    }
  }

  private final ShellExec shell;
  private final Path locksDir;
  private final ContainerConfig containerConfig;

  IncusRunnerCli(ShellExec shell) {
    this(shell, defaultLocksDir());
  }

  IncusRunnerCli(ShellExec shell, Path locksDir) {
    this.shell = Objects.requireNonNull(shell, "shell");
    this.locksDir = Objects.requireNonNull(locksDir, "locksDir").toAbsolutePath().normalize();
    this.containerConfig = new ContainerConfig(shell, this.locksDir);
  }

  static Path defaultLocksDir() {
    return Path.of(System.getProperty("user.home", "."), ".sail", "runner-locks");
  }

  static String instanceName(String project, String workspace) {
    NameValidator.requireValidProjectName(project);
    NameValidator.requireValidWorkspaceName(workspace);
    var name = project + "-" + workspace;
    if (name.length() > MAX_INSTANCE_NAME) {
      throw new IllegalArgumentException(
          "Incus instance name '" + name + "' exceeds " + MAX_INSTANCE_NAME + " characters.");
    }
    return name;
  }

  StorageProbe probeZfsStorage(String explicitPool) {
    if (shell.isDryRun()) {
      return new StorageProbe(explicitPool != null, explicitPool);
    }
    try {
      var result =
          shell.exec(List.of("incus", "storage", "list", "--format", "json"), null, PROBE_TIMEOUT);
      if (!result.ok()) {
        return new StorageProbe(false, explicitPool);
      }
      var detected = firstZfsPool(result.stdout());
      return new StorageProbe(true, explicitPool != null ? explicitPool : detected);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return new StorageProbe(false, explicitPool);
    } catch (Exception ignored) {
      return new StorageProbe(false, explicitPool);
    }
  }

  Optional<InstanceSummary> queryInstance(String instance) throws Exception {
    var result =
        shell.exec(
            List.of("incus", "list", "^" + instance + "$", "--format", "json"),
            null,
            QUERY_TIMEOUT);
    if (!result.ok()) {
      throw new IOException("incus list failed: " + result.reason());
    }
    for (var entry : YamlUtil.parseList(result.stdout())) {
      if (instance.equals(entry.get("name"))) {
        return Optional.of(parseInstance(instance, entry));
      }
    }
    return Optional.empty();
  }

  boolean isAttended(String instance) throws Exception {
    var result =
        shell.exec(List.of("incus", "operation", "list", "--format", "json"), null, QUERY_TIMEOUT);
    if (!result.ok()) {
      throw new IOException("incus operation list failed: " + result.reason());
    }
    for (var op : YamlUtil.parseList(result.stdout())) {
      if (referencesInstance(op, instance)) {
        return true;
      }
    }
    return false;
  }

  void stopInstance(String instance) throws Exception {
    var graceful = shell.exec(List.of("incus", "stop", instance), null, LIFECYCLE_TIMEOUT);
    if (!graceful.ok()) {
      runOrThrow(List.of("incus", "stop", "--force", instance), "incus stop --force " + instance);
    }
  }

  void setConfig(String instance, List<String> assignments) throws Exception {
    if (!shell.isDryRun()) {
      ensurePrivateLocksDir();
    }
    var result = containerConfig.set(instance, assignments);
    if (!result.ok()) {
      throw new IOException("Failed to configure container " + instance + ": " + result.reason());
    }
  }

  void runOrThrow(List<String> command, String action) throws Exception {
    var result = shell.exec(command, null, LIFECYCLE_TIMEOUT);
    if (!result.ok()) {
      throw new IOException("Failed to " + action + ": " + result.reason());
    }
  }

  private void ensurePrivateLocksDir() {
    var parent = locksDir.getParent();
    if (parent != null && !Files.exists(parent, LinkOption.NOFOLLOW_LINKS)) {
      PrivateDirectory.ensure(parent);
    }
    PrivateDirectory.ensure(locksDir);
  }

  private static String firstZfsPool(String json) {
    String fallback = null;
    for (var pool : YamlUtil.parseList(json)) {
      if ("zfs".equals(pool.get("driver"))
          && pool.get("name") instanceof String name
          && !name.isBlank()) {
        if ("default".equals(name)) {
          return name;
        }
        if (fallback == null) {
          fallback = name;
        }
      }
    }
    return fallback;
  }

  private static InstanceSummary parseInstance(String instance, Map<String, Object> entry) {
    var status = Objects.toString(entry.get("status"), "stopped").toLowerCase(Locale.ROOT);
    var config = new LinkedHashMap<String, String>();
    if (entry.get("config") instanceof Map<?, ?> rawConfig) {
      rawConfig.forEach(
          (k, v) -> {
            if (k != null && v != null) {
              config.put(String.valueOf(k), String.valueOf(v));
            }
          });
    }
    var pool =
        entry.get("expanded_devices") instanceof Map<?, ?> devices
                && devices.get("root") instanceof Map<?, ?> root
                && root.get("pool") instanceof String p
            ? p
            : null;
    return new InstanceSummary(instance, status, pool, Map.copyOf(config));
  }

  private static boolean referencesInstance(Map<String, Object> op, String instance) {
    if (!"Running".equals(op.get("status"))
        || !(op.get("resources") instanceof Map<?, ?> resources)
        || !(resources.get("instances") instanceof List<?> instances)) {
      return false;
    }
    for (var ref : instances) {
      var path = String.valueOf(ref).replaceFirst("\\?.*$", "");
      if (instance.equals(path.substring(path.lastIndexOf('/') + 1))) {
        return true;
      }
    }
    return false;
  }
}
