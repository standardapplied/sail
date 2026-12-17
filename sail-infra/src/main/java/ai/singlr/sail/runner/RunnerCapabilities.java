/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.RunnerStore;
import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.regex.Pattern;

/**
 * Deterministic, bounded host capability probe reported by a runner on {@code hello} and {@code
 * runner.capabilities}. Never blocks indefinitely or throws if Incus, system memory probes, or
 * coding harness binaries are absent.
 */
public final class RunnerCapabilities {

  public static final int PROTOCOL_VERSION = 1;
  private static final Duration PROBE_TIMEOUT = Duration.ofSeconds(3);
  private static final Path LINUX_MEMINFO = Path.of("/proc/meminfo");
  private static final Pattern POOL_NAME = Pattern.compile("^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$");

  private RunnerCapabilities() {}

  /**
   * Probes host capabilities for {@code kind} using {@code shell} for bounded external commands.
   */
  public static Map<String, Object> probe(
      RunnerStore.Kind kind, String explicitPool, Integer maxComputers, ShellExec shell) {
    return probe(
        kind,
        explicitPool,
        maxComputers,
        shell,
        Runtime.getRuntime().availableProcessors(),
        LINUX_MEMINFO,
        System.getProperty("os.name", ""),
        System.getenv("PATH"));
  }

  static Map<String, Object> probe(
      RunnerStore.Kind kind,
      String explicitPool,
      Integer maxComputers,
      ShellExec shell,
      int cpuCores,
      Path meminfoPath,
      String osName,
      String pathEnv) {
    Objects.requireNonNull(kind, "kind");
    var normalizedPool = validateOptionalPool(explicitPool);
    var caps = new LinkedHashMap<String, Object>();
    caps.put("protocol", PROTOCOL_VERSION);
    caps.put("cpu_cores", Math.max(1, cpuCores));
    caps.put("memory_mb", detectMemoryMb(osName, meminfoPath, shell));

    var incusProbe =
        kind == RunnerStore.Kind.CLOUD_INCUS && shell != null
            ? new IncusRunnerCli(shell).probeZfsStorage(normalizedPool)
            : new IncusRunnerCli.StorageProbe(
                kind == RunnerStore.Kind.CLOUD_INCUS && normalizedPool != null,
                kind == RunnerStore.Kind.CLOUD_INCUS ? normalizedPool : null);
    caps.put("incus", incusProbe.available());
    if (Strings.isNotBlank(incusProbe.zfsPool())) {
      caps.put("zfs_pool", incusProbe.zfsPool());
    }
    caps.put("harnesses", detectHarnesses(pathEnv));
    if (maxComputers != null && maxComputers > 0) {
      caps.put("max_computers", maxComputers);
    }
    return Collections.unmodifiableMap(caps);
  }

  /** Validates an optional ZFS storage pool name so untrusted flags never reach Incus. */
  public static String validateOptionalPool(String pool) {
    if (Strings.isBlank(pool)) {
      return null;
    }
    var trimmed = pool.strip();
    if (!POOL_NAME.matcher(trimmed).matches() || trimmed.contains("..")) {
      throw new IllegalArgumentException(
          "Invalid storage pool name: '"
              + pool
              + "'. Must match [A-Za-z0-9][A-Za-z0-9._-]* without '..'.");
    }
    return trimmed;
  }

  private static long detectMemoryMb(String osName, Path meminfoPath, ShellExec shell) {
    var lower = osName == null ? "" : osName.toLowerCase(Locale.ROOT);
    if (lower.contains("linux") && meminfoPath != null) {
      return readProcMeminfoMb(meminfoPath);
    }
    if ((lower.contains("mac") || lower.contains("darwin")) && shell != null && !shell.isDryRun()) {
      return readMacSysctlMemoryMb(shell);
    }
    return 0L;
  }

  private static long readProcMeminfoMb(Path meminfoPath) {
    if (!Files.isReadable(meminfoPath)) {
      return 0L;
    }
    try {
      return Files.readAllLines(meminfoPath, StandardCharsets.UTF_8).stream()
          .filter(line -> line.startsWith("MemTotal:"))
          .findFirst()
          .map(line -> line.substring("MemTotal:".length()).strip().split("\\s+")[0])
          .map(value -> Long.parseLong(value) / 1024L)
          .orElse(0L);
    } catch (IOException | NumberFormatException ignored) {
      return 0L;
    }
  }

  private static long readMacSysctlMemoryMb(ShellExec shell) {
    try {
      var result = shell.exec(List.of("sysctl", "-n", "hw.memsize"), null, PROBE_TIMEOUT);
      return result.ok() && Strings.isNotBlank(result.stdout())
          ? Long.parseLong(result.stdout().strip()) / (1024L * 1024L)
          : 0L;
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      return 0L;
    } catch (Exception ignored) {
      return 0L;
    }
  }

  static List<String> detectHarnesses(String pathEnv) {
    if (Strings.isBlank(pathEnv)) {
      return List.of();
    }
    var dirs =
        Arrays.stream(pathEnv.split(Pattern.quote(File.pathSeparator)))
            .filter(entry -> !entry.isBlank())
            .map(Path::of)
            .toList();
    return Harnesses.all().stream()
        .filter(harness -> isExecutableOnPath(dirs, harness.binaryName()))
        .map(harness -> harness.yamlName())
        .toList();
  }

  private static boolean isExecutableOnPath(List<Path> dirs, String binary) {
    return dirs.stream()
        .map(dir -> dir.resolve(binary))
        .anyMatch(path -> Files.isRegularFile(path) && Files.isExecutable(path));
  }
}
