/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.LongSupplier;

/**
 * First-class {@link RunnerRouter.LocalHost} describing the control plane's own local Incus box so
 * {@code GET /v1/runners} never reports zero compute hosts on a working single-server deployment.
 * Uses a single lightweight {@code incus storage list --format json} probe with a bounded timeout
 * and short TTL cache so repeated reads never spawn subprocess storms.
 */
public final class LocalComputeHost implements RunnerRouter.LocalHost {

  static final Duration PROBE_TIMEOUT = Duration.ofSeconds(3);
  static final long CACHE_TTL_NANOS = Duration.ofSeconds(15).toNanos();

  private record CachedProbe(boolean ready, long probedAtNanos) {}

  private final BooleanSupplier available;
  private final int maxComputers;
  private final String os;
  private final String arch;

  LocalComputeHost(BooleanSupplier available, int maxComputers, String os, String arch) {
    this.available = Objects.requireNonNull(available, "available");
    this.maxComputers = maxComputers;
    this.os = Objects.requireNonNull(os, "os");
    this.arch = Objects.requireNonNull(arch, "arch");
  }

  /** Probes local Incus ZFS readiness via {@code shell} with TTL caching and host OS/arch. */
  public static RunnerRouter.LocalHost onThisBox(ShellExec shell, int maxComputers) {
    return onThisBox(shell, maxComputers, System::nanoTime);
  }

  static RunnerRouter.LocalHost onThisBox(ShellExec shell, int maxComputers, LongSupplier nanos) {
    Objects.requireNonNull(shell, "shell");
    Objects.requireNonNull(nanos, "nanos");
    if (maxComputers < 1 || maxComputers > 1024) {
      throw new IllegalArgumentException(
          "Invalid --max-computers: " + maxComputers + ". Expected 1..1024.");
    }
    var cache = new AtomicReference<CachedProbe>();
    BooleanSupplier cachedProbe =
        () -> {
          var now = nanos.getAsLong();
          var current = cache.get();
          if (current != null && now - current.probedAtNanos() < CACHE_TTL_NANOS) {
            return current.ready();
          }
          var ready = isLocalIncusReady(shell);
          cache.set(new CachedProbe(ready, now));
          return ready;
        };
    return new LocalComputeHost(
        cachedProbe,
        maxComputers,
        detectOs(System.getProperty("os.name", "linux")),
        detectArch(System.getProperty("os.arch", "amd64")));
  }

  /** Fixed availability host for tests and golden recording. */
  public static RunnerRouter.LocalHost fixed(
      boolean available, int maxComputers, String os, String arch) {
    return new LocalComputeHost(() -> available, maxComputers, os, arch);
  }

  @Override
  public Optional<Map<String, Object>> describe(int activeComputers) {
    if (!available.getAsBoolean()) {
      return Optional.empty();
    }
    var map = new LinkedHashMap<String, Object>();
    map.put("id", RunnerStore.LOCAL_RUNNER_ID);
    map.put("name", RunnerStore.LOCAL_RUNNER_NAME);
    map.put("kind", RunnerStore.LOCAL_RUNNER_KIND);
    map.put("status", RunnerStore.Status.ONLINE.wire());
    map.put("local", true);
    map.put("os", os);
    map.put("arch", arch);
    map.put("active_computers", Math.max(0, activeComputers));
    map.put("max_computers", maxComputers);
    map.put("capabilities_json", "{}");
    return Optional.of(map);
  }

  /** Single lightweight probe checking whether Incus reports at least one ZFS storage pool. */
  static boolean isLocalIncusReady(ShellExec shell) {
    try {
      var res =
          shell.exec(List.of("incus", "storage", "list", "--format", "json"), null, PROBE_TIMEOUT);
      if (!res.ok()) {
        return false;
      }
      return hasZfsPool(res.stdout());
    } catch (IOException | TimeoutException | RuntimeException unavailable) {
      return false;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return false;
    }
  }

  private static boolean hasZfsPool(String json) {
    if (json == null || json.isBlank()) {
      return false;
    }
    var parsed = YamlUtil.parseList(json);
    for (var item : parsed) {
      if (item instanceof Map<?, ?> map && "zfs".equals(map.get("driver"))) {
        return true;
      }
    }
    return false;
  }

  static String detectOs(String rawOs) {
    var name = rawOs.toLowerCase(Locale.ROOT);
    if (name.contains("mac") || name.contains("darwin")) {
      return "darwin";
    }
    if (name.contains("linux")) {
      return "linux";
    }
    return name.replaceAll("[^a-z0-9._-]", "-");
  }

  static String detectArch(String rawArch) {
    var arch = rawArch.toLowerCase(Locale.ROOT);
    return switch (arch) {
      case "x86_64", "amd64" -> "amd64";
      case "aarch64", "arm64" -> "arm64";
      default -> arch.replaceAll("[^a-z0-9._-]", "-");
    };
  }
}
