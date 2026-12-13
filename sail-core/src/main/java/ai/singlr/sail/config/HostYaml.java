/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import ai.singlr.sail.engine.FileMutex;
import ai.singlr.sail.engine.SailPaths;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Function;

/**
 * Model for {@code /etc/sail/host.yaml} — server-side state written by {@code sail host init} and
 * read by all other commands.
 */
public record HostYaml(
    String storageBackend,
    String pool,
    String poolSource,
    String bridge,
    String baseProfile,
    String image,
    String incusVersion,
    String serverIp,
    String initializedAt,
    WebauthnConfig webauthn,
    SyncConfig sync,
    FileLimits limits,
    RetentionConfig retention,
    ListenConfig listen,
    ComputerConfig computers) {

  public HostYaml {
    webauthn = webauthn == null ? WebauthnConfig.disabled() : webauthn;
    sync = sync == null ? SyncConfig.unset() : sync;
    limits = limits == null ? FileLimits.defaults() : limits;
    retention = retention == null ? RetentionConfig.none() : retention;
    listen = listen == null ? ListenConfig.none() : listen;
    computers = computers == null ? ComputerConfig.none() : computers;
  }

  public HostYaml(
      String storageBackend,
      String pool,
      String poolSource,
      String bridge,
      String baseProfile,
      String image,
      String incusVersion,
      String serverIp,
      String initializedAt,
      WebauthnConfig webauthn,
      SyncConfig sync) {
    this(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        sync,
        FileLimits.defaults(),
        RetentionConfig.none(),
        ListenConfig.none(),
        ComputerConfig.none());
  }

  /** Constructor without a sync role; leaves the box undeclared in the sync star. */
  public HostYaml(
      String storageBackend,
      String pool,
      String poolSource,
      String bridge,
      String baseProfile,
      String image,
      String incusVersion,
      String serverIp,
      String initializedAt,
      WebauthnConfig webauthn) {
    this(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        SyncConfig.unset());
  }

  /** Provisioning-only constructor; passkey settings default to disabled. */
  public HostYaml(
      String storageBackend,
      String pool,
      String poolSource,
      String bridge,
      String baseProfile,
      String image,
      String incusVersion,
      String serverIp,
      String initializedAt) {
    this(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        WebauthnConfig.disabled());
  }

  public static final String DEFAULT_POOL = "devpool";
  public static final String DEFAULT_BRIDGE = "incusbr0";
  public static final String DEFAULT_PROFILE = "singlr-base";
  public static final String DEFAULT_IMAGE = "ubuntu/24.04";
  public static final String BACKEND_DIR = "dir";
  public static final String BACKEND_ZFS = "zfs";

  /**
   * Returns true when this machine is a configured Sail host. The named check matters: {@code
   * RuntimeMode.detect()} defaults to host mode when no config exists for first-run setup, so
   * callers that must act only on real hosts — like the upgrade's database and service steps —
   * check for the host config explicitly.
   */
  public static boolean exists() {
    return Files.exists(SailPaths.hostConfigPath());
  }

  /**
   * Rewrites the host config at {@code path} to what {@code change} makes of it, reading and
   * writing under the round lock of the box's database {@code database} ({@link
   * FileMutex#holdRounds}), which every write of the box's identity holds: a change computed from a
   * copy read before the lock would put back an identity replaced since. Writes nothing when {@code
   * change} returns empty; returns what it wrote.
   */
  public static Optional<HostYaml> rewrite(
      Path path, Path database, Function<HostYaml, Optional<HostYaml>> change) throws IOException {
    try (var rounds = FileMutex.holdRounds(database)) {
      var changed = change.apply(fromMap(YamlUtil.parseFile(path)));
      if (changed.isPresent()) {
        YamlUtil.dumpToFile(changed.get().toMap(), path);
      }
      return changed;
    }
  }

  public boolean isDir() {
    return BACKEND_DIR.equals(storageBackend);
  }

  @SuppressWarnings("unchecked")
  public static HostYaml fromMap(Map<String, Object> map) {
    var backend = Objects.requireNonNullElse((String) map.get("storage_backend"), BACKEND_ZFS);
    return new HostYaml(
        backend,
        (String) map.get("pool"),
        (String) map.get("pool_source"),
        (String) map.get("bridge"),
        (String) map.get("base_profile"),
        (String) map.get("image"),
        (String) map.get("incus_version"),
        (String) map.get("server_ip"),
        (String) map.get("initialized_at"),
        WebauthnConfig.fromMap((Map<String, Object>) map.get("webauthn")),
        SyncConfig.fromMap((Map<String, Object>) map.get("sync")),
        FileLimits.fromMap((Map<String, Object>) map.get("limits")),
        RetentionConfig.fromMap((Map<String, Object>) map.get("retention")),
        ListenConfig.fromMap((Map<String, Object>) map.get("listen")),
        ComputerConfig.fromMap((Map<String, Object>) map.get("computers")));
  }

  /** This host with its sync block replaced and everything else kept. */
  public HostYaml withSync(SyncConfig sync) {
    return new HostYaml(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        sync,
        limits,
        retention,
        listen,
        computers);
  }

  /** This host with its server IP replaced and everything else kept. */
  public HostYaml withServerIp(String serverIp) {
    return new HostYaml(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        sync,
        limits,
        retention,
        listen,
        computers);
  }

  /** This host with its passkey settings replaced and everything else kept. */
  public HostYaml withWebauthn(WebauthnConfig webauthn) {
    return new HostYaml(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        sync,
        limits,
        retention,
        listen,
        computers);
  }

  /** This host with its computers block replaced and everything else kept. */
  public HostYaml withComputers(ComputerConfig computers) {
    return new HostYaml(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        sync,
        limits,
        retention,
        listen,
        computers);
  }

  /** This host with its listen block replaced and everything else kept. */
  public HostYaml withListen(ListenConfig listen) {
    return new HostYaml(
        storageBackend,
        pool,
        poolSource,
        bridge,
        baseProfile,
        image,
        incusVersion,
        serverIp,
        initializedAt,
        webauthn,
        sync,
        limits,
        retention,
        listen,
        computers);
  }

  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("storage_backend", storageBackend);
    map.put("pool", pool);
    map.put("pool_source", poolSource);
    map.put("bridge", bridge);
    map.put("base_profile", baseProfile);
    map.put("image", image);
    map.put("incus_version", incusVersion);
    map.put("server_ip", serverIp);
    map.put("initialized_at", initializedAt);
    if (webauthn != null && !webauthn.equals(WebauthnConfig.disabled())) {
      map.put("webauthn", webauthn.toMap());
    }
    if (sync != null && !sync.equals(SyncConfig.unset())) {
      map.put("sync", sync.toMap());
    }
    if (!limits.equals(FileLimits.defaults()))
      map.put("limits", Map.of("file_max", limits.fileMax()));
    if (!retention.isEmpty()) {
      map.put("retention", retention.toMap());
    }
    if (!listen.isEmpty()) {
      map.put("listen", listen.toMap());
    }
    if (!computers.isEmpty()) {
      map.put("computers", computers.toMap());
    }
    return map;
  }
}
