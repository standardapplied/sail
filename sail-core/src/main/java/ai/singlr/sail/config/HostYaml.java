/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import ai.singlr.sail.common.Strings;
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
 * Model for {@code /var/lib/sail/host.yaml} — server-side state written by {@code sail host init}
 * and read by all other commands.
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
    String handle,
    FileLimits limits,
    ListenConfig listen,
    ComputerConfig computers,
    String portalDomain,
    TrustedProxies trustedProxies,
    ApnsConfig apns) {

  public HostYaml {
    webauthn = webauthn == null ? WebauthnConfig.disabled() : webauthn;
    handle = Strings.isBlank(handle) ? null : handle.strip();
    limits = limits == null ? FileLimits.defaults() : limits;
    listen = listen == null ? ListenConfig.none() : listen;
    computers = computers == null ? ComputerConfig.none() : computers;
    portalDomain =
        Strings.isBlank(portalDomain)
            ? null
            : portalDomain.strip().toLowerCase(java.util.Locale.ROOT);
    trustedProxies = trustedProxies == null ? TrustedProxies.none() : trustedProxies;
    apns = apns == null ? ApnsConfig.disabled() : apns;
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
      String handle,
      FileLimits limits,
      ListenConfig listen,
      ComputerConfig computers,
      String portalDomain,
      TrustedProxies trustedProxies) {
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        ApnsConfig.disabled());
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
      String handle,
      FileLimits limits,
      ListenConfig listen,
      ComputerConfig computers,
      String portalDomain) {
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        TrustedProxies.none());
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
      String handle,
      FileLimits limits,
      ListenConfig listen,
      ComputerConfig computers) {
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
        handle,
        limits,
        listen,
        computers,
        null);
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
        null,
        FileLimits.defaults(),
        ListenConfig.none(),
        ComputerConfig.none());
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

  /** Returns true when this machine is a configured Sail host. */
  public static boolean exists() {
    return Files.exists(SailPaths.hostConfigPath());
  }

  /**
   * Rewrites the host config at {@code path} to what {@code change} makes of it, reading and
   * writing under the round lock of the box's database {@code database}.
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
    var handle = (String) map.get("handle");
    if (Strings.isBlank(handle) && map.get("sync") instanceof Map<?, ?> legacySync) {
      var legacyHandle = legacySync.get("handle");
      if (legacyHandle instanceof String text) {
        handle = text;
      }
    }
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
        handle,
        FileLimits.fromMap((Map<String, Object>) map.get("limits")),
        ListenConfig.fromMap((Map<String, Object>) map.get("listen")),
        ComputerConfig.fromMap((Map<String, Object>) map.get("computers")),
        (String) map.get("portal_domain"),
        TrustedProxies.fromYaml(map.get("trusted_proxies")),
        ApnsConfig.fromMap((Map<String, Object>) map.get("apns")));
  }

  /** This host with its operator handle replaced and everything else kept. */
  public HostYaml withHandle(String handle) {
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
  }

  /** This host with its optional wildcard portal domain replaced and everything else kept. */
  public HostYaml withPortalDomain(String portalDomain) {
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
  }

  /** This host with its trusted reverse-proxy CIDRs replaced and everything else kept. */
  public HostYaml withTrustedProxies(TrustedProxies trustedProxies) {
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
  }

  /** This host with its APNs push configuration replaced and everything else kept. */
  public HostYaml withApns(ApnsConfig apns) {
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
        handle,
        limits,
        listen,
        computers,
        portalDomain,
        trustedProxies,
        apns);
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
    if (Strings.isNotBlank(handle)) {
      map.put("handle", handle);
    }
    if (!limits.equals(FileLimits.defaults())) {
      map.put("limits", Map.of("file_max", limits.fileMax()));
    }
    if (!listen.isEmpty()) {
      map.put("listen", listen.toMap());
    }
    if (!computers.isEmpty()) {
      map.put("computers", computers.toMap());
    }
    if (Strings.isNotBlank(portalDomain)) {
      map.put("portal_domain", portalDomain);
    }
    if (!trustedProxies.isEmpty()) {
      map.put("trusted_proxies", trustedProxies.cidrs());
    }
    if (!apns.equals(ApnsConfig.disabled())) {
      map.put("apns", apns.toMap());
    }
    return map;
  }
}
