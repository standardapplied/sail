/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.RunnerStore;
import java.util.Map;
import java.util.Objects;

/**
 * Handles inbound runner metadata ({@code hello}, {@code heartbeat}), {@code turn.event}, and
 * binary {@link RunnerStreamFrame} callbacks for {@link RunnerTunnelDoor}.
 */
final class RunnerTunnelCallbacks implements RunnerSession.Callbacks {

  private final RunnerStore store;
  private final RunnerRegistry registry;

  RunnerTunnelCallbacks(RunnerStore store, RunnerRegistry registry) {
    this.store = Objects.requireNonNull(store, "store");
    this.registry = Objects.requireNonNull(registry, "registry");
  }

  @Override
  public void onHello(String runnerId, Map<String, Object> payload) {
    var os = stringField(payload, "os", "");
    var arch = stringField(payload, "arch", "");
    var caps = capabilitiesJson(payload.get("capabilities"), false);
    var active = intField(payload, "active_computers", 0);
    store.markOnline(runnerId, os, arch, caps, active);
    registry.dispatchConnected(runnerId);
  }

  @Override
  public void onHeartbeat(String runnerId, Map<String, Object> payload) {
    var active = intField(payload, "active_computers", 0);
    var caps =
        payload.containsKey("capabilities")
            ? capabilitiesJson(payload.get("capabilities"), true)
            : null;
    store.heartbeat(runnerId, active, caps);
  }

  @Override
  public void onTurnEvent(String runnerId, Map<String, Object> payload) {
    registry.dispatchTurnEvent(runnerId, payload);
  }

  @Override
  public void onStreamFrame(String runnerId, RunnerStreamFrame frame) {
    registry.dispatchStreamFrame(runnerId, frame);
  }

  @Override
  public Map<String, Object> onRpcRequest(
      String runnerId, String method, Map<String, Object> params) throws Exception {
    return registry.dispatchReverseRpc(runnerId, method, params);
  }

  private static String stringField(Map<String, Object> map, String key, String fallback) {
    return map.get(key) instanceof String value ? value : fallback;
  }

  private static int intField(Map<String, Object> map, String key, int fallback) {
    return map.get(key) instanceof Number number ? number.intValue() : fallback;
  }

  @SuppressWarnings("unchecked")
  private static String capabilitiesJson(Object raw, boolean allowNull) {
    if (raw == null) {
      return allowNull ? null : "{}";
    }
    if (raw instanceof Map<?, ?> map) {
      return RunnerStore.validateCapabilitiesJson(
          YamlUtil.dumpJson((Map<String, Object>) map), allowNull);
    }
    if (raw instanceof String text) {
      return RunnerStore.validateCapabilitiesJson(text, allowNull);
    }
    throw new IllegalArgumentException("Runner capabilities must be a JSON object.");
  }
}
