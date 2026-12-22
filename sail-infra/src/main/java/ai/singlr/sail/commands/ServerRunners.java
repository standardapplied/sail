/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.RateLimitGate;
import ai.singlr.sail.api.RunnerRouter;
import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerTunnelDoor;
import ai.singlr.sail.runner.TerminalWebSocketBridge;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.util.Optional;

/**
 * Control-plane runner subsystem boot helper for {@link ServerStartCommand}: marks stale online
 * runners offline on startup, binds the optional {@link RunnerTunnelDoor} (with {@code SAILPT10}
 * {@link RemoteTerminalRelay} demuxing), registers clean shutdown hooks, and provides the live
 * {@link RunnerRegistry} and {@link RunnerRouter.Tunnel}.
 */
final class ServerRunners {

  private final RunnerRegistry registry;
  private final RunnerRouter.Tunnel tunnel;
  private final Optional<String> connectUrl;
  private final Optional<RemoteTerminalRelay> remoteTerminal;

  private ServerRunners(
      RunnerRegistry registry,
      RunnerRouter.Tunnel tunnel,
      Optional<String> connectUrl,
      Optional<RemoteTerminalRelay> remoteTerminal) {
    this.registry = registry;
    this.tunnel = tunnel;
    this.connectUrl = connectUrl;
    this.remoteTerminal = remoteTerminal;
  }

  static ServerRunners boot(
      String host, int runnerPort, RunnerStore runners, GracefulShutdown shutdown)
      throws IOException {
    return boot(host, runnerPort, runners, shutdown, null, null, null);
  }

  static ServerRunners boot(
      String host,
      int runnerPort,
      RunnerStore runners,
      GracefulShutdown shutdown,
      InetSocketAddress localTerminalAddress,
      String publicHttpsOrigin,
      RateLimitGate rateLimits)
      throws IOException {
    runners.markAllOffline();
    var registry = RunnerRegistry.defaultSinks(runners::markOffline);
    shutdown.register(registry::closeAll);
    Optional<String> url = Optional.empty();
    Optional<RemoteTerminalRelay> remoteTerminal = Optional.empty();
    if (runnerPort > 0) {
      var bindAddress = new InetSocketAddress(host, runnerPort);
      var door = new RunnerTunnelDoor(bindAddress, runners, registry);
      if (rateLimits != null) {
        door.setPreAuthRateLimiter(rateLimits::tryAcquireAuthByAddress);
        door.setTerminalWsRateLimiter(rateLimits::tryAcquireTerminalWsByAddress);
      }
      door.start();
      var boundAddress = new InetSocketAddress(bindAddress.getAddress(), door.port());
      var terminalWsUrl = PublicTunnelUrls.terminalWsUrl(publicHttpsOrigin);
      var relay = new RemoteTerminalRelay(registry, boundAddress, terminalWsUrl);
      door.setRawProtocolHandler(relay::handleRawProtocol);
      door.setTerminalBridge(new TerminalWebSocketBridge(relay, localTerminalAddress));
      shutdown.register(door);
      url = Optional.of(PublicTunnelUrls.runnerConnectUrl(boundAddress, publicHttpsOrigin));
      remoteTerminal = Optional.of(relay);
    }
    var advertised = url;
    var tunnel =
        new RunnerRouter.Tunnel() {
          @Override
          public void disconnect(String runnerId) {
            registry.disconnect(runnerId, "revoked");
          }

          @Override
          public Optional<String> connectUrl() {
            return advertised;
          }
        };
    return new ServerRunners(registry, tunnel, url, remoteTerminal);
  }

  RunnerRegistry registry() {
    return registry;
  }

  RunnerRouter.Tunnel tunnel() {
    return tunnel;
  }

  Optional<String> connectUrl() {
    return connectUrl;
  }

  Optional<RemoteTerminalRelay> remoteTerminal() {
    return remoteTerminal;
  }

  static String connectUrlFor(InetSocketAddress bound) {
    return PublicTunnelUrls.runnerConnectUrl(bound, null);
  }

  static java.util.Map<String, Object> handleRemoteTerminalEvent(
      ai.singlr.sail.api.MessagingRouter.Stores messaging,
      String runnerId,
      java.util.Map<String, Object> params) {
    var project = params.get("project") instanceof String p ? p : "";
    var workspace = params.get("workspace") instanceof String w ? w : "";
    if (project.isBlank() || workspace.isBlank()) {
      return java.util.Map.of("ok", false);
    }
    var container = "main".equals(workspace) ? project : project + "-" + workspace;
    var assigned = messaging.runners().findAssignedByContainer(container);
    if (assigned.isEmpty()
        || assigned.get().revoked()
        || !runnerId.equals(assigned.get().runner().id())
        || !project.equals(assigned.get().project())
        || !workspace.equals(assigned.get().workspace())) {
      return java.util.Map.of("ok", false);
    }
    var threadId = assigned.get().threadId();
    var ownerId = messaging.runners().threadOwner(threadId).orElse(null);
    if (ownerId == null) {
      return java.util.Map.of("ok", false);
    }
    messaging.notifyTerminalSessionsChanged(ownerId, threadId);
    return java.util.Map.of("ok", true);
  }

  static java.util.Map<String, Object> handleRemoteAuthCapture(
      ai.singlr.sail.api.MessagingRouter.Stores messaging,
      String runnerId,
      java.util.Map<String, Object> params) {
    var runner = messaging.runners().findById(runnerId).orElse(null);
    if (runner == null || runner.kind() != RunnerStore.Kind.CLOUD_INCUS) {
      return java.util.Map.of("ok", false);
    }
    var threadId = params.get("thread_id") instanceof String t ? t : "";
    if (threadId.isBlank()
        || !messaging.runners().runnerOfThread(threadId).filter(runnerId::equals).isPresent()) {
      return java.util.Map.of("ok", false);
    }
    var ownerId = messaging.runners().threadOwner(threadId).orElse(null);
    if (ownerId == null || !(params.get("files") instanceof java.util.Map<?, ?> files)) {
      return java.util.Map.of("ok", false);
    }
    var harness = params.get("harness") instanceof String h ? h.strip() : "";
    if (!harness.isBlank() && !ai.singlr.sail.harness.Harnesses.names().contains(harness)) {
      return java.util.Map.of("ok", false);
    }
    try {
      var personAuth = ai.singlr.sail.engine.PersonAuthStore.onThisBox();
      var updated =
          ai.singlr.sail.engine.PersonAuthBundle.unpack(personAuth.personDir(ownerId), files);
      if (updated > 0) {
        var targets =
            harness.isBlank()
                ? java.util.List.of("claude-code", "codex", "antigravity")
                : java.util.List.of(harness);
        var now = messaging.clock().instant();
        for (var h : targets) {
          ai.singlr.sail.store.AgentAuthStore.recordCaptured(
              messaging.db(),
              messaging.streamLog(),
              ownerId,
              h,
              messaging.fdes().logins(),
              personAuth,
              now);
        }
      }
      return java.util.Map.of("ok", true, "updated", updated);
    } catch (Exception e) {
      System.err.println("  [runner] auth.capture failed for " + runnerId + ": " + e.getMessage());
      return java.util.Map.of("ok", false, "error", "Failed to capture auth.");
    }
  }
}
